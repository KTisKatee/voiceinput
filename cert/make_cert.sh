#!/bin/bash
# Optional: create your OWN self-signed code-signing identity in your login
# keychain, so macOS keeps VoiceInput's permission grants (Microphone, Input
# Monitoring, Accessibility) across rebuilds. Without it, builds are ad-hoc
# signed and macOS may ask for the permissions again after every rebuild.
#
# A self-signed identity gives a stable code identity only. It gives no
# Gatekeeper trust.
#
# Nothing is written into the repository: the key and certificate are created
# in a temporary directory with a random passphrase, imported, then trashed.
#
# Env:
#   CERT_NAME  common name of the identity (default "VoiceInput Self-Signed")
#   LOGIN_PW   login keychain password (optional; only used to let codesign use
#              the key without a GUI prompt; omit it and macOS prompts once)
#
# Then build with: SIGN_IDENTITY="VoiceInput Self-Signed" bash native/make_app.sh
set -euo pipefail

CN="${CERT_NAME:-VoiceInput Self-Signed}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning "$KEYCHAIN" | grep -qF "\"$CN\""; then
    echo "An identity named \"$CN\" already exists in your login keychain." >&2
    exit 1
fi

WORK="$(mktemp -d)"
trap '/usr/bin/trash "${WORK:?}" 2>/dev/null || true' EXIT
P12_PASS="$(openssl rand -hex 24)"

cat > "${WORK:?}/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no
[dn]
CN = $CN
[v3]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
CNF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "${WORK:?}/key.pem" -out "${WORK:?}/cert.pem" -config "${WORK:?}/cert.cnf"

# macOS `security import` needs a legacy-PBE PKCS#12. OpenSSL 3+ needs -legacy;
# LibreSSL (the macOS default openssl) does not know the flag.
if ! openssl pkcs12 -export -legacy -inkey "${WORK:?}/key.pem" -in "${WORK:?}/cert.pem" \
        -name "$CN" -out "${WORK:?}/identity.p12" -passout "pass:$P12_PASS" 2>/dev/null; then
    openssl pkcs12 -export -inkey "${WORK:?}/key.pem" -in "${WORK:?}/cert.pem" \
        -name "$CN" -out "${WORK:?}/identity.p12" -passout "pass:$P12_PASS"
fi

security import "${WORK:?}/identity.p12" -k "$KEYCHAIN" -P "$P12_PASS" \
    -T /usr/bin/codesign -T /usr/bin/security

if [ -n "${LOGIN_PW:-}" ]; then
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
        -k "$LOGIN_PW" "$KEYCHAIN" >/dev/null
fi

echo "=== identity ==="
security find-identity -p codesigning "$KEYCHAIN" | grep -F "$CN" || echo "NOT FOUND"
