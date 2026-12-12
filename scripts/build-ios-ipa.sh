#!/usr/bin/env bash
# Builds an unsigned (ad-hoc signed) Sosy IPA for sideloading.
# Usage: scripts/build-ios-ipa.sh 1.9.6
set -euo pipefail
V="${1:?usage: $0 <version>}"
cd "$(dirname "$0")/.."
export JAVA_HOME="$(/usr/libexec/java_home -v 21)"

case "${SOSY_BUILD_PROFILE:-optimized}" in
  fast) configuration=Debug ;;
  optimized) configuration=Release ;;
  *) echo "SOSY_BUILD_PROFILE must be fast or optimized" >&2; exit 2 ;;
esac

# Link once before Xcode with enough heap for Kotlin/Native. The Xcode phase
# then embeds the framework and copies resources for the same configuration.
./gradlew --build-cache ":sharedUi:link${configuration}FrameworkIosArm64" \
  -Dorg.gradle.jvmargs="-Xmx6g -Dfile.encoding=UTF-8 -Djava.net.preferIPv4Stack=true"
./gradlew --stop >/dev/null

xcodebuild -project iosApp/iosApp.xcodeproj -scheme iosApp -configuration "$configuration" \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build/dd \
  MARKETING_VERSION="$V" ENABLE_DEBUG_DYLIB=NO \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build

APP=build/dd/Build/Products/${configuration}-iphoneos/Sosy.app
find "$APP" -type d -empty -delete
for f in "$APP"/Frameworks/*.framework; do codesign --force --sign - --timestamp=none "$f"; done
codesign --force --sign - --timestamp=none --generate-entitlement-der \
  --entitlements iosApp/LayaWidgets/LayaWidgets.entitlements "$APP/PlugIns/LayaWidgets.appex"
codesign --force --sign - --timestamp=none --generate-entitlement-der \
  --entitlements iosApp/iosApp/iosApp.entitlements "$APP"

codesign --verify --strict "$APP"

rm -rf build/ipa && mkdir -p build/ipa/Payload && cp -R "$APP" build/ipa/Payload/
(cd build/ipa && zip -qry "../Sosy-$V-ios.ipa" Payload)
echo "Built build/Sosy-$V-ios.ipa"
