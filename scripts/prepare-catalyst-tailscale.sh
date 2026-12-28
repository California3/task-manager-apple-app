#!/bin/bash
# Add the Mac Catalyst universal variant without rebuilding or changing the iOS binaries.
# Run this on Apple Silicon before building the Mac Catalyst destination.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
rev=6e39932dde8ba75d13a79281cb0792d78e74e79f
go_version=go1.27.5
go_sha=fc3e42ad253316ca380b8c79650e5949a2070035240bcba14020400eef19d2b0
tags=ios,macos,maccatalyst,ts_omit_logtail
variant=ios-arm64_x86_64-maccatalyst
framework="$root/ThirdParty/TailscaleKit.xcframework"
marker="$root/ThirdParty/.tailscale-kit-catalyst-source"
expected="$rev $go_version $tags deployment=18.0 arch=arm64,x86_64 dsym=1"
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || { echo 'Catalyst build needs Apple Silicon and Xcode.' >&2; exit 1; }
bash "$root/scripts/prepare-embedded-tailscale.sh"
has_universal_archs() {
    local archs
    archs=$(xcrun lipo -archs "$1") || return 1
    [[ "$archs" == "arm64 x86_64" || "$archs" == "x86_64 arm64" ]]
}
bin="$framework/$variant/TailscaleKit.framework/Versions/A/TailscaleKit"
if [[ -f "$marker" && $(cat "$marker") == "$expected" && -f "$bin" ]] &&
    has_universal_archs "$bin" &&
    [[ $(xcrun vtool -show-build "$bin" | grep -c "platform MACCATALYST") == 2 ]]; then
    echo 'Pinned Catalyst Tailscale dependency already prepared.'
    exit 0
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/tm-catalyst-tailscale.XXXXXX")
trap 'rm -rf "$work"' EXIT
if ! command -v go >/dev/null 2>&1 || [[ $(go version) != "go version $go_version darwin/arm64" ]]; then
    curl --fail --location --retry 3 --proto '=https' --tlsv1.2 -o "$work/go.tar.gz" "https://go.dev/dl/$go_version.darwin-arm64.tar.gz"
    printf '%s  %s\n' "$go_sha" "$work/go.tar.gz" | shasum -a 256 -c -
    tar -xzf "$work/go.tar.gz" -C "$work"
    export PATH="$work/go/bin:$PATH"
fi
git init -q "$work/source"
git -C "$work/source" remote add origin https://github.com/tailscale/libtailscale.git
git -C "$work/source" fetch --depth=1 origin "$rev"
git -C "$work/source" checkout -q --detach FETCH_HEAD
[[ $(git -C "$work/source" rev-parse HEAD) == "$rev" ]]
cat > "$work/clangwrap" <<'CLANG'
#!/bin/sh
set -e
sdk=$(xcrun --sdk macosx --show-sdk-path)
cc=$(xcrun --sdk macosx --find clang)
exec "$cc" -target "${CATALYST_ARCH:?}-apple-ios18.0-macabi" -isysroot "$sdk" -isystem "$sdk/System/iOSSupport/usr/include" -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" "$@"
CLANG
chmod +x "$work/clangwrap"
cd "$work/source"
export GOTOOLCHAIN=local GOFLAGS=-mod=readonly
CGO_ENABLED=1 GOOS=ios GOARCH=arm64 CATALYST_ARCH=arm64 CC="$work/clangwrap" go build -p 2 -ldflags -w -tags "$tags" -o libtailscale_catalyst_arm64.a -buildmode=c-archive
CGO_ENABLED=1 GOOS=ios GOARCH=amd64 CATALYST_ARCH=x86_64 CC="$work/clangwrap" go build -p 2 -ldflags -w -tags "$tags" -o libtailscale_catalyst_x86_64.a -buildmode=c-archive
xcrun lipo -create libtailscale_catalyst_arm64.a libtailscale_catalyst_x86_64.a -output libtailscale_ios.a
xcodebuild -project swift/TailscaleKit.xcodeproj -scheme 'TailscaleKit (iOS)' -configuration Release \
  -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' -derivedDataPath "$work/build" \
  SUPPORTS_MACCATALYST=YES SUPPORTED_PLATFORMS='iphoneos iphonesimulator macosx' \
  SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD=NO DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER=NO \
  IPHONEOS_DEPLOYMENT_TARGET=18.0 MACOSX_DEPLOYMENT_TARGET=15.0 ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO -jobs 2 build
fw="$work/build/Build/Products/Release-maccatalyst/TailscaleKit.framework"
has_universal_archs "$fw/TailscaleKit"
[[ $(xcrun vtool -show-build "$fw/TailscaleKit" | grep -c 'platform MACCATALYST') == 2 ]]
[[ $(xcrun vtool -show-build "$fw/TailscaleKit" | grep -c 'minos 18.0') == 2 ]]
cp "$root/ThirdParty/TailscalePrivacyInfo.xcprivacy" "$fw/Versions/A/Resources/PrivacyInfo.xcprivacy"
xcodebuild -create-xcframework \
  -framework "$framework/ios-arm64/TailscaleKit.framework" -debug-symbols "$framework/ios-arm64/dSYMs/TailscaleKit.framework.dSYM" \
  -framework "$framework/ios-arm64-simulator/TailscaleKit.framework" -debug-symbols "$framework/ios-arm64-simulator/dSYMs/TailscaleKit.framework.dSYM" \
  -framework "$fw" -debug-symbols "$fw.dSYM" -output "$work/TailscaleKit.xcframework"
for slice in ios-arm64 ios-arm64-simulator; do
    cmp "$framework/$slice/TailscaleKit.framework/TailscaleKit" "$work/TailscaleKit.xcframework/$slice/TailscaleKit.framework/TailscaleKit"
done
new="$root/ThirdParty/.tailscale-kit-new-$$"
mv "$work/TailscaleKit.xcframework" "$new"
mv "$framework" "$work/original"
if ! mv "$new" "$framework"; then
    mv "$work/original" "$framework"
    exit 1
fi
printf '%s\n' "$expected" > "$marker"
echo 'Pinned native Catalyst variant prepared; original iOS slices verified unchanged.'
