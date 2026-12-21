#!/bin/bash
set -euo pipefail
case "${CI_XCODEBUILD_ACTION:-}" in
  test-without-building|test) ;;
  *) exit 0 ;;
esac
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
log="${TMPDIR:-/tmp}/task-manager-cloud-fixture.log"
nohup python3 "$here/chat_host.py" --port 18443 >"$log" 2>&1 </dev/null &
pid=$!
for attempt in {1..40}; do
    if ! kill -0 "$pid" 2>/dev/null; then
        cat "$log" >&2
        exit 1
    fi
    if python3 -c 'import socket; socket.create_connection(("127.0.0.1", 18443), timeout=1).close()' 2>/dev/null; then
        exit 0
    fi
    sleep 0.25
done
kill "$pid" 2>/dev/null || true
cat "$log" >&2
exit 1
