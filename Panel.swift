import SwiftUI
import AVFoundation

final class PreviewSurface: NSView {
    weak var model: Model?
    private var dragStart: (point: NSPoint, layout: Layout)?
    private var dragging = false
    private var pinchAnchor: CGPoint?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let model else { return }
        dragStart = (convert(event.locationInWindow, from: nil), model.layout)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, bounds.width > 0, bounds.height > 0 else { return }
        let p = convert(event.locationInWindow, from: nil)
        let dx = p.x - start.point.x, dy = p.y - start.point.y
        guard dragging || hypot(dx, dy) >= 3 else { return }
        dragging = true
        model?.layout.move(start.layout.x + dx / bounds.width, start.layout.y - dy / bounds.height)
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; dragging = false }
        guard dragStart != nil, bounds.width > 0, bounds.height > 0 else { return }
        if dragging { mouseDragged(with: event); return }
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.contains(p) else { return }
        model?.layout.move(p.x / bounds.width, 1 - p.y / bounds.height)
    }

    override func magnify(with event: NSEvent) {
        guard let model else { return }
        dragStart = nil
        let size = model.layout.size * (1 + event.magnification)
        if event.phase == .began || pinchAnchor == nil {
            pinchAnchor = model.capture.resizeAnchor(for:model.layout)
        }
        model.layout.zoom(size,anchor:pinchAnchor)
        if event.phase == .ended || event.phase == .cancelled || event.phase.isEmpty { pinchAnchor=nil }
    }
}

struct Monitor: NSViewRepresentable {
    let model: Model
    func makeNSView(context: Context) -> PreviewSurface {
        let view = PreviewSurface()
        view.model = model
        view.wantsLayer = true
        let layer = model.capture.layerForPreview()
        layer.backgroundColor = NSColor.white.cgColor
        layer.videoGravity = .resizeAspect
        view.layer = layer
        view.setAccessibilityLabel(tr("プレビュー。クリックまたはドラッグで移動、ピンチで拡大縮小", "Preview. Click or drag to move. Pinch to resize."))
        return view
    }
    func updateNSView(_ view: PreviewSurface, context: Context) {}
}

// The app icon's round head, dot eyes and straight mouth, at thumbnail scale.
private struct MoodSample: View {
    static let character = Bundle.main.url(forResource:"kehaiCharacter",withExtension:"png")
        .flatMap { NSImage(contentsOf:$0) } ?? NSImage(systemSymbolName:"person.fill",accessibilityDescription:nil) ?? NSImage()
    let mood: Mood
    let selected: Bool
    @State private var hover=false
    var body: some View {
        ZStack(alignment:.topLeading) {
            let v=mood.values
            let side=158.0 * v.size * 1.42
            Image(nsImage:Self.character)
                .resizable()
                .interpolation(.high)
                .frame(width:side,height:side)
                .saturation(v.saturation/100)
                .opacity(1-v.transparency/100)
                .offset(x:284*v.x - 0.484*side,y:side*0.055)
                .frame(width:284,height:158,alignment:.bottomLeading)
                .background(.white)
            Text(mood.title)
                .font(.system(size:16,weight:.medium))
                .foregroundStyle(Color(white:0.2))
                .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius:12))
        .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(
            selected || hover ? Color.accentColor : Color.black.opacity(0.1),lineWidth:selected ? 3 : hover ? 2 : 1))
        .contentShape(RoundedRectangle(cornerRadius:12))
        .onHover { hover=$0 }
    }
}

private struct CharacterTrack: NSViewRepresentable {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let onEditing: (Bool) -> Void

    final class Track: NSView {
        var control: CharacterTrack!
        private var offset: CGFloat = 0
        private var travel: CGFloat { max(1, bounds.width - bounds.height) }
        override func mouseDown(with event: NSEvent) {
            let range = control.bounds
            let fraction = (control.value-range.lowerBound)/(range.upperBound-range.lowerBound)
            let dx = convert(event.locationInWindow,from:nil).x - bounds.height/2 - travel*fraction
            offset = abs(dx) <= bounds.height/2 ? dx : 0
            control.onEditing(true)
            if offset == 0 { mouseDragged(with:event) }
        }
        override func mouseDragged(with event: NSEvent) {
            let x = convert(event.locationInWindow,from:nil).x - bounds.height/2 - offset
            let range = control.bounds
            control.value = range.lowerBound + min(1,max(0,x/travel))*(range.upperBound-range.lowerBound)
        }
        override func mouseUp(with event: NSEvent) {
            mouseDragged(with:event)
            control.onEditing(false)
        }
    }
    func makeNSView(context: Context) -> Track { let view = Track(); view.control = self; return view }
    func updateNSView(_ view: Track, context: Context) { view.control = self }
}

private struct CharacterSlider: View {
    enum Kind {
        case size, opacity, color, motion
        var spec: (left: String, right: String, title: String, bounds: ClosedRange<Double>) {
            switch self {
            case .size: (tr("きゅっ", "Tiny"), tr("どーん", "Big"), tr("サイズ", "Size"), 12...200)
            case .opacity: (tr("すっ", "Faint"), tr("くっきり", "Solid"), tr("不透明度", "Opacity"), 0...100)
            case .motion: (tr("たまに", "Rarely"), tr("ぬるぬる", "Smooth"), tr("動き", "Motion"), 0...Double(Layout.rates.count-1))
            case .color: (tr("さらり", "Soft"), tr("ぱきっ", "Vivid"), tr("彩度", "Saturation"), 0...200)
            }
        }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let kind: Kind
    @Binding var value: Double
    var onEditing: (Bool) -> Void = { _ in }
    private let travel: CGFloat = 164
    private let radius: CGFloat = 19

    var body: some View {
        let spec = kind.spec
        let low = spec.bounds.lowerBound
        let span = spec.bounds.upperBound - low
        let t = min(1, max(0, (value-low)/span))
        let side = kind == .size ? 18 + 25 * sqrt(t) : 35
        let rate = kind == .motion ? Layout.rates[Int(value)] : 30
        let number = kind == .motion
            ? motionLabel(rate)
            : value.formatted(.number.precision(.fractionLength(0...1))) + "%"
        HStack(spacing: 10) {
            Text(spec.left).frame(width:58, alignment:.trailing).accessibilityHidden(true)
            ZStack(alignment:.leading) {
                Capsule().fill(.primary.opacity(0.18)).frame(width:travel,height:5).offset(x:radius)
                Capsule().fill(.primary.opacity(0.4)).frame(width:travel*t,height:5).offset(x:radius)
                ZStack(alignment:.bottom) {
                    Circle().fill(kind == .color ? Color(hue:0.55,saturation:0.72*t,brightness:0.98) : .white)
                    if kind == .motion && !reduceMotion {
                        TimelineView(.periodic(from: .now, by: 1/rate)) { tick in
                            let phase = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4)
                            Image(nsImage:MoodSample.character).resizable().interpolation(.high)
                                .frame(width:side,height:side)
                                .offset(x:3 * sin(phase * 2 * .pi / 2.4))
                        }
                    } else {
                        Image(nsImage:MoodSample.character).resizable().interpolation(.high)
                            .frame(width:side,height:side)
                            .saturation(kind == .color ? t*4 : 1)
                            .opacity(kind == .opacity ? 0.18 + 0.82*t : 1)
                            .offset(y:max(0,side-37))
                    }
                }
                .frame(width:radius*2,height:radius*2)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.black.opacity(0.15)))
                .shadow(color:.black.opacity(0.2),radius:2,y:1)
                .offset(x:travel*t)
            }
            .frame(width:travel+2*radius,height:44,alignment:.leading)
            .overlay {
                CharacterTrack(value:$value, bounds:spec.bounds, onEditing:onEditing)
                    .frame(width:travel+2*radius,height:2*radius)
            }
            .focusable()
            .onKeyPress(.leftArrow) { value = max(low,value-1); return .handled }
            .onKeyPress(.rightArrow) { value = min(spec.bounds.upperBound,value+1); return .handled }
            .accessibilityRepresentation {
                Slider(value:$value, in:spec.bounds, step:1)
                    .accessibilityLabel(spec.title + tr("、", ", ") + spec.left + tr("から", " to ") + spec.right)
                    .accessibilityValue(number)
            }
            .help(spec.title + " " + number)
            Text(spec.right).frame(width:58, alignment:.leading).accessibilityHidden(true)
        }
    }
}

struct Panel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanding: Mood?
    @State private var showDetails = false
    @ObservedObject var model: Model
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if !model.choosing || expanding != nil {
                    Monitor(model: model)
                        .frame(width:576,height:324)
                        .clipShape(RoundedRectangle(cornerRadius:12))
                        .overlay(RoundedRectangle(cornerRadius:12).stroke(.quaternary).allowsHitTesting(false))
                        .transition(.opacity)
                }
                if model.choosing || expanding != nil {
                    ForEach(Array(Mood.allCases.enumerated()),id: \.element) { index,mood in
                        let zoomed = expanding == mood && !reduceMotion
                        Button { start(mood) } label: {
                            MoodSample(mood:mood,selected:model.layout.mood==mood && expanding==nil)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(mood.title)
                        .accessibilityValue(mood.hint)
                        .help(mood.hint)
                        .scaleEffect(zoomed ? 576.0/284 : 1)
                        .offset(x:zoomed ? 0 : index%2 == 0 ? -146 : 146,
                                y:zoomed ? 0 : index<2 ? -83 : 83)
                        .opacity(expanding == nil || expanding == mood ? 1 : 0)
                        .zIndex(expanding == mood ? 2 : 1)
                        .allowsHitTesting(expanding == nil)
                        .transition(.opacity)
                    }
                }
            }
            .frame(width:576,height:324)
            .clipShape(RoundedRectangle(cornerRadius:12))
            ZStack {
                if model.choosing {
                    HStack {
                        Text(tr("今日のＷｅｂ会議。どんなかんじでいく？", "How do you want to show up today?")).font(.headline)
                        Spacer()
                        Button(tr("今の設定で始める", "Use current settings")) { start(nil) }
                            .buttonStyle(.borderless)
                    }
                } else {
                    controls
                }
            }
            .frame(height:32)
            .transaction { $0.animation=nil }
            .padding(.horizontal,4)
            .padding(.top,12)
            if !["待機中", "プレビュー中", "仮想カメラ使用中"].contains(model.status) {
                Text(displayStatus(model.status)).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true).padding(.top,8)
            }
        }
        .padding(14)
        .frame(width:604)
        .fixedSize(horizontal:false,vertical:true)
    }
    private func start(_ mood: Mood?) {
        guard expanding==nil,model.choosing else {return}
        if let mood { model.layout.apply(mood) }
        withAnimation(reduceMotion ? .easeOut(duration:0.12) : .smooth(duration:0.38)) {
            expanding=mood
            model.choosing=false
        } completion: {
            withAnimation(.easeOut(duration:0.18)) { expanding=nil }
        }
        model.refresh()
    }
    private var controls: some View {
            HStack(spacing: 12) {
                Button {
                    withAnimation(.easeOut(duration:0.18)) { model.choosing=true }
                    model.refresh()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName:"square.grid.2x2.fill").font(.system(size:16))
                        Text(tr("気分を選び直す", "Change mood")).font(.system(size:14,weight:.semibold))
                    }
                    .padding(.horizontal, 5)
                    .frame(minHeight: 24)
                    .fixedSize()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityValue(model.layout.mood?.title ?? tr("カスタム", "Custom"))
                .help(tr("4分割の選択画面に戻る", "Back to the four moods"))
                .disabled(expanding != nil)
                Button { showDetails.toggle() } label: {
                    Label(tr("詳細", "Details"),systemImage:"slider.horizontal.3").fixedSize()
                }
                .buttonStyle(.borderless)
                .help(tr("サイズ、透明度、彩度、背景、動きを調整", "Adjust size, opacity, saturation, background and motion"))
                .popover(isPresented:$showDetails,arrowEdge:.bottom) { details }
                Spacer(minLength: 0)
                Divider().frame(height: 16)
                Toggle(isOn: $model.layout.mirror) {
                    Image(systemName: "flip.horizontal")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(model.layout.mirror ? Color.white : Color.primary)
                        .frame(width: 30, height: 26)
                        .background(model.layout.mirror ? Color.accentColor : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .toggleStyle(.button)
                .buttonStyle(.plain)
                .accessibilityLabel(tr("左右反転", "Mirror"))
                .help(model.layout.mirror ? tr("左右反転をオフにする", "Turn mirroring off") : tr("左右反転をオンにする", "Turn mirroring on"))
                Button {
                    model.layout.restoreMood()
                } label: {
                    Image(systemName: "arrow.counterclockwise").frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .disabled(model.layout.lastMood == nil)
                .accessibilityLabel(resetLabel)
                .help(resetLabel)
                Menu {
                    Picker(tr("カメラ", "Camera"), selection: $model.layout.camera) {
                        Text(tr("自動選択", "Automatic")).tag("")
                        ForEach(model.cameras, id: \.uniqueID) { camera in
                            Text(camera.localizedName).tag(camera.uniqueID)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(tr("カメラを選択", "Choose camera"))
                .help(tr("カメラを選択", "Choose camera"))
            }
    }
    private var resetLabel: String {
        guard let mood=model.layout.lastMood else { return tr("気分を選ぶと元に戻せます", "Choose a mood to enable reset") }
        return tr("「\(mood.title)」の設定に戻す", "Reset to \(mood.title)")
    }
    private var details: some View { AdjustmentPanel(model:model) }
}

private struct AdjustmentPanel: View {
    @ObservedObject var model: Model
    @State private var sliderAnchor: CGPoint?

    var body: some View {
        VStack(spacing: 6) {
            let layout = model.layout
            let side = 180 * layout.size * 1.12
            Color(white:layout.background).frame(width:320,height:180)
                .overlay(alignment:.topLeading) {
                    Image(nsImage:MoodSample.character).resizable().interpolation(.high)
                        .frame(width:side,height:side)
                        .scaleEffect(x:layout.mirror ? -1 : 1, y:1)
                        .saturation(layout.saturation/100)
                        .opacity(1-layout.transparency/100)
                        .position(x:320*layout.x, y:180*(layout.y+layout.size/2)-side*0.445)
                }
                .clipShape(RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(.black.opacity(0.1)))
                .accessibilityLabel(tr("映り方の見本", "Preview of your appearance"))
                .padding(.bottom, 4)
            CharacterSlider(kind: .size, value: Binding(
                get: { model.layout.size * 100 },
                set: { value in
                    let anchor = sliderAnchor ?? model.capture.resizeAnchor(for: model.layout)
                    model.layout.zoom(value / 100, anchor: anchor)
                })) { editing in
                    sliderAnchor = editing ? model.capture.resizeAnchor(for: model.layout) : nil
                }
            CharacterSlider(kind: .opacity, value: Binding(
                get: { 100 - model.layout.transparency },
                set: { model.layout.transparency = 100 - $0 }))
            CharacterSlider(kind: .color, value: $model.layout.saturation)
            HStack(spacing: 8) {
                Text(tr("背景", "Background"))
                Circle().fill(.black).frame(width:14,height:14)
                    .overlay(Circle().stroke(.secondary, lineWidth:1))
                Slider(value: $model.layout.background, in: 0...1, step: 0.01)
                    .accessibilityLabel(tr("背景の明るさ", "Background brightness"))
                    .accessibilityValue(layout.background.formatted(.percent))
                Circle().fill(.white).frame(width:14,height:14)
                    .overlay(Circle().stroke(.secondary, lineWidth:1))
            }.frame(width:320)
            CharacterSlider(kind: .motion, value: $model.layout.motion)
            Text(motionLabel(layout.fps))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .font(.system(size: 13, weight: .medium))
        .fixedSize().padding(.horizontal, 14).padding(.vertical, 12)
    }
}
