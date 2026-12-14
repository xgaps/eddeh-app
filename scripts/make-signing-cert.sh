#!/bin/bash
# Creates a self-signed code signing certificate, "Eddeh Local Signing", in the
# login keychain. build-app.sh calls this once when there is no Apple Development
# identity. Signing every build with the same certificate keeps the app's
# designated requirement stable, so macOS keeps the Screen Recording permission
# across rebuilds (an ad hoc signature changes with every build).
#
# The certificate is not trusted system-wide and isn't needed to be: codesign can
# sign with it, and TCC only compares the requirement.
set -euo pipefail

NAME="Eddeh Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "\"$NAME\" already exists"
  exit 0
fi

# /usr/bin/openssl (LibreSSL) writes a .p12 that `security import` can read.
OPENSSL=/usr/bin/openssl
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf"

# Not tr | head: with pipefail, tr's SIGPIPE ended the script silently.
PASS=$("$OPENSSL" rand -hex 16)
"$OPENSSL" pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$TMP/cert.p12" -passout "pass:$PASS"

security import "$TMP/cert.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign
echo "Created \"$NAME\" in the login keychain"
