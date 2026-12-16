import AppKit
import SystemExtensions

final class CameraActivation: NSObject, OSSystemExtensionRequestDelegate {
    static let shared = CameraActivation()
    private var requestInProgress = false
    func activate() {
        guard !requestInProgress else { return }
        guard Bundle.main.bundleURL.deletingLastPathComponent().path == "/Applications" else {
            inform("kehaiを「アプリケーション」フォルダに移動してから、もう一度開いてください。")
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
        inform("システム設定の「一般」から「ログイン項目と機能拡張」を開き、「カメラ機能拡張」でkehaiを許可してください。")
    }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        requestInProgress = false
        if result == .willCompleteAfterReboot { inform("Macを再起動するとkehaiのカメラが有効になります。") }
    }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        requestInProgress = false
        inform("カメラ拡張を有効にできませんでした。\n" + error.localizedDescription)
    }
    private func inform(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "kehai"
        alert.informativeText = message
        alert.runModal()
    }
}
