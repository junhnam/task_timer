import SwiftUI
import TaskTimerCore

struct AutoControlSettingsView: View {
    @Bindable var viewModel: AppViewModel

    @State private var idleMinutes: Int = 5
    @State private var stopOnSleepAndLock: Bool = true
    @State private var autoResumeOnReturn: Bool = true
    @State private var autoResumeMaxGapMinutes: Int = 60
    @State private var autoResumeOnAppSwitch: Bool = true
    @State private var savedBanner: Bool = false

    private let idleOptions = [3, 5, 10, 15, 30]
    private let gapOptions = [15, 30, 60, 120, 240]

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
                Toggle("自動停止後にPC操作を再開したら、前回のプロジェクトを自動再開する", isOn: $autoResumeOnReturn)
                if autoResumeOnReturn {
                    Picker("自動再開を有効にするブランク上限", selection: $autoResumeMaxGapMinutes) {
                        ForEach(gapOptions, id: \.self) { m in
                            Text("\(m) 分以内（超えた場合は通知で確認）").tag(m)
                        }
                    }
                    Text("自動再開した際は通知バナーからワンクリックで取り消し（停止＋破棄）できます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("関連アプリを前面にしたら該当プロジェクトを自動再開する", isOn: $autoResumeOnAppSwitch)
                Text("各プロジェクトの編集画面で「関連アプリ（例: Xcode, Logic Pro）」を登録すると、そのアプリを開いた瞬間に自動計測が始まります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("AI 連携ステータス") {
                LabeledContent("ローカル API") {
                    Text(viewModel.serverRunning ? "稼働中 (127.0.0.1:\(viewModel.serverPort))" : "停止中")
                        .foregroundStyle(viewModel.serverRunning ? .green : .red)
                }
                Text("AI セッションは作業フォルダ・過去の会話履歴・指示文の文脈から自動で対象プロジェクトを再開・新規作成し、AI 処理中もハートビートでカウントを継続します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        savedBanner = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            savedBanner = false
        }
    }
}
