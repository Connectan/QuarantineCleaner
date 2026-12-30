#!/bin/bash
# 認証スキップ インストーラー
#
# 使い方:
#   curl -fsSL https://raw.githubusercontent.com/Connectan/QuarantineCleaner/main/install.sh | bash
#
# 環境変数:
#   INSTALL_DIR  インストール先（既定: /Applications、書き込めない場合は ~/Applications）
#   NO_OPEN=1    インストール後にアプリを起動しない

set -euo pipefail

REPO="Connectan/QuarantineCleaner"
APP_NAME="認証スキップ.app"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "このインストーラーは macOS 専用です。" >&2
  exit 1
fi

if [ "$(id -u)" -eq 0 ]; then
  echo "sudo を付けずに、一般ユーザーで実行してください。" >&2
  exit 1
fi

for cmd in curl ditto xattr; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "エラー: ${cmd} が見つかりません。" >&2
    exit 1
  fi
done

if [ ! -d "$INSTALL_DIR" ] || [ ! -w "$INSTALL_DIR" ]; then
  INSTALL_DIR="${HOME}/Applications"
  mkdir -p "$INSTALL_DIR"
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

URL="https://github.com/${REPO}/releases/latest/download/QuarantineCleaner.zip"
echo "↓ ダウンロード中: ${URL}"
curl -fL --retry 3 --proto '=https' --tlsv1.2 -o "${TMP_DIR}/app.zip" "$URL"

echo "展開中..."
ditto -x -k "${TMP_DIR}/app.zip" "${TMP_DIR}/unzipped"

SRC="${TMP_DIR}/unzipped/${APP_NAME}"
if [ ! -d "$SRC" ]; then
  echo "エラー: 展開先に ${APP_NAME} が見つかりませんでした。" >&2
  exit 1
fi

DEST="${INSTALL_DIR}/${APP_NAME}"

# 起動中の場合は終了させる
pkill -x QuarantineCleaner >/dev/null 2>&1 || true

if [ -e "$DEST" ]; then
  rm -rf "$DEST"
fi
ditto "$SRC" "$DEST"

# 念のため隔離属性を削除（curl 経由なので通常は最初から付いていません）
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

echo "✓ インストール完了: ${DEST}"

if [ "${NO_OPEN:-0}" != "1" ]; then
  open "$DEST"
fi
