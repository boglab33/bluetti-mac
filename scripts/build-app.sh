#!/usr/bin/env bash
# Build "Bluetti Monitor.app" and a zip of it in build/.
#
#   scripts/build-app.sh                  ad-hoc signed, for this Mac
#   UNIVERSAL=1 scripts/build-app.sh      Apple silicon + Intel (needs Xcode)
#   SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=name scripts/build-app.sh
#                                         signed and notarized, for sharing
#
# Needs macOS 14+ and Xcode or the Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

APP="build/Bluetti Monitor.app"
ARCHS=()
[[ "${UNIVERSAL:-}" == 1 ]] && ARCHS=(--arch arm64 --arch x86_64)

swift build -c release --product BluettiMonitor ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c release --product BluettiMonitor ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/BluettiMonitor"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BluettiMonitor"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# App icon from the 1024 px PNG.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z $size $size Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Translations: every .strings file of a language (Localizable.strings, plus
# feature tables such as Outages.strings) goes into one Localizable.strings;
# InfoPlist.strings is copied as it is.
for dir in Resources/Localization/*.lproj; do
    out="$APP/Contents/Resources/$(basename "$dir")"
    mkdir -p "$out"
    : > "$out/Localizable.strings"
    for f in "$dir"/*.strings; do
        [[ "$(basename "$f")" == InfoPlist.strings ]] && cp "$f" "$out/" && continue
        cat "$f" >> "$out/Localizable.strings"
        echo >> "$out/Localizable.strings"
    done
    plutil -lint -s "$out/Localizable.strings"
done

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
else
    codesign --force --sign - "$APP" # ad-hoc: runs on this Mac
fi

ZIP="build/BluettiMonitor-$(defaults read "$PWD/$APP/Contents/Info" CFBundleShortVersionString).zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

if [[ -n "${SIGN_IDENTITY:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
fi

echo "Built $APP"
echo "      $ZIP"
