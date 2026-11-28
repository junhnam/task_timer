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

## Phase 2: 将来拡張

- [ ] 日時別の時間ログ管理画面（日別・週別・月別サマリ）
- [ ] セッション履歴の手動修正・エクスポート
