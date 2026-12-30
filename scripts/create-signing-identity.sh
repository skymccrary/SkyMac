#!/bin/bash
# Creates a self-signed code-signing certificate named "SkyMac Local Signing"
# in the login keychain, so permission grants survive rebuilds.
# macOS may ask for your login keychain password, and trusting the certificate
# for code signing may require approving it in Keychain Access.
set -euo pipefail

NAME="SkyMac Local Signing"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$NAME\""; then
  echo "$NAME already exists and is valid."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
  -subj "/CN=$NAME" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning"

openssl pkcs12 -export -legacy -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$TMP/identity.p12" -passout pass:skymac 2>/dev/null || \
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$TMP/identity.p12" -passout pass:skymac

security import "$TMP/identity.p12" -k "$KEYCHAIN" -P skymac -T /usr/bin/codesign

# Allow codesign to use the key without repeated prompts.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$KEYCHAIN" >/dev/null 2>&1 || \
  echo "Note: could not pre-authorize codesign for the key; you may see a keychain prompt on first signing."

# Trust the certificate for code signing (user trust domain, no admin needed if allowed).
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem" || \
  echo "Note: trusting the certificate failed. Open Keychain Access, find '$NAME', set Trust > Code Signing to 'Always Trust'."

security find-identity -v -p codesigning
