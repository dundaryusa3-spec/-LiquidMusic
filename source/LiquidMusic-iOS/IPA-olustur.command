#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/kumone"

work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/sosymix-ipa.XXXXXXXX")"
cp Package.swift "$work/Package.swift"
cleanup() {
    cp "$work/Package.swift" Package.swift
    rm -rf "$work"
}
trap cleanup EXIT
cp ../Package.iphone.swift Package.swift

BUILD_SETTINGS=()
if [ -n "${SOSYMIX_BUNDLE_ID:-}" ]; then
    if [[ ! "$SOSYMIX_BUNDLE_ID" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
        echo "error: supply the registered iOS bundle identifier" >&2
        exit 2
    fi
    BUILD_SETTINGS+=(PRODUCT_BUNDLE_IDENTIFIER="$SOSYMIX_BUNDLE_ID")
fi

# This artifact is unsigned. Only enable CarPlay for a build provisioned for
# that capability through the signed archive path.
xcodebuild -version
xcodebuild -workspace ios/KumoneIOS.xcworkspace -scheme KumoneIOS \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$work/derived" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    KUMONE_INFOPLIST_FILE=Config/Info.plist KUMONE_ENTITLEMENTS_FILE=Config/KumoneIOS.entitlements \
    MARKETING_VERSION="${SOSYMIX_VERSION:-0.3.38}" CURRENT_PROJECT_VERSION="${SOSYMIX_BUILD_NUMBER:-16}" \
    "${BUILD_SETTINGS[@]}" build
app="$work/derived/Build/Products/Release-iphoneos/KumoneIOS.app"
if [ -n "${SOSYMIX_BUNDLE_ID:-}" ]; then
    actual_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
    if [ "$actual_id" != "$SOSYMIX_BUNDLE_ID" ]; then
        echo "error: built bundle identifier does not match the requested App ID" >&2
        exit 2
    fi
fi
mkdir -p "$work/Payload"
ditto "$app" "$work/Payload/KumoneIOS.app"
(cd "$work" && zip -qry LiquidMusic.ipa Payload)
unzip -tq "$work/LiquidMusic.ipa"
mv "$work/LiquidMusic.ipa" ../LiquidMusic.ipa
