#!/bin/bash
# 编译 → 打包 .app（含图标 / ad-hoc 签名）→ 打成 dmg
set -euo pipefail
cd "$(dirname "$0")"

VERSION="1.4.0"
APP="dist/EyeGuard.app"
DMG="dist/EyeGuard-${VERSION}.dmg"

echo "==> 清理"
rm -rf dist build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build

echo "==> 编译 Swift"
swiftc -O -o "$APP/Contents/MacOS/EyeGuard" EyeGuard.swift -framework AppKit

echo "==> 生成图标"
swift make-icon.swift build/AppIcon.iconset >/dev/null
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

echo "==> 写入 Info.plist"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>EyeGuard</string>
  <key>CFBundleDisplayName</key><string>EyeGuard</string>
  <key>CFBundleIdentifier</key><string>com.rexhuang.eyeguard</string>
  <key>CFBundleExecutable</key><string>EyeGuard</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict>
</plist>
PLIST

echo "==> 签名（ad-hoc）"
codesign --force --deep -s - "$APP" >/dev/null 2>&1 || echo "   (签名跳过)"

echo "==> 制作 dmg"
rm -rf build/dmg
mkdir -p build/dmg
cp -R "$APP" build/dmg/
ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname "EyeGuard ${VERSION}" \
  -srcfolder build/dmg -ov -format UDZO \
  -fs HFS+ "$DMG"

echo "==> 完成"
echo "  app : $(pwd)/$APP"
echo "  dmg : $(pwd)/$DMG  ($(du -h "$DMG" | cut -f1))"
