#!/bin/bash
# Makes a free, self-signed code-signing certificate named "Cuerda" in your login
# keychain. build-app.sh then signs Cuerda with it, so macOS sees each new build
# as the same app and keeps its permissions, like Accessibility. Run it once on
# the Mac that builds Cuerda. Back up the certificate with Keychain Access:
# File > Export Items. Without it, new builds need the permissions again.
set -euo pipefail
NAME="Cuerda"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning 2>/dev/null | grep -q "\"$NAME\""; then
  echo "A code-signing certificate named \"$NAME\" is already in your keychain."
  exit 0
fi

umask 077
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/cert.cnf" <<CNF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CNF

# macOS's own LibreSSL: the security tool reads the PKCS#12 files it makes.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
  -config "$WORK/cert.cnf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
PASS="$(/usr/bin/openssl rand -hex 24)"
/usr/bin/openssl pkcs12 -export -name "$NAME" -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -passout "pass:$PASS" -out "$WORK/cert.p12"
security import "$WORK/cert.p12" -k "$KEYCHAIN" -f pkcs12 -P "$PASS" -T /usr/bin/codesign >/dev/null

echo "Made the code-signing certificate \"$NAME\" in your login keychain."
