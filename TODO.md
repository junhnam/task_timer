# TODO — task_timer

## Phase 1: MVP 実装

- [x] プロジェクト基盤・`Package.swift`・仕様ドキュメント作成
- [x] `TaskTimerCore` 実装（モデル・SQLite・自動マッチャー・並行稼働エンジン・復帰通知トリガー）
- [x] `TaskTimerServer` 実装（`127.0.0.1:17420` HTTP/1.1 JSON API）
- [x] `TaskTimerCLI` 実装（CLI / フックハンドラ / stdio MCP サーバー）と `integrations/` 整備
- [x] `TaskTimerApp` 実装（メニューバー常駐・ダッシュボード・OS 無操作/スリープ監視・通知連携）と `scripts/build-app.sh`
- [x] `TaskTimerCoreTests` 実装・`swift test` 全件パス確認（11/11 passed）
- [x] `TaskTimer.app` / `task-timer` リリースビルドと実機スモークテスト検証
- [x] `README.md` 整備・個人情報/機密チェック

## Phase 1.5: ローカル環境接続・公開

- [x] この Mac へ `TaskTimer.app` / `task-timer` CLI 配置・実機起動確認
- [x] Antigravity CLI に `task-timer` フック＆MCP を接続・`ai-hub doctor` 問題 0 確認
- [x] ログイン時自動起動（LaunchAgent `com.tasktimer.app`）の設定・`scripts/autostart.sh` 追加
- [x] GitHub 公開リポジトリ `junhnam/task_timer` 作成・push

## Phase 2: 日時別ログ管理・快適な自動再開/停止

- [x] コア層拡張（`associatedApps`・`StopReason.screenLock`・`app_settings` 無破壊マイグレーション・日別分割集計 `LogAnalytics`・セッション CRUD）
- [x] 自動再開/停止エンジン拡張（操作復帰自動再開・有効ウィンドウ・関連アプリ自動再開・DB 会話復元）
- [x] HTTP API & CLI 拡張（`/api/v1/logs`, `/api/v1/sessions`, `/api/v1/settings`, `task-timer logs`）
- [x] SwiftUI UI 拡張（ダッシュボードタブ化：プロジェクト / 日時別ログ / 自動制御設定、棒グラフ、セッション編集/手動追加、自動再開通知）
- [x] 自動テスト拡充（19/19 passed）・リリースビルド＆実機アプリ更新検証
- [x] 自動停止トリガーの厳密化（AI 単独稼働時の別アプリ操作切り離し・App Nap 防止・残り時間表示）
- [x] 日時ログのタスク内容箇条書きサマリ（`summary_items`・Git/PR 自動抽出・MCP `add_session_summary`・CLI `summarize`・UI 表示/編集）

## Phase 3: クラウド退避・同期（GitHub プライベートリポジトリ）

- [x] 同期モデル・`tombstones` マイグレーション・月別 JSON マージ同期 `SyncManager` 実装
- [x] HTTP API（`/api/v1/sync/*`）・CLI（`task-timer sync`）・自動同期スケジューラ・設定 UI 実装
- [x] 実 `git` 双方向同期＆復元テスト検証（23/23 passed）・リリースビルド・実機更新
- [x] 退避用プライベートリポジトリ `junhnam/task-timer-data` 作成・初回同期＆公開リポジトリ push

## Phase 4: 多プロジェクト対応・全件可視化・最近使った順ソート

- [x] `lastUsedAt` 導入による最近使った順ソート（計測中優先 → 直近利用順、メニューバー＆ダッシュボード反映）
- [x] ダッシュボードのソート切替（最近使った順/累計時間順/名前順）・インクリメンタル検索・インライン割合バー＆最終利用時刻表示
- [x] メニューバーの検索欄（5件以上）・スクロール領域拡大
- [x] ログ画面に全期間（All-Time）タブ追加・全プロジェクトスクロール横棒グラフ（0秒含む）・API `period=all`・CLI `logs --all`・長期スパース日別集計
- [x] 積み上げ棒グラフの高さ溢れ修正・全件ツールチップ・ホバーハイライト連動・16色＋黄金角 HSL カラー自動分散
- [x] テストスイートを Swift Testing へ移行し CommandLineTools 環境で 27/27 全件パス確認
- [x] リリースビルド・実機アプリ/CLI更新・ローカルコミット
- [ ] （ユーザー確認後）公開リポジトリ `junhnam/task_timer` へ push
