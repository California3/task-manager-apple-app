#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -version
for sdk in iphoneos iphonesimulator; do
  actual=$(xcrun --sdk "$sdk" --show-sdk-version)
  if [[ "$actual" != 27.1 ]]; then
    echo "Select Xcode 27.1. The $sdk SDK is $actual." >&2
    exit 1
  fi
done
work=$(mktemp -d)
devices=()
cleanup() {
  for device in ${devices[@]+"${devices[@]}"}; do xcrun simctl delete "$device" || true; done
  rm -rf "$work"
}
trap cleanup EXIT
args=(-project TaskManager.xcodeproj -scheme TaskManager -derivedDataPath "$work/build" CODE_SIGNING_ALLOWED=NO)
xcodebuild "${args[@]}" -configuration Release -destination 'generic/platform=iOS' build
xcrun simctl list runtimes -j > "$work/runtimes.json"
for model in 'iPhone 17' 'iPhone Duo'; do
  selection=$(python3 - "$model" "$work/runtimes.json" <<'PY'
import json, sys
name, filename = sys.argv[1:]
with open(filename) as f:
    runtimes = json.load(f)["runtimes"]
matches = []
for runtime in runtimes:
    if not runtime.get("isAvailable") or not runtime["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-"):
        continue
    version = tuple(map(int, runtime["version"].split(".")))
    if version[:2] > (27, 1):
        continue
    for device in runtime.get("supportedDeviceTypes", []):
        if device["name"] == name:
            matches.append((version, runtime["identifier"], device["identifier"]))
if not matches:
    sys.exit("Install a compatible simulator runtime for " + name + " in Xcode.")
_, runtime, device = max(matches)
print(device, runtime)
PY
)
  read -r type runtime <<< "$selection"
  udid=$(xcrun simctl create "Apple client check $model" "$type" "$runtime")
  devices+=("$udid")
  xcrun simctl boot "$udid"
  xcrun simctl bootstatus "$udid" -b
  xcodebuild "${args[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$udid" \
    -parallel-testing-enabled NO -resultBundlePath "$work/$udid.xcresult" test
done
