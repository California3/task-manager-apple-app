#!/bin/bash
# Verify the actual device binary, not just Xcode settings or the simulator.
set -euo pipefail
app="${1:?Pass the built TaskManager.app directory}"
exe="$app/TaskManager"
framework="$app/Frameworks/TailscaleKit.framework/TailscaleKit"
[[ -f "$exe" && -f "$framework" ]] || { echo 'error: embedded TailscaleKit binary missing' >&2; exit 1; }
deps=$(xcrun otool -L "$exe")
runs=$(xcrun otool -l "$exe")
[[ "$deps" == *'@rpath/TailscaleKit.framework/TailscaleKit'* ]] || { echo 'error: TailscaleKit linkage missing' >&2; exit 1; }
if ! awk '/cmd LC_RPATH$/ { rpath=1; next } rpath && $1=="path" { if ($2=="@executable_path/Frameworks") found=1; rpath=0 } END { exit !found }' <<< "$runs"; then
  echo 'error: device executable is missing LC_RPATH @executable_path/Frameworks; it would crash at launch' >&2
  exit 1
fi
echo 'Verified device TailscaleKit linkage, embedded binary and executable-relative rpath.'
