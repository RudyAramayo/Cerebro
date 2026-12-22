#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
viper_tests=$(mktemp -d)
trap 'rm -f "$viper_tests/test-status" && rmdir "$viper_tests"' EXIT
xcrun swiftc -swift-version 5 \
    Cerebro/ROBSystemStatusWindowController.swift \
    Cerebro/ROBViperNetworkStatus.swift \
    Tests/ROBViperNetworkStatusTests.swift -o "$viper_tests/test-status"
"$viper_tests/test-status" "$@"
