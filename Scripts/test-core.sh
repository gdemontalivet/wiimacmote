#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP_BIN="$(mktemp -t wiimacmote-core-tests)"
trap 'rm -f "$TMP_BIN"' EXIT

swiftc \
  -parse-as-library \
  "$ROOT_DIR/wiimacmote/WiimoteProtocol.swift" \
  "$ROOT_DIR/Tests/CoreTests.swift" \
  -o "$TMP_BIN"

"$TMP_BIN"
