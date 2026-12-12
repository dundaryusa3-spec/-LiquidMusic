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

# This artifact is unsigned. Only enable CarPlay for a build provisioned for
# that capability through the signed archive path.
xcodebuild -version
xcodebuild -workspace ios/KumoneIOS.xcworkspace -scheme KumoneIOS \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$work/derived" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    KUMONE_INFOPLIST_FILE=Config/Info.plist KUMONE_ENTITLEMENTS_FILE=Config/KumoneIOS.entitlements \
    MARKETING_VERSION="${SOSYMIX_VERSION:-0.3.38}" CURRENT_PROJECT_VERSION="${SOSYMIX_BUILD_NUMBER:-16}" build
mkdir -p "$work/Payload"
ditto "$work/derived/Build/Products/Release-iphoneos/KumoneIOS.app" "$work/Payload/KumoneIOS.app"
(cd "$work" && zip -qry LiquidMusic.ipa Payload)
unzip -tq "$work/LiquidMusic.ipa"
mv "$work/LiquidMusic.ipa" ../LiquidMusic.ipa
