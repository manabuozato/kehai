import Foundation

enum Mood: String, CaseIterable, Codable {
    // Keep the original raw values for saved layouts.
    case normal = "まあ ふつうに", small = "ちょこん", cool = "すーん", quiet = "けはいをけせ"
    var values: (x: Double, size: Double, saturation: Double, transparency: Double) {
        switch self {
        case .normal: (0.69,  0.624, 80, 10)
        case .small:  (0.808, 0.576, 70, 30)
        case .cool:   (0.872, 0.384, 50, 40)
        case .quiet:  (0.915, 0.240,  0, 75)
        }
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
    // Missing in earlier versions. Background stays independent of the mood.
    private(set) var grayPercent: Int? = nil
    var background: Double {
        get { Double(min(100, max(0, grayPercent ?? 100))) / 100 }
        set {
            let level = newValue.isFinite ? Int((min(1, max(0, newValue)) * 100).rounded()) : 100
            grayPercent = level == 100 ? nil : level
        }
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
