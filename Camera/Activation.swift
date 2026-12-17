import AppKit
import SystemExtensions

final class CameraActivation: NSObject, OSSystemExtensionRequestDelegate {
    static let shared = CameraActivation()
    private var requestInProgress = false
    func activate() {
        guard !requestInProgress else { return }
        guard Bundle.main.bundleURL.deletingLastPathComponent().path == "/Applications" else {
            inform(tr("kehai wo keseを「アプリケーション」フォルダに移動してから、もう一度開いてください。", "Move kehai wo kese to Applications and open it again."))
            return
        }
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: "jp.manabuozato.White.Camera", queue: .main)
        request.delegate = self
        requestInProgress = true
        OSSystemExtensionManager.shared.submitRequest(request)
    }
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension old: OSSystemExtensionProperties,
                 withExtension new: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        new.bundleVersion.compare(old.bundleVersion, options: .numeric) == .orderedDescending ? .replace : .cancel
    }
    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        inform(tr("システム設定の「一般」から「ログイン項目と機能拡張」を開き、「カメラ機能拡張」でkehai wo keseを許可してください。", "In System Settings, go to General > Login Items & Extensions > Camera Extensions and enable kehai wo kese."))
    }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        requestInProgress = false
        if result == .willCompleteAfterReboot { inform(tr("Macを再起動するとkehai wo keseのカメラが有効になります。", "Restart your Mac to enable the kehai wo kese camera.")) }
    }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        requestInProgress = false
        inform(tr("カメラ拡張を有効にできませんでした。\n", "Could not enable the camera extension.\n") + error.localizedDescription)
    }
    private func inform(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "kehai wo kese"
        alert.informativeText = message
        alert.runModal()
    }
}
