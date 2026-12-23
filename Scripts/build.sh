#!/bin/zsh
# Builds the app into build/. Nothing is installed anywhere.
#   Scripts/build.sh                    for this Mac's processor, signed for this Mac only
#   UNIVERSAL=1 Scripts/build.sh        for Apple silicon and Intel
#   SIGN_ID="Developer ID Application: …" Scripts/build.sh    signed for other Macs too
# The name lives here and nowhere else in what users see.
set -euo pipefail
cd "${0:A:h}/.."
NAME="${APP_NAME:-OpenMagic}"
ID="${APP_ID:-org.openmagic.app}"
VERSION="${VERSION:-0.1.1}"

args=(-c release --product OpenMagic)
# No folder names of the computer it was built on inside the program.
args+=(-Xswiftc -file-prefix-map -Xswiftc "$PWD=.")
[[ -n "${UNIVERSAL:-}" ]] && args+=(--arch arm64 --arch x86_64)
[[ -n "${DEVHOOKS:-}" ]] && args+=(--scratch-path .build/dev -Xswiftc -DDEVHOOKS)
log="$(swift build "${args[@]}" 2>&1)" || { print -r -- "$log" | grep -E "error" || print -r -- "$log"; exit 1; }
BIN="$(swift build "${args[@]}" --show-bin-path)/OpenMagic"

OUT="${OUT:-build}"
APP="$OUT/$NAME.app"
mkdir -p build "$OUT"
[[ -e "$APP" ]] && rm -r "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
strip -x "$APP/Contents/MacOS/$NAME"
cp LICENSE "$APP/Contents/Resources/" 2>/dev/null || true
swiftc Sources/OpenMagic/Star.swift Scripts/icon/main.swift -o .build/draw-icon
.build/draw-icon build/icon.iconset
iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>${BUILD:-1}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>To take the files you have selected in Finder when you press the shortcut.</string>
  <key>NSLocalNetworkUsageDescription</key><string>To reach an AI model running on another computer in your network, if you set one up.</string>
  <key>NSDesktopFolderUsageDescription</key><string>To work on the files you pick there.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>To work on the files you pick there.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>To work on the files you pick there.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>To work on the files you pick there.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>To work on the files you pick there.</string>
  <!-- Own model servers are often plain http; the settings warn when a key would travel unencrypted. -->
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
  <key>NSServices</key><array><dict>
    <key>NSMenuItem</key><dict><key>default</key><string>$NAME</string></dict>
    <key>NSMessage</key><string>openPanel</string>
    <key>NSPortName</key><string>$NAME</string>
    <key>NSSendFileTypes</key><array><string>public.item</string></array>
    <key>NSRequiredContext</key><dict/>
  </dict></array>
</dict></plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"

# What macOS itself shows in its permission questions, and which languages the app speaks.
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/uk.lproj"
print '/* the English texts are in Info.plist */' > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
cat > "$APP/Contents/Resources/uk.lproj/InfoPlist.strings" <<'STRINGS'
"NSAppleEventsUsageDescription" = "Щоб узяти файли, вибрані у Finder, коли ви натискаєте клавіатурне скорочення.";
"NSLocalNetworkUsageDescription" = "Щоб зв’язатися з моделлю ШІ на іншому комп’ютері вашої мережі, якщо ви її налаштуєте.";
"NSDesktopFolderUsageDescription" = "Щоб працювати з файлами, які ви там виберете.";
"NSDocumentsFolderUsageDescription" = "Щоб працювати з файлами, які ви там виберете.";
"NSDownloadsFolderUsageDescription" = "Щоб працювати з файлами, які ви там виберете.";
"NSRemovableVolumesUsageDescription" = "Щоб працювати з файлами, які ви там виберете.";
"NSNetworkVolumesUsageDescription" = "Щоб працювати з файлами, які ви там виберете.";
STRINGS
plutil -lint -s "$APP/Contents/Resources/uk.lproj/InfoPlist.strings"

if [[ -n "${SIGN_ID:-}" ]]; then
  codesign --force --options runtime --timestamp --entitlements Scripts/entitlements.plist --sign "$SIGN_ID" "$APP"
else
  codesign --force --sign - "$APP"
fi
codesign --verify --strict "$APP"
print "$APP  $(du -sh "$APP" | cut -f1)"
