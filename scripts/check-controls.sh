#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Linux ]]; then
  echo "This isolated CA check runs on Linux. Use scripts/check-iphone.sh for Apple Simulator." >&2
  exit 2
fi
work=$(mktemp -d)
peer=
cleanup() {
  if [[ -n "$peer" ]]; then kill "$peer" 2>/dev/null || true; wait "$peer" 2>/dev/null || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
compiler="${SWIFTC:-swiftc}"
"$compiler" -warnings-as-errors -use-ld=bfd TaskManager/Conversation.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift \
  ClientTests/ControlRoundTrip.swift -o "$work/controls"
bash scripts/start-chat-check.sh "$work" &
peer=$!
for attempt in {1..30}; do
  if curl --silent --fail --cacert "$work/ca.pem" https://127.0.0.1:18443/api/health >/dev/null 2>&1; then break; fi
  kill -0 "$peer"
  sleep 1
done
curl --silent --fail --cacert "$work/ca.pem" https://127.0.0.1:18443/api/health >/dev/null
# FoundationNetworking reads the distro CA bundle. Mount the test CA only inside this process tree.
unshare --user --map-root-user --mount --propagation private sh -ec '
  mount --bind "$1" /etc/ssl/certs/ca-certificates.crt
  exec "$2"
' sh "$work/ca.pem" "$work/controls"
