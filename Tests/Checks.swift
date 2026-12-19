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
    print("PASS adaptive mask: 30/12 fps, cut, failure, restart, clock, format, local motion")
 }

 static func main() throws {
    checkSubjectLock()
    checkAdaptiveMask()
    checkLabels()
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
    precondition(old.fps == 30)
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
