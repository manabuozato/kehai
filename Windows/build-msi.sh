#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=0.3.8
flag=-DKEHAI_MSI
b="$PWD/build/windows"
dest=$(mktemp -d "$b/release.XXXXXX")
echo "$dest"
echo '552d8a984054e59b5d773d24b9b12022b22046ceb2bbc4c9aaeaceb36a9ddf24  Windows/Models/pphumanseg.onnx' | shasum -a 256 -c -
export DOTNET_ROOT="$PWD/build/windows/sdk" DOTNET_CLI_HOME="$PWD/build/windows/home" NUGET_PACKAGES="$PWD/build/windows/packages" DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
export PATH="$DOTNET_ROOT:$PATH"
cd Windows

dotnet run --project Check/Check.csproj -c Release
for rid in win-arm64 win-x64; do
 dotnet publish Kehai.csproj -p:Version="$version" -c Release -r "$rid" --self-contained true -o "$dest/$rid"
 mkdir -p "$dest/$rid/Notices"
 cp ../LICENSE "$dest/$rid/Notices/Kehai-LICENSE.txt"
 cp Installer/Apache-2.0.txt Installer/PP-HumanSeg.txt "$dest/$rid/Notices/"
 cp "$b"/packages/microsoft.ml.onnxruntime/1.30.0/{LICENSE,ThirdPartyNotices.txt} "$dest/$rid/Notices/"
 cp "$b"/packages/microsoft.netcore.app.runtime."$rid"/10.0.16/LICENSE.TXT "$dest/$rid/Notices/dotnet-license.txt"
 cp "$b"/packages/microsoft.netcore.app.runtime."$rid"/10.0.16/THIRD-PARTY-NOTICES.TXT "$dest/$rid/Notices/dotnet-notices.txt"
 cp "$b"/packages/microsoft.windowsdesktop.app.runtime."$rid"/10.0.16/LICENSE "$dest/$rid/Notices/desktop-license.txt"
done
cd ..
set -e
root=$PWD
d="$PWD/build/windows/sdkcpp/c/Include/10.0.26100.0"
z="$PWD/build/windows/cross/ziglang/lib/libc/include/any-windows-any"
linker="$(rustc --print sysroot)/lib/rustlib/aarch64-apple-darwin/bin/rust-lld"
rc=("$b/cross/ziglang/zig" rc)
if [ -n "${KEHAI_RESINATOR:-}" ]; then rc=("$KEHAI_RESINATOR" "$b/cross/ziglang/lib"); fi
"${rc[@]}" /d "KEHAI_FILE_VERSION=${version//./,},0" /d "KEHAI_VERSION=\"$version\"" -- Windows/Native/Camera.rc "$dest/camera.res"
for arch in x64 arm64;do
  cpu=x86_64; if [ "$arch" = arm64 ];then cpu=aarch64;fi
  out="$dest/win-$arch"
  clang++ "$flag" -target "$cpu-w64-windows-gnu" -O2 -fms-extensions -fno-rtti -fno-exceptions -ffreestanding -fno-stack-protector -D_WIN32_WINNT=0x0A00 -isystem "$z" -isystem "$d/um" -c Windows/Native/Camera.cpp -o "$out/../$arch.obj"
  "$linker" -flavor link /dll /noentry /nodefaultlib /machine:$arch "/libpath:$root/build/windows/sdkcpp/c/um/$arch" "/out:$out/KehaiSource.dll" "/implib:$out/../$arch.lib" "$out/../$arch.obj" "$dest/camera.res" kernel32.Lib Ole32.Lib Mfplat.lib Mf.lib mfsensorgroup.lib mfuuid.lib Uuid.Lib /export:DllGetClassObject /export:DllCanUnloadNow /export:StartKehai /export:StopKehai /export:KehaiDeviceId
  file "$out/KehaiSource.dll"
done
PYTHONPATH="$b/analysis-tools" python3 Windows/Installer/build.py "$dest" "$version"
