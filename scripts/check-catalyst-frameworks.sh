#!/bin/bash
set -euo pipefail
app="${1:?Pass TaskManager.app}"
exe="$app/Contents/MacOS/TaskManager"
fw="$app/Contents/Frameworks/TailscaleKit.framework/Versions/A/TailscaleKit"
[[ -f "$exe" && -f "$fw" ]]
root=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$root/AppInfo.plist" "$root/AppInfoCatalyst.plist" "$app/Contents/Info.plist" <<'PYPLIST'
import plistlib, sys
with open(sys.argv[1], 'rb') as f: mobile = plistlib.load(f)
with open(sys.argv[2], 'rb') as f: desktop = plistlib.load(f)
with open(sys.argv[3], 'rb') as f: built = plistlib.load(f)
assert desktop.pop('UIApplicationSceneManifest', {}).get('UIApplicationSupportsMultipleScenes') is False
assert desktop.pop('LSApplicationCategoryType', None) == 'public.app-category.productivity'
assert built.get('LSApplicationCategoryType') == 'public.app-category.productivity'
assert desktop == mobile, "Mac plist must retain shared security declarations"
assert built.get('UIApplicationSceneManifest', {}).get('UIApplicationSupportsMultipleScenes') is False
assert built.get('ITSAppUsesNonExemptEncryption') == mobile.get('ITSAppUsesNonExemptEncryption')
PYPLIST
xcrun vtool -show-build "$exe" | grep -q 'platform MACCATALYST'
xcrun vtool -show-build "$fw" | grep -q 'platform MACCATALYST'
# Xcode Debug emits a small launcher plus the actual executable dylib.
linked="$exe"
[[ ! -f "$app/Contents/MacOS/TaskManager.debug.dylib" ]] || linked="$app/Contents/MacOS/TaskManager.debug.dylib"
deps=$(xcrun otool -L "$linked")
runs=$(xcrun otool -l "$linked")
[[ "$deps" == *'@rpath/TailscaleKit.framework/Versions/A/TailscaleKit'* ]]
[[ "$runs" == *'@executable_path/../Frameworks'* ]]
echo 'Verified native Catalyst executable, embedded TailscaleKit and rpath.'
