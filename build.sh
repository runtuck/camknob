#!/bin/zsh
# Builds Camknob.app. Needs the Xcode Command Line Tools.
#
#   ./build.sh            build for this Mac: build/Camknob.app
#   ./build.sh install    build for this Mac and install to ~/Applications
#   ./build.sh release    universal build (Apple silicon + Intel), no install:
#                         dist/Camknob-<version>.zip, its .sha256 and .sig
#   ./build.sh test       run the unit tests
#   ./build.sh check [--roundtrip]
#                         headless hardware check: list connected UVC cameras and their controls
#                         (--roundtrip nudges brightness one step and back, skipped while the camera is in use)
#   ./build.sh snapshot   render the real views with demo data to docs/snapshots (offscreen)
#
# Signed with the self-signed "runtuck Camknob" certificate when it is on this Mac (tools/make_codesign_identity.sh),
# else ad-hoc. Not notarized.
set -euo pipefail
cd "$(dirname "$0")"

VERSION=1.0.0
BUILD=1
MIN_MACOS=14.0
MODE=${1:-build}
CORE=(Source/UVC.swift Source/Control.swift Source/Store.swift Source/ReleaseCheck.swift)
SOURCES=($CORE Source/USB.swift Source/Cameras.swift Source/Preview.swift Source/Panel.swift Source/Updater.swift
         Source/Windows.swift Source/Hotkey.swift Source/Settings.swift Source/main.swift)
FRAMEWORKS=(-framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement -framework CryptoKit
            -framework IOKit -framework AVFoundation -framework CoreMediaIO)

run_tests() {
    mkdir -p build
    swiftc -swift-version 6 -o build/tests "${CORE[@]}" Tests/Fixtures.swift Tests/main.swift
    ./build/tests
}

compile() { # $1 = arch, $2 = output
    swiftc -swift-version 6 -O -target "$1-apple-macos$MIN_MACOS" -o "$2" "${SOURCES[@]}" "${FRAMEWORKS[@]}"
}

make_app() { # $@ = arches
    local app=build/Camknob.app
    rm -rf "$app" build/AppIcon.iconset
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/AppIcon.iconset

    local bins=()
    for arch in "$@"; do
        compile "$arch" "build/Camknob-$arch"
        bins+=("build/Camknob-$arch")
    done
    lipo -create "${bins[@]}" -output "$app/Contents/MacOS/Camknob"

    # App icon from Source/icon.png (regenerate it with: swift tools/make_icon.swift Source/icon.png)
    for s in 16 32 128 256 512; do
        sips -z $s $s Source/icon.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
        sips -z $((s*2)) $((s*2)) Source/icon.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
    done
    iconutil -c icns build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"

    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Camknob</string>
    <key>CFBundleDisplayName</key><string>Camknob</string>
    <key>CFBundleIdentifier</key><string>io.github.runtuck.camknob</string>
    <key>CFBundleExecutable</key><string>Camknob</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>NSHumanReadableCopyright</key><string>MIT License</string>
    <key>NSCameraUsageDescription</key><string>Camknob shows a live preview so you can see your changes. The controls work without it.</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
    plutil -lint "$app/Contents/Info.plist" >/dev/null

    # Hardened runtime with only the camera entitlement (for the preview). Signed with the stable runtuck identity
    # when it is on this Mac, so macOS keeps the Camera permission across versions.
    local ent=Source/Camknob.entitlements
    local kc="${CAMKNOB_SIGN_KEYCHAIN:-$HOME/.config/runtuck/camknob-codesign/signing.keychain-db}"
    local id="${CAMKNOB_SIGN_IDENTITY:-C6E3B00B495F25BB1F036C706D7EAACA0AFF48AB}"
    if [[ -f "$kc" && -f "$(dirname "$kc")/keychain.pass" ]]; then
        old=(${(f)"$(security list-keychains -d user | tr -d '"' | sed 's/^ *//')"})
        # Whatever happens (error, Ctrl-C), put the search list back and lock the signing keychain again.
        trap 'security list-keychains -d user -s "${old[@]}"; security lock-keychain "$kc" 2>/dev/null' EXIT INT TERM
        security unlock-keychain -p "$(cat "$(dirname "$kc")/keychain.pass")" "$kc"
        security list-keychains -d user -s "${old[@]}" "$kc"
        codesign --force --options runtime --entitlements "$ent" --keychain "$kc" --sign "$id" "$app"
        security list-keychains -d user -s "${old[@]}"
        security lock-keychain "$kc"
        trap - EXIT INT TERM
    else
        echo "note: signing ad-hoc (no runtuck signing identity found)"
        codesign --force --options runtime --entitlements "$ent" --sign - "$app"
    fi
    codesign --verify --strict "$app"
}

case "$MODE" in
    test)
        run_tests
        ;;
    check)
        mkdir -p build
        swiftc -swift-version 6 -o build/uvc-check Source/UVC.swift Source/Control.swift Source/Store.swift Source/USB.swift \
            tools/uvc-check/main.swift -framework IOKit -framework CoreMediaIO
        ./build/uvc-check "${@:2}"
        ;;
    release)
        run_tests
        make_app arm64 x86_64
        mkdir -p dist
        zip="dist/Camknob-$VERSION.zip"
        rm -f "$zip" "$zip.sha256"
        ditto -c -k --keepParent build/Camknob.app "$zip"
        (cd dist && shasum -a 256 "Camknob-$VERSION.zip" > "Camknob-$VERSION.zip.sha256")
        # Sign the hash for the in-app updater (key: $CAMKNOB_SIGNING_KEY or ~/.config/runtuck/camknob-signing.key).
        rm -f "$zip.sig"
        if [ -n "${CAMKNOB_SIGNING_KEY:-}" ] || [ -f ~/.config/runtuck/camknob-signing.key ]; then
            swift tools/sign_release.swift sign "$zip" "$(cut -d' ' -f1 "$zip.sha256")"
        else
            echo "No signing key: built without $zip.sig (the in-app updater will refuse this release)." >&2
        fi
        lipo -archs build/Camknob.app/Contents/MacOS/Camknob
        cat "$zip.sha256"
        ;;
    snapshot)
        # Demo-data renders of the real views for docs and the video. Offscreen; never shipped.
        mkdir -p build
        swiftc -swift-version 6 -D SNAPSHOT -target "$(uname -m)-apple-macos$MIN_MACOS" -o build/camknob-snapshot \
            "${SOURCES[@]}" Source/Snapshot.swift "${FRAMEWORKS[@]}"
        CAMKNOB_SNAPSHOT_DIR="${2:-docs/snapshots}" ./build/camknob-snapshot
        ;;
    build)
        make_app "$(uname -m)"
        echo "Built build/Camknob.app"
        ;;
    install)
        make_app "$(uname -m)"
        mkdir -p ~/Applications
        rm -rf ~/Applications/Camknob.app
        cp -R build/Camknob.app ~/Applications/
        echo "Installed ~/Applications/Camknob.app"
        ;;
    *)
        echo "usage: ./build.sh [build|install|release|test|check [--roundtrip]|snapshot [dir]]" >&2
        exit 2
        ;;
esac
