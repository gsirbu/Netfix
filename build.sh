#!/bin/sh
# Builds Netfix.app into ./build. The version number comes from the VERSION file.
#   ./build.sh           release build
#   ./build.sh install   build, then copy to /Applications
#   ./build.sh package   build, then zip it as build/Netfix.zip (what the other Mac installs)
#   ./build.sh release   package, then publish it on GitHub as release v<VERSION>;
#                        every installed Netfix then offers "Update to <VERSION>"
set -e
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
VERSION="$(tr -d ' \n' < VERSION)"
# 1.2 -> 10200, so every release has a higher build number than the one before.
BUILD="$(echo "$VERSION" | awk -F. '{ printf "%d", $1 * 10000 + $2 * 100 + $3 }')"

xcodebuild -project Netfix.xcodeproj -scheme Netfix -configuration Release \
  -derivedDataPath build/DerivedData -destination 'platform=macOS,arch=arm64' \
  -skipPackagePluginValidation -quiet build \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD"

rm -rf build/Netfix.app
cp -R build/DerivedData/Build/Products/Release/Netfix.app build/Netfix.app

# Sign with Netfix's own certificate, so every version is the same app to macOS and its
# permission questions (network disk, local network) are asked once, not after each update.
# The certificate lives outside the repository, in a keychain of its own; without it the build
# stays ad-hoc signed and macOS asks again for each new version.
SIGNING="$HOME/Library/Application Support/Netfix Signing"
KEYCHAIN="$SIGNING/netfix-signing.keychain-db"
if [ -f "$KEYCHAIN" ] && [ -f "$SIGNING/password" ] && [ -f "$SIGNING/cert.pem" ]; then
  IDENTITY="$(openssl x509 -in "$SIGNING/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"
  security unlock-keychain -p "$(cat "$SIGNING/password")" "$KEYCHAIN"
  for framework in build/Netfix.app/Contents/Frameworks/*.framework; do
    codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp=none "$framework" 2>/dev/null
  done
  codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp=none build/Netfix.app 2>/dev/null
  codesign --verify --deep --strict build/Netfix.app
  echo "Signed: Netfix Self-Signed"
else
  echo "Not signed with the Netfix certificate (none in $SIGNING): ad-hoc build."
fi
echo "Built: $(pwd)/build/Netfix.app ($VERSION)"

case "$1" in
  install)
    rm -rf /Applications/Netfix.app
    cp -R build/Netfix.app /Applications/Netfix.app
    echo "Installed: /Applications/Netfix.app"
    ;;
  package|release)
    rm -f build/Netfix.zip
    ditto -c -k --keepParent build/Netfix.app build/Netfix.zip
    echo "Packaged: $(pwd)/build/Netfix.zip"
    if [ "$1" = "release" ]; then
      gh release create "v$VERSION" build/Netfix.zip --title "Netfix $VERSION" --notes "${2:-Netfix $VERSION}"
      echo "Released: v$VERSION"
    fi
    ;;
esac
