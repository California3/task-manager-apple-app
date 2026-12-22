#!/usr/bin/env bash
# Build a macOS/arm64 slice from the same pinned upstream used by the iOS app.
# Never touch the existing iOS XCFramework or install a system VPN.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
rev=6e39932dde8ba75d13a79281cb0792d78e74e79f
go_version=go1.27.5
archive_sha=fc3e42ad253316ca380b8c79650e5949a2070035240bcba14020400eef19d2b0
framework="$root/ThirdParty/Mac/TailscaleKit.framework"
marker="$root/ThirdParty/.bridge-tailscale-kit-source"
expected="$rev $go_version darwin/arm64,ts_omit_logtail deployment=15.0"
if [[ -f "$marker" && -f "$framework/Versions/A/TailscaleKit" && $(cat "$marker") == "$expected" ]]; then
    echo 'Pinned macOS Bridge Tailscale framework is already prepared.'
    exit 0
fi
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]]
work=$(mktemp -d "${TMPDIR:-/tmp}/tm-bridge-tailscale.XXXXXX")
trap 'rm -rf "$work"' EXIT
if ! command -v go >/dev/null 2>&1 || [[ $(go version) != "go version $go_version darwin/arm64" ]]; then
    curl --fail --location --retry 3 --proto '=https' --tlsv1.2 -o "$work/go.tar.gz" "https://go.dev/dl/$go_version.darwin-arm64.tar.gz"
    printf '%s  %s\n' "$archive_sha" "$work/go.tar.gz" | shasum -a 256 -c -
    tar -xzf "$work/go.tar.gz" -C "$work"
    export PATH="$work/go/bin:$PATH"
fi
export CGO_ENABLED=1 GOTOOLCHAIN=local GOFLAGS=-mod=readonly
git init -q "$work/upstream"
git -C "$work/upstream" remote add origin https://github.com/tailscale/libtailscale.git
git -C "$work/upstream" fetch --depth=1 origin "$rev"
git -C "$work/upstream" checkout -q --detach FETCH_HEAD
[[ $(git -C "$work/upstream" rev-parse HEAD) == "$rev" ]]
cd "$work/upstream"
MACOSX_DEPLOYMENT_TARGET=15.0 CGO_CFLAGS="-mmacos-version-min=15.0" CGO_LDFLAGS="-mmacos-version-min=15.0" \
    GOOS=darwin GOARCH=arm64 go build -p 2 -ldflags -w -tags ts_omit_logtail -o libtailscale.a -buildmode=c-archive
xcodebuild -project swift/TailscaleKit.xcodeproj -scheme 'TailscaleKit (macOS)' -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/build" MACOSX_DEPLOYMENT_TARGET=15.0 \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO -jobs 2 build
candidate="$work/build/Build/Products/Release/TailscaleKit.framework"
test -f "$candidate/Versions/A/TailscaleKit"
xcrun vtool -show-build "$candidate/Versions/A/TailscaleKit" | grep -q 'minos 15.0'
xcrun lipo "$candidate/Versions/A/TailscaleKit" -verify_arch arm64
cp "$root/ThirdParty/TailscalePrivacyInfo.xcprivacy" "$candidate/Versions/A/Resources/PrivacyInfo.xcprivacy"
mkdir -p "$root/ThirdParty/Mac"
new="$root/ThirdParty/.bridge-tailscale-kit-new-$$"
ditto "$candidate" "$new"
if [[ -d "$framework" ]]; then mv "$framework" "$work/old-framework"; fi
if ! mv "$new" "$framework"; then
    if [[ -d "$work/old-framework" ]]; then mv "$work/old-framework" "$framework"; fi
    exit 1
fi
printf '%s\n' "$expected" > "$marker"
echo 'Prepared native macOS app-scoped Tailscale framework.'
