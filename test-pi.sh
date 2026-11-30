#!/bin/bash
# Runs the Pi on this Mac through a test build of the relay against a stand-in
# for the service, with Graft's add-on and whichever of pi-anthropic-auth,
# pi-cold-compact and pi-cache-keeper Pi has installed. Needs Pi and python3;
# touches no Pi settings, login or session, no real port and no network.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build.noindex/relay-tests"
mkdir -p "$BUILD"
swiftc -swift-version 5 -D TESTING -target "$(uname -m)-apple-macos${MACOS_DEPLOYMENT_TARGET:-13.0}" \
    "$ROOT"/Sources/Shared/*.swift "$ROOT"/Sources/Relay/*.swift -o "$BUILD/graft-relay"
python3 "$ROOT/Tests/pi.py" "$BUILD/graft-relay" "$ROOT/Sources/Pi/claude-graft.ts"
