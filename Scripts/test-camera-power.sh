#!/bin/bash
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$(mktemp -d "${TMPDIR:-/tmp}/cerebro-camera-power.XXXXXX")"
trap 'rm -rf "$out"' EXIT
# Run the production state machine with controlled device completions and no hardware.
{ echo 'import Foundation'; sed -n '/^final class ROBCameraPowerController/,$p' "$root/Cerebro/ROBCameraPower.swift"; } > "$out/Controller.swift"
swiftc "$out/Controller.swift" "$root/Tests/ROBCameraPowerTests.swift" -o "$out/check"
"$out/check"
