# SPEC — task_timer

最終更新: 2026-11-28

## 1. 概要

`task_timer` は macOS ローカルで動作するプロジェクト別作業時間計測アプリおよび AI 連携基盤である。

## 2. コア機能仕様（MVP）

### 2.1 プロジェクト管理
- プロジェクトは以下の属性を持つ:
  - `id` (UUID), `name` (大文字小文字を区別しない一意制約), `colorHex`, `workspacePaths` (`[String]`), `keywords` (`[String]`), `isArchived`, `createdAt`, `updatedAt`
- 累計時間は秒単位（`HH:MM:SS`）で算出・表示する。
- 全体サマリは全プロジェクト累計の延べ時間（並行稼働分を含む合算）を秒単位で表示する。

### 2.2 タイマー稼働モデル（並行稼働・入れ替わり）
- 1プロジェクトにつき同時稼働セッションは最大 1つとする。
- 異なる複数プロジェクトは同時に稼働可能（並行稼働）。
- 開始モード:
  - `exclusive: false`（既定）: 他の稼働プロジェクトを止めずに並行開始
  - `exclusive: true`: 他の稼働プロジェクトを `switched` 理由で停止して開始
- 停止モード: 単体停止 (`stop(projectId:)`) または全停止 (`stopAll`)。

### 2.3 自動ストップ・放置時間差し引き・異常終了復旧
- **無操作タイムアウト**: 300秒（5分）。
  - **手動起動セッション (`manual`)**: OS 最終入力または当該プロジェクトの AI 活動が 300秒以内にあれば継続。両方 300秒以上途絶えたら自動停止。
  - **AI 起動セッション (`ai_hook` / `ai_mcp`)**:
    - 当該プロジェクトで AI ターン実行中（上限無音 600秒）または AI 活動が 300秒以内にあれば継続。
    - 他に稼働中セッションがある場合、当該プロジェクトの AI 活動が 300秒途絶えたら単独で自動停止。
    - 当該プロジェクトのみ単独稼働中の場合、OS 最終入力が 300秒以内であれば継続し、両方 300秒途絶えたら自動停止。
  - **放置時間の差し引き**: 自動停止時の終了時刻は `lastActivityAt`（最後の活動時刻）に補正し、放置されていた 300秒は計上しない。
- **スリープ停止**: `NSWorkspace.willSleepNotification` 検知時、全稼働セッションを現在時刻で即座に停止（`stopReason = .sleep`）。スリープ復帰時に自動再開しない。
- **クラッシュ復旧**: 稼働中セッションは 30秒ごとに `last_heartbeat_at` を DB にチェックポイント保存。次回起動時に未終了セッションがあれば `last_heartbeat_at` で自動クローズ（`stopReason = .crashRecovery`）。

### 2.4 自動停止後の復帰リマインド通知
- `idle_timeout` または `sleep` で 1つ以上のセッションが自動停止された場合、停止プロジェクト一覧を `ResumeOffer` として保持する。
- 未稼働状態のままユーザー操作（OS アイドル時間のリセット、またはスリープ復帰後の操作）を検知したタイミングで 1回だけ再開リマインド通知を発火する。
- 通知手段:
  - macOS ローカル通知（`UNUserNotificationCenter`、`再開する` / `閉じる` アクション付き）
  - アプリ内再開バナー（メニューバーポップオーバーおよびメインウィンドウ上部）
- ユーザーが再開・却下・または手動/AI で別タイマーを開始した時点で `ResumeOffer` はクリアされる。

### 2.5 AI 連携（ローカル HTTP API / CLI / フック / MCP）
- ローカル HTTP API: `127.0.0.1:17420`（環境変数 `TASK_TIMER_PORT` で変更可）
- プロジェクト自動解決の優先順位:
  1. `workspacePaths` の完全一致・サブパス一致（最長パス優先）
  2. 同一 `aiConversationId` で既に稼働中・紐づけ済みのプロジェクト
  3. プロジェクト名・`keywords` のテキスト照合
  4. 未一致時は仮セッション（`isPending = true`）で即計測開始し、AI の文脈判定（MCP `start_project_timer` / `resolve_session_project` またはツール操作パス）により確定プロジェクトへ秒数欠損なく付け替え
- フック (`task-timer hook <event>`):
  - `session-start`, `pre-invocation`, `tool-use`, `stop` を受け取り、ローカル API へ短タイムアウト送信。
  - 通信失敗・アプリ未起動時も必ず `exit 0` で終了し、AI の実行を妨げない。
- MCP (`task-timer mcp`):
  - JSON-RPC 2.0 over stdio。ツール: `list_projects`, `get_timer_status`, `start_project_timer`, `stop_project_timer`。

## 3. データ永続化（SQLite）

- 保存先: `~/Library/Application Support/TaskTimer/task_timer.sqlite`（`TASK_TIMER_DATA_DIR` で上書き可）
- テーブル: `projects`, `time_sessions`（将来の日時別集計に対応できるよう全セッションの開始・終了・秒数・トリガー元・停止理由を保持）
