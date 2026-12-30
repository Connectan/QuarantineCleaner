#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="認証スキップ"
BUNDLE="${APP_NAME}.app"
MIN_MACOS="13.0"

# アイコン生成（初回またはスクリプト更新時）
if [ ! -f Resources/AppIcon.icns ] || [ Scripts/make_icon.swift -nt Resources/AppIcon.icns ]; then
  echo "Generating icon..."
  mkdir -p build
  swift Scripts/make_icon.swift Resources/icon_1024.png
  ICONSET="build/AppIcon.iconset"
  rm -rf "$ICONSET"
  mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    double=$((size * 2))
    sips -z "$size" "$size" Resources/icon_1024.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$double" "$double" Resources/icon_1024.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
fi

mkdir -p build

# Intel / Apple Silicon のユニバーサルバイナリをビルド
for arch in arm64 x86_64; do
  echo "Compiling for ${arch}..."
  swiftc -O -swift-version 5 -parse-as-library \
    -target "${arch}-apple-macos${MIN_MACOS}" \
    Sources/main.swift \
    -o "build/QuarantineCleaner-${arch}" \
    -framework SwiftUI -framework AppKit -framework UniformTypeIdentifiers
done

echo "Building app bundle..."
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp Resources/Info.plist "$BUNDLE/Contents/Info.plist"
cp Resources/AppIcon.icns "$BUNDLE/Contents/Resources/AppIcon.icns"

lipo -create \
  "build/QuarantineCleaner-arm64" \
  "build/QuarantineCleaner-x86_64" \
  -output "$BUNDLE/Contents/MacOS/QuarantineCleaner"
chmod +x "$BUNDLE/Contents/MacOS/QuarantineCleaner"

if [ -n "${SIGN_IDENTITY:-}" ]; then
  echo "Signing with: ${SIGN_IDENTITY}"
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "$BUNDLE"
else
  # 証明書がない場合は ad-hoc 署名（この Mac では動くが、他の Mac では公証警告が出る）
  codesign --force --sign - "$BUNDLE" >/dev/null 2>&1
fi

# 配布用 zip（GitHub Releases にアップロードする）
mkdir -p dist
rm -f "dist/QuarantineCleaner.zip" "dist/QuarantineCleaner.zip.sha256"
ditto -c -k --sequesterRsrc --keepParent "$BUNDLE" "dist/QuarantineCleaner.zip"
(cd dist && shasum -a 256 "QuarantineCleaner.zip" > "QuarantineCleaner.zip.sha256")

echo "Built: $PWD/$BUNDLE"
echo "Zip:   $PWD/dist/QuarantineCleaner.zip"
lipo -info "$BUNDLE/Contents/MacOS/QuarantineCleaner"
