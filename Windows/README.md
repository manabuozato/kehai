# Kehai wo kese for Windows 11

[Windows 11 開発者向けプレビュー 0.3.2](https://github.com/manabuozato/kehai/releases/tag/windows-v0.3.2) は未署名です。管理者権限が必要です。公式サイトのDMGはMac用です。

The [unsigned MSI preview](https://github.com/manabuozato/kehai/releases/tag/windows-v0.3.2) requires administrator approval. Use an isolated test environment. Both 0.3.2 packages passed build and extraction checks. Neither has been run on Windows yet. The previous Arm64 release (0.3.1) passed an upgrade and synthetic camera test in a Windows 11 VM.

Choose a mood to start the virtual camera. Select kehai wo kese in your meeting app. Click or drag to position yourself on a white background. Scroll to resize. The preview can be closed during a call. Quit from the notification area.

## Build and test

From a fresh checkout on Apple Silicon with Xcode command line tools, Rust installed through rustup, Homebrew, Python 3 and pip:

```sh
brew install msitools
bash Windows/prepare-mac.sh
DOTNET_PROCESSOR_COUNT=4 bash Windows/build-msi.sh
```

The setup verifies the .NET SDK, Windows SDK and [segmentation model](https://huggingface.co/qualcomm/MediaPipe-Selfie-Segmentation) archives against SHA-256 values. The build checks the renderer, two CPU architectures, camera class, product metadata, MSI tables and extracted file contents. The [manual check](../.github/workflows/windows-check.yml) does not publish binaries. Build outputs under build/windows/release.* are unsigned and intended for isolated testing.

Installation needs administrator approval. The MSI installs in Program Files, creates a Start menu entry and registers an in-process camera source for all users. It installs no kernel driver. The app makes a session camera available to the current user after mood selection. Close the meeting preview and quit the app before uninstalling through Settings > Apps > Installed apps. Local display preferences remain in %LOCALAPPDATA%\\KehaiWoKese\\pose.json.

## Code signing policy

No Windows signing certificate has been issued to this project. The project is applying to [SignPath Foundation](https://signpath.org/) for free code signing of the Windows build only. Approval is pending. The maintainer [manabuozato](https://github.com/manabuozato) is responsible for source changes, review of outside contributions and manual release approval. Only project-owned binaries and installers are intended for signing. Dependencies retain their own signatures. The source code is covered by the [MIT License](../LICENSE). The [icon and character](../Assets/NOTICE.md) have separate terms and are excluded from the Windows build starting with 0.3.2. The mood selector draws simple shapes in code.

## Privacy

Camera frames are processed on the PC. The Windows app does not record video, capture audio or send frames over the network. It passes the composited video to local apps that select the virtual camera. Those apps control their own transmissions and recording. The build downloads dependencies, but the installed app includes the model and runtime.
