#!/usr/bin/env bash
set -euo pipefail
project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_dir"

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "Xcode 27 only installs and runs on Apple Silicon (arm64). Current architecture: $(uname -m)" >&2
  exit 2
fi
xcode_version="$(xcodebuild -version)"
if [[ "$xcode_version" != *"Xcode 27"* ]]; then
  echo "Xcode 27 is required. Current toolchain:" >&2
  echo "$xcode_version" >&2
  exit 2
fi

xcodebuild -project PhoneAgent.xcodeproj -scheme PhoneAgent \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/ios CODE_SIGNING_ALLOWED=NO build

app="$project_dir/build/ios/Build/Products/Debug-iphonesimulator/PhoneAgent.app"
if [[ ! -d "$app" ]]; then
  echo "Expected app bundle not found: $app" >&2
  exit 1
fi

mkdir -p "$project_dir/build/ios"
ditto -c -k --sequesterRsrc --keepParent "$app" "$project_dir/build/ios/PhoneAgent.app.zip"
echo "Built app: $app"
echo "Archive:   $project_dir/build/ios/PhoneAgent.app.zip"
