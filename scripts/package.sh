#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

export MACOSX_DEPLOYMENT_TARGET=13.0
architectures="${1:-$(uname -m)}"
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/.package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/MinuteBar.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

case "$architectures" in
    arm64|x86_64) requested=("$architectures") ;;
    universal) requested=(arm64 x86_64) ;;
    *) echo "Usage: $0 [arm64|x86_64|universal]" >&2; exit 2 ;;
esac
binaries=()
for arch in "${requested[@]}"; do
    case "$arch" in
        arm64) target=aarch64-apple-darwin ;;
        x86_64) target=x86_64-apple-darwin ;;
    esac
    CARGO_TARGET_DIR="$PWD/target" cargo build --locked --release --target "$target"
    binaries+=("target/$target/release/minutebar")
done

bin="$app/Contents/MacOS/minutebar"
if [[ "${#binaries[@]}" == 1 ]]; then
    cp "${binaries[0]}" "$bin"
else
    xcrun lipo -create "${binaries[@]}" -output "$bin"
fi
chmod 755 "$bin"
cp macos/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
version=$(sed -n 's/^version = "\([^"]*\)"/\1/p' Cargo.toml)
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$app/Contents/Info.plist"

swift macos/icon.swift "$stage/icon.png"
sips -z 512 512 "$stage/icon.png" --out "$stage/icon-512.png" >/dev/null
sips -s format icns "$stage/icon-512.png" --out "$app/Contents/Resources/MinuteBar.icns" >/dev/null

if [[ -n "${MINUTEBAR_SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$MINUTEBAR_SIGN_IDENTITY" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"

if [[ -n "${MINUTEBAR_NOTARY_PROFILE:-}" ]]; then
    ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$stage/notarize.zip"
    xcrun notarytool submit "$stage/notarize.zip" --keychain-profile "$MINUTEBAR_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    codesign --verify --strict "$app"
fi

zip="MinuteBar-$version-macos-$architectures.zip"
ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$stage/$zip"
if [[ -e dist/MinuteBar.app ]]; then
    mv dist/MinuteBar.app "$stage/previous.app"
fi
mv "$app" dist/MinuteBar.app
mv -f "$stage/$zip" "dist/$zip"
(cd dist && shasum -a 256 "$zip" > "$zip.sha256")
echo "dist/MinuteBar.app"
echo "dist/$zip"
