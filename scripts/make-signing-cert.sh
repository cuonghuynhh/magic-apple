#!/bin/sh
# Creates a self-signed code-signing identity "MagicApple Local Signing"
# in the login keychain. Idempotent.
set -eu

NAME="MagicApple Local Signing"
DIR="$(cd "$(dirname "$0")/.." && pwd)/build/signing"
KEYCHAIN="$(security login-keychain -d user | tr -d '" ' | sed 's/\/*$//')"
KEYCHAIN="${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

if security find-identity -v -p codesigning "$KEYCHAIN" | grep -q "$NAME"; then
    echo "identity '$NAME' already exists and is trusted"
    exit 0
fi

mkdir -p "$DIR"
cat > "$DIR/openssl.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = MagicApple Local Signing
[ext]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
EOF

openssl req -x509 -newkey rsa:2048 -keyout "$DIR/key.pem" -out "$DIR/cert.pem" \
    -days 3650 -nodes -config "$DIR/openssl.cnf" 2>/dev/null
openssl pkcs12 -export -out "$DIR/identity.p12" -inkey "$DIR/key.pem" \
    -in "$DIR/cert.pem" -passout pass:magicapple 2>/dev/null

# Import into login keychain; -A lets any app use the key without prompting.
security import "$DIR/identity.p12" -k "$KEYCHAIN" -A -P magicapple -t agg

# Trust it for code signing. This may pop a GUI/authorization prompt;
# if it can't be satisfied non-interactively we print the manual command.
if security add-trusted-cert -d -r trustRoot -p codeSign -k "$KEYCHAIN" "$DIR/cert.pem" 2>/dev/null; then
    echo "identity '$NAME' created and trusted for code signing"
else
    echo "WARNING: could not trust the cert non-interactively." >&2
    echo "Run this yourself (one GUI authorization prompt):" >&2
    echo "  security add-trusted-cert -d -r trustRoot -p codeSign -k $KEYCHAIN $DIR/cert.pem" >&2
    exit 2
fi
