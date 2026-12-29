#!/usr/bin/env bash
# Local builds must keep the app's persistent Keychain identity before launch.
# Usage: bash tool/build_macos_local.sh [--debug|--profile|--release] [--distribution=appstore|github] [--fuse] [--launch] [Flutter build arguments...]
set -euo pipefail
cd "$(dirname "$0")/.."
MODE=release
CONFIGURATION=Release
LAUNCH=false
DISTRIBUTION=appstore
FUSE_ARGS=()
BUILD_ARGS=()
for argument in "$@"; do
  case "$argument" in
    --debug) MODE=debug; CONFIGURATION=Debug ;;
    --profile) MODE=profile; CONFIGURATION=Profile ;;
    --release) MODE=release; CONFIGURATION=Release ;;
    --launch) LAUNCH=true ;;
    --distribution=github|--distribution=appstore) DISTRIBUTION="${argument#*=}" ;;
    --distribution=*) echo "Unknown distribution: $argument" >&2; exit 2 ;;
    --fuse) FUSE_ARGS=(--fuse) ;;
    --dart-define=CRISP_DISTRIBUTION=*|--dart-define=CRISP_ENABLE_FUSE=*)
      echo 'Use --distribution=github and optionally --fuse to select the direct build.' >&2
      exit 2 ;;
    *) BUILD_ARGS+=("$argument") ;;
  esac
done
if [[ "$DISTRIBUTION" = github && "$MODE" != release ]]; then
  echo 'The direct distribution requires --release.' >&2
  exit 2
fi
if [[ "$DISTRIBUTION" != github && ${#FUSE_ARGS[@]} != 0 ]]; then
  echo 'The FUSE bridge requires --distribution=github.' >&2
  exit 2
fi
APP="$PWD/build/macos/Build/Products/$CONFIGURATION/CrispCloud.app"
while IFS= read -r executable; do
  if [[ "$executable" = "$APP/Contents/MacOS/CrispCloud" ]]; then
    echo "This build's app is running. Preserve its open work and use a separate checkout or close it before rebuilding." >&2
    exit 1
  fi
done < <(ps -axo comm=)
# Fail before compilation if a usable persistent identity/profile is missing.
SIGNING_CONFIGURATION="$CONFIGURATION" bash tool/sign_macos_local.sh --check
VERSION="$(sed -n 's/^version:[[:space:]]*//p' pubspec.yaml | head -1)"
REVISION="$(git rev-parse --short HEAD)"
BUILD_ARGS+=("--dart-define=APP_VERSION=$VERSION" "--dart-define=GIT_HASH=$REVISION")
if [[ "$MODE" = release ]]; then
  python3 tool/macos_distribution.py build --profile "$DISTRIBUTION" \
    ${FUSE_ARGS[@]+"${FUSE_ARGS[@]}"} -- "${BUILD_ARGS[@]}"
else
  flutter build macos "--$MODE" \
    --dart-define=CRISP_DISTRIBUTION=appstore --dart-define=CRISP_ENABLE_FUSE=false \
    "${BUILD_ARGS[@]}"
fi
SIGNING_CONFIGURATION="$CONFIGURATION" bash tool/sign_macos_local.sh "$APP"
EXPECTED_IDENTITY="=anchor apple generic and identifier \"com.CrispStrobe.cloud\" and certificate leaf[subject.OU] = \"${TEAM:-N9XSJ4M3GT}\""
codesign --verify --deep --strict --test-requirement "$EXPECTED_IDENTITY" "$APP"
if [[ "$MODE" = release ]]; then
  python3 tool/macos_distribution.py verify --profile "$DISTRIBUTION" --app "$APP"
fi
if $LAUNCH; then open -n "$APP"; fi
printf 'Stable-signed local app: %s\n' "$APP"
