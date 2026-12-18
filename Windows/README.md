# Kehai wo kese for Windows 11

ソースコードの検証版です。署名済みのWindowsインストーラーはまだありません。公式サイトのDMGはMac用です。

This is a source preview for Windows 11 on x64 and Arm64. There is no signed Windows download yet. The Mac download cannot install this version.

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

No Windows signing certificate has been issued to this project. The project is preparing to apply for open source signing. The maintainer [manabuozato](https://github.com/manabuozato) is responsible for source changes, review of outside contributions and manual release approval. Only project-owned binaries and installers are intended for signing. Dependencies retain their own signatures. The source code is covered by the [MIT License](../LICENSE). The [icon and character](../Assets/NOTICE.md) have separate terms.

## Privacy

Camera frames are processed on the PC. The Windows app does not record video, capture audio or send frames over the network. It passes the composited video to local apps that select the virtual camera. Those apps control their own transmissions and recording. The build downloads dependencies, but the installed app includes the model and runtime.
