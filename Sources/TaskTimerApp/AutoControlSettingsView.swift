import SwiftUI
import TaskTimerCore

struct AutoControlSettingsView: View {
    @Bindable var viewModel: AppViewModel

    @State private var idleMinutes: Int = 5
    @State private var stopOnSleepAndLock: Bool = true
    @State private var autoResumeOnReturn: Bool = true
    @State private var autoResumeMaxGapMinutes: Int = 60
    @State private var autoResumeOnAppSwitch: Bool = true

    @State private var syncEnabled: Bool = false
    @State private var syncRemoteURL: String = ""
    @State private var autoSyncOnStop: Bool = true
    @State private var autoSyncIntervalMinutes: Int = 30

    @State private var savedBanner: Bool = false

    private let idleOptions = [3, 5, 10, 15, 30]
    private let gapOptions = [15, 30, 60, 120, 240]
    private let syncIntervalOptions = [15, 30, 60, 120]

    var body: some View {
        Form {
            Section("自動停止") {
                Picker("無操作で自動停止するまでの時間", selection: $idleMinutes) {
                    ForEach(idleOptions, id: \.self) { m in
                        Text("\(m) 分（放置時間は差し引き）").tag(m)
                    }
                }
                Toggle("スリープ・画面ロック時に即座に自動停止する", isOn: $stopOnSleepAndLock)
            }

            Section("快適な自動再開") {
                Toggle("自動停止後にPC操作を再開したら、手動開始プロジェクトを自動再開する", isOn: $autoResumeOnReturn)
                if autoResumeOnReturn {
                    Picker("自動再開を有効にするブランク上限", selection: $autoResumeMaxGapMinutes) {
                        ForEach(gapOptions, id: \.self) { m in
                            Text("\(m) 分以内（超えた場合は通知で確認）").tag(m)
                        }
                    }
                    Text("AI 起動プロジェクトは別タスク開始時の誤カウントを防ぐため、対象プロジェクトの AI 活動再開時のみ自動で再開されます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("関連アプリを前面にしたら該当プロジェクトを自動再開する", isOn: $autoResumeOnAppSwitch)
                Text("各プロジェクトの編集画面で「関連アプリ（例: Xcode, Logic Pro）」を登録すると、そのアプリを開いた瞬間に自動計測が始まります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("クラウド退避・同期（GitHub プライベートリポジトリ）") {
                Toggle("GitHub プライベートリポジトリへ月別 JSON で自動同期する", isOn: $syncEnabled)

                TextField("リポジトリ（例: username/task-timer-data）", text: $syncRemoteURL)
                    .textFieldStyle(.roundedBorder)

                Toggle("タイマー停止時にバックグラウンドで自動同期する", isOn: $autoSyncOnStop)

                Picker("定期自動同期の間隔", selection: $autoSyncIntervalMinutes) {
                    ForEach(syncIntervalOptions, id: \.self) { m in
                        Text("\(m) 分ごと").tag(m)
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        save()
                        viewModel.syncNow()
                    } label: {
                        if viewModel.syncStatus.isSyncing {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("同期中...")
                            }
                        } else {
                            Label("今すぐ同期", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(viewModel.syncStatus.isSyncing || syncRemoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    VStack(alignment: .leading, spacing: 2) {
                        if let res = viewModel.syncStatus.lastResult {
                            Text(res.message)
                                .font(.caption)
                                .foregroundStyle(.green)
                        } else if let err = viewModel.syncStatus.lastError {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        } else {
                            Text("未同期（新しい Mac では `task-timer sync --repo <repo>` で復元可能）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                LabeledContent("ローカル DB 容量") {
                    Text(formatBytes(viewModel.syncStatus.localDatabaseBytes))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            Section("AI 連携ステータス") {
                LabeledContent("ローカル API") {
                    Text(viewModel.serverRunning ? "稼働中 (127.0.0.1:\(viewModel.serverPort))" : "停止中")
                        .foregroundStyle(viewModel.serverRunning ? .green : .red)
                }
            }

            HStack {
                if savedBanner {
                    Label("設定を保存しました", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                }
                Spacer()
                Button("設定を保存") {
                    save()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            loadFromViewModel()
        }
    }

    private func loadFromViewModel() {
        let s = viewModel.snapshot.settings
        let mins = max(1, s.idleTimeoutSeconds / 60)
        idleMinutes = idleOptions.contains(mins) ? mins : 5
        stopOnSleepAndLock = s.stopOnSleepAndLock
        autoResumeOnReturn = s.autoResumeOnReturn
        let gapMins = max(15, s.autoResumeMaxGapSeconds / 60)
        autoResumeMaxGapMinutes = gapOptions.contains(gapMins) ? gapMins : 60
        autoResumeOnAppSwitch = s.autoResumeOnAppSwitch

        let sync = viewModel.syncStatus.settings
        syncEnabled = sync.enabled
        syncRemoteURL = sync.remoteURL
        autoSyncOnStop = sync.autoSyncOnStop
        autoSyncIntervalMinutes = syncIntervalOptions.contains(sync.autoSyncIntervalMinutes) ? sync.autoSyncIntervalMinutes : 30
    }

    private func save() {
        let updated = AutoControlSettings(
            idleTimeoutSeconds: idleMinutes * 60,
            stopOnSleepAndLock: stopOnSleepAndLock,
            autoResumeOnReturn: autoResumeOnReturn,
            autoResumeMaxGapSeconds: autoResumeMaxGapMinutes * 60,
            autoResumeOnAppSwitch: autoResumeOnAppSwitch
        )
        viewModel.updateSettings(updated)

        let updatedSync = SyncSettings(
            enabled: syncEnabled,
            remoteURL: syncRemoteURL,
            autoSyncOnStop: autoSyncOnStop,
            autoSyncIntervalMinutes: autoSyncIntervalMinutes
        )
        viewModel.updateSyncSettings(updatedSync)

        savedBanner = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            savedBanner = false
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
