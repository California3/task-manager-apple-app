#!/bin/bash
set -euo pipefail
app="${1:?Pass TaskManager.app}"
exe="$app/Contents/MacOS/TaskManager"
fw="$app/Contents/Frameworks/TailscaleKit.framework/Versions/A/TailscaleKit"
[[ -f "$exe" && -f "$fw" ]]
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
