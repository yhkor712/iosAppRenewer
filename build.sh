#!/bin/bash
# 编译「续签助手.app」。执行 ./build.sh install 会装到 ~/Applications
set -euo pipefail
cd "$(dirname "$0")"
# 不在源码文件夹里编译：系统会给「文稿」里的文件加扩展属性，签名会失败
OUT="$HOME/Library/Caches/AppRenew/build"
APP="$OUT/续签助手.app"
rm -rf "$OUT" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OUT/icon.iconset"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 Sources/*.swift -o "$APP/Contents/MacOS/AppRenew"

swift icon.swift "$OUT/icon.png"
for s in 16 32 128 256 512; do
    sips -z $s $s "$OUT/icon.png" --out "$OUT/icon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$OUT/icon.png" --out "$OUT/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$OUT/icon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>yhkor.apprenew</string>
    <key>CFBundleName</key><string>续签助手</string>
    <key>CFBundleExecutable</key><string>AppRenew</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSDocumentsFolderUsageDescription</key><string>续签时需要读取你放在「文稿」里的 Xcode 项目。</string>
    <key>NSDesktopFolderUsageDescription</key><string>续签时需要读取你放在桌面的 Xcode 项目。</string>
</dict></plist>
PLIST

# 用开发证书签名：重新编译后，系统仍认得是同一个 app，不会重复询问文件夹权限
ID=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${ID:--}" "$APP"
echo "完成：$APP"

if [ "${1:-}" = install ]; then
    mkdir -p ~/Applications
    rm -rf ~/Applications/续签助手.app
    cp -R "$APP" ~/Applications/
    echo "已安装到 ~/Applications"
fi
