#!/usr/bin/env bash
# Local synthetic transport verification; no internet access or stored credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
w="$(mktemp -d)"; pid=""
cleanup() {
  if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi
  rm -rf "$w"
}
trap cleanup EXIT
compiler=(xcrun swiftc)
src=(TaskManager/ServerRoute.swift TaskManager/ProxyTLSFramer.swift TaskManager/PlainTextTransport.swift)
"${compiler[@]}" TaskManager/ServerRoute.swift ClientTests/ServerRouteCheck.swift -o "$w/route"
"${compiler[@]}" TaskManager/ServerRoute.swift TaskManager/CloudServerProfiles.swift TaskManager/BridgeSharedKeychain.swift TaskManager/ServerCredential.swift ClientTests/CloudServerProfilesCheck.swift -o "$w/cloud-profiles"
"$w/cloud-profiles"
"$w/route"
"${compiler[@]}" "${src[@]}" ClientTests/ServerProxyTransportCheck.swift -o "$w/transport"
for mode in noauth auth; do
  if [[ "$mode" == auth ]]; then
    python3 ClientTests/server_proxy_host.py --auth > "$w/$mode.log" 2>&1 &
  else
    python3 ClientTests/server_proxy_host.py > "$w/$mode.log" 2>&1 &
  fi
  pid=$!
  for _ in {1..50}; do [[ -s "$w/$mode.log" ]] && break; sleep .1; done
  read -r h s < "$w/$mode.log"
  if [[ "$mode" == auth ]]; then
    "$w/transport" "$h" "$s" --auth
  else
    "$w/transport" "$h" "$s"
  fi
  kill "$pid"; wait "$pid" || true; pid=""
done
# Certificate authority exists only in this private ephemeral fixture.
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$w/ca.key" -out "$w/ca.pem" -days 2 -subj "/CN=TaskManager Proxy Test CA" -addext "basicConstraints=critical,CA:TRUE" >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "$w/server.key" -out "$w/server.csr" -subj "/CN=test.invalid" >/dev/null 2>&1
printf 'subjectAltName=DNS:test.invalid\nextendedKeyUsage=serverAuth\n' > "$w/ext"
openssl x509 -req -in "$w/server.csr" -CA "$w/ca.pem" -CAkey "$w/ca.key" -CAcreateserial -out "$w/server.pem" -days 2 -extfile "$w/ext" >/dev/null 2>&1
openssl x509 -in "$w/ca.pem" -outform DER -out "$w/ca.der"
"${compiler[@]}" -D TM_PROXY_TLS_FIXTURE "${src[@]}" ClientTests/ServerProxyTLSCheck.swift -o "$w/tls"
python3 ClientTests/server_proxy_host.py --auth --tls "$w/server.pem" "$w/server.key" > "$w/tls.log" 2>&1 &
pid=$!
for _ in {1..50}; do [[ -s "$w/tls.log" ]] && break; sleep .1; done
read -r h s < "$w/tls.log"
"$w/tls" "$h" "$s" "$w/ca.der"
kill "$pid"; wait "$pid" || true; pid=""
