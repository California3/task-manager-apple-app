#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(xcodebuild -version)
echo "$version"
if [[ "${version%%$'\n'*}" != 'Xcode 27.3' ]]; then
  echo 'Select Xcode 27.3 with DEVELOPER_DIR.' >&2
  exit 1
fi
for sdk in iphoneos iphonesimulator; do
  actual=$(xcrun --sdk "$sdk" --show-sdk-version)
  echo "$sdk SDK $actual"
  if [[ "$actual" != 27.3 ]]; then
    echo "Select Xcode 27.3. The $sdk SDK is $actual." >&2
    exit 1
  fi
done
bash scripts/prepare-embedded-tailscale.sh
work=$(mktemp -d)
results=${APPLE_CHECK_RESULTS:-"$work/results"}
mkdir -p "$results"
devices=()
peer=

cleanup() {
  if [[ -n "$peer" ]]; then kill "$peer" 2>/dev/null || true; wait "$peer" 2>/dev/null || true; fi
  for device in ${devices[@]+"${devices[@]}"}; do xcrun simctl delete "$device" || true; done
  rm -rf "$work"
}
trap cleanup EXIT
args=(-project TaskManager.xcodeproj -scheme TaskManager -derivedDataPath "$work/build")
xcodebuild "${args[@]}" CODE_SIGNING_ALLOWED=NO -configuration Release -destination 'generic/platform=iOS' build
xcrun simctl list runtimes -j > "$work/runtimes.json"
cp "$work/runtimes.json" "$results/runtimes.json"
xcrun simctl help > "$results/simctl.txt" 2>&1 || true
xcrun simctl io help > "$results/simctl-io.txt" 2>&1 || true
bash scripts/start-chat-check.sh "$work" &
peer=$!
for attempt in {1..30}; do
  if curl --silent --fail --cacert "$work/ca.pem" https://127.0.0.1:18443/api/health >/dev/null 2>&1; then break; fi
  kill -0 "$peer"
  sleep 1
done
curl --silent --show-error --fail --cacert "$work/ca.pem" https://127.0.0.1:18443/api/health
failed=0
for model in 'iPhone 17' 'iPhone Duo' 'iPad Pro 11-inch (M5)'; do
  selection=$(python3 scripts/select-simulator.py "$model" < "$work/runtimes.json")
  read -r type runtime <<< "$selection"
  echo "Testing $model using $runtime ($type)"
  udid=$(xcrun simctl create "Apple client check $model" "$type" "$runtime")
  devices+=("$udid")
  printf '%s\t%s\t%s\t%s\n' "$model" "$type" "$runtime" "$udid" >> "$results/destinations.tsv"
  tests=()
  suite=${APPLE_CHECK_SUITE:-full}
  case "$suite" in full|landscape) ;; *) echo "Unknown suite: $suite" >&2; exit 2 ;; esac
  prefix=WorkspaceUITests/WorkspaceFlowTests
  if [[ "$model" == iPad* ]]; then
    tests=("-only-testing:$prefix/testLandscapeChatSwitchRestoresDraftAndReadingPosition"
           "-only-testing:$prefix/testComposerCompletesSkillBeforeExplicitSend"
           "-only-testing:$prefix/testLandscapeSkillCompletionWithTab")
    if [[ "$suite" == full ]]; then tests+=("-only-testing:$prefix/testInspectSessionActivity"); fi
  elif [[ "$suite" == landscape && "$model" == 'iPhone 17' ]]; then
    tests=("-only-testing:$prefix/testConnectAndChatOverHTTPS")
  elif [[ "$suite" == landscape ]]; then
    tests=("-only-testing:$prefix/testComposerCompletesSkillBeforeExplicitSend")
  elif [[ "$model" == 'iPhone Duo' ]]; then
    tests=("-skip-testing:$prefix/testConnectAndChatOverHTTPS")
  fi
  xcrun simctl boot "$udid"
  xcrun simctl bootstatus "$udid" -b
  xcrun simctl keychain "$udid" add-root-cert "$work/ca.pem"
  # Simulator Keychain access needs the app identity from Xcode local signing.
  xcodebuild "${args[@]}" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- -configuration Debug -destination "platform=iOS Simulator,id=$udid" \
    -parallel-testing-enabled NO -resultBundlePath "$results/$model.xcresult" \
    ${tests[@]+"${tests[@]}"} test || failed=1
  xcrun simctl shutdown "$udid"
done
exit "$failed"
