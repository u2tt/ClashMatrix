#!/bin/bash
# Builds a universal Release .app and packages it as DMG + zip in dist/.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="ClashMatrix"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Sources/ClashMatrix/Info.plist)
BUILD_DIR=".build"
APP="$BUILD_DIR/Build/Products/Release/$APP_NAME.app"
DIST="dist"

if [ ! -f "$APP_NAME.xcodeproj/project.pbxproj" ]; then
  xcodegen generate
fi

xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" \
  -configuration Release -derivedDataPath "./$BUILD_DIR" \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build

codesign --verify --deep --strict "$APP"

rm -rf "$DIST/staging"
mkdir -p "$DIST/staging"
cp -R "$APP" "$DIST/staging/"
ln -s /Applications "$DIST/staging/Applications"

if diskutil image create from --help >/dev/null 2>&1; then
  diskutil image create from --format UDZO --volumeName "$APP_NAME" \
    "$DIST/staging" "$DIST/$APP_NAME-$VERSION.dmg" >/dev/null
else
  hdiutil create -volname "$APP_NAME" -srcfolder "$DIST/staging" \
    -ov -format UDZO "$DIST/$APP_NAME-$VERSION.dmg" >/dev/null
fi
rm -rf "$DIST/staging"
ditto -c -k --keepParent "$APP" "$DIST/$APP_NAME-$VERSION-macOS-universal.zip"

shasum -a 256 "$DIST/$APP_NAME-$VERSION.dmg" "$DIST/$APP_NAME-$VERSION-macOS-universal.zip" \
  > "$DIST/SHA256SUMS.txt"

echo "Built:"
ls -lh "$DIST"/*.dmg "$DIST"/*.zip
