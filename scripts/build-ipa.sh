#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_dir"

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "Xcode 27 only runs on Apple Silicon (arm64). Current architecture: $(uname -m)" >&2
  exit 2
fi
xcode_version="$(xcodebuild -version)"
if [[ "$xcode_version" != *"Xcode 27"* ]]; then
  echo "Xcode 27 is required. Current toolchain:" >&2
  echo "$xcode_version" >&2
  exit 2
fi

derived="$project_dir/build/ios-device"
out="$project_dir/build/ios"
mkdir -p "$out"

# Signed IPA requires SIGNING_* environment variables; otherwise build unsigned IPA
# for local re-signing (e.g. Sideloadly with a free Apple ID).
if [[ -n "${SIGNING_P12_BASE64:-}" ]]; then
  : "${SIGNING_P12_PASSWORD:?SIGNING_P12_PASSWORD is required}"
  : "${SIGNING_PROFILE_APP_BASE64:?SIGNING_PROFILE_APP_BASE64 is required}"
  : "${SIGNING_PROFILE_ACTIVITY_BASE64:?SIGNING_PROFILE_ACTIVITY_BASE64 is required}"
  export_method="${SIGNING_EXPORT_METHOD:-development}"
  tmp="$(mktemp -d)"
  trap 'security delete-keychain "$tmp/signing.keychain-db" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT

  keychain="$tmp/signing.keychain-db"
  kc_pass="phoneagent-signing-$$"
  security create-keychain -p "$kc_pass" "$keychain"
  security set-keychain-settings -lut 21600 "$keychain"
  security unlock-keychain -p "$kc_pass" "$keychain"
  security list-keychains -d user -s "$keychain" $(security list-keychains -d user | tr -d '"')

  echo "$SIGNING_P12_BASE64" | base64 -D > "$tmp/signing.p12"
  security import "$tmp/signing.p12" -k "$keychain" -P "$SIGNING_P12_PASSWORD" -A -T /usr/bin/codesign
  security set-key-partition-list -S apple-tool:,apple: -s -k "$kc_pass" "$keychain" >/dev/null
  identity="$(security find-identity -v -p codesigning "$keychain" | grep -E 'iPhone (Developer|Distribution)' | head -1 | sed -E 's/.*"([^"]+)".*/\1/')"
  [[ -n "$identity" ]] || { echo "No usable iPhone signing identity in certificate" >&2; exit 1; }
  echo "Signing identity: $identity"

  profiles_dir="$HOME/Library/MobileDevice/Provisioning Profiles"
  mkdir -p "$profiles_dir"

  install_profile() {
    local b64="$1" path="$tmp/profile.mobileprovision" xml uuid name bid team
    echo "$b64" | base64 -D > "$path"
    xml="$(security cms -D -i "$path")"
    uuid="$(printf '%s' "$xml" | /usr/libexec/PlistBuddy -c 'Print :UUID' /dev/stdin)"
    name="$(printf '%s' "$xml" | /usr/libexec/PlistBuddy -c 'Print :Name' /dev/stdin)"
    bid="$(printf '%s' "$xml" | /usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' /dev/stdin | sed -E 's/^[A-Z0-9]+\.(.*)$/\1/')"
    team="$(printf '%s' "$xml" | /usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' /dev/stdin)"
    cp "$path" "$profiles_dir/$uuid.mobileprovision"
    printf '%s|%s|%s|%s\n' "$uuid" "$name" "$bid" "$team"
  }

  IFS='|' read -r app_uuid app_name app_bid team_id < <(install_profile "$SIGNING_PROFILE_APP_BASE64")
  IFS='|' read -r act_uuid act_name act_bid _ < <(install_profile "$SIGNING_PROFILE_ACTIVITY_BASE64")
  echo "Profiles: $app_bid -> $app_name ; $act_bid -> $act_name ; team=$team_id"

  xcodebuild -project PhoneAgent.xcodeproj -scheme PhoneAgent \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$derived" -archivePath "$derived/PhoneAgent.xcarchive" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" \
    PROVISIONING_PROFILE_SPECIFIER="$app_name" \
    archive

  plist="$out/ExportOptions.plist"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict/></plist>\n' > "$plist"
  /usr/libexec/PlistBuddy -c "Add :method string $export_method" "$plist" 2>/dev/null || /usr/libexec/PlistBuddy -c "Set :method $export_method" "$plist"
  /usr/libexec/PlistBuddy -c "Add :signingStyle string manual" "$plist" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :teamID string $team_id" "$plist" 2>/dev/null || /usr/libexec/PlistBuddy -c "Set :teamID $team_id" "$plist"
  /usr/libexec/PlistBuddy -c "Add :provisioningProfiles dict" "$plist" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :provisioningProfiles:$app_bid string $app_name" "$plist" 2>/dev/null || /usr/libexec/PlistBuddy -c "Set :provisioningProfiles:$app_bid $app_name" "$plist"
  /usr/libexec/PlistBuddy -c "Add :provisioningProfiles:$act_bid string $act_name" "$plist" 2>/dev/null || /usr/libexec/PlistBuddy -c "Set :provisioningProfiles:$act_bid $act_name" "$plist"
  /usr/libexec/PlistBuddy -c "Add :stripSwiftSymbols bool true" "$plist" 2>/dev/null || true

  xcodebuild -exportArchive -archivePath "$derived/PhoneAgent.xcarchive" \
    -exportPath "$out/export" -exportOptionsPlist "$plist"

  mv "$out/export/PhoneAgent.ipa" "$out/PhoneAgent-signed.ipa"
  echo "Signed IPA: $out/PhoneAgent-signed.ipa"
else
  xcodebuild -project PhoneAgent.xcodeproj -scheme PhoneAgent \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO build

  app="$derived/Build/Products/Release-iphoneos/PhoneAgent.app"
  [[ -d "$app" ]] || { echo "Expected device app bundle not found: $app" >&2; exit 1; }
  rm -rf "$derived/Payload" "$out/PhoneAgent-unsigned.ipa"
  mkdir -p "$derived/Payload"
  ditto "$app" "$derived/Payload/PhoneAgent.app"
  (cd "$derived" && zip -q -r "$out/PhoneAgent-unsigned.ipa" Payload)
  echo "Unsigned IPA: $out/PhoneAgent-unsigned.ipa"
fi
