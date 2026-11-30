# KNOWLEDGE — task_timer

調査結果・技術的知見・トラブルシュートの記録。

## 開発環境（2026-11-28 確認）

- macOS 26.6.2 (Build 25G83)
- Xcode 27.2 / Apple Swift 6.4.2 (`arm64-apple-macosx26.0`)
- 外部パッケージなしで標準フレームワーク（`SwiftUI`, `AppKit`, `Network`, `CoreGraphics`, `UserNotifications`, `SQLite3`）のみで完結できる。

## 設計・実装メモ

- OS 無操作時間の取得には `IOKit` の `IOHIDSystem`（`HIDIdleTime` ナノ秒プロパティ）を第1優先とし、取得できない場合のみ `CGEventSource.secondsSinceLastEventType` の主要イベント（`.mouseMoved` / `.keyDown` 等）の最小値にフォールバックする（アクセシビリティ権限不要。なお Swift の `CGEventType` には `anyInputEventType` 定数が直接公開されていないためこの方式を採用）。
- `UNUserNotificationCenter.current()` は `.app` バンドル（有効な `CFBundleIdentifier` を持つ `Info.plist` 付き）として起動された場合に有効になる。CLI や `swift run` で直接実行した場合にクラッシュしないよう、バンドル識別子を確認してから通知センターを初期化するガードを入れる必要がある。
- Antigravity CLI（agy）のフックは `SessionStart` / `PreInvocation` / `PostInvocation` / `PreToolUse` / `PostToolUse` / `Stop` で共通フィールド `conversationId`, `cwd`, `workspacePaths`, `lastUserInput`, `hookEventName` を stdin JSON で渡す。フックは異常終了すると fail-closed になるイベントがあるため、必ず `exit 0` で終了させる。
- Apple Silicon (arm64) macOS では、既に一度実行したバイナリ（例: `/usr/local/bin/task-timer`）を `cp` で同一 inode に上書きするとカーネルの署名キャッシュ不整合で `SIGKILL (137)` になる。更新時は `install -m 755`（新しい inode で置換）と `codesign --force --sign -` を使うこと。
- メニューバー常駐（`LSUIElement = true`）のバックグラウンド監視 `Timer` は macOS の App Nap で発火が間引かれる恐れがあるため、`ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: ...)` を保持する（システムスリープは妨げない）。
- Antigravity CLI のサブエージェントは独自の `conversationId` で全フック（`PreInvocation` / `PostToolUse` / `Stop`）を発火する。親の `<brain>/<親ID>/.system_generated/subagents/<子ID>.json` から親 ID を逆引きし、サブエージェントの活動は親プロジェクトのハートビート維持のみに限定（`toolPath` 等での別プロジェクト新規作成を行わず、`session-start` / `stop` は無視）することで、横断調査サブエージェントが他リポジトリを誤カウントする問題を防ぐ。
- `Sources/TaskTimerCLI/main.swift` のようにファイル名が `main.swift` のソースに `@main` 属性を付けると Swift 6 ではトップレベルコード扱いと衝突するケースがあるため、`@main` ではなくファイル末尾の `TaskTimerCLIMain.main()` で起動する。
- Xcode.app が無く CommandLineTools のみ（Swift 6.3+）の環境では `XCTest` は利用できないが、Swift Testing (`Testing.framework`) が同梱されている。テストスイートを `import Testing`（`@Suite` / `@Test` / `#expect`）に統一し、CommandLineTools 環境では以下のコマンドで `swift test` を実行できる:
  `swift test --disable-xctest --enable-swift-testing -Xswiftc -F/Library/Developer/CommandLineTools/Library/Developer/Frameworks -Xlinker -F/Library/Developer/CommandLineTools/Library/Developer/Frameworks -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/usr/lib`
