import Foundation

enum DisplayLanguage {
    static func isJapanese(_ tag: String?) -> Bool {
        tag?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first == "ja"
    }
    static let japanese = isJapanese(Locale.preferredLanguages.first)
}

func tr(_ ja: String, _ en: String) -> String {
    DisplayLanguage.japanese ? ja : en
}

extension Mood {
    var title: String {
        if DisplayLanguage.japanese { return rawValue }
        switch self {
        case .normal: return "As usual"
        case .small: return "Tucked away"
        case .cool: return "Low profile"
        case .quiet: return "Barely there"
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

func motionLabel(_ rate: Double) -> String {
    rate <= 1
        ? tr("約\(Int(1/rate))秒に1回", "Every \(Int(1/rate))s")
        : tr("最大\(Int(rate)) fps", "Up to \(Int(rate)) fps")
}

// The video worker uses stable messages. Translate only at the UI boundary.
func displayStatus(_ status: String) -> String {
    if DisplayLanguage.japanese { return status }
    switch status {
    case "待機中": return "Ready"
    case "カメラの許可待ち": return "Waiting for camera access"
    case "システム設定でカメラを許可してください": return "Allow camera access in System Settings"
    case "カメラが見つかりません": return "No camera found"
    case "カメラを開けません": return "Could not open the camera"
    case "カメラの形式が未対応です": return "Unsupported camera format"
    case "カメラを開始できません": return "Could not start the camera"
    case Sink.name + " に接続できません": return "Could not connect to \(Sink.name)"
    case "仮想カメラ使用中": return "Virtual camera in use"
    case "プレビュー中": return "Previewing"
    case Sink.waiting: return "Waiting for \(Sink.name) extension approval"
    case "プレビュー中 ・ " + Sink.waiting: return "Previewing · \(displayStatus(Sink.waiting))"
    case "映像処理を開始できません": return "Could not start video processing"
    case "カメラを確認中": return "Checking camera"
    default: return status
    }
}
