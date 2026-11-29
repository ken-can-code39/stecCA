#!/usr/bin/env bash
set -Eeuo pipefail

: "${CFSSL_CA:=/etc/cfssl/certs/intermediate_ca.pem}"
: "${CFSSL_CA_KEY:=/etc/cfssl/certs/intermediate_ca-key.pem}"
: "${CFSSL_CONFIG:=/etc/cfssl/certs/cfssl-config.json}"
: "${CFSSL_DB_CONFIG:=/etc/cfssl/db_config.json}"
: "${WORKDIR:=/tmp/stecCA-smoke}"

rm -rf "$WORKDIR"
mkdir -p "$WORKDIR"
trap 'rm -rf "$WORKDIR"' EXIT

cat > "$WORKDIR/csr.json" <<'JSON'
{"CN":"smoke.test","key":{"algo":"rsa","size":2048},"names":[{"O":"stecCA smoke"}]}
JSON

cfssl gencert -db-config "$CFSSL_DB_CONFIG" -ca "$CFSSL_CA" -ca-key "$CFSSL_CA_KEY" \
  -config "$CFSSL_CONFIG" -profile server "$WORKDIR/csr.json" \
  | cfssljson -bare "$WORKDIR/smoke"
test -s "$WORKDIR/smoke.pem"
test -s "$WORKDIR/smoke-key.pem"

serial=$(openssl x509 -in "$WORKDIR/smoke.pem" -serial -noout | cut -d= -f2)
aki=$(openssl x509 -in "$WORKDIR/smoke.pem" -text -noout \
  | awk '/Authority Key Identifier/{getline; print}' | tr -d ' :')
cfssl revoke -db-config "$CFSSL_DB_CONFIG" -serial "$serial" -aki "$aki"
cfssl crl -db-config "$CFSSL_DB_CONFIG" -ca "$CFSSL_CA" -ca-key "$CFSSL_CA_KEY" > "$WORKDIR/crl.pem"
openssl crl -in "$WORKDIR/crl.pem" -inform PEM -noout
cfssl ocspdump -loglevel=0 -db-config "$CFSSL_DB_CONFIG" > "$WORKDIR/ocspdump"
test -s "$WORKDIR/ocspdump"

echo "CFSSL signing, revocation, CRL, and OCSP smoke test passed"
