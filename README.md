# 認証スキップ (QuarantineCleaner)

![スクリーンショット](docs/screenshot.png)

未公証のアプリを開くたびに出る

> 「"○○" は Apple で確認できないため開きません」→ システム設定 → プライバシーとセキュリティ →「このまま開く」→ パスワード / Touch ID

という毎回の手間をなくすための macOS アプリです。

アプリをドロップするだけで、そのアプリに付いた **隔離属性（`com.apple.quarantine`）** を削除します。Gatekeeper 自体は無効化しません。

## インストール

macOS 13 以降、Intel / Apple Silicon 両対応（ユニバーサルバイナリ）。

### かんたんインストール（警告なし・おすすめ）

ターミナルで以下を実行します。

```bash
curl -fsSL https://raw.githubusercontent.com/Connectan/QuarantineCleaner/main/install.sh | bash
```

- `/Applications` に `認証スキップ.app` をインストールして起動します（書き込めない場合は `~/Applications`）。
- スクリプトの内容は [install.sh](install.sh) で確認できます。
- `curl` で取得して隔離属性を付けない＆削除するため、**Gatekeeper の警告は出ません**。

### 手動インストール（Releases から）

1. [Releases](https://github.com/Connectan/QuarantineCleaner/releases/latest) から `QuarantineCleaner.zip` をダウンロード
2. 展開して `認証スキップ.app` を `/Applications` へ
3. このアプリは未公証のため、ブラウザ経由のダウンロードでは**初回だけ** macOS の警告が出ます。次のどちらかで開けます:
   - Finder で `認証スキップ.app` を右クリック →「開く」→ もう一度「開く」
   - ターミナルで隔離属性を削除: `xattr -dr com.apple.quarantine "/Applications/認証スキップ.app"`

## 使い方

1. `認証スキップ.app` を開く
2. 認証をスキップしたいアプリ（`.app`）をウィンドウにドラッグ＆ドロップ、またはウィンドウをクリックして選択（複数可）
3. 「解除しました」と表示されたら完了。以降は通常どおりダブルクリックで開けます

- `/Applications` 内などで書き込みに管理者権限が必要な場合だけ、macOS のパスワード画面が **1 回** 表示されます（複数アプリをまとめて処理します）。
- すでに隔離属性がないアプリは「対象なし」と表示されます。
- DMG など読み取り専用の場所にあるアプリは解除できません。先に `/Applications` などへコピーしてください。

### ターミナルから使う場合

```bash
"/Applications/認証スキップ.app/Contents/MacOS/QuarantineCleaner" --cli /Applications/SomeApp.app
```

## 仕組み

- 対象アプリに対して `/usr/bin/xattr -d -r com.apple.quarantine <アプリ>` を実行しているだけです。
- 隔離属性は「ブラウザなどでダウンロードした」ことを示すフラグで、これがあると Gatekeeper の初回確認が走ります。削除すると確認は出なくなります。
- アプリ本体の改変、署名の変更、`spctl --master-disable` のような Gatekeeper 全体の無効化は行いません。
- 管理者権限が必要な場合は `osascript` の `do shell script ... with administrator privileges` で、対象アプリをまとめて 1 回だけ処理します。

## 注意

- **信頼できる配布元のアプリだけに使ってください。** 隔離属性を外すということは、macOS の初回チェックを通さずに実行するということです。
- 動作確認環境: macOS 15.7.8 (Intel / x86_64)

## 署名・公証について

このリポジトリのリリースは **Apple の Developer ID 署名・公証を受けていません**（ad-hoc 署名のみ）。そのため、ブラウザから直接ダウンロードして開くと初回に Gatekeeper の警告が出ます。警告なしで配布するには Apple Developer Program の「Developer ID Application」証明書が必要です。

証明書がある環境では次のように署名・公証できます。

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
xcrun notarytool store-credentials "notary-profile" \
  --apple-id "you@example.com" --team-id "TEAMID" --password "app-specific-password"
NOTARY_PROFILE="notary-profile" ./notarize.sh
```

公証済みの `dist/QuarantineCleaner.zip` を Releases に置き換えれば、ブラウザからのダウンロードでも警告は出なくなります。

## 再ビルド

Command Line Tools（`swiftc`）が必要です。

```bash
./build.sh
```

`dist/QuarantineCleaner.zip` と SHA-256（`dist/QuarantineCleaner.zip.sha256`）が生成されます。

## ファイル構成

```
QuarantineCleaner/
├── Sources/main.swift       ← UI・処理本体（SwiftUI + AppKit）
├── Scripts/make_icon.swift  ← アイコン生成スクリプト
├── Resources/               ← Info.plist・アイコン
├── build.sh                 ← ビルド（ユニバーサル）+ zip 作成
├── notarize.sh              ← Developer ID 署名済みアプリの公証
├── install.sh               ← かんたんインストーラー
└── docs/screenshot.png
```

## ライセンス

MIT
