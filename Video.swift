import AVFoundation
import CoreMediaIO
import Vision
import CoreImage
import Metal
import IOSurface

enum DisplayLanguage {
    static func isJapanese(_ tag: String?) -> Bool {
        tag?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first == "ja"
    }
    static let japanese = isJapanese(Locale.preferredLanguages.first)
}

func tr(_ ja: String, _ en: String) -> String {
    DisplayLanguage.japanese ? ja : en
}

enum Mood: String, CaseIterable, Codable {
    case normal = "まあ ふつうに", small = "ちょこん", cool = "すーん", quiet = "けはいをけせ"
    // Keep the original raw values for saved layouts.
    var title: String {
        if DisplayLanguage.japanese { return rawValue }
        switch self {
        case .normal: return "As usual"
        case .small: return "Tucked away"
        case .cool: return "Low profile"
        case .quiet: return "Barely there"
        }
    }
    var values: (x: Double, size: Double, saturation: Double, transparency: Double) {
        switch self {
        case .normal: (0.69,  0.624, 80, 10)
        case .small:  (0.808, 0.576, 70, 30)
        case .cool:   (0.872, 0.384, 50, 40)
        case .quiet:  (0.915, 0.240,  0, 75)
        }
    }
    var hint: String {
        let v=values
        if !DisplayLanguage.japanese {
            let location = self == .normal ? "Bottom right, closer to center" : "Bottom right"
            return "\(location), size \((v.size*100).formatted(.number.precision(.fractionLength(0...1))))%, saturation \(Int(v.saturation))%, opacity \(Int(100-v.transparency))%"
        }
        let position = self == .normal ? "右下、少し中央寄り" : "右下"
        return "\(position)、サイズ\((v.size*100).formatted(.number.precision(.fractionLength(0...1))))%、彩度\(Int(v.saturation))%、不透明度\(Int(100-v.transparency))%"
    }
}

struct Layout: Codable, Equatable {
    var size = 0.55, x = 0.5, y = 0.725
    var mirror = false
    var camera = ""
    static let rates: [Double] = [0.1, 0.2, 0.5, 1, 5, 15, 30]
    private(set) var motionStep: Int? = nil
    var motion: Double {
        get { Double(motionStep.flatMap { Self.rates.indices.contains($0) ? $0 : nil } ?? (Self.rates.count-1)) }
        set {
            guard newValue.isFinite else { return }
            let step = Int(max(0,min(Double(Self.rates.count-1),newValue.rounded())))
            motionStep = step == Self.rates.count-1 ? nil : step
        }
    }
    var fps: Double { Self.rates[Int(motion)] }
    // Older saved layouts have no transparency field.
    private(set) var transparencyPercent: Int? = nil
    var transparency: Double {
        get { Double(min(100, max(0, transparencyPercent ?? 0))) }
        set { transparencyPercent = newValue.isFinite ? Int(min(100, max(0, newValue)).rounded()) : 0 }
    }
    private(set) var saturationPercent: Int? = nil
    var saturation: Double {
        get { Double(min(200,max(0,saturationPercent ?? 100))) }
        set { saturationPercent = newValue.isFinite ? Int(min(200,max(0,newValue)).rounded()) : 100 }
    }
    var mood: Mood? {
        Mood.allCases.first { mood in
            let v=mood.values
            return abs(v.size-size)<0.00001 && abs(v.x-x)<0.00001 &&
                abs(1-v.size/2-y)<0.00001 && v.saturation==saturation && v.transparency==transparency
        }
    }
    private(set) var lastMood: Mood? = nil
    mutating func restoreMood() {
        if let lastMood { apply(lastMood) }
    }
    mutating func apply(_ mood: Mood) {
        lastMood = mood
        motionStep = nil
        let v=mood.values
        size=v.size
        move(v.x,1-v.size/2)
        transparency=v.transparency
        saturation=v.saturation
    }
    mutating func move(_ u: Double, _ v: Double) {
        x = min(1,max(0,u)); y = min(1,max(0,v))
    }
    // Normalized offsets from the camera centre, with y increasing downwards.
    func resizeAnchor(subject: CGRect) -> CGPoint {
        let left = mirror ? 1 - subject.maxX : subject.minX
        let right = mirror ? 1 - subject.minX : subject.maxX
        let horizontal = x < 0.48 ? left : x > 0.52 ? right : 0.5
        let edgeX = x + (horizontal - 0.5) * size
        let edgeY = y + (subject.maxY - 0.5) * size
        return CGPoint(x:(min(1,max(0,edgeX))-x)/size, y:(min(1,max(0,edgeY))-y)/size)
    }
    mutating func zoom(_ factor: Double, anchor: CGPoint? = nil) {
        guard factor.isFinite else { return }
        let next = max(0.12,min(2,factor))
        guard next != size else { return }
        let fixed = anchor ?? resizeAnchor(subject:CGRect(x:0,y:0,width:1,height:1))
        move(x + (size-next)*fixed.x, y + (size-next)*fixed.y)
        size = next
    }
    mutating func place(_ index: Int) {
        let edge = min(0.5,size/2)
        move([edge,0.5,1-edge,0.5][index], index == 3 ? 0.5 : 1-edge)
    }
    static func load() -> Layout {
        guard let data = UserDefaults.standard.data(forKey:"layout"),
              var v = try? JSONDecoder().decode(Layout.self,from:data) else { return Layout() }
        v.size = min(2,max(0.12,v.size)); v.move(v.x,v.y)
        if v.lastMood == nil { v.lastMood = v.mood }
        return v
    }
}

final class Sink {
    #if WHITE_CAMERA
    static let uid = "63A24F27-A5DF-4F4F-91B7-AA2D0D3323E3"
    static let name = "kehai wo kese"
    #else
    static let uid = "7626645E-4425-469E-9D8B-97E0FA59AC75"
    static let name = "OBS Virtual Camera"
    #endif
    static let waiting = name + " 拡張の承認待ち"
    private var device: UInt32 = 0, stream: UInt32 = 0
    private var queue: CMSimpleQueue?
    var connected: Bool { queue != nil }
    func ids(_ object: UInt32, _ selector: UInt32, _ scope: UInt32 = UInt32(kCMIOObjectPropertyScopeGlobal)) -> [UInt32] {
        var a = CMIOObjectPropertyAddress(mSelector:selector,mScope:scope,mElement:0)
        var n: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object,&a,0,nil,&n)==0, n>0, n%4==0 else { return [] }
        var values = [UInt32](repeating:0,count:Int(n/4)), used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object,&a,0,nil,n,&used,&values)==0 else { return [] }
        return Array(values.prefix(Int(used/4)))
    }
    func find(_ target:String=Sink.uid) -> UInt32? {
        for d in ids(UInt32(kCMIOObjectSystemObject),UInt32(kCMIOHardwarePropertyDevices)) {
            var a = CMIOObjectPropertyAddress(mSelector:UInt32(kCMIODevicePropertyDeviceUID),mScope:UInt32(kCMIOObjectPropertyScopeGlobal),mElement:0)
            var value: Unmanaged<CFString>?, used: UInt32 = 0
            if CMIOObjectGetPropertyData(d,&a,0,nil,UInt32(MemoryLayout.size(ofValue:value)),&used,&value)==0,
               let uid = value?.takeRetainedValue() as String?, uid.uppercased()==target.uppercased() { return d }
        }
        return nil
    }
    private var lastSent = 0.0
    #if WHITE_CAMERA
    // White consumes buffers only while its source stream is open.
    // A full queue stops successful writes. Never interrupt a healthy stream.
    static func writerActive(lastSent: Double, now: Double) -> Bool {
        now >= lastSent && now - lastSent < 1.25
    }
    #else
    private var nextCheck = 0.0
    private var earlyReleases = [Double]()
    // Use surface lifetime only as a hint. CMIO confirms whether capture stops.
    func observe(_ sample: CMSampleBuffer, on work: DispatchQueue) {
        lastSent=ProcessInfo.processInfo.systemUptime
        guard let b=sample.imageBuffer, let ref=CVPixelBufferGetIOSurface(b) else {return}
        let surface=ref.takeUnretainedValue(), start=lastSent
        work.asyncAfter(deadline:.now() + .microseconds(950)) { [weak self] in
            guard let self, self.connected else {return}
            let now=ProcessInfo.processInfo.systemUptime
            guard now-start < 0.0014, !IOSurfaceIsInUse(surface) else {return}
            self.earlyReleases.removeAll {now-$0 > 3}
            self.earlyReleases.append(now)
        }
    }
    #endif
    func running(_ id: UInt32) -> Bool {
        ids(id, UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere)).first == 1
    }
    // The output stream itself counts as a client. Recheck between frames.
    func hasReader() -> Bool {
        guard connected else { return find().map(running) ?? false }
        let now = ProcessInfo.processInfo.systemUptime
        #if WHITE_CAMERA
        if Self.writerActive(lastSent:lastSent, now:now) { return true }
        stop()
        return false
        #else
        earlyReleases.removeAll {now-$0 > 3}
        if now < nextCheck && earlyReleases.count < 4 && now-lastSent < 3 { return true }
        earlyReleases.removeAll()
        nextCheck = now + 60
        guard CMIODeviceStopStream(device,stream) == 0 else { stop(); return false }
        // CMIO publishes the running flag asynchronously after StopStream.
        usleep(1000)
        guard running(device), CMIODeviceStartStream(device,stream) == 0 else {
            queue=nil
            return false
        }
        return true
        #endif
    }
    func start() -> Bool {
        if connected { return true }
        guard let d = find(), let s = ids(d,UInt32(kCMIODevicePropertyStreams),UInt32(kCMIODevicePropertyScopeOutput)).first else { return false }
        var q: Unmanaged<CMSimpleQueue>?
        guard CMIOStreamCopyBufferQueue(s,{_,_,_ in},nil,&q)==0, let buffer = q?.takeRetainedValue(),
              CMIODeviceStartStream(d,s)==0 else { return false }
        device=d; stream=s; queue=buffer; lastSent=ProcessInfo.processInfo.systemUptime
        #if !WHITE_CAMERA
        nextCheck=lastSent+60; earlyReleases.removeAll()
        #endif
        return true
    }
    func stop() {
        if connected { CMIODeviceStopStream(device,stream); queue=nil }
    }
    func send(_ frame: CMSampleBuffer) -> Bool {
        guard let q=queue, CMSimpleQueueGetCount(q)<CMSimpleQueueGetCapacity(q) else { return false }
        let ref = Unmanaged.passRetained(frame)
        if CMSimpleQueueEnqueue(q,element:ref.toOpaque()) != 0 { ref.release(); return false }
        #if WHITE_CAMERA
        lastSent=ProcessInfo.processInfo.systemUptime
        #endif
        return true
    }
}

// Limit preview-only work before Vision. Never pair an old mask with a new frame.
struct PreviewCadence {
    private var last: Double?
    mutating func accepts(_ pts: Double, previewOnly: Bool, fps: Double = 30) -> Bool {
        let rate = previewOnly ? min(15, fps) : fps
        guard rate < 30, pts.isFinite else { last=nil; return true }
        // Allow camera clock jitter, including 29.97 fps inputs.
        if let last, pts >= last, pts-last < 1.0/rate - 0.003 { return false }
        last=pts
        return true
    }
}

final class Renderer {
    let canvas = CGRect(x:0,y:0,width:1920,height:1080)
    let white = CIImage(color: .white)
    let context: CIContext
    let request = VNGeneratePersonSegmentationRequest()
    let sequence = VNSequenceRequestHandler()
    var pool: CVPixelBufferPool?
    var description: CMVideoFormatDescription?
    init() {
        let options: [CIContextOption:Any] = [.memoryTarget:16,.cacheIntermediates:false,.workingColorSpace:NSNull()]
        if let gpu = MTLCreateSystemDefaultDevice() { context=CIContext(mtlDevice:gpu,options:options) }
        else { context=CIContext(options:options) }
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let attrs: [String:Any] = [kCVPixelBufferWidthKey as String:1920,kCVPixelBufferHeightKey as String:1080,
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String:true,kCVPixelBufferIOSurfacePropertiesKey as String:[:]]
        CVPixelBufferPoolCreate(nil,nil,attrs as CFDictionary,&pool)
    }
    private(set) var subject: CGRect?
    func mask(_ buffer: CVPixelBuffer) -> CIImage? {
        subject = nil
        do { try sequence.perform([request],on:buffer) } catch { return nil }
        guard let m=request.results?.first?.pixelBuffer,
              CVPixelBufferLockBaseAddress(m,.readOnly)==0 else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(m,.readOnly) }
        guard let p=CVPixelBufferGetBaseAddress(m)?.assumingMemoryBound(to:UInt8.self) else { return nil }
        let w=CVPixelBufferGetWidth(m), h=CVPixelBufferGetHeight(m), row=CVPixelBufferGetBytesPerRow(m)
        var solid=0, empty=0, left=w, right=0, bottom=0
        for y in stride(from:0,to:h,by:4) {
            for x in stride(from:0,to:w,by:4) {
                let v=p[y*row+x]
                if v>200 {
                    solid+=1
                    left=min(left,x); right=max(right,x); bottom=max(bottom,y)
                } else if v<30 { empty+=1 }
            }
        }
        guard solid>max(3,w*h/8000), empty>w*h/1600 else { return nil }
        // Use the existing mask pass. Map fitted camera coordinates to the canvas.
        let fit = min(canvas.width / CGFloat(CVPixelBufferGetWidth(buffer)),
                      canvas.height / CGFloat(CVPixelBufferGetHeight(buffer)))
        let sx = fit * CGFloat(CVPixelBufferGetWidth(buffer)) / canvas.width
        let sy = fit * CGFloat(CVPixelBufferGetHeight(buffer)) / canvas.height
        subject = CGRect(x:0.5 + (CGFloat(left)/CGFloat(w)-0.5)*sx, y:0,
                         width:CGFloat(min(w,right+4)-left)/CGFloat(w)*sx,
                         height:0.5 + (CGFloat(min(h,bottom+4))/CGFloat(h)-0.5)*sy)
        return CIImage(cvPixelBuffer:m)
    }
    func compose(_ input: CIImage, _ mask: CIImage?, _ layout: Layout) -> CIImage {
        guard let mask, layout.transparency < 100 else { return white.cropped(to:canvas) }
        let box=input.extent
        let scale=layout.size*min(canvas.width/box.width,canvas.height/box.height)
        let t=CGAffineTransform(translationX:canvas.width*layout.x,y:canvas.height*(1-layout.y))
            .scaledBy(x:layout.mirror ? -scale : scale,y:scale).translatedBy(x:-box.midX,y:-box.midY)
        let m=mask.transformed(by:CGAffineTransform(scaleX:box.width/mask.extent.width,y:box.height/mask.extent.height))
            .transformed(by:t).applyingFilter("CIColorControls",parameters:[kCIInputContrastKey:1.14])
        let foreground = input.transformed(by:t)
        let colored = layout.saturation == 100 ? foreground :
            foreground.applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:layout.saturation/100])
        let result = colored.applyingFilter("CIBlendWithMask",parameters:[
            kCIInputBackgroundImageKey:white,kCIInputMaskImageKey:m]).cropped(to:canvas)
        guard layout.transparency > 0 else { return result }
        let veil = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: layout.transparency / 100))
        return veil.cropped(to: canvas).composited(over: result.applyingFilter("CIColorClamp"))
    }
    func frame(_ image: CIImage) -> CMSampleBuffer? {
        var out: CVPixelBuffer?
        let limit=[kCVPixelBufferPoolAllocationThresholdKey as String:4] as CFDictionary
        guard let pool,CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil,pool,limit,&out)==0,let out else { return nil }
        context.render(image,to:out,bounds:canvas,colorSpace:CGColorSpaceCreateDeviceRGB())
        return timedFrame(out)
    }
    // Reuse only a finished composite. Every transmitted sample needs a fresh timestamp.
    func timedFrame(_ out: CVPixelBuffer) -> CMSampleBuffer? {
        if description==nil { CMVideoFormatDescriptionCreateForImageBuffer(allocator:nil,imageBuffer:out,formatDescriptionOut:&description) }
        guard let description else { return nil }
        var timing=CMSampleTimingInfo(duration:CMTime(value:1,timescale:30),presentationTimeStamp:CMClockGetTime(CMClockGetHostTimeClock()),decodeTimeStamp:.invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator:nil,imageBuffer:out,formatDescription:description,sampleTiming:&timing,sampleBufferOut:&sample)
        return sample
    }
}
