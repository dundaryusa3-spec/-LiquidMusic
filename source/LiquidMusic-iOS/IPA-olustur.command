#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/kumone"
cp ../Package.iphone.swift Package.swift
xcodebuild -version
xcodebuild -workspace ios/KumoneIOS.xcworkspace -scheme KumoneIOS -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$RUNNER_TEMP/ios-dd" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO MARKETING_VERSION=0.3.38 CURRENT_PROJECT_VERSION=16 build
mkdir -p "$RUNNER_TEMP/kumone-payload/Payload"
ditto "$RUNNER_TEMP/ios-dd/Build/Products/Release-iphoneos/KumoneIOS.app" "$RUNNER_TEMP/kumone-payload/Payload/KumoneIOS.app"
out="$(pwd)/../LiquidMusic.ipa"
(cd "$RUNNER_TEMP/kumone-payload" && zip -qry "$out" Payload)
