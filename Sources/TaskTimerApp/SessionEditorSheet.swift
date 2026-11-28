import SwiftUI
import TaskTimerCore

struct SessionEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let projects: [Project]
    let existingEntry: SessionLogEntry?
    let onSave: (UUID, Date, Date, [String]) -> Void

    @State private var selectedProjectId: UUID
    @State private var startedAt: Date
    @State private var endedAt: Date
    @State private var summaryText: String

    init(
        projects: [Project],
        existingEntry: SessionLogEntry? = nil,
        defaultDate: Date = Date(),
        onSave: @escaping (UUID, Date, Date, [String]) -> Void
    ) {
        self.projects = projects
        self.existingEntry = existingEntry
        self.onSave = onSave

        let initialProjectId = existingEntry?.session.projectId ?? projects.first?.id ?? UUID()
        _selectedProjectId = State(initialValue: initialProjectId)

        if let existing = existingEntry?.session {
            _startedAt = State(initialValue: existing.startedAt)
            _endedAt = State(initialValue: existing.endedAt ?? Date())
            _summaryText = State(initialValue: existing.effectiveSummaryItems.joined(separator: "\n"))
        } else {
            let end = defaultDate
            let start = end.addingTimeInterval(-1800)
            _startedAt = State(initialValue: start)
            _endedAt = State(initialValue: end)
            _summaryText = State(initialValue: "")
        }
    }

    private var durationSeconds: Int {
        Int(floor(endedAt.timeIntervalSince(startedAt)))
    }

    private var isRunningSession: Bool {
        existingEntry?.isRunning == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existingEntry == nil ? "作業ログを手動追加" : "作業ログを編集")
                .font(.title3.bold())

            if projects.isEmpty {
                Text("先にプロジェクトを作成してください。")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("プロジェクト")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Picker("プロジェクト", selection: $selectedProjectId) {
                        ForEach(projects) { project in
                            Text(project.name).tag(project.id)
                        }
                    }
                    .labelsHidden()
                }

                if isRunningSession {
                    Text("計測中のセッションはプロジェクトとタスクサマリのみ変更できます。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        DatePicker("開始日時", selection: $startedAt, displayedComponents: [.date, .hourAndMinute])
                        DatePicker("終了日時", selection: $endedAt, displayedComponents: [.date, .hourAndMinute])
                    }

                    HStack {
                        Text("計上時間")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if durationSeconds >= 0 {
                            Text(DurationFormatter.format(durationSeconds))
                                .font(.system(.headline, design: .monospaced))
                                .monospacedDigit()
                        } else {
                            Text("終了日時は開始日時以降にしてください")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(8)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("タスク内容サマリ（箇条書き・1行1項目 / PRタイトルややったこと）")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    TextEditor(text: $summaryText)
                        .font(.subheadline)
                        .frame(height: 96)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                }
            }

            HStack {
                Spacer()
                Button("キャンセル") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(existingEntry == nil ? "追加" : "保存") {
                    let items = summaryText
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    onSave(selectedProjectId, startedAt, endedAt, items)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(projects.isEmpty || (!isRunningSession && durationSeconds < 0))
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
