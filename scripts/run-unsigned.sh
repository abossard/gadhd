#!/usr/bin/env bash

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

xcodegen generate --spec project.yml --quiet
xcodebuild \
  -project GADHD.xcodeproj \
  -scheme GADHD \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  build

app_args=()
if [[ "${1:-}" == "--connect-github-cli" ]]; then
  app_args=(--args --connect-github-cli)
fi

open -n build/DerivedData/Build/Products/Debug/GADHD.app "${app_args[@]}"
