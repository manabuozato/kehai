#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
keychainArgs=()
if [[ -n "${WHITE_KEYCHAIN:-}" ]]; then
  [[ -f "$WHITE_KEYCHAIN" ]] || { echo "White signing keychain not found" >&2; exit 1; }
  keychainArgs=(--keychain "$WHITE_KEYCHAIN")
fi
if [[ ${1:-} == release || ${1:-} == build/camera-release.* ]]; then
  : "${WHITE_IDENTITY:?Developer ID Application certificate required}"
  # macOS may report ambiguous names even with --keychain. Select the exact leaf.
  fingerprint=$(security find-identity -v -p codesigning ${WHITE_KEYCHAIN:+"$WHITE_KEYCHAIN"} |
    awk -F'"' -v name="$WHITE_IDENTITY" '$2 == name {split($1, fields, " "); print fields[2]}')
  [[ "$fingerprint" =~ ^[A-Fa-f0-9]{40}$ ]] || { echo "Select one Developer ID using WHITE_KEYCHAIN" >&2; exit 1; }
fi
mode=${1:-check}
host=jp.manabuozato.White
ext=$host.Camera
case "$mode" in
  check) team=CHECKONLY0 ;;
  release)
    team=${WHITE_TEAM:?Set WHITE_TEAM to your Apple Team ID}
    [[ "$team" =~ ^[A-Z0-9]{10}$ && -f "${WHITE_PROFILE:?Developer ID provisioning profile required}" ]]
    [[ "${WHITE_IDENTITY:?Developer ID Application certificate required}" == "Developer ID Application: "*" ($team)" ]]
    ;;
  *) echo "Usage: bash Camera/build.sh [check|release]" >&2; exit 2 ;;
esac
mkdir -p build Modules
root=$(mktemp -d "$PWD/build/camera-$mode.XXXXXX")
app="$root/kehai wo kese.app"
plugin="$app/Contents/Library/SystemExtensions/$ext.systemextension"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$plugin/Contents/MacOS"
cp Assets/kehai.icns Assets/kehaiCharacter.png "$app/Contents/Resources/"
cp Camera/Privacy*.txt "$app/Contents/Resources/"
cp -R Camera/en.lproj Camera/ja.lproj "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
plutil -replace CFBundleIconFile -string kehai.icns "$app/Contents/Info.plist"
sed "s/TEAMID/$team/g" Camera/Info.plist > "$plugin/Contents/Info.plist"
# Adaptive segmentation is host-only. Keep the camera extension version unchanged.
plutil -replace CFBundleVersion -string 41 "$app/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string 0.9.15 "$app/Contents/Info.plist"
plutil -insert CFBundleDevelopmentRegion -string en "$app/Contents/Info.plist"
for key in CFBundleName CFBundleExecutable; do
  plutil -replace "$key" -string "kehai wo kese" "$app/Contents/Info.plist"
done
plutil -insert CFBundleDisplayName -string "kehai wo kese" "$app/Contents/Info.plist"
plutil -insert NSSystemExtensionUsageDescription -string "会議アプリでkehai wo keseをカメラとして使います。" "$app/Contents/Info.plist"
for target in Host Camera; do
  sed "s/TEAMID/$team/g" "Camera/$target.entitlements" > "$root/$target.entitlements"
done
plutil -lint "$root/"*.entitlements "$app/Contents/Info.plist" "$plugin/Contents/Info.plist"
compile=(swiftc -O -target arm64-apple-macos15.0 -module-cache-path "$PWD/Modules")
"${compile[@]}" Camera/main.swift -o "$plugin/Contents/MacOS/$ext"
author=(Camera/Author.swift)
cp Website/feedback/pair.webp Website/treats/tip-0.png "$app/Contents/Resources/"
if [[ ${KEHAI_STORE_BUILD:-0} == 1 ]]; then
  [[ $mode == check ]] || exit 2
  author+=(-D MAC_APP_STORE AppStore/Tips.swift)
  cp Website/treats/tip-{1,2}.png "$app/Contents/Resources/"
fi
"${compile[@]}" -D WHITE_CAMERA "${author[@]}" White.swift Panel.swift Layout.swift Localization.swift Video.swift Capture.swift Camera/Activation.swift -o "$app/Contents/MacOS/kehai wo kese"
if [[ $mode == check ]]; then
  "${compile[@]}" -D CAMERA_CHECK Camera/main.swift -o "$root/check"
  "$root/check"
  "${compile[@]}" -D WHITE_CAMERA Layout.swift Localization.swift Video.swift Camera/Author.swift Tests/Checks.swift -o "$root/check-renderer"
  "$root/check-renderer"
  codesign --force -s - --entitlements "$root/Camera.entitlements" "$plugin"
  codesign --force -s - --entitlements "$root/Host.entitlements" "$app"
  echo 'Local structure check only. Do not install or distribute.'
else
  security cms -D -i "$WHITE_PROFILE" -o "$root/profile.plist"
  [[ $(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.application-identifier" "$root/profile.plist") == "$team.$host" ]]
  [[ $(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.developer.system-extension.install" "$root/profile.plist") == true ]]
  cp "$WHITE_PROFILE" "$app/Contents/embedded.provisionprofile"
  sign=(codesign ${keychainArgs[@]+"${keychainArgs[@]}"} --force --timestamp --options runtime -s "$fingerprint")
  "${sign[@]}" --entitlements "$root/Camera.entitlements" "$plugin"
  "${sign[@]}" --entitlements "$root/Host.entitlements" "$app"
fi
codesign --verify --deep --strict --verbose=2 "$app"
if [[ $mode == release ]]; then
  ditto -c -k --keepParent "$app" "$root/kehai-for-notary.zip"
  echo 'Notarization and stapling still required.'
fi
echo "$root"
