#!/usr/bin/env bash
# Build dist/Moss.app: the GUI (Contents/MacOS/Moss), the CLI helper
# (Contents/Helpers/moss), fonts, icon, and Sparkle, signed inside out.
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${MOSS_CONFIGURATION:-release}"
identity="${MOSS_CODESIGN_IDENTITY:--}"
version="${MOSS_VERSION:-0.1.0}"
build="${MOSS_BUILD:-0}"
distribution="${MOSS_DISTRIBUTION:-0}"
app="dist/Moss.app"
icon="Resources/AppIcon/Moss.icns"
sparkle=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"

if [[ "$distribution" == 1 ]]; then
  [[ "$identity" == 'Developer ID Application:'* ]] || { echo 'Developer ID Application identity required.' >&2; exit 1; }
  [[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo 'A positive release build number is required.' >&2; exit 1; }
fi
[[ -f "$icon" ]] || { echo "Missing $icon; run: swift script/make_icon.swift" >&2; exit 1; }

swift package resolve --force-resolved-versions
mkdir -p dist
# MossApp is the GUI product; moss is the CLI. macOS volumes are
# case-insensitive, so the two binaries never share a directory.
products=(MossApp moss)
if [[ "${MOSS_UNIVERSAL:-0}" == 1 ]]; then
  for arch in arm64 x86_64; do
    for product in "${products[@]}"; do
      swift build -c "$configuration" --arch "$arch" --product "$product" --force-resolved-versions
    done
    bin_dir="$(swift build -c "$configuration" --arch "$arch" --show-bin-path)"
    cp "$bin_dir/MossApp" "dist/Moss-gui-$arch"
    cp "$bin_dir/moss" "dist/moss-cli-$arch"
  done
  lipo -create dist/Moss-gui-arm64 dist/Moss-gui-x86_64 -output dist/Moss-gui
  lipo -create dist/moss-cli-arm64 dist/moss-cli-x86_64 -output dist/moss-cli
  rm -f dist/Moss-gui-arm64 dist/Moss-gui-x86_64 dist/moss-cli-arm64 dist/moss-cli-x86_64
else
  for product in "${products[@]}"; do
    swift build -c "$configuration" --product "$product" --force-resolved-versions
  done
  bin_dir="$(swift build -c "$configuration" --show-bin-path)"
  cp "$bin_dir/MossApp" dist/Moss-gui
  cp "$bin_dir/moss" dist/moss-cli
fi

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources/Fonts" "$app/Contents/Frameworks"
cp dist/Moss-gui "$app/Contents/MacOS/Moss"
cp dist/moss-cli "$app/Contents/Helpers/moss"
cp Resources/Fonts/*.ttf Resources/Fonts/OFL.txt "$app/Contents/Resources/Fonts/"
cp "$icon" "$app/Contents/Resources/Moss.icns"
ditto "$sparkle" "$app/Contents/Frameworks/Sparkle.framework"
python3 - "$app" "$version" "$build" "$distribution" <<'PY'
import pathlib, plistlib, re, sys
app, version, build, distribution = sys.argv[1:]
if not re.fullmatch(r'\d+\.\d+\.\d+', version) or not build.isdecimal():
    raise SystemExit('Expected a numeric three-part version and numeric build.')
public_key = pathlib.Path('Config/sparkle-public-key.txt').read_text().strip()
markdown = ['md', 'markdown', 'mdown', 'mkd', 'mkdn']
plist = {
    'CFBundleExecutable': 'Moss', 'CFBundleIdentifier': 'com.erikjohansson.Moss',
    'CFBundleName': 'Moss', 'CFBundleDisplayName': 'Moss', 'CFBundlePackageType': 'APPL',
    'CFBundleShortVersionString': version, 'CFBundleVersion': build,
    'CFBundleIconFile': 'Moss', 'CFBundleInfoDictionaryVersion': '6.0',
    'CFBundleDevelopmentRegion': 'en',
    'LSMinimumSystemVersion': '14.0', 'LSUIElement': False,
    'LSApplicationCategoryType': 'public.app-category.productivity',
    'NSHighResolutionCapable': True, 'NSPrincipalClass': 'NSApplication',
    'NSHumanReadableCopyright': 'Moss grows around the stone. It never changes the stone.',
    'CFBundleDocumentTypes': [{
        'CFBundleTypeName': 'Markdown document', 'CFBundleTypeRole': 'Viewer',
        'LSHandlerRank': 'Alternate', 'LSItemContentTypes': ['net.daringfireball.markdown'],
        'CFBundleTypeExtensions': markdown,
    }],
    'UTImportedTypeDeclarations': [{
        'UTTypeIdentifier': 'net.daringfireball.markdown', 'UTTypeDescription': 'Markdown document',
        'UTTypeConformsTo': ['public.plain-text'],
        'UTTypeTagSpecification': {'public.filename-extension': markdown,
                                   'public.mime-type': 'text/markdown'},
    }],
    'NSCalendarsFullAccessUsageDescription': "Moss reads today's meetings from your calendar. It never writes to it.",
    'NSCalendarsUsageDescription': "Moss reads today's meetings from your calendar. It never writes to it.",
    'MossUpdatesEnabled': distribution == '1',
    'SUFeedURL': 'https://github.com/ejohane/moss/releases/latest/download/appcast.xml',
    'SUPublicEDKey': public_key, 'SUEnableAutomaticChecks': True,
    'SUScheduledCheckInterval': 3600, 'SUAutomaticallyUpdate': False,
    'SUAllowsAutomaticUpdates': False, 'SUEnableSystemProfiling': False,
}
with open(f'{app}/Contents/Info.plist', 'wb') as output:
    plistlib.dump(plist, output)
PY
printf 'APPL????' > "$app/Contents/PkgInfo"

xattr -cr "$app"
# Sign nested executables and bundles inside out; do not use --deep to sign.
sign_args=(--force --sign "$identity")
if [[ "$identity" != '-' ]]; then
  sign_args+=(--options runtime --timestamp)
fi
framework="$app/Contents/Frameworks/Sparkle.framework"
codesign "${sign_args[@]}" --identifier com.erikjohansson.Moss.cli "$app/Contents/Helpers/moss"
for nested in "$framework"/Versions/B/XPCServices/*.xpc \
  "$framework/Versions/B/Updater.app" "$framework/Versions/B/Autoupdate"; do
  codesign "${sign_args[@]}" "$nested"
done
codesign "${sign_args[@]}" "$framework"
codesign "${sign_args[@]}" --entitlements Config/Moss.entitlements "$app"
codesign --verify --deep --strict "$app"
echo "Built $app ($version, build $build)"
