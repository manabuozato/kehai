import AVFoundation
import CoreMediaIO
import Vision
import CoreImage
import Metal
import IOSurface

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

// Accessed only on Capture.work. Keep a mask and a small luma reference,
// never the camera buffer. Always composite the current camera image.
final class AdaptiveMask {
    private static let columns = 192, rows = 108
    private var reference = [UInt8](repeating: 0, count: columns * rows)
    private var sample = [UInt8](repeating: 0, count: columns * rows)
    private var cached: CIImage?
    private var lastRaw: CIImage?, olderRaw: CIImage?
    private var stamp = Double.nan, previous = Double.nan
    private var width = 0, height = 0
    private var format: OSType = 0
    private(set) var refreshed = false
    private var lastMotion = Double.nan
    // Bridge short gaps between moving frames, then fade back to the stable matte.
    var contourStrength: Double {
        let age = previous - lastMotion
        guard age.isFinite, age >= 0 else { return 0 }
        return min(1, max(0, (0.15 - age) / 0.075))
    }

    func reset() {
        cached = nil
        lastRaw = nil
        olderRaw = nil
        stamp = .nan
        previous = .nan
        lastMotion = .nan
        refreshed = false
    }

    func resolve(_ buffer: CVPixelBuffer, at time: Double, infer: () -> CIImage?) -> CIImage? {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let type = CVPixelBufferGetPixelFormatType(buffer)
        guard time.isFinite, w >= Self.columns, h >= Self.rows,
              type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
              type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(buffer) == 2,
              let moved = sampleMotion(buffer, w, h) else {
            reset()
            refreshed = true
            return infer()
        }
        if time <= previous || time - previous > 0.20 || w != width || h != height || type != format {
            lastMotion = .nan
        } else if moved && time - stamp < 0.15 {
            lastMotion = time
        }
        defer { previous = time }
        // Never reuse across a timestamp discontinuity or beyond 150 ms.
        if let cached, !moved, time > previous, time - stamp < 0.15,
           w == width, h == height, type == format {
            refreshed = false
            return cached
        }
        refreshed = true
        cached = nil
        guard let mask = infer() else { lastRaw = nil; olderRaw = nil; lastMotion = .nan; return nil }
        // Use only raw observations so the filter graph stays bounded.
        if !moved, time > previous, time - stamp <= 0.20,
           w == width, h == height, type == format,
           let lastRaw, lastRaw.extent == mask.extent {
            let history = olderRaw.map {
                lastRaw.applyingFilter("CIDissolveTransition", parameters: [
                    kCIInputTargetImageKey: $0, kCIInputTimeKey: 0.5
                ])
            } ?? lastRaw
            let stable = mask.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: history, kCIInputTimeKey: olderRaw == nil ? 0.45 : 0.60
            ])
            // Bound history at each pixel. Strong foreground and background win immediately.
            let ceiling = mask.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: 0.14])
            let floor = mask.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.14])
            cached = stable.applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: ceiling])
                .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: floor])
            olderRaw = lastRaw
        } else {
            olderRaw = nil
            cached = mask
        }
        lastRaw = mask
        stamp = time
        width = w
        height = h
        format = type
        swap(&sample, &reference)
        return cached
    }

    private func sampleMotion(_ buffer: CVPixelBuffer, _ w: Int, _ h: Int) -> Bool? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == 0 else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let p = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        // Compare with the last successful inference so slow motion accumulates.
        return reference.withUnsafeBufferPointer { old in
            sample.withUnsafeMutableBufferPointer { current in
                let a = old.baseAddress!, b = current.baseAddress!
                var changed = 0, peak = 0, total = 0
                for y in 0..<Self.rows {
                    let line = p + ((2*y + 1) * h / (2*Self.rows)) * stride
                    var rowChanges = 0
                    for x in 0..<Self.columns {
                        let i = y * Self.columns + x
                        let q = line + ((2*x + 1) * w / (2*Self.columns))
                        let value: UInt8
                        if w >= 6 * Self.columns && h >= 6 * Self.rows {
                            let upper = Int(q[-stride-1]) + Int(q[-stride+1])
                            let lower = Int(q[stride-1]) + Int(q[stride+1])
                            value = UInt8((upper + lower + 2) >> 2)
                        } else { value = q[0] }
                        b[i] = value
                        let delta = abs(Int(value) - Int(a[i]))
                        total += delta
                        if delta > 22 { rowChanges += 1 }
                    }
                    changed += rowChanges
                    peak = max(peak, rowChanges)
                }
                // Never suppress local motion, hands, or a large scene change.
                let n = Self.columns * Self.rows
                if changed > 650 || peak >= 32 || total > 12 * n { return true }
                if total <= 6 * n && changed <= 124 && peak < 12 { return false }
                // Horizontal lighting bands can change the luma of a whole
                // scanline. Discount only the common shift present on both
                // sides. This affects scheduling only, never output pixels.
                let half = Self.columns / 2
                var shared = 0, adjusted = 0
                for y in 0..<Self.rows {
                    let offset = y * Self.columns
                    var left = 0, right = 0
                    for x in 0..<half {
                        let i = offset + x
                        left += Int(b[i]) - Int(a[i])
                        right += Int(b[i+half]) - Int(a[i+half])
                    }
                    let common = (left > 0) == (right > 0) ? min(abs(left), abs(right)) : 0
                    shared += 2 * common
                    if changed > 124 || peak >= 12 {
                        let shift = (left > 0 ? 1 : -1) * min(16,(common + half/2)/half)
                        var local = 0
                        for x in 0..<Self.columns {
                            let i = offset + x
                            if abs(Int(b[i]) - Int(a[i]) - shift) > 22 { local += 1 }
                        }
                        adjusted += local
                        if local >= 12 || adjusted > 124 { return true }
                    }
                }
                return total - shared > 6 * n
            }
        }
    }
}

// Limit preview-only work before Vision.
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
    private let solo = true
    private let outputSpace = CGColorSpaceCreateDeviceRGB()
    private var lock = SubjectLock()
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
        let full = CIImage(cvPixelBuffer:m)
        var keep = 0..<w
        if solo {
            guard let span=lock.select(p,w,h,row,at:ProcessInfo.processInfo.systemUptime) else {return nil}
            keep=span
        }
        var solid=0, empty=0, left=w, right=0, bottom=0
        if solo {
            left=lock.left; right=lock.right; bottom=lock.bottom
        } else {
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
        }
        // Use the existing mask pass. Map fitted camera coordinates to the canvas.
        let fit = min(canvas.width / CGFloat(CVPixelBufferGetWidth(buffer)),
                      canvas.height / CGFloat(CVPixelBufferGetHeight(buffer)))
        let sx = fit * CGFloat(CVPixelBufferGetWidth(buffer)) / canvas.width
        let sy = fit * CGFloat(CVPixelBufferGetHeight(buffer)) / canvas.height
        subject = CGRect(x:0.5 + (CGFloat(left)/CGFloat(w)-0.5)*sx, y:0,
                         width:CGFloat(min(w,right+4)-left)/CGFloat(w)*sx,
                         height:0.5 + (CGFloat(min(h,bottom+4))/CGFloat(h)-0.5)*sy)
        if keep == 0..<w {return full}
        let selected=full.cropped(to:CGRect(x:keep.lowerBound,y:0,width:keep.count,height:h))
        return selected.composited(over:CIImage(color:.black).cropped(to:full.extent))
    }
    // Narrow the transition without changing the original solid foreground gain.
    // Clamp before the existing contrast adjustment to preserve preset opacity.
    func refinedMask(_ mask: CIImage) -> CIImage {
        mask.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 3.2])
            .applyingFilter("CIColorClamp")
            .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.14])
    }
    // Follow the current frame along the normal of the Vision silhouette.
    // Sample both sides; corrections are local and never expose a zero mask.
    static let contourKernel: CIKernel? = {
        guard MTLCreateSystemDefaultDevice()?.supportsDynamicLibraries == true else { return nil }
        let source = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        using namespace coreimage;
        [[stitchable]] float4 contour(coreimage::sampler matte, coreimage::sampler camera, float stepSize, float amount, destination dest) {
            float2 p = dest.coord();
            float a = matte.sample(matte.transform(p)).r;
            if (a <= 0.28 || a >= 0.72) return float4(a,a,a,1);
            float2 dx = float2(stepSize,0), dy = dx.yx;
            float2 g = float2(matte.sample(matte.transform(p+dx)).r - matte.sample(matte.transform(p-dx)).r,
                              matte.sample(matte.transform(p+dy)).r - matte.sample(matte.transform(p-dy)).r);
            float strength = length(g);
            if (strength < 0.09) return float4(a,a,a,1);
            float2 n = g * (stepSize / strength);
            float2 inside = p + n * 2.5, outside = p - n * 2.5;
            float hi = matte.sample(matte.transform(inside)).r;
            float lo = matte.sample(matte.transform(outside)).r;
            float3 fg = camera.sample(camera.transform(inside)).rgb;
            float3 bg = camera.sample(camera.transform(outside)).rgb;
            float3 c = camera.sample(camera.transform(p)).rgb;
            // Sample along the tangent so an isolated speck cannot pull the contour.
            float2 tangent = float2(-n.y,n.x) * 1.8;
            float3 l = camera.sample(camera.transform(p-tangent)).rgb;
            float3 r = camera.sample(camera.transform(p+tangent)).rgb;
            float3 spread = max(abs(c-l),abs(c-r));
            float agreement = 1.0 - smoothstep(0.001,0.018,dot(spread,spread));
            float3 axis = fg - bg;
            float energy = dot(axis,axis);
            float t = saturate(dot(c-bg,axis) / max(energy,0.0001));
            float3 error = c - mix(bg,fg,t);
            float trust = smoothstep(0.45,0.84,hi-lo) * smoothstep(0.008,0.064,energy)
                        * (1.0 - smoothstep(0.003,0.05,dot(error,error)));
            // Limit both directions equally. On a shallow matte ramp even a
            // small alpha change can displace the outline by several pixels.
            float limit = min(0.14, strength * 0.20);
            float band = 1.0 - smoothstep(0.10, 0.22, abs(a - 0.5));
            float delta = clamp((t - a) * 0.85, -limit, limit);
            float raw = a + amount * band * trust * delta;
            float value = mix(raw,min(a,raw+0.060),(1.0-agreement)*smoothstep(0.37,0.49,raw));
            // Restore the steep transition without moving its midpoint.
            value += amount * (1.0 - agreement) * clamp((value - 0.5) * 0.18, -0.04, 0.04);
            return float4(value,value,value,1);
        }
        """
        do { return try CIKernel.kernels(withMetalString: source).first }
        catch { return nil }
    }()

    func contourMask(_ mask: CIImage, _ input: CIImage, strength: Double = 1) -> CIImage {
        let box = input.extent
        let scaled = mask.transformed(by: CGAffineTransform(scaleX: box.width/mask.extent.width,
                                                             y: box.height/mask.extent.height))
        let radius = max(1.5, box.width / 230)
        guard strength > 0, let kernel = Self.contourKernel else { return scaled }
        return kernel.apply(extent: box, roiCallback: { _, rect in
            rect.insetBy(dx: -ceil(2.5*radius+1), dy: -ceil(2.5*radius+1))
        }, arguments: [scaled.clampedToExtent(), input.clampedToExtent(), radius, strength]) ?? scaled
    }
    func compose(_ input: CIImage, _ mask: CIImage?, _ layout: Layout, contourStrength: Double = 0) -> CIImage {
        let gray = layout.background
        let background = gray == 1 ? white : CIImage(color: CIColor(red:gray, green:gray, blue:gray))
        guard let mask, layout.transparency < 100 else { return background.cropped(to:canvas) }
        let box=input.extent
        let scale=layout.size*min(canvas.width/box.width,canvas.height/box.height)
        let t=CGAffineTransform(translationX:canvas.width*layout.x,y:canvas.height*(1-layout.y))
            .scaledBy(x:layout.mirror ? -scale : scale,y:scale).translatedBy(x:-box.midX,y:-box.midY)
        let m=refinedMask(contourMask(mask,input,strength:contourStrength).transformed(by:t))
        // The mask can reach past the camera frame, where there are no pixels.
        // Extend the edge colour, then keep only whole pixels inside the frame.
        let foreground = input.clampedToExtent().transformed(by:t)
        let edge = box.applying(t)
        let frame = CGRect(x:ceil(edge.minX), y:ceil(edge.minY),
                           width:max(0,floor(edge.maxX)-ceil(edge.minX)), height:max(0,floor(edge.maxY)-ceil(edge.minY)))
        let colored = layout.saturation == 100 ? foreground :
            foreground.applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:layout.saturation/100])
        // Contrast can push the mask outside 0...1, tinting a mid-gray backdrop.
        // Keep the original white pipeline unchanged.
        let blendMask = gray == 1 ? m : m.applyingFilter("CIColorClamp")
        let result = colored.applyingFilter("CIBlendWithMask",parameters:[
            kCIInputBackgroundImageKey:background,kCIInputMaskImageKey:blendMask])
            .cropped(to:frame).composited(over:background).cropped(to:canvas)
        guard layout.transparency > 0 else { return result }
        let veil = CIImage(color: CIColor(red: gray, green: gray, blue: gray, alpha: layout.transparency / 100))
        return veil.cropped(to: canvas).composited(over: result.applyingFilter("CIColorClamp"))
    }
    func frame(_ image: CIImage) -> CMSampleBuffer? {
        var out: CVPixelBuffer?
        let limit=[kCVPixelBufferPoolAllocationThresholdKey as String:4] as CFDictionary
        guard let pool,CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil,pool,limit,&out)==0,let out else { return nil }
        context.render(image,to:out,bounds:canvas,colorSpace:solo ? outputSpace : CGColorSpaceCreateDeviceRGB())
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
// The camera is fixed. Track the original horizontal span, not the largest newcomer.
struct SubjectLock {
    private var anchor: Range<Int>?
    private var excluded: Range<Int>?
    private var separated = 0
    private var protectedSide = 0
    private var clean = 0
    // The lock must expire. Otherwise a subject who returns in another place,
    // or two people from the start, would stay white for the whole meeting.
    private static let vacancy = 3.0, relocation = 5.0, ambiguity = 3.0
    private var vacantSince: Double?
    private var ambiguousSince: Double?
    private var candidate: (span: Range<Int>, since: Double)?
    // After an empty view, someone walks in from an edge. Do not lock onto the
    // first visible sliver. Follow a lone silhouette until it settles.
    private static let settling = 3.0
    private var arriving = false
    private var arrivedAt: Double?
    private mutating func release() {
        anchor=nil; excluded=nil; candidate=nil
        separated=0; protectedSide=0; clean=0
    }
    private(set) var left=0, right=0, bottom=0
    private var counts = [Int](repeating: 0, count: 64)
    mutating func select(_ p: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ row: Int, at now: Double = 0) -> Range<Int>? {
        guard w >= 64, h >= 32 else { return nil }
        left=w; right=0; bottom=0
        var solid=0, empty = 0, bits: UInt64 = 0
        counts.withUnsafeMutableBufferPointer { c in
            let base = c.baseAddress!
            base.update(repeating:0, count:64)
            for y in stride(from: 2, to: h, by: 6) {
                let line = p + y * row
                for i in 0..<64 {
                    let v = line[((2*i+1)*w)>>7]
                    if v > 200 { base[i] += 1; solid += 1; bottom = y }
                    else if v < 30 { empty += 1 }
                }
            }
            for i in 0..<64 where base[i] > 0 { bits |= UInt64(1) << i; left=min(left,i*w/64); right=max(right,(i+1)*w/64-1) }
        }
        guard solid > max(3,h/48), bits != 0 else {
            candidate=nil; ambiguousSince=nil
            let since=vacantSince ?? now
            vacantSince=since
            if now-since >= Self.vacancy { release(); arriving=true; arrivedAt=nil }
            return nil
        }
        vacantSince=nil
        guard empty > h/9 else { return nil }
        bits |= (bits << 1) & (bits >> 1)
        var found=0
        var chosen: Range<Int>?, best=0, other: Range<Int>?
        var largest: Range<Int>?, largestMass=0
        while bits != 0 {
            let lo=bits.trailingZeroBitCount, hi=lo+(~(bits >> lo)).trailingZeroBitCount
            bits &= UInt64.max << hi
            var mass=0
            for i in lo..<hi { mass += counts[i] }
            guard mass > max(3,h/24) else {continue}
            found+=1
            guard found <= 2 else { candidate=nil; ambiguousSince=nil; return nil }
            let span=lo..<hi
            if mass > largestMass && excluded?.overlaps(span) != true { largest=span; largestMass=mass }
            var score=mass
            if let a=anchor {
                let overlap=min(hi,a.upperBound)-max(lo,a.lowerBound)
                score = overlap > 0 && overlap*3 >= a.count && span.count*2 >= a.count ? overlap*128/(a.count+span.count) : 0
            }
            if score > best { other=chosen ?? other; chosen=span; best=score }
            else { other=span }
        }
        if arriving {
            let since=arrivedAt ?? now
            arrivedAt=since
            if found > 1 || now-since >= Self.settling { arriving=false }
            else if let span=largest { anchor=span; chosen=span }
        }
        guard let picked=chosen else {
            // Someone else is in view. Accept them only after they stay put,
            // never a passer-by or the person already excluded beside the subject.
            ambiguousSince=nil
            guard let span=largest else { candidate=nil; return nil }
            if let c=candidate, (min(span.upperBound,c.span.upperBound)-max(span.lowerBound,c.span.lowerBound))*2 >= max(span.count,c.span.count) {
                if now-c.since >= Self.relocation { release() }
            } else { candidate=(span,now) }
            return nil
        }
        candidate=nil
        if anchor == nil && other != nil {
            // Wait for one person to leave, then settle on the larger silhouette.
            let since=ambiguousSince ?? now
            ambiguousSince=since
            guard now-since >= Self.ambiguity else { return nil }
        }
        ambiguousSince=nil
        // Hold only the boundary facing the newcomer. The current mask still
        // determines the face, the free side, and all background pixels.
        if let a=anchor, other == nil {
            let growRight = picked.upperBound - a.upperBound
            let growLeft = a.lowerBound - picked.lowerBound
            if protectedSide == 0 {
                // A single silhouette often widens as exposure settles or
                // the subject raises an arm. Require a distinct second span.
                if let e=excluded, separated >= 2 {
                    protectedSide = e.lowerBound >= a.upperBound ? 1 : -1
                }
            }
            if protectedSide != 0 {
                let fromRight = protectedSide > 0
                let growth = fromRight ? growRight : growLeft
                clean = growth <= 1 ? clean+1 : 0
                if clean < 2 {
                    // Use an inward safety margin while the silhouettes touch.
                    let inset = max(1,a.count/10)
                    let lo = fromRight ? 0 : (a.lowerBound+inset)*w/64
                    let hi = fromRight ? (a.upperBound-inset)*w/64 : w
                    left=max(left,lo)
                    right=min(right,hi-1)
                    guard left < right else { return nil }
                    return lo..<hi
                }
            }
        }
        protectedSide=0
        clean=0
        if let other {
            separated = excluded?.overlaps(other) == true ? min(2,separated+1) : 1
        } else { separated=0 }
        // Keep the trusted span during pure expansion, including a gradual
        // reach. The visible matte still covers the entire current silhouette.
        // Lateral movement updates the anchor as soon as either edge recedes.
        if let a=anchor, other == nil, picked.count > a.count,
           picked.lowerBound <= a.lowerBound, picked.upperBound >= a.upperBound {
            excluded=nil
            return 0..<w
        }
        anchor=picked
        excluded=other
        guard let other else { return 0..<w }
        let edge=(other.lowerBound>picked.lowerBound ? picked.upperBound+other.lowerBound : other.upperBound+picked.lowerBound)*w/128
        left=picked.lowerBound*w/64; right=picked.upperBound*w/64-1
        return other.lowerBound>picked.lowerBound ? 0..<edge : edge..<w
    }
}
