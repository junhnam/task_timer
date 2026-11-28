# AGENTS.md — task_timer

## プロジェクト概要

`task_timer` は、macOS 上で動作するローカル作業時間計測クライアントアプリ＋CLI/MCP 連携ツール群。
仕様の正本は `SPEC.md`、タスク進捗は `TODO.md`、調査・知見は `KNOWLEDGE.md`、検討経緯は `DISCUSSIONS.md` を参照すること。

## 技術スタック

- 言語・UI: Swift 6 / SwiftUI / AppKit (`MenuBarExtra` + メインウィンドウ)
- 対応 OS: macOS 14+
- 永続化: 標準 `libsqlite3`（外部依存なし）
- ローカル通信: `Network.framework` (`NWListener`, `127.0.0.1:17420`)
- 通知・活動監視: `UserNotifications` / `CoreGraphics` (`CGEventSource`) / `NSWorkspace`

## ディレクトリ構成

- `Sources/TaskTimerCore/` — モデル・SQLite 永続化・プロジェクト自動照合・並行稼働対応タイマーエンジン
- `Sources/TaskTimerServer/` — ローカル HTTP/1.1 JSON API サーバー
- `Sources/TaskTimerApp/` — macOS メニューバー常駐＋ダッシュボード SwiftUI アプリ
- `Sources/TaskTimerCLI/` — CLI (`task-timer`) および軽量 stdio MCP サーバー (`task-timer mcp`)
- `Tests/TaskTimerCoreTests/` — 単体・結合テスト
- `integrations/` — AI エージェント（Antigravity CLI / 汎用）向けフック設定と導入スクリプト
- `scripts/build-app.sh` — `TaskTimer.app` バンドルと `task-timer` CLI のリリースビルド

## よく使うコマンド

- テスト実行: `swift test`
- デバッグビルド: `swift build`
- アプリ＆CLI ビルド: `bash scripts/build-app.sh`

## 禁止事項・注意点

- 公開リポジトリ前提のため、個人環境固有のパス・ユーザー名・プロジェクト名をソースコードにハードコードしないこと
- `TaskTimerCLI` のフック処理 (`task-timer hook ...`) は、アプリ未起動・タイムアウト・通信エラー時も必ず `exit 0` で正常終了し、AI エージェントの動作を妨げないこと
- データ保存先の既定は `~/Library/Application Support/TaskTimer/task_timer.sqlite` とし、テスト時は環境変数 `TASK_TIMER_DATA_DIR` で分離すること
