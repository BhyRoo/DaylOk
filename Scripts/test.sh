#!/usr/bin/env bash
# Runs the test suite.
# The swift-testing macro plugin must be passed explicitly because this machine
# has Command Line Tools rather than a full Xcode install.
set -euo pipefail
cd "$(dirname "$0")/.."
PLUGIN_DIR="$(dirname "$(xcrun --find swiftc)")/../lib/swift/host/plugins/testing"
exec swift test -Xswiftc -plugin-path -Xswiftc "${PLUGIN_DIR}" "$@"
