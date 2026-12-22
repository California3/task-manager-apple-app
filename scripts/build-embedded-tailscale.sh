#!/usr/bin/env bash
# Reproduce the app-only Tailscale dependency from audited upstream source.
# Does not edit the app project or upload/distribute a build.
set -euo pipefail
rev=6e39932dde8ba75d13a79281cb0792d78e74e79f
checkout="${1:?Path to upstream libtailscale checkout}"
out="${2:?New output directory}"
checkout="$(cd "$checkout" && pwd)"
[[ "$(git -C "$checkout" rev-parse HEAD)" == "$rev" ]]
[[ "$(go version)" == "go version go1.27.5 darwin/arm64" ]]
[[ ! -e "$out" ]]
mkdir -p "$out"
out="$(cd "$out" && pwd)"
mkdir "$out/source"
git -C "$checkout" archive "$rev" | tar -x -C "$out/source"
cd "$out/source"
export CGO_ENABLED=1 GOTOOLCHAIN=local GOFLAGS=-mod=readonly
tags=ios,ts_omit_logtail
# Use Apple SDK clang for Go's CGO archive. Keep minimum OS 18.0 for
# the Swift wrapper so adding the SDK does not drop existing devices.
GOOS=ios GOARCH=arm64 CC="$PWD/swift/script/clangwrap-ios.sh" go build -p 2 -ldflags -w -tags "$tags" -o libtailscale_ios.a -buildmode=c-archive
GOOS=ios GOARCH=arm64 CC="$PWD/swift/script/clangwrap-ios-sim-arm.sh" go build -p 2 -ldflags -w -tags "$tags" -o libtailscale_ios_sim_arm64.a -buildmode=c-archive
cp libtailscale_ios_sim_arm64.a libtailscale_ios_sim.a
GOOS=ios GOARCH=arm64 go list -deps -tags "$tags" -f '{{if .Module}}{{.Module.Path}} {{.Module.Version}}{{end}}' . | sort -u > "$out/modules.txt"
xcodebuild -project swift/TailscaleKit.xcodeproj -scheme 'TailscaleKit (iOS)' -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$out/device" IPHONEOS_DEPLOYMENT_TARGET=18.0 CODE_SIGNING_ALLOWED=NO -jobs 2 build
xcodebuild -project swift/TailscaleKit.xcodeproj -scheme 'TailscaleKit (Simulator)' -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath "$out/simulator" IPHONEOS_DEPLOYMENT_TARGET=18.0 ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO -jobs 2 build
xcodebuild -create-xcframework \
  -framework "$out/device/Build/Products/Release-iphoneos/TailscaleKit.framework" \
  -debug-symbols "$out/device/Build/Products/Release-iphoneos/TailscaleKit.framework.dSYM" \
  -framework "$out/simulator/Build/Products/Release-iphonesimulator/TailscaleKit.framework" \
  -debug-symbols "$out/simulator/Build/Products/Release-iphonesimulator/TailscaleKit.framework.dSYM" \
  -output "$out/TailscaleKit.xcframework"
shasum -a 256 "$out/TailscaleKit.xcframework"/ios-arm64/TailscaleKit.framework/TailscaleKit > "$out/device.sha256"
echo "Framework candidate generated; inspect signatures, privacy report, licenses and export classification before release."
