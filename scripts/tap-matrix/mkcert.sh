#!/bin/bash
# The run's throwaway CA and the stub's server certificate (127.0.0.1 + localhost), for one
# Simulator only (`xcrun simctl keychain <udid> add-root-cert`). Deleted with the run. iOS rules:
# SAN, serverAuth EKU, RSA 2048, at most 825 days (here 2).
set -euo pipefail
dir="${1:?usage: mkcert.sh <dir>}"
umask 077   # the keys are readable by this user only (0600)
mkdir -p "$dir"; cd "$dir"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=Hearth tap-matrix throwaway CA" \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:0" -addext "keyUsage=critical,keyCertSign,cRLSign" \
  -addext "nameConstraints=critical,permitted;IP:127.0.0.1/255.255.255.255,permitted;DNS:localhost" \
  -keyout ca.key -out ca.pem 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=127.0.0.1" -keyout server.key -out server.csr 2>/dev/null
cat > server.ext <<'X'
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:127.0.0.1,DNS:localhost
X
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 2 -sha256 \
  -extfile server.ext -out server.pem 2>/dev/null
rm -f server.csr server.ext ca.srl
chmod 600 ca.key server.key
echo "$dir/ca.pem"
