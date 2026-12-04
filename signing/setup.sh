#!/bin/bash
# One-time setup: create a self-signed code-signing certificate and sign the
# binary with it.
#
# Why: macOS records the Accessibility grant against the code signature. The
# default ad-hoc signature is a hash of the binary, so every rebuild looks like
# a different program and the grant is lost. Signing with a stable certificate
# keeps the grant across rebuilds.
#
# Run this once, from your own account (it asks for sudo to trust the cert):
#
#   ./signing/setup.sh
#
# After that, ./build.sh signs every build and ./install.sh keeps working
# without re-approving Accessibility.
set -euo pipefail
cd "$(dirname "$0")"

IDENTITY="rdp-keepalive signing"
BUNDLE_ID="com.local.rdp-keepalive"
KEYCHAIN="${RDPK_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
BIN="$PWD/../bin/rdp-keepalive"

if [ "$(id -u)" -eq 0 ]; then
    echo "run this as yourself, not root; it asks for sudo only where needed" >&2
    exit 1
fi

if security find-identity -v -p codesigning 2>/dev/null | grep -qF "$IDENTITY"; then
    echo "identity '$IDENTITY' already exists; nothing to create"
else
    WORK="$(mktemp -d -t rdpk-sign)"
    trap 'rm -rf "$WORK"' EXIT
    PASS="$(openssl rand -hex 16)"

    echo "generating self-signed code-signing certificate…"
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
        -subj "/CN=$IDENTITY" \
        -addext "basicConstraints=critical,CA:false" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null

    echo "packaging…"
    openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
        -out "$WORK/id.p12" -passout "pass:$PASS" \
        -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 2>/dev/null

    echo "importing into $(basename "$KEYCHAIN")…"
    # -A lets codesign use the key without a keychain prompt. The key is only
    # trusted by this Mac and only signs this tool.
    security import "$WORK/id.p12" -k "$KEYCHAIN" -P "$PASS" -A

    echo "trusting the certificate for code signing (sudo)…"
    sudo security add-trusted-cert -d -r trustRoot -p codeSign \
        -k /Library/Keychains/System.keychain "$WORK/cert.pem"
fi

if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "$IDENTITY"; then
    echo "error: codesign still cannot see '$IDENTITY'." >&2
    echo "Open Keychain Access, select the certificate, and set" >&2
    echo "Trust › Code Signing to 'Always Trust', then re-run this script." >&2
    exit 1
fi

if [ ! -f "$BIN" ]; then
    echo "no binary yet; run ./build.sh, then re-run this script" >&2
    exit 1
fi

echo "signing the binary…"
codesign --force --identifier "$BUNDLE_ID" --sign "$IDENTITY" "$BIN"
codesign --verify "$BIN"

echo
echo "done. signature identity:"
codesign -dv "$BIN" 2>&1 | grep -E "Authority|Identifier" | sed 's/^/  /'
echo "designated requirement (what macOS remembers):"
codesign -d -r- "$BIN" 2>&1 | tail -1 | sed 's/^/  /'
echo
echo "Now grant Accessibility to the installed binary one last time;"
echo "rebuilds after this keep the grant."
