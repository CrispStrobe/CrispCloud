#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/crispcloud-heif-test.XXXXXX")"
trap 'find "$fixture" -depth -delete' EXIT

swiftc -O "$root/apple/HEIFConversion.swift" \
  "$root/test/native/heif_conversion_test.swift" -o "$fixture/heif_conversion_test"
"$fixture/heif_conversion_test" "$@"
