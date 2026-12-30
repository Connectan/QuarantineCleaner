#!/bin/bash
# Developer ID で署名済みのアプリを Apple に公証（notarize）して staple するスクリプト。
#
# 事前準備:
#   1. Apple Developer Program の "Developer ID Application" 証明書をキーチェーンにインストール
#   2. アプリパスワードで notarytool のプロファイルを保存:
#        xcrun notarytool store-credentials "notary-profile" \
#          --apple-id "you@example.com" --team-id "TEAMID" --password "app-specific-password"
#   3. 署名付きでビルド:
#        SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
#   4. 公証:
#        NOTARY_PROFILE="notary-profile" ./notarize.sh
#
# 成功すると dist/QuarantineCleaner.zip が公証済み・staple 済みのアプリに置き換わります。

set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="認証スキップ.app"
BUNDLE="${APP_NAME}.app"
: "${NOTARY_PROFILE:?NOTARY_PROFILE を指定してください（例: NOTARY_PROFILE=\"notary-profile\" ./notarize.sh）}"

if [ ! -d "$BUNDLE" ]; then
  echo "エラー: ${BUNDLE} がありません。先に ./build.sh を実行してください。" >&2
  exit 1
fi

if ! codesign -dv "$BUNDLE" 2>&1 | grep -q "Authority=Developer ID Application"; then
  echo "エラー: ${BUNDLE} は Developer ID Application で署名されていません。" >&2
  echo "SIGN_IDENTITY を指定して ./build.sh をやり直してください。" >&2
  exit 1
fi

mkdir -p dist
rm -f "dist/QuarantineCleaner-notarize.zip"

echo "公証用 zip を作成中..."
ditto -c -k --sequesterRsrc --keepParent "$BUNDLE" "dist/QuarantineCleaner-notarize.zip"

echo "Apple に公証を依頼中（数分かかることがあります）..."
xcrun notarytool submit "dist/QuarantineCleaner-notarize.zip" \
  --keychain-profile "$NOTARY_PROFILE" \
  --wait

echo "公証チケットを staple 中..."
xcrun stapler staple "$BUNDLE"
xcrun stapler validate "$BUNDLE"

echo "Gatekeeper の評価を確認中..."
spctl --assess --type execute --verbose=4 "$BUNDLE"

rm -f "dist/QuarantineCleaner-notarize.zip" "dist/QuarantineCleaner.zip" "dist/QuarantineCleaner.zip.sha256"
ditto -c -k --sequesterRsrc --keepParent "$BUNDLE" "dist/QuarantineCleaner.zip"
(cd dist && shasum -a 256 "QuarantineCleaner.zip" > "QuarantineCleaner.zip.sha256")

echo "✓ 公証・staple 完了: $PWD/dist/QuarantineCleaner.zip"
