#!/bin/bash
# Runs the test suite. Everything happens inside a temporary directory; the
# suite redirects Application Support and Applications before the first check.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build.noindex/tests"

mkdir -p "$BUILD"

swiftc -swift-version 5 \
    -target "$(uname -m)-apple-macos${MACOS_DEPLOYMENT_TARGET:-13.0}" \
    "$ROOT/Sources/Shared/GraftCore.swift" \
    "$ROOT/Sources/Shared/ProfileBase.swift" \
    "$ROOT/Sources/Shared/SidebarSync.swift" \
    "$ROOT/Sources/Shared/SidebarStorage.swift" \
    "$ROOT/Sources/Shared/Diagnostics.swift" \
    "$ROOT/Sources/Shared/ManualUpdates.swift" \
    "$ROOT/Sources/Shared/ClaudeUpdateGate.swift" \
    "$ROOT/Sources/Shared/UsagePool.swift" \
    "$ROOT/Sources/Shared/PoolCompaction.swift" \
    "$ROOT/Sources/Shared/PoolEnvironment.swift" \
    "$ROOT/Sources/Shared/CommandLineEnvironment.swift" \
    "$ROOT/Sources/Shared/PiHarness.swift" \
    "$ROOT/Sources/Shared/PoolHTTP.swift" \
    "$ROOT/Sources/Relay/PoolState.swift" \
    "$ROOT/Sources/App/Model.swift" \
    "$ROOT/Sources/App/ChatConflict.swift" \
    "$ROOT/Sources/App/Installer.swift" \
    "$ROOT/Sources/App/ProfileOpener.swift" \
    "$ROOT/Sources/App/Settings.swift" \
    "$ROOT/Sources/App/UsageAPI.swift" \
    "$ROOT/Sources/App/WebUsage.swift" \
    "$ROOT/Sources/App/SessionStarter.swift" \
    "$ROOT/Sources/App/AutoSessions.swift" \
    "$ROOT/Sources/App/WhatsNew.swift" \
    "$ROOT/Sources/App/ClaudeCredentials.swift" \
    "$ROOT/Sources/App/CommandLineLogin.swift" \
    "$ROOT/Sources/App/UsageMonitor.swift" \
    "$ROOT/Sources/App/UpdateRecovery.swift" \
    "$ROOT/Sources/App/ClaudeUpdateFlow.swift" \
    "$ROOT/Sources/App/ClaudeDesktopUpdater.swift" \
    "$ROOT/Sources/App/FrontClaude.swift" \
    "$ROOT/Sources/App/UsagePoolController.swift" \
    "$ROOT/Sources/App/ClaudeCodeEnvironment.swift" \
    "$ROOT/Sources/App/AccountSignIn.swift" \
    "$ROOT/Sources/App/Artifacts.swift" \
    "$ROOT/Sources/App/Projects.swift" \
    "$ROOT/Sources/App/Links.swift" \
    "$ROOT/Sources/App/Dictation.swift" \
    "$ROOT/Sources/App/DictationHistory.swift" \
    "$ROOT/Sources/App/TokenUsage.swift" \
    "$ROOT/Tests/main.swift" \
    -o "$BUILD/tests"

# Installer copies this into every bundle it builds, and finds it beside the
# running executable.
swiftc -swift-version 5 \
    -target "$(uname -m)-apple-macos${MACOS_DEPLOYMENT_TARGET:-13.0}" \
    "$ROOT/Sources/Shared/GraftCore.swift" \
    "$ROOT/Sources/Shared/ProfileBase.swift" \
    "$ROOT/Sources/Shared/SidebarSync.swift" \
    "$ROOT/Sources/Shared/SidebarStorage.swift" \
    "$ROOT/Sources/Shared/Diagnostics.swift" \
    "$ROOT/Sources/Shared/ManualUpdates.swift" \
    "$ROOT/Sources/Shared/ClaudeUpdateGate.swift" \
    "$ROOT/Sources/Shared/UsagePool.swift" \
    "$ROOT/Sources/Shared/PoolCompaction.swift" \
    "$ROOT/Sources/Shared/PoolEnvironment.swift" \
    "$ROOT/Sources/Shared/CommandLineEnvironment.swift" \
    "$ROOT/Sources/Shared/PiHarness.swift" \
    "$ROOT/Sources/Launcher/main.swift" \
    -o "$BUILD/graft-launch"

"$BUILD/tests"
