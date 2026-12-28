#!/bin/bash
# Run a fully local sandboxed Catalyst test. A pinned upstream checkout and
# Go 1.27.5 are required for the temporary test control server, not for the app.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
checkout="${1:?Pass the pinned upstream libtailscale checkout}"
rev=6e39932dde8ba75d13a79281cb0792d78e74e79f
[[ $(git -C "$checkout" rev-parse HEAD) == "$rev" ]]
[[ $(go version) == "go version go1.27.5 darwin/arm64" ]]
fwdir="$root/ThirdParty/TailscaleKit.xcframework/ios-arm64_x86_64-maccatalyst"
[[ -f "$fwdir/TailscaleKit.framework/TailscaleKit" ]] || { echo 'Run prepare-catalyst-tailscale.sh first.' >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/tm-catalyst-localqa.XXXXXX")
pid=""
cleanup() { if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi; rm -rf "$work"; }
trap cleanup EXIT
mkdir "$work/source"
git -C "$checkout" archive "$rev" | tar -x -C "$work/source"
cd "$work/source"
python3 - <<'PY'
from pathlib import Path
p=Path('tstestcontrol/tstestcontrol.go')
t=p.read_text()
assert t.count('func main() {}') == 1
p.write_text(t.replace('"errors"', '"errors"\n "fmt"').replace('func main() {}', 'func main() { buf := make([]C.char, 1024); if RunControl(&buf[0], 1024) != 0 { panic("control start failed") }; fmt.Println(C.GoString(&buf[0])); select {} }'))
PY
CGO_ENABLED=1 GOTOOLCHAIN=local GOFLAGS=-mod=readonly go build -p 2 -tags ts_omit_logtail -o "$work/local-testcontrol" ./tstestcontrol
probe="$work/TailnetProbe.app"
mkdir -p "$probe/Contents/MacOS" "$probe/Contents/Frameworks"
cat > "$probe/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.california3.taskmanager.catalystnetworkqa</string>
<key>CFBundleExecutable</key><string>TailnetProbe</string>
<key>CFBundleName</key><string>TailnetProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
cat > "$work/QA.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.network.client</key><true/>
<key>com.apple.security.network.server</key><true/>
</dict></plist>
PLIST
ditto "$fwdir/TailscaleKit.framework" "$probe/Contents/Frameworks/TailscaleKit.framework"
sdk=$(xcrun --sdk macosx --show-sdk-path)
cc=$(xcrun --sdk macosx --find clang)
for arch in arm64 x86_64; do
  "$cc" -target "$arch-apple-ios18.0-macabi" -isysroot "$sdk" -isystem "$sdk/System/iOSSupport/usr/include" -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" -F "$fwdir" -framework Foundation -framework TailscaleKit -Wl,-rpath,@executable_path/../Frameworks "$root/ClientTests/CatalystTailnetProbe.m" -o "$work/probe-$arch"
done
xcrun lipo -create "$work/probe-arm64" "$work/probe-x86_64" -output "$probe/Contents/MacOS/TailnetProbe"
codesign --force --sign - "$probe/Contents/Frameworks/TailscaleKit.framework"
codesign --force --sign - --entitlements "$work/QA.entitlements" "$probe"
codesign --verify --strict --deep "$probe"
for arch in arm64 x86_64; do
  if [[ "$arch" == x86_64 ]] && ! /usr/bin/arch -x86_64 /usr/bin/true; then
    echo 'SKIP Intel execution: no Rosetta translation available (Intel slice still compiled).'
    continue
  fi
  "$work/local-testcontrol" > "$work/control.log" 2>&1 &
  pid=$!
  url=""
  for i in $(seq 1 100); do
    url=$(grep -E '^http://127\.0\.0\.1:[0-9]+$' "$work/control.log" | head -1 || true)
    [[ -n "$url" ]] && break
    sleep 0.2
  done
  [[ -n "$url" ]]
  echo "Testing sandboxed Catalyst $arch with isolated local control"
  /usr/bin/arch "-$arch" "$probe/Contents/MacOS/TailnetProbe" "$url"
  kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; pid=""
done
