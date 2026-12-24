import SwiftUI
import AVFoundation
import ServiceManagement
import CoreMediaIO

private let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? Sink.name

final class Model: ObservableObject {
    let capture=Capture()
    @Published var layout=Layout.load() {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(layout),forKey:"layout")
            let copy=layout
            capture.work.async { self.capture.layout=copy }
            if oldValue.camera != layout.camera { refresh() }
        }
    }
    @Published var cameras=[AVCaptureDevice]()
    @Published var status="待機中"
    @Published var active=false
    var changed: ((String,Bool)->Void)?
    @Published var choosing=true
    var showing=false, asking=false
    var discovery: AVCaptureDevice.DiscoverySession!
    var timer: Timer?
    func start() {
        var a=CMIOObjectPropertyAddress(mSelector:UInt32(kCMIOHardwarePropertyAllowScreenCaptureDevices),mScope:UInt32(kCMIOObjectPropertyScopeGlobal),mElement:0)
        var one: UInt32=1
        CMIOObjectSetPropertyData(UInt32(kCMIOObjectSystemObject),&a,0,nil,4,&one)
        discovery = .init(deviceTypes:[.builtInWideAngleCamera,.external],mediaType:.video,position:.unspecified)
        capture.report={ [weak self] msg,on in DispatchQueue.main.async {
            if self?.status != msg { self?.status=msg }
            if self?.active != on { self?.active=on }
            self?.changed?(msg,on)
        }}
        timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self] _ in self?.refresh() }
        timer?.tolerance=0.15
        refresh()
    }
    func refresh() {
        let all=discovery.devices
        let virtualCamera=all.first { $0.uniqueID.uppercased()==Sink.uid }
        let inputs=all.filter { $0.deviceType == .builtInWideAngleCamera || ($0.deviceType == .external && $0.transportType == 0x75736220 && $0.uniqueID.uppercased() != Sink.uid) }
        if cameras.map(\.uniqueID) != inputs.map(\.uniqueID) { cameras=inputs }
        let device=layout.camera.isEmpty ? inputs.first(where:{$0.deviceType == .builtInWideAngleCamera}) ?? inputs.first : inputs.first(where:{$0.uniqueID==layout.camera})
        let visible=showing
        capture.work.async { [weak self] in
            guard let self else { return }
            let demand=virtualCamera != nil && self.capture.sink.hasReader()
            DispatchQueue.main.async {
                guard visible==self.showing else { return }
                self.apply(device:device,demand:demand,available:virtualCamera != nil)
            }
        }
    }
    func apply(device: AVCaptureDevice?, demand: Bool, available: Bool) {
        let preview = showing && !choosing
        if preview || demand {
            switch AVCaptureDevice.authorizationStatus(for:.video) {
            case .authorized: break
            case .notDetermined:
                if !asking {
                    asking=true; status="カメラの許可待ち"; changed?(status,false)
                    AVCaptureDevice.requestAccess(for:.video) { _ in DispatchQueue.main.async { self.asking=false; self.refresh() } }
                }
                return
            default:
                capture.work.async { self.capture.stop() }
                status="システム設定でカメラを許可してください"; active=false; changed?(status,false); return
            }
        }
        capture.update(layout,device:device,show:preview,demand:demand,available:available)
    }
}

// The video process owns every camera frame. Its pipes carry only commands and status.
final class VideoDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model=Model()
    var window:NSWindow?
    var idle: DispatchWorkItem?
    var lastMessage=""
    private var quitMonitor: Any?
    static func isQuitKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        return event.type == .keyDown && flags == .command && event.charactersIgnoringModifiers?.lowercased() == "q"
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        model.changed={ [weak self] status,active in
            guard let self else {return}
            let title = active && status == "仮想カメラ使用中" ? tr("\(appName) ・ 送出中", "\(appName) · Live") : appName
            if self.window?.title != title { self.window?.title = title }
            let message=(active ? "1":"0")+status
            if message != self.lastMessage {
                print(message); fflush(stdout); self.lastMessage=message
            }
            if active || self.model.showing || self.model.asking {
                self.idle?.cancel(); self.idle=nil
            } else if self.idle==nil {
                let job=DispatchWorkItem { [weak self] in
                    guard let self,!self.model.active,!self.model.showing,!self.model.asking else {return}
                    NSApp.terminate(nil)
                }
                self.idle=job
                DispatchQueue.main.asyncAfter(deadline:.now()+2,execute:job)
            }
        }
        // The status item lives in the parent. Ask it to quit, so polling
        // cannot restart the worker while a meeting app is still connected.
        quitMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard self?.window?.isKeyWindow == true, Self.isQuitKey(event) else { return event }
            if !event.isARepeat { print("quit"); fflush(stdout) }
            return nil
        }
        model.start()
        if CommandLine.arguments.contains("--preview") {show()}
        DispatchQueue.global(qos:.utility).async {
            while let line=readLine() {
                if line=="preview" { DispatchQueue.main.async { self.show() } }
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
    func show() {
        idle?.cancel(); idle=nil
        if window==nil {
            model.choosing=true
            let panel=NSWindow(contentViewController:NSHostingController(rootView:Panel(model:model)))
            panel.title=appName; panel.styleMask=[.titled,.closable]; panel.isReleasedWhenClosed=false
            panel.delegate=self; panel.center(); window=panel
        }
        model.showing=true; model.refresh()
        NSApp.activate(ignoringOtherApps:true); window?.makeKeyAndOrderFront(nil)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool { show(); return true }
    func windowWillClose(_ notification:Notification) {
        model.showing=false; window=nil; model.capture.releasePreview(); model.refresh()
    }
    func applicationWillTerminate(_ notification:Notification) {
        if let quitMonitor { NSEvent.removeMonitor(quitMonitor) }
        model.capture.work.sync { model.capture.stop() }
    }
}

// Keep the resident menu independent of Vision, Metal and the preview window.
final class Delegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    let detector=Sink()
    var child:Process?
    var commands:Pipe?
    var timer:Timer?
    var status="待機中", active=false, quitting=false, pendingPreview=false
    var retryAfter=Date.distantPast
    var cameraID:UInt32?
    func applicationDidFinishLaunching(_ notification:Notification) {
        #if WHITE_CAMERA
        CameraActivation.shared.activate()
        #if MAC_APP_STORE && STORE_TIPS
        Task { @MainActor in TipStore.shared.observe() }
        #endif
        #endif
        signal(SIGPIPE,SIG_IGN)
        let menu=NSMenu(); menu.delegate=self; item.menu=menu
        item.button?.title=appName; updateIcon()
        timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self] _ in self?.poll() }
        timer?.tolerance=0.15
        if !UserDefaults.standard.bool(forKey:"opened") || CommandLine.arguments.contains("--preview") { show() }
        else {poll()}
    }
    func updateIcon() {
        item.button?.image=NSImage(systemSymbolName:active ? "video.fill":"video.slash",accessibilityDescription:active ? tr("カメラ使用中", "Camera on"):tr("カメラ停止", "Camera off"))
        item.button?.imagePosition = .imageLeading
        item.button?.toolTip = "\(appName) ・ " + displayStatus(status) + tr("\n会議アプリでは \(Sink.name) を選択", "\nChoose \(Sink.name) in your meeting app")
    }
    func poll() {
        guard child==nil,!quitting,Date()>=retryAfter else {return}
        #if WHITE_CAMERA
        // CMIO can reuse an old device ID when the extension updates.
        cameraID=detector.find()
        #else
        if let d=cameraID, detector.ids(d,UInt32(kCMIODevicePropertyDeviceIsAlive)).first != 1 {cameraID=nil}
        if cameraID==nil {cameraID=detector.find()}
        #endif
        guard let d=cameraID else {status=Sink.waiting;return}
        if detector.running(d) { launch(preview:false) } else {status="待機中"}
    }
    func launch(preview:Bool) {
        guard !quitting,let url=Bundle.main.executableURL else {return}
        if let child {
            guard preview else {return}
            guard child.isRunning,let commands else {pendingPreview=true;return}
            do {try commands.fileHandleForWriting.write(contentsOf:Data("preview\n".utf8))}
            catch {pendingPreview=true}
            return
        }
        let process=Process(),input=Pipe(),output=Pipe()
        process.executableURL=url
        process.arguments=preview ? ["--video","--preview"]:["--video"]
        process.standardInput=input; process.standardOutput=output
        process.terminationHandler={ [weak self] p in
            DispatchQueue.main.async {
                guard let self,self.child===p else {return}
                self.child=nil; self.commands=nil; self.active=false; self.updateIcon()
                if p.terminationStatus != 0 {
                    self.status="映像処理を開始できません"; self.retryAfter=Date().addingTimeInterval(10)
                } else if self.status.contains("許可") || self.status.contains("できません") || self.status.contains("見つかりません") {
                    self.retryAfter=Date().addingTimeInterval(10)
                } else {self.status="待機中"}
                if self.pendingPreview { self.pendingPreview=false; self.show() }
            }
        }
        do {
            try process.run()
            commands=input; child=process; status="カメラを確認中"
            DispatchQueue.global(qos:.utility).async { [weak self] in
                var data=Data()
                while true {
                    let bytes=output.fileHandleForReading.availableData
                    if bytes.isEmpty {break}
                    data.append(bytes)
                    while let end=data.firstIndex(of:10) {
                        let line=String(decoding:data[..<end],as:UTF8.self)
                        data.removeSubrange(...end)
                        guard line == "quit" || line.first=="0" || line.first=="1" else {continue}
                        DispatchQueue.main.async { [weak self] in
                            guard let self,self.child===process else {return}
                            if line == "quit" {
                                NSApp.terminate(nil)
                                return
                            }
                            self.active=line.first=="1"; self.status=String(line.dropFirst()); self.updateIcon()
                        }
                    }
                }
            }
        } catch {status="映像処理を開始できません";retryAfter=Date().addingTimeInterval(10)}
    }
    func menuNeedsUpdate(_ menu:NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle:displayStatus(status),action:nil,keyEquivalent:"")
        menu.items.first?.toolTip=tr("会議アプリでは \(Sink.name) を選択", "Choose \(Sink.name) in your meeting app")
        menu.addItem(withTitle:tr("プレビューを開く", "Open Preview"),action:#selector(show),keyEquivalent:"p").target=self
        #if WHITE_CAMERA
        if cameraID == nil {
            menu.addItem(withTitle:tr("カメラ拡張を有効にする", "Enable Camera Extension"),action:#selector(activateCamera),keyEquivalent:"").target=self
        }
        #endif
        let login=menu.addItem(withTitle:tr("ログイン時に起動", "Open at Login"),action:#selector(toggle),keyEquivalent:"")
        login.target=self; login.state=SMAppService.mainApp.status == .enabled ? .on:.off
        #if WHITE_CAMERA
        menu.addItem(withTitle:AuthorPanel.title,action:#selector(openAuthor),keyEquivalent:"").target=self
        menu.addItem(withTitle:tr("プライバシーについて", "Privacy"),action:#selector(openPrivacy),keyEquivalent:"").target=self
        #endif
        menu.addItem(.separator())
        menu.addItem(withTitle:tr("\(appName)を終了", "Quit \(appName)"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
    }
    #if WHITE_CAMERA
    @objc func activateCamera() { CameraActivation.shared.activate() }
    @MainActor @objc func openAuthor() { AuthorPanel.shared.open() }
    @objc func openPrivacy() {
        if let url=Bundle.main.url(forResource:tr("Privacy", "Privacy-en"),withExtension:"txt") { NSWorkspace.shared.open(url) }
    }
    #endif
    @objc func toggle() {
        do {
            let service=SMAppService.mainApp
            if service.status == .enabled {try service.unregister()} else {try service.register()}
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { let alert=NSAlert(error:error); alert.runModal() }
    }
    @objc func show() {
        UserDefaults.standard.set(true,forKey:"opened")
        launch(preview:true)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {show();return true}
    func applicationWillTerminate(_ notification:Notification) {
        quitting=true; timer?.invalidate()
        try? commands?.fileHandleForWriting.close()
    }
}
@main struct White {
    static func main() {
        let app=NSApplication.shared
        let delegate:NSApplicationDelegate=CommandLine.arguments.contains("--video") ? VideoDelegate() : Delegate()
        app.delegate=delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
