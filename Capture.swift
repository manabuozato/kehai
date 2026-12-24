import AVFoundation
import CoreImage
import AppKit
import OSLog
import CoreMediaIO

final class Capture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let log=Logger(subsystem:"jp.manabuozato.White",category:"video")
    let work=DispatchQueue(label:"White.capture",qos:.userInitiated)
    let sink=Sink()
    private let subject = OSAllocatedUnfairLock<CGRect?>(initialState:nil)
    func resizeAnchor(for layout: Layout) -> CGPoint {
        layout.resizeAnchor(subject:subject.withLock { $0 } ?? CGRect(x:0,y:0,width:1,height:1))
    }
    // Initialize the display layer on the main thread only when a preview opens.
    private var previewLayer: AVSampleBufferDisplayLayer?
    private var display: AVSampleBufferDisplayLayer?
    func layerForPreview() -> AVSampleBufferDisplayLayer {
        dispatchPrecondition(condition: .onQueue(.main))
        if let layer=previewLayer {return layer}
        let layer=AVSampleBufferDisplayLayer()
        previewLayer=layer
        work.async { self.display=layer }
        return layer
    }
    func releasePreview() {
        previewLayer=nil
        work.async {
            self.display?.sampleBufferRenderer.flush(removingDisplayedImage:true)
            self.display=nil
        }
    }
    // Single video worker. Coalesce camera callbacks and discard stale frames.
    private static let arrivals=DispatchSource.makeUserDataAddSource(queue:DispatchQueue(label:"White.input",qos:.userInitiated))
    private var raw: (id:UInt32, stream:UInt32, queue:CMSimpleQueue)?
    private var rawTime=0.0, previousPTS = -1.0
    private var fallbackID=""
    private var cadence=PreviewCadence()
    private var held: CVPixelBuffer?
    private let adaptiveMask = AdaptiveMask()
    private func resetMotion() {
        adaptiveMask.reset()
        held=nil
        cadence=PreviewCadence()
    }
    override init() {
        super.init()
        Self.arrivals.setEventHandler { [weak self] in
            self?.work.sync { self?.readInput() }
        }
        Self.arrivals.resume()
    }
    private func startInput(_ device:AVCaptureDevice)->Bool {
        guard device.deviceType == .builtInWideAngleCamera,
              AVCaptureDevice.authorizationStatus(for:.video) == .authorized,
              fallbackID != device.uniqueID, let id=sink.find(device.uniqueID),
              let stream=sink.ids(id,UInt32(kCMIODevicePropertyStreams),UInt32(kCMIODevicePropertyScopeInput)).first else {return false}
        var result:Unmanaged<CMSimpleQueue>?
        guard CMIOStreamCopyBufferQueue(stream,{_,_,_ in Capture.arrivals.add(data:1)},nil,&result)==0,
              let queue=result?.takeRetainedValue() else {return false}
        guard CMIODeviceStartStream(id,stream)==0 else {return false}
        raw=(id,stream,queue); current=device.uniqueID
        renderer=Renderer(); rawTime=ProcessInfo.processInfo.systemUptime; last=rawTime
        previousPTS = -1
        log.notice("CMIO input started")
        return true
    }
    private func readInput() {
        guard let raw else {return}
        autoreleasepool {
            var latest:CMSampleBuffer?
            while let ptr=CMSimpleQueueDequeue(raw.queue) {
                latest=Unmanaged<CMSampleBuffer>.fromOpaque(ptr).takeRetainedValue()
            }
            guard let sample=latest,let b=sample.imageBuffer else {return}
            let width=CVPixelBufferGetWidth(b),height=CVPixelBufferGetHeight(b)
            if previousPTS<0 {log.notice("input size=\(width,privacy:.public)x\(height,privacy:.public)")}
            guard width>=1280,height>=720,width<=1920,height<=1080,width*9==height*16 else {
                fallbackID=current
                return
            }
            rawTime=ProcessInfo.processInfo.systemUptime
            let pts=sample.presentationTimeStamp.seconds
            if pts.isFinite && pts>previousPTS && pts-previousPTS<0.025 {return}
            previousPTS=pts
            render(b,pts:pts)
        }
    }
    var session: AVCaptureSession?
    var renderer: Renderer?
    var current="", preview=false
    var layout=Layout() {
        didSet { if layout != oldValue { resetMotion() } }
    }
    var report: (String,Bool)->Void = {_,_ in}
    var last=0.0, frames=0, sent=0, masks=0
    func stop() {
        if let raw {
            CMIODeviceStopStream(raw.id,raw.stream)
            while let ptr=CMSimpleQueueDequeue(raw.queue) {
                Unmanaged<CMSampleBuffer>.fromOpaque(ptr).release()
            }
            self.raw=nil
        }
        session?.stopRunning(); session=nil; renderer=nil; sink.stop()
        subject.withLock { $0=nil }
        display?.sampleBufferRenderer.flush(removingDisplayedImage:true)
        resetMotion()
        current=""; frames=0; sent=0; masks=0
    }
    func update(_ v: Layout, device: AVCaptureDevice?, show: Bool, demand: Bool, available: Bool) {
        work.async { [self] in
            layout=v
            if preview && !show { display?.sampleBufferRenderer.flush(removingDisplayedImage:true) }
            preview=show
            guard show || demand else {
                if raw != nil || session != nil || sink.connected { stop() }
                report(available ? "待機中" : Sink.waiting,false); return
            }
            guard let device else { stop(); report("カメラが見つかりません",false); return }
            if raw != nil && ProcessInfo.processInfo.systemUptime-rawTime>1.5 { fallbackID=current }
            if current != device.uniqueID || (raw == nil && session?.isRunning != true) || (raw != nil && fallbackID==current) {
                stop()
                if !startInput(device) {
                let s=AVCaptureSession()
                guard let input=try? AVCaptureDeviceInput(device:device),s.canAddInput(input) else { report("カメラを開けません",false); return }
                s.addInput(input)
                if s.canSetSessionPreset(.hd1280x720) { s.sessionPreset = .hd1280x720 }
                let o=AVCaptureVideoDataOutput()
                o.alwaysDiscardsLateVideoFrames=true
                if o.availableVideoPixelFormatTypes.contains(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
                    o.videoSettings=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                }
                guard s.canAddOutput(o) else { report("カメラの形式が未対応です",false); return }
                s.addOutput(o)
                if let c=o.connection(with:.video), c.isVideoMirroringSupported {
                    c.automaticallyAdjustsVideoMirroring=false; c.isVideoMirrored=false
                }
                o.setSampleBufferDelegate(self,queue:work)
                if device.activeFormat.videoSupportedFrameRateRanges.contains(where:{$0.minFrameRate<=30 && $0.maxFrameRate>=30}),
                   (try? device.lockForConfiguration()) != nil {
                    device.activeVideoMinFrameDuration=CMTime(value:1,timescale:30)
                    device.unlockForConfiguration()
                }
                renderer=Renderer(); session=s; current=device.uniqueID
                s.startRunning(); last=ProcessInfo.processInfo.systemUptime
                guard s.isRunning else { stop(); report("カメラを開始できません",false); return }
            }
            }
            if demand != sink.connected { resetMotion() }
            if !demand { sink.stop() }
            if demand && !sink.start() {
                if !show { stop() }
                report(Sink.name + " に接続できません",show); return
            }
            report(demand ? "仮想カメラ使用中" : available ? "プレビュー中" : "プレビュー中 ・ " + Sink.waiting,true)
        }
    }
    func captureOutput(_ output: AVCaptureOutput,didOutput sampleBuffer: CMSampleBuffer,from connection: AVCaptureConnection) {
        autoreleasepool {
            guard output === session?.outputs.first, let b=sampleBuffer.imageBuffer else { return }
            render(b,pts:sampleBuffer.presentationTimeStamp.seconds)
        }
    }
    private func render(_ b:CVPixelBuffer,pts:Double) {
            guard let renderer else { return }
            let fps=layout.fps
            let clock=pts.isFinite ? pts : ProcessInfo.processInfo.systemUptime
            if !cadence.accepts(clock,previewOnly:preview && !sink.connected,fps:fps) {
                if sink.connected, let held, let sample=renderer.timedFrame(held), sink.send(sample) {
                    sent+=1
                    #if !WHITE_CAMERA
                    sink.observe(sample,on:work)
                    #endif
                }
                return
            }
            held=nil
            let m: CIImage?
            if layout.transparency >= 100 {
                adaptiveMask.reset()
                m = nil
            } else if fps < 30 {
                // Each manually scheduled frame gets a fresh mask.
                m = renderer.mask(b)
            } else {
                m = adaptiveMask.resolve(b, at:pts) { renderer.mask(b) }
            }
            if preview, let bounds=renderer.subject { subject.withLock { $0=bounds } }
            let image=renderer.compose(CIImage(cvPixelBuffer:b),m,layout,
                                       contourStrength:fps < 30 ? 1 : adaptiveMask.contourStrength)
            guard let f=renderer.frame(image) else { resetMotion(); return }
            if fps < 30 && sink.connected { held=f.imageBuffer }
            if preview, let display {
                let r=display.sampleBufferRenderer
                if r.requiresFlushToResumeDecoding { r.flush() }
                if r.isReadyForMoreMediaData { r.enqueue(f) }
            }
            if sink.send(f) {
                sent+=1
                #if !WHITE_CAMERA
                sink.observe(f,on:work)
                #endif
            }
            frames+=1
            if m != nil && (fps < 30 || adaptiveMask.refreshed) { masks+=1 }
            let now=ProcessInfo.processInfo.systemUptime
            if now-last>=5 {
                log.notice("fps=\(Double(self.frames)/(now-self.last),privacy:.public) frames=\(self.frames,privacy:.public) sent=\(self.sent,privacy:.public) masks=\(self.masks,privacy:.public)")
                last=now; frames=0; sent=0; masks=0
            }
        }
}
