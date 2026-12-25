#!/usr/bin/env bash
# pod install for ios/ (or $1), retried only when the CocoaPods CDN rate-limits
# the shared runner (HTTP 429 from cdn.cocoapods.org or raw.githubusercontent.com).
# Any other failure stops at once, with CocoaPods' own output.
#
#   tool/pod_install_with_retry.sh [project-directory]
#
# Run `flutter build ios --config-only` first, so that Generated.xcconfig and the
# plugin symlinks exist.
set -uo pipefail

project=${1:-ios}
attempts=${POD_INSTALL_ATTEMPTS:-4}
delay=${POD_INSTALL_FIRST_DELAY:-60}
log=$(mktemp)
trap 'rm -f "$log"' EXIT

for attempt in $(seq 1 "$attempts"); do
  PATH="/usr/bin:$PATH" env -u GEM_HOME -u GEM_PATH -u RUBYOPT \
    pod install --project-directory="$project" 2>&1 | tee "$log"
  status=${PIPESTATUS[0]}
  if [ "$status" -eq 0 ]; then
    exit 0
  fi
  if ! grep -Eq '429|Too Many Requests' "$log"; then
    echo "::error::pod install failed (exit $status), not a CDN rate limit; not retrying"
    exit "$status"
  fi
  if [ "$attempt" -eq "$attempts" ]; then
    echo "::error::pod install still rate-limited by the CocoaPods CDN after $attempts attempts"
    exit "$status"
  fi
  echo "::warning::CocoaPods CDN rate limit (attempt $attempt of $attempts); retrying in ${delay}s"
  sleep "$delay"
  delay=$((delay * 2))
done
