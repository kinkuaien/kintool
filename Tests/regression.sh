#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d /tmp/kintool-regression.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
xcrun swiftc -j 1 -whole-module-optimization Modules/{BatteryTools,HardwareTemperature,Telemetry,MediaDestination,ClipboardHistory,ClipboardPersistence,PlainTextPasteboard}.swift \
    Tests/Regression/main.swift -o "$stage/regression"
"$stage/regression"
