#!/usr/bin/env bash
set -euo pipefail
# The caller owns this temporary directory and the lifetime of the HTTPS peer.
dir="${1:?expected a temporary directory}"
umask 077
cat > "$dir/cert.cnf" <<'CONFIG'
[req]
distinguished_name = dn
prompt = no
[dn]
CN = Simulator chat check
[ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
[server]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = IP:127.0.0.1
CONFIG
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -sha256 \
  -config "$dir/cert.cnf" -extensions ca -keyout "$dir/ca.key" -out "$dir/ca.pem" 2>/dev/null
openssl req -new -newkey rsa:2048 -nodes -config "$dir/cert.cnf" \
  -subj '/CN=127.0.0.1' -keyout "$dir/server.key" -out "$dir/server.csr" 2>/dev/null
openssl x509 -req -in "$dir/server.csr" -CA "$dir/ca.pem" -CAkey "$dir/ca.key" \
  -set_serial 2 -days 1 -sha256 -extfile "$dir/cert.cnf" -extensions server -out "$dir/server.pem"
exec python3 ClientTests/chat_host.py "$dir/server.pem" "$dir/server.key"
