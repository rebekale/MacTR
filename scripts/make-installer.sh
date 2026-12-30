#!/bin/bash
# Builds dist/MacTR-<version>.pkg, which installs MacTR.app into /Applications.
# Needs libusb from Homebrew plus "Developer ID Application" and "Developer ID Installer"
# certificates. The package is signed but not notarized.
set -euo pipefail
cd "$(dirname "$0")/.."

# Own build folder: a login item may be running .build/release/MacTR.
build=(swift build -c release --scratch-path .build/installer)
"${build[@]}"
bin=$("${build[@]}" --show-bin-path)
usb=/opt/homebrew/opt/libusb

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app=$work/root/MacTR.app
fw=$app/Contents/Frameworks
exe=$app/Contents/MacOS/MacTR
plist=$app/Contents/Info.plist
mkdir -p "$fw" "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/MacTR" "$exe"
cp Sources/MacTR/Resources/Info.plist "$plist"
ditto "$bin/Sparkle.framework" "$fw/Sparkle.framework"
cp "$usb/lib/libusb-1.0.0.dylib" "$fw/"
cp LICENSE "$app/Contents/Resources/LICENSE"
cp "$usb/COPYING" "$app/Contents/Resources/LICENSE-libusb"
cp .build/installer/artifacts/sparkle/Sparkle/LICENSE "$app/Contents/Resources/LICENSE-Sparkle"

# The feed belongs to the original project: an update would replace this version with theirs.
/usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$plist"

chmod u+w "$fw/libusb-1.0.0.dylib"
install_name_tool -id @rpath/libusb-1.0.0.dylib "$fw/libusb-1.0.0.dylib"
install_name_tool -change "$usb/lib/libusb-1.0.0.dylib" @rpath/libusb-1.0.0.dylib \
    -add_rpath @executable_path/../Frameworks "$exe"
if otool -L "$exe" "$fw/libusb-1.0.0.dylib" | grep "^[[:space:]]*/opt/"; then
    echo "MacTR still needs the Homebrew files above" >&2
    exit 1
fi

# Inside out: each signature covers the ones within it.
sign=(codesign --force --options runtime --timestamp --sign "Developer ID Application")
sparkle=$fw/Sparkle.framework/Versions/B
"${sign[@]}" "$sparkle/XPCServices/Installer.xpc"
"${sign[@]}" --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
"${sign[@]}" "$sparkle/Autoupdate" "$sparkle/Updater.app"
"${sign[@]}" "$fw/Sparkle.framework" "$fw/libusb-1.0.0.dylib"
"${sign[@]}" --entitlements scripts/MacTR.entitlements "$app"
codesign --verify --deep --strict "$app"

# Without this the installer may put the app over another copy it finds on the disk.
pkgbuild --analyze --root "$work/root" "$work/parts.plist"
plutil -replace 0.BundleIsRelocatable -bool false "$work/parts.plist"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$plist")
pkgbuild --root "$work/root" --component-plist "$work/parts.plist" --install-location /Applications \
    --identifier com.beret21.MacTR.pkg --version "$version" "$work/MacTR.pkg"

cat > "$work/needs.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>os</key><array><string>26.0</string></array>
<key>arch</key><array><string>arm64</string></array>
</dict></plist>
PLIST
mkdir -p dist
productbuild --product "$work/needs.plist" --package "$work/MacTR.pkg" \
    --sign "Developer ID Installer" --timestamp "dist/MacTR-$version.pkg"
