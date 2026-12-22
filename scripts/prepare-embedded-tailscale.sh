#!/bin/bash
# Local and Xcode Cloud share the same pinned, checksum-verified dependency.
# This only installs a framework inside this source checkout, not on macOS.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
rev=6e39932dde8ba75d13a79281cb0792d78e74e79f
go_version=go1.27.5
archive_sha=fc3e42ad253316ca380b8c79650e5949a2070035240bcba14020400eef19d2b0
framework="$root/ThirdParty/TailscaleKit.xcframework"
marker="$root/ThirdParty/.tailscale-kit-source"
expected="$rev $go_version ios,ts_omit_logtail deployment=18.0 dsym=1"
if [[ -f "$marker" && -f "$framework/Info.plist" && -f "$framework/ios-arm64/TailscaleKit.framework/TailscaleKit" && -f "$framework/ios-arm64-simulator/TailscaleKit.framework/TailscaleKit" ]] && [[ $(cat "$marker") == "$expected" ]]; then
    for slice in ios-arm64 ios-arm64-simulator; do
        cp "$root/ThirdParty/TailscalePrivacyInfo.xcprivacy" "$framework/$slice/TailscaleKit.framework/PrivacyInfo.xcprivacy"
    done
    echo 'Pinned Tailscale dependency already prepared.'
    exit 0
fi
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || { echo 'The pinned iOS SDK build requires Apple Silicon macOS.' >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/tm-tailscale-build.XXXXXX")
trap 'rm -rf "$work"' EXIT
if ! command -v go >/dev/null 2>&1 || [[ $(go version) != "go version $go_version darwin/arm64" ]]; then
    curl --fail --location --retry 3 --proto '=https' --tlsv1.2 -o "$work/go.tar.gz" "https://go.dev/dl/$go_version.darwin-arm64.tar.gz"
    printf '%s  %s\n' "$archive_sha" "$work/go.tar.gz" | shasum -a 256 -c -
    tar -xzf "$work/go.tar.gz" -C "$work"
    export PATH="$work/go/bin:$PATH"
fi
# Restrict dependency resolution to the pinned Go module graph and checksum database.
export GOTOOLCHAIN=local GOFLAGS=-mod=readonly
if [[ $# -eq 0 ]]; then
    git init -q "$work/upstream"
    git -C "$work/upstream" remote add origin https://github.com/tailscale/libtailscale.git
    git -C "$work/upstream" fetch --depth=1 origin "$rev"
    git -C "$work/upstream" checkout -q --detach FETCH_HEAD
    checkout="$work/upstream"
else
    checkout="$1"
fi
bash "$root/scripts/build-embedded-tailscale.sh" "$checkout" "$work/build"
for slice in ios-arm64 ios-arm64-simulator; do
    binary="$work/build/TailscaleKit.xcframework/$slice/TailscaleKit.framework/TailscaleKit"
    test -f "$binary"
    xcrun vtool -show-build "$binary" | grep -q 'minos 18.0'
    cp "$root/ThirdParty/TailscalePrivacyInfo.xcprivacy" "$work/build/TailscaleKit.xcframework/$slice/TailscaleKit.framework/PrivacyInfo.xcprivacy"
done
mkdir -p "$root/ThirdParty"
# No existing working copy is removed until both new slices are verified.
new="$root/ThirdParty/.tailscale-kit-new-$$"
mv "$work/build/TailscaleKit.xcframework" "$new"
rm -f "$marker"
if [[ -d "$framework" ]]; then mv "$framework" "$work/old-framework"; fi
if ! mv "$new" "$framework"; then
    if [[ -d "$work/old-framework" ]]; then mv "$work/old-framework" "$framework"; fi
    exit 1
fi
printf '%s\n' "$expected" > "$marker"
echo 'Prepared the pinned, app-only Tailscale SDK (no system VPN).'
