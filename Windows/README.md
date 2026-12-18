# Kehai wo kese for Windows 11

[Windows 11 開発者向けプレビュー 0.3.8](https://github.com/manabuozato/kehai/releases/tag/windows-v0.3.8) は未署名です。管理者権限が必要です。公式サイトのDMGはMac用です。

The [unsigned MSI preview](https://github.com/manabuozato/kehai/releases/tag/windows-v0.3.8) requires administrator approval. Use an isolated test environment. Both installers passed package checks. We tested the Arm64 build in Zoom video settings on Windows 11 ARM in VMware Fusion. The x64 build has not been tested on a PC.

Intel・AMDの64ビットPCではx64、Arm版Windowsではarm64を選びます。会議アプリと旧版を終了し、MSIを開いてインストールします。気分を選んだら、Zoomのビデオ設定で「kehai wo kese」を選びます。参加前に背景を確認してください。

初期テスト版が残っていると、検索から旧版が開くことがあります。ビデオをオフにし、旧版を終了してから `C:\Program Files\Kehai wo kese\kehai wo kese.exe` を起動してください。離席時や終了前は会議アプリのビデオをオフにしてください。使用中に「終了」を押すと撮影を止めて白画面に切り替えます。会議アプリのプレビューを閉じ、2秒以上待ってから再度「終了」を選びます。

Choose a mood to start the virtual camera. Select kehai wo kese in your meeting app. Click or drag to position yourself on a white background. Scroll to resize. The preview can be closed during a call. Quit from the notification area.

## Camera and privacy controls

If an older LocalTest MSIX is also installed, Windows Search can open that copy under the same name. Exit it with meeting video off, then launch `C:\Program Files\Kehai wo kese\kehai wo kese.exe` and create a distinct per-user shortcut named `Kehai MSI - Kehai wo kese`. Check the running process path and file version in Task Manager before testing. The installed product list alone cannot identify the running copy.

The Windows build checks for a face using Windows FaceDetector on a reduced grayscale image, without identifying anyone. A face must overlap the segmentation mask. A brief turn is tolerated for up to 750 ms while the old position remains supported. Longer turns, a covered face or poor lighting may make the picture go white. An object or photo can still cause a false positive. At slow display rates the camera checks presence at least five times per second when input permits.

Quit from the tray stops capture and locks output to white while the client is connected. Close the client preview, wait two seconds, then choose Quit again to exit. This depends on the camera service connection. A crash, forced exit or manual device change can still cause a meeting app to choose a physical camera. Turn off meeting video before leaving or shutting down.

The 0.3.8 build uses the March 2023 PP-HumanSeg model from OpenCV Zoo on CPU. It processes current pixels at the selected frame rate, normally refreshing segmentation about 6 to 12 times per second. Large foreground changes trigger an earlier check. Missing detections produce a white frame. Segmentation can still make mistakes. See [model attribution](Installer/PP-HumanSeg.txt).

## Build and test

From a fresh checkout on Apple Silicon with Xcode command line tools, Rust installed through rustup, Homebrew, Python 3 and pip:

```sh
brew install msitools
bash Windows/prepare-mac.sh
DOTNET_PROCESSOR_COUNT=4 bash Windows/build-msi.sh
```

The setup verifies the .NET SDK, Windows SDK and [segmentation model](https://github.com/opencv/opencv_zoo/tree/main/models/human_segmentation_pphumanseg) archives against SHA-256 values. The build checks the renderer, two CPU architectures, camera class, product metadata, MSI tables and extracted file contents. The [manual check](../.github/workflows/windows-check.yml) does not publish binaries. Build outputs under build/windows/release.* are unsigned and intended for isolated testing.

Installation needs administrator approval. The MSI installs in Program Files, creates a Start menu entry and registers an in-process camera source for all users. It installs no kernel driver. The app makes a session camera available to the current user after mood selection. Close the meeting preview and quit the app before uninstalling through Settings > Apps > Installed apps. Local display preferences remain in %LOCALAPPDATA%\\KehaiWoKese\\pose.json.

## Code signing policy

No Windows signing certificate has been issued to this project. The project is applying to [SignPath Foundation](https://signpath.org/) for free code signing of the Windows build only. Approval is pending. The maintainer [manabuozato](https://github.com/manabuozato) is responsible for source changes, review of outside contributions and manual release approval. Only project-owned binaries and installers are intended for signing. Dependencies retain their own signatures. The source code is covered by the [MIT License](../LICENSE). The [icon and character](../Assets/NOTICE.md) have separate terms and are excluded from the Windows build starting with 0.3.2. The mood selector draws simple shapes in code.

## Privacy

Camera frames are processed on the PC. The Windows app does not record video, capture audio or send frames over the network. It passes the composited video to local apps that select the virtual camera. Those apps control their own transmissions and recording. The build downloads dependencies, but the installed app includes the model and runtime.
