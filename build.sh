#!/bin/bash
# Build rdp-keepalive from source.
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p bin .build/mc

# The sandboxed module cache under /var/folders is not writable here, and the
# installed SDK is a different Swift build than the compiler, so point both the
# module cache and the temp dir at this folder.
TMPDIR="$PWD/.build" swiftc -O -swift-version 5 \
    -module-cache-path "$PWD/.build/mc" \
    rdp-keepalive.swift -o bin/rdp-keepalive

if security find-identity -v -p codesigning 2>/dev/null | grep -qF "rdp-keepalive signing"; then
    codesign --force --identifier com.local.rdp-keepalive \
        --sign "rdp-keepalive signing" bin/rdp-keepalive
    echo "built and signed $(pwd)/bin/rdp-keepalive (stable identity)"
else
    echo "built $(pwd)/bin/rdp-keepalive (ad-hoc; run ./signing/setup.sh once"
    echo "to make the Accessibility grant survive rebuilds)"
fi
