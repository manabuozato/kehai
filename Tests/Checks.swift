import Metal
import AVFoundation
import CoreImage
import CoreMediaIO
@main struct Checks {
 static func checkLabels() {
    precondition(DisplayLanguage.isJapanese("ja-JP") && DisplayLanguage.isJapanese("ja"))
    precondition(!DisplayLanguage.isJapanese("fr-FR") && !DisplayLanguage.isJapanese(nil))
    precondition(DisplayLanguage.isJapanese("JA_jp"))
    precondition(!DisplayLanguage.isJapanese("en-JP"))
    let japanese = DisplayLanguage.japanese
    let titles = japanese
        ? ["まあ ふつうに","ちょこん","すーん","けはいをけせ"]
        : ["As usual","Tucked away","Low profile","Barely there"]
    precondition(Mood.allCases.map(\.title) == titles)
    let speeds = japanese
        ? ["約10秒に1回","約5秒に1回","約2秒に1回","約1秒に1回","最大5 fps","最大15 fps","最大30 fps"]
        : ["Every 10s","Every 5s","Every 2s","Every 1s","Up to 5 fps","Up to 15 fps","Up to 30 fps"]
    precondition(Layout.rates.map(motionLabel) == speeds)
    precondition(displayStatus("待機中") == (japanese ? "待機中" : "Ready"))
    precondition(displayStatus("プレビュー中 ・ " + Sink.waiting) == (japanese
        ? "プレビュー中 ・ " + Sink.waiting
        : "Previewing · Waiting for \(Sink.name) extension approval"))
    precondition(displayStatus("unknown") == "unknown")
    print("PASS labels, motion rates and camera status", japanese ? "ja" : "en")
 }


 static func checkSubjectLock() {
  var lock = SubjectLock()
  func test(_ spans: [Range<Int>]) -> Range<Int>? {
   var bytes = [UInt8](repeating:0,count:384*216)
   for y in 30..<216 { for span in spans {
    for x in span.lowerBound*6..<span.upperBound*6 {bytes[y*384+x]=255}
   }}
   return bytes.withUnsafeBufferPointer {lock.select($0.baseAddress!,384,216,384)}
  }
  precondition(test([8..<32,44..<56]) == nil)
  precondition(test([8..<32,44..<56]) == nil)
  precondition(test([8..<32]) == 0..<384)
  precondition(test([8..<32,44..<56]) == 0..<228)
  precondition(test([8..<32,44..<56]) == 0..<228)
  precondition(test([8..<56]) == 0..<180)
  precondition(test([44..<56]) == nil)
  precondition(test([]) == nil)
  precondition(test([8..<32]) == 0..<180)
  precondition(test([8..<32]) == 0..<384)
  print("PASS initial ambiguity, lock, right exclusion, known merge, departure, blank, recovery")
  precondition(test([8..<45]) == 0..<384)
  lock = SubjectLock()
  precondition(test([32..<58]) == 0..<384)
  precondition(test([0..<20,32..<58]) == 156..<384)
  precondition(test([0..<20,32..<58]) == 156..<384)
  precondition(test([0..<10,16..<23,32..<58]) == nil)
  precondition(test([0..<58]) == 204..<384)
  print("PASS left exclusion, three spans")
  lock = SubjectLock()
  precondition(test([23..<41]) == 0..<384)
  for _ in 0..<30 {
   precondition(test([10..<54]) == 0..<384)
   precondition(test([10..<54]) == 0..<384)
   precondition(test([23..<41]) == 0..<384)
  }
  precondition(test([10..<54]) == 0..<384)
  precondition(test([43..<63]) == nil)
  precondition(test([]) == nil)
  precondition(test([23..<41]) == 0..<384)
  for radius in 9...23 {
   precondition(test([(32-radius)..<(32+radius)]) == 0..<384)
  }
  precondition(test([48..<63]) == nil)
  for _ in 0..<30 { precondition(test([23..<41]) == 0..<384) }
  for x in 24...38 { precondition(test([x..<(x+18)]) == 0..<384) }
  precondition(test([2..<20]) == nil)
  precondition(test([]) == nil)
  print("PASS gradual reach, recovery, lateral movement and disjoint rejection")
  print("PASS wide silhouette, return, disjoint stranger and empty frame")
  // Times are seconds at 30 fps. Returns the first visible time after start.
  var clock = 0.0
  func hold(_ spans: [Range<Int>], _ seconds: Double) -> (first: Double?, last: Range<Int>?) {
   var bytes = [UInt8](repeating:0,count:384*216)
   for y in 30..<216 { for span in spans {
    for x in span.lowerBound*6..<span.upperBound*6 {bytes[y*384+x]=255}
   }}
   let start=clock
   var first: Double?, last: Range<Int>?
   for _ in 0..<Int(seconds*30) {
    last=bytes.withUnsafeBufferPointer {lock.select($0.baseAddress!,384,216,384,at:clock)}
    if last != nil && first == nil { first=clock-start }
    clock+=1/30.0
   }
   return (first,last)
  }
  lock = SubjectLock()
  precondition(hold([8..<26],1).first == 0)
  precondition(hold([],3.5).first == nil)
  precondition(hold([36..<54],1).first == 0)
  lock = SubjectLock()
  precondition(hold([16..<46],1).first == 0)
  precondition(hold([],3.5).first == nil)
  precondition(hold([25..<38],1).first == 0)
  print("PASS subject returns elsewhere or smaller after three empty seconds")
  lock = SubjectLock()
  _ = hold([8..<26],1)
  precondition(hold([],2).first == nil)
  precondition(hold([36..<54],4).first == nil)
  precondition(hold([8..<26],1).first == 0)
  let moved=hold([36..<54],7)
  precondition(moved.first! >= 5 && moved.first! < 5.2 && moved.last == 0..<384)
  print("PASS short absence keeps the lock, settled relocation after five seconds")
  lock = SubjectLock()
  _ = hold([8..<20],1)
  for x in stride(from:24,to:50,by:1) { precondition(hold([x..<(x+12)],0.4).first == nil) }
  lock = SubjectLock()
  _ = hold([8..<26],1)
  _ = hold([8..<26,40..<54],2)
  precondition(hold([40..<54],60).first == nil)
  print("PASS walking passer-by and excluded bystander stay hidden")
  lock = SubjectLock()
  let pair=hold([4..<16,30..<56],5)
  precondition(pair.first! >= 3 && pair.first! < 3.2 && pair.last == 138..<384)
  precondition(hold([4..<16,24..<36,44..<56],5).first == nil)
  print("PASS two people from the start settle on the larger silhouette")
  for speed in [8.0,16,30] { for side in 0..<3 {
   lock = SubjectLock()
   _ = hold([8..<26],1)
   _ = hold([],4)
   var hidden=0
   for i in 0..<240 {
    let t=Double(i)/30
    let x=side == 0 ? max(36,64-speed*t) : side == 1 ? min(40,-18+speed*t) :
        t*speed < 44 ? 64-speed*t : min(38,20+speed*(t-44/speed))
    let lo=max(0,Int(x)), hi=min(64,Int(x)+18)
    if hi-lo >= 3 && hold([lo..<hi],1/30.0+0.0001).first == nil { hidden+=1 }
   }
   precondition(hidden <= 3)
  }}
  lock = SubjectLock()
  _ = hold([],4)
  precondition(hold([30..<48],4).first == 0)
  precondition(hold([4..<16],2).first == nil)
  print("PASS walking in from either edge stays visible, then locks")
 }

 // A bright camera image on white must never produce a dark pixel, even when
 // the subject touches a camera edge that lies inside the output canvas.
 static func checkCameraFrame() {
  let renderer=Renderer(), full=CGRect(x:0,y:0,width:1920,height:1080)
  let input=CIImage(color:CIColor(red:0.78,green:0.78,blue:0.78)).cropped(to:full)
  for mirror in [false,true] { for strength in [0.0,1] { for side in 0..<4 {
   var b: CVPixelBuffer?
   CVPixelBufferCreate(nil,512,384,kCVPixelFormatType_OneComponent8,[kCVPixelBufferIOSurfacePropertiesKey:[:]] as CFDictionary,&b)
   CVPixelBufferLockBaseAddress(b!,[])
   let p=CVPixelBufferGetBaseAddress(b!)!.assumingMemoryBound(to:UInt8.self), row=CVPixelBufferGetBytesPerRow(b!)
   for y in 0..<384 { for x in 0..<512 {
    p[y*row+x] = [x<110 && y>120, x>400 && y>120, x>180 && x<330 && y<260, x>180 && x<330 && y>120][side] ? 255:0
   }}
   CVPixelBufferUnlockBaseAddress(b!,[])
   var layout=Layout(); layout.zoom(0.624); layout.move(0.4,0.45); layout.mirror=mirror
   let out=renderer.frame(renderer.compose(input,CIImage(cvPixelBuffer:b!),layout,contourStrength:strength))!.imageBuffer!
   CVPixelBufferLockBaseAddress(out,.readOnly)
   let q=CVPixelBufferGetBaseAddress(out)!.assumingMemoryBound(to:UInt8.self), stride=CVPixelBufferGetBytesPerRow(out)
   var seen=0
   for y in 0..<1080 { for x in 0..<1920 {
    let v=q[y*stride+x*4+1]
    precondition(v>=190)
    if v<230 { seen+=1 }
   }}
   CVPixelBufferUnlockBaseAddress(out,.readOnly)
   precondition(seen>20_000)
  }}}
  print("PASS no dark block when the subject touches any camera edge")
 }

 static func checkAdaptiveMask() {
    func make(_ value: UInt8, _ width: Int = 384, _ type: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) -> CVPixelBuffer {
        var b: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil,width,216,type,nil,&b)==0)
        let buffer=b!
        precondition(CVPixelBufferLockBaseAddress(buffer,[])==0)
        for i in 0..<CVPixelBufferGetPlaneCount(buffer) {
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer,i)!,i==0 ? Int32(value):128,
                   CVPixelBufferGetHeightOfPlane(buffer,i)*CVPixelBufferGetBytesPerRowOfPlane(buffer,i))
        }
        CVPixelBufferUnlockBaseAddress(buffer,[])
        return buffer
    }
    let gate=AdaptiveMask(), still=make(100), cut=make(22)
    let mask=CIImage(color:.white)
    var calls=0
    func read(_ b:CVPixelBuffer,_ time:Double,_ valid:Bool=true) -> CIImage? {
        gate.resolve(b,at:time) {calls+=1;return valid ? mask:nil}
    }
    for i in 0..<30 { precondition(read(still,Double(i)/30) != nil) }
    precondition(calls==6)
    gate.reset()
    for i in 0..<12 { _=read(still,Double(i)/12) }
    precondition(calls==12)
    gate.reset()
    _=read(still,0)
    precondition(read(cut,0.033,false)==nil && gate.refreshed)
    precondition(read(still,0.066,false)==nil && gate.refreshed)
    _=read(still,0.1)
    precondition(gate.refreshed)
    _=read(still,0.133)
    precondition(!gate.refreshed)
    for t in [0.12,0.12,0.4,Double.nan,0.41] {
        _=read(still,t);precondition(gate.refreshed)
    }
    gate.reset()
    _=read(still,0.42);precondition(gate.refreshed)
    _=read(make(100,768),0.43);precondition(gate.refreshed)
    _=read(make(100,768,kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),0.44)
    precondition(gate.refreshed)
    let rgb=make(100,384,kCVPixelFormatType_32BGRA)
    _=read(rgb,0.45);precondition(gate.refreshed)
    _=read(rgb,0.46);precondition(gate.refreshed)
    _=read(still,0.47)
    let hand=make(100)
    CVPixelBufferLockBaseAddress(hand,[])
    memset(CVPixelBufferGetBaseAddressOfPlane(hand,0)!+CVPixelBufferGetBytesPerRowOfPlane(hand,0),200,30)
    CVPixelBufferUnlockBaseAddress(hand,[])
    _=read(hand,0.5);precondition(gate.refreshed)
    _=read(make(108),0.53);precondition(gate.refreshed)
    let r = Renderer()
    func level(_ image: CIImage) -> Int {
        var pixel: UInt8 = 0
        r.context.render(image, toBitmap:&pixel, rowBytes:1,
                         bounds:CGRect(x:0,y:0,width:1,height:1),format:.L8,colorSpace:nil)
        return Int(pixel)
    }
    let black = CIImage(color:.black)
    gate.reset()
    _ = read(still, 1)
    let fade = gate.resolve(still, at:1.17) { black }!
    precondition(abs(level(fade)-36)<=1 && level(r.refinedMask(fade))==0)
    let secondBlack = gate.resolve(still, at:1.34) { black }!
    precondition(level(secondBlack) <= 37 && level(r.refinedMask(secondBlack)) == 0)
    precondition(level(gate.resolve(still, at:1.51) { black }!) == 0)

    precondition(level(gate.resolve(hand, at:1.68) { black }!)==0)
    _ = read(still, 1.85)
    precondition(read(still,2.02,false)==nil)
    precondition(level(gate.resolve(still, at:2.05) { black }!)==0)
    _ = read(still, 2.22)
    gate.reset()
    precondition(level(gate.resolve(still, at:2.39) { black }!)==0)
    // A one-update wobble around 50% should not flip the silhouette.
    func gray(_ v: CGFloat) -> CIImage {
        CIImage(color: CIColor(red:v, green:v, blue:v, alpha:1))
    }
    gate.reset()
    _ = gate.resolve(still, at:3) { gray(0.45) }
    _ = gate.resolve(still, at:3.17) { gray(0.45) }
    let wobble = gate.resolve(still, at:3.34) { gray(0.55) }!
    precondition(abs(level(wobble)-125)<=1)
    precondition(level(r.refinedMask(wobble)) < 128)
    let solid = gate.resolve(still, at:3.51) { mask }!
    precondition(level(r.refinedMask(solid)) == 255)
    let gone = gate.resolve(still, at:3.68) { black }!
    precondition(level(r.refinedMask(gone)) == 0)
    precondition(level(gate.resolve(still, at:4) { mask }!) == 255)
    precondition(level(gate.resolve(still, at:4.17) { black }!) <= 37)
    precondition(level(gate.resolve(hand, at:4.2) { mask }!) == 255)
    precondition(level(gate.resolve(hand, at:4.37) { gray(0.9) }!) >= 240)
    gate.reset()
    _ = read(still, 5)
    precondition(gate.contourStrength == 0)
    _ = read(hand, 5.04)
    precondition(gate.contourStrength == 1)
    _ = read(hand, 5.15)
    precondition((0.4...0.6).contains(gate.contourStrength))
    _ = read(hand, 5.22)
    precondition(gate.contourStrength == 0)
    _ = read(still, 5.25)
    precondition(gate.contourStrength == 1)
    precondition(read(hand, 5.28, false) == nil && gate.contourStrength == 0)
    gate.reset()
    precondition(gate.contourStrength == 0)
    print("PASS motion correction activates, fades, clears on failure and reset")
    print("PASS bounded three-mask history, edge reversal, gap and motion recovery")
    print("PASS stationary smoothing, no ghost, motion, failure and reset")
    print("PASS adaptive mask: 30/12 fps, cut, failure, restart, clock, format, local motion")
 }

 static func main() throws {
    checkSubjectLock()
    checkAdaptiveMask()
    checkLabels()
    #if MAC_APP_STORE
    precondition(AuthorChoice.visible == [.praise, .suggestion])
    #else
    precondition(AuthorChoice.visible == AuthorChoice.allCases)
    #endif
    let choices = AuthorChoice.allCases.flatMap { $0.options.map { $0.0 } }
    precondition(choices.count == 11 && Set(choices).count == 11 && AuthorChoice.treat.options.isEmpty)
    precondition(AuthorFeedback.request(for: "unlisted") == nil)
    for code in choices {
        let req = AuthorFeedback.request(for: code)!
        precondition(req.url?.absoluteString == "https://kehaiwokese.app/api/feedback")
        precondition(req.httpMethod == "POST" && req.httpBody == nil && !req.httpShouldHandleCookies)
        precondition(req.value(forHTTPHeaderField: "X-Kehai-Choice") == code)
        precondition(req.value(forHTTPHeaderField: "Origin") == "https://kehaiwokese.app")
    }
    print("PASS 11 feedback choices, no arbitrary text, body or cookies")
    var cadence=PreviewCadence()
    for rate in [15.0,29.97,30.0,60.0] {
        cadence=PreviewCadence()
        let count=(0..<Int(rate.rounded())*10).filter {
            cadence.accepts(Double($0)/rate,previewOnly:true)
        }.count
        precondition(count==150)
    }
    precondition(cadence.accepts(0,previewOnly:true))
    precondition(!cadence.accepts(0.033,previewOnly:true))
    for i in 1...300 { precondition(cadence.accepts(Double(i)/30,previewOnly:false)) }
    precondition(cadence.accepts(10.01,previewOnly:true))
    precondition(cadence.accepts(.nan,previewOnly:true))
    print("PASS preview 15 fps, immediate stream transition, timestamp reset")
    #if WHITE_CAMERA
    for tick in 1...54000 {
        let t=Double(tick)/30
        precondition(Sink.writerActive(lastSent:t-1.0/30, now:t))
    }
    precondition(!Sink.writerActive(lastSent:1, now:2.25))
    print("PASS simulated 30 minutes with regular writes, stalled writer timeout")
    #endif
    let r=Renderer(), box=CGRect(x:0,y:0,width:1280,height:720)
    let input=CIImage(color:.red).cropped(to:box)
    let mask=CIImage(color:.white).cropped(to:CGRect(x:320,y:0,width:640,height:720)).composited(over:CIImage(color:.black)).cropped(to:box)
    var l=Layout()
    func check(_ m:CIImage?,_ point:(Int,Int)?) {
        let f=r.frame(r.compose(input,m,l))!
        let b=f.imageBuffer!
        CVPixelBufferLockBaseAddress(b,.readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b,.readOnly) }
        let p=CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to:UInt8.self)
        let row=CVPixelBufferGetBytesPerRow(b)
        for y in 0..<1080 {
            for x in 0..<1920 {
                let i=y*row+4*x
                if point == nil || x==0 || x==1919 {
                    precondition(p[i]==255 && p[i+1]==255 && p[i+2]==255 && p[i+3]==255,"white failed \(x) \(y)")
                }
                if let (u,v)=point, u==x && v==y { let expected = Int((l.transparency * 2.55).rounded())
                    precondition(abs(Int(p[i])-expected)<=2 && abs(Int(p[i+1])-expected)<=2 && p[i+2]==255 && p[i+3]==255,"placement or transparency") }
            }
        }
    }
    // Preserve both endpoints and the midpoint while narrowing the soft edge.
    for (value, expected) in [(0.0,0),(0.25,0),(0.32,0),(0.4,34),(0.5,128),(0.6,221),(0.68,255),(0.75,255),(1.0,255)] {
        let gray=CIImage(color:CIColor(red:value,green:value,blue:value))
        var pixel:UInt8=0
        r.context.render(r.refinedMask(gray),toBitmap:&pixel,rowBytes:1,
                         bounds:CGRect(x:0,y:0,width:1,height:1),format:.L8,colorSpace:nil)
        precondition(abs(Int(pixel)-expected)<=2,"mask transition at \(value) gave \(pixel)")
    }
    if MTLCreateSystemDefaultDevice()?.supportsDynamicLibraries == true {
        precondition(Renderer.contourKernel != nil)
        // The same uncertain silhouette must follow a moving image edge in both directions.
        let rect = CGRect(x:0, y:0, width:64, height:32)
        func row(_ x: Int, halfWidth: CGFloat = 2, speck: Bool = false) -> [UInt8] {
            let ramp = CIFilter(name:"CILinearGradient", parameters:[
                "inputPoint0":CIVector(x:32.5-halfWidth,y:16), "inputPoint1":CIVector(x:32.5+halfWidth,y:16),
                "inputColor0":CIColor.black, "inputColor1":CIColor.white
            ])!.outputImage!.cropped(to:rect)
            var subject = CIImage(color:.white).cropped(to:CGRect(x:x,y:0,width:64-x,height:32))
                .composited(over:CIImage(color:.black)).cropped(to:rect)
            if speck {
                subject = CIImage(color:.white).cropped(to:CGRect(x:32,y:16,width:1,height:1))
                    .composited(over:subject)
            }
            var pixels = [UInt8](repeating:0,count:64)
            r.context.render(r.refinedMask(r.contourMask(ramp,subject)),toBitmap:&pixels,rowBytes:64,
                bounds:CGRect(x:0,y:16,width:64,height:1),format:.L8,colorSpace:nil)
            return pixels
        }
        let noisy = row(34,speck:true)
        precondition(noisy[32] <= 129 && noisy[31] == 0 && noisy[33] == 255)
        print("PASS isolated bright pixel cannot pull background across the contour")
        let left = row(31), right = row(34)
        precondition(left[32] > 225 && right[32] < 15)
        precondition(left[28] == 0 && right[36] == 255 && row(31) == left)
        // A softer mask must not snap to either extreme as the edge moves.
        let softLeft = row(31, halfWidth:3), softRight = row(34, halfWidth:3)
        precondition(abs(Int(softLeft[32])-221) <= 4 && abs(Int(softRight[32])-34) <= 4)
        precondition(softLeft[31] < 128 && softRight[33] > 128)
        precondition(row(31, halfWidth:3) == softLeft)
        print("PASS Metal contour follows moving edge without history or background expansion")
    }
    print("PASS mask edge transition")
    checkCameraFrame()
    check(nil,nil)
    for i in 0...3 {
        l.place(i); check(mask,(Int(l.x*1920),Int(l.y*1080)))
    }
    // Measure the actual rendered foreground, including a non-centred subject.
    let cutout=CIImage(color:.white).cropped(to:CGRect(x:256,y:72,width:704,height:504))
        .composited(over:CIImage(color:.black).cropped(to:box))
    func edges(_ v: Layout, threshold: UInt8 = 128) -> (Int,Int,Int) {
        let buffer=r.frame(r.compose(input,cutout,v))!.imageBuffer!
        CVPixelBufferLockBaseAddress(buffer,.readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        let base=CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to:UInt8.self)
        let row=CVPixelBufferGetBytesPerRow(buffer)
        var left=1920, right=0, bottom=0
        for y in 0..<1080 {
            for x in 0..<1920 where base[y*row+4*x]<threshold {
                left=min(left,x); right=max(right,x); bottom=max(bottom,y)
            }
        }
        precondition(right>left && bottom>0)
        return (left,right,bottom)
    }
    for mirror in [false,true] {
        for x in [0.23,0.5,0.77] {
            var v=Layout(size:0.52,x:x,y:0.63,mirror:mirror)
            let start=edges(v)
            let anchor=v.resizeAnchor(subject:CGRect(x:0.2,y:0.2,width:0.55,height:0.7))
            for size in [0.35,0.12,0.6,0.52] {
                v.zoom(size,anchor:anchor)
                let end=edges(v)
                precondition(abs(end.2-start.2)<=1)
                if x<0.5 { precondition(abs(end.0-start.0)<=1) }
                if x>0.5 { precondition(abs(end.1-start.1)<=1) }
                if x==0.5 { precondition(v.x==0.5) }
            }
        }
    }
    print("PASS rendered left, centre, right, bottom, mirror and round trip within 1 px")
    let old=try JSONDecoder().decode(Layout.self,from:Data(#"{"size":0.12,"camera":"","x":0.88,"y":0.91,"mirror":true}"#.utf8))
    precondition(old.transparency==0 && old.mirror && old.size==0.12 && old.x==0.88 && old.y==0.91)
    precondition(old.saturation==100 && old.mood==nil)
    precondition(old.fps == 30 && old.background == 1)
    var grayLayout = Layout()
    grayLayout.background = 0.5
    grayLayout.apply(.quiet)
    grayLayout.restoreMood()
    let savedGray = try JSONDecoder().decode(Layout.self, from: JSONEncoder().encode(grayLayout))
    precondition(savedGray.background == 0.5)
    grayLayout = Layout()
    grayLayout.size = 1
    grayLayout.move(0.5,0.5)
    func grayLayoutCheck(_ level:Double, _ alpha:Double, _ matte:CIImage?) {
        grayLayout.background = level
        grayLayout.transparency = alpha
        let buffer = r.frame(r.compose(input,matte,grayLayout))!.imageBuffer!
        CVPixelBufferLockBaseAddress(buffer,.readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        let row = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to:UInt8.self)
            .advanced(by:540*CVPixelBufferGetBytesPerRow(buffer))
        for x in [0,240,960,1680,1919] {
            let a = x == 960 && matte != nil ? 1-alpha/100 : 0
            let bg = level*(1-a)
            for (i,v) in [bg,bg,bg+a,1].enumerated() {
                precondition(abs(Double(row[4*x+i])-v*255)<2,"grayLayout output x=\(x) channel=\(i) actual=\(row[4*x+i]) expected=\(v*255)")
            }
        }
    }
    for level in [0.0,0.5,0.86,1.0] {
        grayLayoutCheck(level,0,nil)
        for alpha in [0.0,50,100] { grayLayoutCheck(level,alpha,mask) }
    }
    print("PASS background levels, opacity, mask loss, mood and persistence")
    for (index, rate) in Layout.rates.enumerated() {
        var choice=old
        choice.apply(.quiet)
        choice.motion=Double(index)
        var saved=try JSONDecoder().decode(Layout.self,from:JSONEncoder().encode(choice))
        precondition(saved.fps == rate)
        for preview in [true,false] {
            var gate=PreviewCadence()
            let count=(0..<900).filter { gate.accepts(Double($0)/30,previewOnly:preview,fps:rate) }.count
            precondition(count == Int(30*(preview ? min(rate,15) : rate)))
        }
        saved.restoreMood()
        precondition(saved.fps == 30)
    }
    let original=r.frame(r.compose(input,mask,l))!
    let repeated=r.timedFrame(original.imageBuffer!)!
    precondition(repeated.imageBuffer === original.imageBuffer)
    precondition(repeated.presentationTimeStamp > original.presentationTimeStamp)
    print("PASS seven motion rates, preview limits, persistence, restore and fresh timestamps")
    var moodLayout=Layout(size:0.55,x:0.725,y:0.725,mirror:true,camera:"test")
    moodLayout.saturation=72
    precondition(Mood.allCases.map(\.rawValue)==["まあ ふつうに","ちょこん","すーん","けはいをけせ"])
    precondition(Mood.allCases.map { 100-$0.values.transparency } == [90,70,60,25])
    precondition(Mood.allCases.map { $0.values.saturation } == [80,70,50,0])
    precondition(Mood.allCases.map { $0.values.size } == [0.624,0.576,0.384,0.24])
    precondition(Mood.allCases.allSatisfy { $0.values.x>0.5 })
    precondition(Mood.normal.values.x < Mood.small.values.x)
    for mood in Mood.allCases {
        moodLayout.apply(mood)
        let v=mood.values
        precondition(moodLayout.mood==mood && moodLayout.mirror && moodLayout.camera=="test")
        precondition(moodLayout.x==v.x && moodLayout.size==v.size && abs(moodLayout.y+v.size/2-1)<0.00001)
        precondition(moodLayout.saturation==v.saturation && moodLayout.transparency==v.transparency)
        let saved=try JSONDecoder().decode(Layout.self,from:JSONEncoder().encode(moodLayout))
        precondition(saved.mood==mood)
        let bounds=edges(saved,threshold:230)
        precondition(bounds.1>bounds.0)
        let expectedX = (v.x + 0.025*v.size)*1920
        precondition(abs(Double(bounds.0+bounds.1)/2-expectedX)<3)
        precondition(abs(Double(bounds.1-bounds.0+1)-0.55*v.size*1920)<4)
        moodLayout.move(0.2,0.3)
        precondition(moodLayout.mood==nil)
        var edited=moodLayout
        edited.zoom(1.4); edited.saturation=199; edited.transparency=96
        edited.camera="usb"; edited.mirror=false
        var reopened=try JSONDecoder().decode(Layout.self,from:JSONEncoder().encode(edited))
        reopened.restoreMood()
        precondition(reopened.mood==mood && reopened.camera=="usb" && !reopened.mirror)
    }
    moodLayout.transparency=1
    precondition(moodLayout.mood==nil)
    l.saturation=0
    let gray=r.frame(r.compose(input,mask,l))!.imageBuffer!
    CVPixelBufferLockBaseAddress(gray,.readOnly)
    let pixel=CVPixelBufferGetBaseAddress(gray)!.assumingMemoryBound(to:UInt8.self)+540*CVPixelBufferGetBytesPerRow(gray)+960*4
    precondition(pixel[0]>0 && pixel[0]<255 && pixel[0]==pixel[1] && pixel[1]==pixel[2])
    CVPixelBufferUnlockBaseAddress(gray,.readOnly)
    l.saturation=200; check(nil,nil)
    l.saturation=100
    print("PASS moods, anchors, grayscale, legacy saturation and white fallback")
    for percent in [0.0,25,50,75,100] {
        l.transparency=percent
        check(mask,percent==100 ? nil : (960,540))
    }
    l.transparency=37
    check(nil,nil)
    print("PASS legacy layout, 0/25/50/75/100% and absent mask")
    l.saturation=65; l.move(0.32,0.68); l.mirror=true; l.zoom(0.44)
    let restored=try JSONDecoder().decode(Layout.self,from:JSONEncoder().encode(l))
    precondition(restored==l)
    print("PASS white 2073600 pixels, presets, settings roundtrip")
    print(Sink.name,Sink().find() as Any)
    for d in AVCaptureDevice.DiscoverySession(deviceTypes:[.builtInWideAngleCamera,.external],mediaType:.video,position:.unspecified).devices {
        print(d.localizedName,String(d.transportType,radix:16),d.isInUseByAnotherApplication,d.uniqueID.uppercased()==Sink.uid)
    }
    let blank=r.frame(r.white.cropped(to:r.canvas))!.imageBuffer!
    let start=ProcessInfo.processInfo.systemUptime
    for _ in 0..<30 { autoreleasepool { precondition(r.mask(blank)==nil) } }
    print("PASS Vision blank x30, elapsed",ProcessInfo.processInfo.systemUptime-start)
 }
}
