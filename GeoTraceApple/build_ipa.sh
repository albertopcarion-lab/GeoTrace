#!/usr/bin/env bash
set -euo pipefail

# Builds an unsigned GeoTrace.ipa ready for LiveContainer on iOS.
# Run on macOS with Xcode & xcodegen installed:
#   brew install xcodegen
#   ./build_ipa.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "==> Generating GeoTrace.xcodeproj with XcodeGen..."
xcodegen generate

rm -rf build Payload GeoTrace.ipa

echo "==> Compiling unsigned Release arm64 GeoTrace.app..."
xcodebuild \
  -project GeoTrace.xcodeproj \
  -scheme GeoTrace \
  -configuration Release \
  -sdk iphoneos \
  -arch arm64 \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP_PATH="build/DerivedData/Build/Products/Release-iphoneos/GeoTrace.app"
if [ ! -d "$APP_PATH" ]; then
  echo "Error: GeoTrace.app not found at $APP_PATH"
  exit 1
fi

echo "==> Packaging Payload/GeoTrace.app -> GeoTrace.ipa..."
mkdir -p Payload
cp -R "$APP_PATH" Payload/
zip -qry GeoTrace.ipa Payload
rm -rf Payload

echo "==> Done! Output: $SCRIPT_DIR/GeoTrace.ipa"
echo "    AirDrop GeoTrace.ipa to your iPhone and open it in LiveContainer."
