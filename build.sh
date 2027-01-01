#!/bin/sh
# Builds Pomodoro.app from Pomodoro.swift and installs it to ~/Applications.
set -e
cd "$(dirname "$0")"
APP=build/Pomodoro.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Pomodoro.swift Assistant.swift -o "$APP/Contents/MacOS/Pomodoro"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Pomodoro</string>
  <key>CFBundleDisplayName</key><string>Pomodoro</string>
  <key>CFBundleIdentifier</key><string>local.pomodoro.app</string>
  <key>CFBundleExecutable</key><string>Pomodoro</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Pomodoro checks the active browser tab during focus sessions so it can clear sites you've chosen to block.</string>
</dict></plist>
EOF

# App icon: the Lucide sprout in one solid green on a warm tile (skipped quietly if anything fails)
if [ ! -f build/AppIcon.icns ]; then
  (
    swift -e '
import AppKit
let img = NSImage(size: NSSize(width: 1024, height: 1024))
img.lockFocus()
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(red: 0.965, green: 0.945, blue: 0.91, alpha: 1), ending: NSColor(red: 0.925, green: 0.895, blue: 0.845, alpha: 1))!.draw(in: tile, angle: -90)
let sprout = NSImage(contentsOfFile: "icons/sprout.svg")!
let glyph = NSImage(size: NSSize(width: 560, height: 560))
glyph.lockFocus()
sprout.draw(in: NSRect(x: 0, y: 0, width: 560, height: 560))
NSColor(red: 0.24, green: 0.48, blue: 0.31, alpha: 1).set()
NSRect(x: 0, y: 0, width: 560, height: 560).fill(using: .sourceAtop)
glyph.unlockFocus()
glyph.draw(in: NSRect(x: 232, y: 224, width: 560, height: 560))
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/icon.png"))
' &&
    mkdir -p build/AppIcon.iconset &&
    for s in 16 32 128 256 512; do
      sips -z $s $s build/icon.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
      sips -z $((s*2)) $((s*2)) build/icon.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
    done &&
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
  ) || echo "(icon generation skipped)"
fi
[ -f build/AppIcon.icns ] && cp build/AppIcon.icns "$APP/Contents/Resources/"

# Interface icons (Lucide, ISC license)
mkdir -p "$APP/Contents/Resources/Icons"
cp icons/*.svg icons/LICENSE "$APP/Contents/Resources/Icons/"

# Interface font: Familjen Grotesk (SIL Open Font License)
mkdir -p "$APP/Contents/Resources/Fonts"
cp fonts/FamiljenGrotesk.ttf fonts/OFL.txt "$APP/Contents/Resources/Fonts/"

codesign --force --sign - "$APP"

mkdir -p ~/Applications
pkill -x Pomodoro 2>/dev/null || true
rm -rf ~/Applications/Pomodoro.app
cp -R "$APP" ~/Applications/
echo "Installed ~/Applications/Pomodoro.app"
