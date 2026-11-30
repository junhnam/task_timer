import AppKit
import SwiftUI
import TaskTimerCore

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        if cleaned.count == 6 {
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        } else {
            r = 0.15; g = 0.39; b = 0.92
        }
        self.init(red: r, green: g, blue: b)
    }
}

struct ProjectEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existingProject: Project?
    let runningApps: [String]
    let onSave: (String, String, [String], [String], [String]) -> Void

    @State private var name: String
    @State private var colorHex: String
    @State private var workspacePathsText: String
    @State private var keywordsText: String
    @State private var associatedAppsText: String

    init(
        existingProject: Project? = nil,
        runningApps: [String] = [],
        onSave: @escaping (String, String, [String], [String], [String]) -> Void
    ) {
        self.existingProject = existingProject
        self.runningApps = runningApps
        self.onSave = onSave
        _name = State(initialValue: existingProject?.name ?? "")
        _colorHex = State(initialValue: existingProject?.colorHex ?? ProjectColorPalette.defaultColorHex)
        _workspacePathsText = State(initialValue: existingProject?.workspacePaths.joined(separator: "\n") ?? "")
        _keywordsText = State(initialValue: existingProject?.keywords.joined(separator: ", ") ?? "")
        _associatedAppsText = State(initialValue: existingProject?.associatedApps.joined(separator: ", ") ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existingProject == nil ? "新規プロジェクト" : "プロジェクト編集")
                .font(.title3.bold())

            VStack(alignment: .leading, spacing: 5) {
                Text("プロジェクト名")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                TextField("例: task_timer / 作曲 / アプリ開発", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("カラー")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 8), alignment: .leading, spacing: 8) {
                    ForEach(ProjectColorPalette.colors, id: \.self) { hex in
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle()
                                    .stroke(Color.primary, lineWidth: colorHex == hex ? 2.5 : 0)
                                    .padding(-2)
                            )
                            .onTapGesture {
                                colorHex = hex
                            }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("紐づけフォルダパス（AI自動判定用・1行1パス）")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("フォルダを追加...") {
                        pickFolder()
                    }
                    .controlSize(.small)
                }
                TextEditor(text: $workspacePathsText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 60)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("文脈キーワード（AI指示文からの自動判定用・カンマ区切り）")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                TextField("例: suno, 作曲, 歌詞", text: $keywordsText)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("関連アプリ（前面にしたら自動再開・カンマ区切り）")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !runningApps.isEmpty {
                        Menu("起動中アプリから追加") {
                            ForEach(runningApps, id: \.self) { appName in
                                Button(appName) {
                                    appendAssociatedApp(appName)
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                }
                TextField("例: Logic Pro, Xcode", text: $associatedAppsText)
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Spacer()
                Button("キャンセル") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(existingProject == nil ? "作成" : "保存") {
                    let paths = workspacePathsText
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let keywords = keywordsText
                        .components(separatedBy: CharacterSet(charactersIn: ",、"))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let apps = associatedAppsText
                        .components(separatedBy: CharacterSet(charactersIn: ",、"))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    onSave(name, colorHex, paths, keywords, apps)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            let trimmed = workspacePathsText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                workspacePathsText = url.path
            } else {
                workspacePathsText = trimmed + "\n" + url.path
            }
        }
    }

    private func appendAssociatedApp(_ appName: String) {
        let current = associatedAppsText
            .components(separatedBy: CharacterSet(charactersIn: ",、"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !current.contains(where: { $0.caseInsensitiveCompare(appName) == .orderedSame }) {
            associatedAppsText = (current + [appName]).joined(separator: ", ")
        }
    }
}
