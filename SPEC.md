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
- テーブル: `projects`（`associated_apps` を含む）、`time_sessions`、`app_settings`（マイグレーションで既存 DB を無破壊更新）

## 4. Phase 2 拡張仕様（日時別ログ管理・快適な自動再開/停止）

### 4.1 日時別ログ管理
- 期間切替: 日別 / 週別（7日間）/ 月別、およびプロジェクト絞り込み。
- 日付またぎセッション（例: 23:50〜翌 00:20）は、ローカルタイムゾーンの 00:00 境界で正確に日割り分割して集計する。
- **タスク内容の箇条書きサマリ (`summary_items`)**:
  - 各セッションに箇条書き配列を保持し、日別/期間サマリおよびセッション明細に表示する。
  - AI 指示文の要約に加え、ツール実行時の `git commit -m` / `gh pr create --title` / `gh repo create` から自動抽出して重複なく蓄積する。
  - CLI (`task-timer summarize`)・MCP (`add_session_summary`)・ログ編集シートからも追記・修正可能。
- セッション明細の閲覧・手動追加・編集（プロジェクト変更・開始/終了時刻変更・箇条書きサマリ編集）・削除をサポートし、累計時間へ即座に反映する。
- API (`GET /api/v1/logs`, `POST/PATCH/DELETE /api/v1/sessions`, `POST /api/v1/sessions/summary`) および CLI (`task-timer logs`, `task-timer summarize`) を提供する。

### 4.2 快適な自動再開・自動停止
- **厳密な AI セッション自動停止**: AI 起動セッション (`ai_hook` / `ai_mcp`) は当該プロジェクトの AI 活動または関連アプリ前面操作のみで継続とし、別アプリ操作で延長せず無音 5分で最終 AI 活動時刻に確定停止する（別作業中の即再起動ループも抑止）。
- **App Nap 防止**: `ProcessInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep])` によりバックグラウンド常駐中の 1秒監視タイマー遅延を防ぎつつ、システムスリープは許可する。
- **自動停止カウントダウン表示**: メニューバーポップオーバーで待機中の残り自動停止時間を表示する。
- **画面ロック停止**: `com.apple.screenIsLocked` 検知時に全稼働セッションを即停止（`stopReason = .screenLock`）。
- **操作復帰時の自動再開モード (`autoResumeOnReturn`)**:
  - **手動で開始したプロジェクト**が自動停止され、設定ウィンドウ（既定 60分）以内に PC 操作へ復帰した場合のみ自動再開し「自動再開しました（取り消し可）」通知を表示する。
  - **AI 起動セッション**は PC 操作のみでは自動再開せず、そのプロジェクトの AI 活動（または関連アプリ前面化）が再開されたときにのみ自動再開する（別 AI タスク開始時の誤並行カウントを防止）。
  - 無効またはウィンドウ超過時は従来どおり確認通知＋バナーのみ表示する。
- **汎用親フォルダの紐づけガード**: ホーム・Documents・ドキュメント・Desktop・他プロジェクトの親ディレクトリ（非 git）はプロジェクト固有の `workspacePaths` として自動登録・自動一致させない。

## 5. クラウド退避・同期仕様（GitHub プライベートリポジトリ）

- 退避先: ユーザーが指定する GitHub プライベートリポジトリ（`owner/repo` 短縮記法または Git URL）。認証は macOS の既存 `git` / `gh`（Keychain）を使用し、トークンをアプリに保存しない。
- リポジトリ構造:
  - `projects.json`（プロジェクトメタデータ）
  - `sessions/YYYY-MM.json`（月別の確定済みセッション履歴・箇条書きサマリ含む）
  - `deleted.json`（削除済みプロジェクト・セッションの tombstone）
- 同期アルゴリズム: リモートを取得したうえで Swift 側で ID 単位の決定的マージ（プロジェクトは `updatedAt` LWW、セッションは UUID ユニオン＋tombstone 適用）を行い push するため、複数端末でも Git コンフリクトが発生せず、削除データの復活も防ぐ。
- 同期トリガー: タイマー停止時の自動バックグラウンド同期（最短 30 秒デバウンス）、設定間隔（既定 30 分）の定期同期、設定画面の「今すぐ同期」ボタン、および CLI `task-timer sync [--repo <repo>] [--status]`。
- **関連アプリ前面化による自動再開 (`autoResumeOnAppSwitch`)**:
  - プロジェクトに `associatedApps`（アプリ名または Bundle ID）を設定しておくと、対象アプリが前面化した際に停止中の該当プロジェクトを自動再開する（AI 作業や並行稼働を邪魔せず、重複起動もしない）。
- **DB ベースの AI 会話復元**: アプリ再起動後も `ai_conversation_id` から直近プロジェクトを復元してシームレスに自動再開する。
- **アプリ内設定**: 無操作タイムアウト秒数（3/5/10/15分等）、自動再開モード、関連アプリ自動再開、スリープ/ロック停止を `app_settings` に永続化し UI・API から変更可能とする。
