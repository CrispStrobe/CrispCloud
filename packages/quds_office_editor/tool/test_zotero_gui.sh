#!/usr/bin/env bash
# Run after resolving the editor's Flutter dependencies. No downloads or CI setup.
set -euo pipefail
if (( $# == 1 )); then
  echo 'Supply either no ZIPs or the original and successive restored exports.' >&2
  exit 2
fi
archives=''
for file in "$@"; do
  [[ "$file" = /* ]] || file="$PWD/$file"
  if [[ ! -r "$file" || ! -f "$file" || "$file" == *'|'* ]]; then
    echo "Expected a readable archive without a pipe in its path: $file" >&2
    exit 2
  fi
  archives="${archives:+$archives|}$file"
done
cd "$(dirname "$0")/.."
# Linux x64 only. Compile once, then release the compiler before starting
# flutter_tester. The standard runner below remains the portable default.
if [[ ${CRISPZOT_LOW_MEMORY:-0} == 1 ]]; then
  : "${FLUTTER_ROOT:?Set FLUTTER_ROOT to a precached Linux Flutter SDK}"
  sdk="$FLUTTER_ROOT/bin/cache/dart-sdk"
  engine="$FLUTTER_ROOT/bin/cache/artifacts/engine"
  host="$engine/linux-x64"
  packages=../../.dart_tool/package_config.json
  [[ -f "$packages" ]] || packages=.dart_tool/package_config.json
  if [[ ! -f "$packages" || ! -x "$host/flutter_tester" ]]; then
    echo 'Resolve workspace dependencies and precache the Linux SDK first.' >&2
    exit 2
  fi
  packages="$PWD/$packages"
  work=$(mktemp -d)
  trap 'rm -rf -- "$work"' EXIT
  mkdir -p "$work/assets/shaders"
  for shader in "$FLUTTER_ROOT"/packages/flutter/lib/src/material/shaders/*.frag; do
    "$host/impellerc" --iplr --sksl --input="$shader" --input-type=frag \
      --include="${shader%/*}" --include="$host/shader_lib" \
      --sl="$work/assets/shaders/${shader##*/}" --spirv="$work/${shader##*/}.spv"
  done
  "$sdk/bin/dartaotruntime" --old_gen_heap_size=1450 --new_gen_semi_max_size=8 \
    "$sdk/bin/snapshots/frontend_server_aot.dart.snapshot" \
    --target=flutter --sdk-root "$engine/common/flutter_patched_sdk/" \
    --packages="$packages" --no-embed-source-text --no-link-platform \
    --output-dill="$work/tests.dill" "-DCRISPZOT_GUI_ARCHIVES=$archives" \
    tool/zotero_gui.dart >"$work/build.log" 2>&1 || {
      head -100 "$work/build.log" >&2
      exit 1
    }
  FLUTTER_TEST=true "$host/flutter_tester" --disable-vm-service \
    --enable-checked-mode --verify-entry-points --enable-software-rendering \
    --no-enable-impeller --non-interactive --use-test-fonts --packages="$packages" \
    --flutter-assets-dir="$work/assets" --icu-data-file-path="$host/icudtl.dat" \
    "$work/tests.dill" 2>&1 | tee "$work/results.log"
  # flutter_tester can exit zero after a failed or incomplete standalone run.
  grep -q 'All tests passed!' "$work/results.log"
  exit 0
fi
# Release the compiler and test VM between suites. No overlapping isolates.
for suite in transfer format dialog; do
  flags=()
  if [[ "$suite" == dialog && -n "$archives" ]]; then
    flags+=("--dart-define=CRISPZOT_GUI_ARCHIVES=$archives")
  fi
  flutter test --no-pub --concurrency=1 --reporter=expanded \
    "${flags[@]}" "test/word_zotero_${suite}_test.dart"
done
