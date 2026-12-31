#!/bin/bash
# Builds Bombilla.app into build/ (git-ignored), without opening Xcode.
#
#   scripts/build-app.sh            release build
#   scripts/build-app.sh debug      debug build
set -euo pipefail
cd "$(dirname "$0")/.."

config="${1:-release}"
jobs="${BOMBILLA_JOBS:-4}"
for product in BombillaApp bombilla; do
    nice -n 10 scripts/swift.sh build -c "$config" -j "$jobs" --product "$product"
done
bin="$(scripts/swift.sh build -c "$config" --show-bin-path)"

app="build/Bombilla.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$bin/BombillaApp" "$app/Contents/MacOS/Bombilla"
# The command-line tool. Not beside the app's own binary: on a
# case-insensitive disk the two names are the same file.
cp "$bin/bombilla" "$app/Contents/Helpers/bombilla"
cp -R Effects Looks "$app/Contents/Resources/"
cp docs/agent-guide.md NOTICE LICENSE Assets/AppIcon.icns "$app/Contents/Resources/"

version="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/EditorKit/Editor.swift)"
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Bombilla</string>
    <key>CFBundleDisplayName</key><string>Bombilla</string>
    <key>CFBundleIdentifier</key><string>app.bombilla.editor</string>
    <key>CFBundleExecutable</key><string>Bombilla</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleVersion</key><string>${version}</string>
    <key>CFBundleShortVersionString</key><string>${version}</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>Records voice-over onto the timeline.</string>
    <key>UTExportedTypeDeclarations</key>
    <array><dict>
        <key>UTTypeIdentifier</key><string>app.bombilla.project</string>
        <key>UTTypeDescription</key><string>Bombilla project</string>
        <key>UTTypeConformsTo</key><array><string>com.apple.package</string></array>
        <key>UTTypeTagSpecification</key>
        <dict><key>public.filename-extension</key><array><string>bombilla</string></array></dict>
    </dict></array>
    <key>CFBundleDocumentTypes</key>
    <array><dict>
        <key>CFBundleTypeName</key><string>Bombilla project</string>
        <key>CFBundleTypeRole</key><string>Editor</string>
        <key>LSHandlerRank</key><string>Owner</string>
        <key>LSTypeIsPackage</key><true/>
        <key>LSItemContentTypes</key><array><string>app.bombilla.project</string></array>
    </dict></array>
</dict>
</plist>
EOF

# The hardened runtime needs the audio-input entitlement for voice-over.
entitlements="$(mktemp -t bombilla-entitlements)"
trap 'rm -f "$entitlements"' EXIT
cat > "$entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>
PLIST
# macOS knows a program by its signature. A stable one keeps privacy grants
# (folders, the microphone) and the Keychain items with the sign-ins across
# rebuilds; an ad-hoc signature is a new app each time. Used, in this order:
# BOMBILLA_SIGN_IDENTITY, a local certificate named "Bombilla Local Signing"
# (Keychain Access > Certificate Assistant > Create a Certificate, type Code
# Signing), and the certificate Xcode makes for an Apple account.
identity=-
for wanted in "${BOMBILLA_SIGN_IDENTITY:-}" "Bombilla Local Signing" "Apple Development: "; do
    [[ -n "$wanted" ]] || continue
    # By its hash, so two certificates with one name are not ambiguous.
    found="$(security find-identity -p codesigning 2>/dev/null | grep -v CSSMERR | grep -F "\"$wanted" | head -1 | awk '{print $2}' || true)"
    if [[ -n "$found" ]]; then identity="$found"; echo "signing with a certificate from your keychain"; break; fi
done
if [[ "$identity" == - ]]; then echo "signing ad hoc (no certificate): after each rebuild macOS asks for permissions again, and about the sign-ins in the Keychain"; fi
sign() { codesign --force --sign "$identity" --options runtime --entitlements "$entitlements" "$@"; }
sign --identifier app.bombilla.cli "$app/Contents/Helpers/bombilla"
sign "$app"
echo "built: $app"
