import SwiftUI
import TaskTimerCore

enum ProjectSortMode: String, CaseIterable, Identifiable {
    case recent = "最近使った順"
    case totalTime = "累計時間順"
    case name = "名前順"

    var id: String { rawValue }
}

struct DashboardView: View {
    @Bindable var viewModel: AppViewModel

    @State private var showingCreateSheet = false
    @State private var editingProject: Project?
    @State private var deletingProject: Project?
    @State private var searchText: String = ""
    @State private var sortMode: ProjectSortMode = .recent

    private var displayedProjects: [ProjectSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [ProjectSummary]
        if query.isEmpty {
            filtered = viewModel.snapshot.projects
        } else {
            filtered = viewModel.snapshot.projects.filter { summary in
                summary.project.name.lowercased().contains(query)
                    || summary.project.keywords.contains(where: { $0.lowercased().contains(query) })
                    || summary.project.associatedApps.contains(where: { $0.lowercased().contains(query) })
            }
        }

        switch sortMode {
        case .recent:
            // TimerEngine already sorts running first -> most recently used at top
            return filtered
        case .totalTime:
            return filtered.sorted { lhs, rhs in
                if lhs.totalSeconds != rhs.totalSeconds { return lhs.totalSeconds > rhs.totalSeconds }
                return lhs.project.name.localizedCaseInsensitiveCompare(rhs.project.name) == .orderedAscending
            }
        case .name:
            return filtered.sorted { $0.project.name.localizedCaseInsensitiveCompare($1.project.name) == .orderedAscending }
        }
    }

    private var maxProjectSeconds: Int {
        max(1, viewModel.snapshot.projects.map(\.totalSeconds).max() ?? 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Top Navigation Tabs
            HStack {
                Picker("画面切替", selection: $viewModel.selectedDashboardTab) {
                    ForEach(DashboardTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 340)

                Spacer()

                HStack(spacing: 6) {
                    Circle()
                        .fill(viewModel.serverRunning ? Color.green : Color.red)
                        .frame(width: 7, height: 7)
                    Text("延べ \(viewModel.snapshot.formattedGrandTotal)")
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .monospacedDigit()
                }
            }

            // Recent Auto-Resume Banner (with one-click undo)
            if let autoResumed = viewModel.recentAutoResume {
                HStack(spacing: 10) {
                    Image(systemName: "bolt.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(autoResumed.triggerSource == .appSwitch
                             ? "関連アプリの起動を検知して自動開始しました"
                             : "操作復帰を検知して自動再開しました")
                            .font(.subheadline.bold())
                        Text(autoResumed.projectNames.joined(separator: " / "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("取り消す") {
                        viewModel.undoAutoResume(projectIds: autoResumed.projectIds)
                    }
                    .controlSize(.small)
                    Button("OK") {
                        viewModel.dismissAutoResumeBanner()
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            // Resume Offer Banner
            if let offer = viewModel.snapshot.resumeOffer {
                HStack(spacing: 12) {
                    Image(systemName: "bell.badge.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stopBannerTitle(offer.stopReason))
                            .font(.subheadline.bold())
                        Text("対象: \(offer.projectNames.joined(separator: " / "))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("再開する") {
                        viewModel.resumeFromOffer()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("閉じる") {
                        viewModel.dismissResumeOffer()
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            if let err = viewModel.lastErrorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            // Main tab body
            switch viewModel.selectedDashboardTab {
            case .projects:
                projectsTabContent
            case .logs:
                LogsView(viewModel: viewModel)
            case .settings:
                AutoControlSettingsView(viewModel: viewModel)
            }
        }
        .padding(18)
        .frame(minWidth: 820, minHeight: 600)
        .sheet(isPresented: $showingCreateSheet) {
            ProjectEditorSheet(runningApps: viewModel.runningRegularAppNames()) { name, colorHex, paths, keywords, apps in
                viewModel.createProject(name: name, colorHex: colorHex, workspacePaths: paths, keywords: keywords, associatedApps: apps)
            }
        }
        .sheet(item: $editingProject) { project in
            ProjectEditorSheet(existingProject: project, runningApps: viewModel.runningRegularAppNames()) { name, colorHex, paths, keywords, apps in
                viewModel.updateProject(id: project.id, name: name, colorHex: colorHex, workspacePaths: paths, keywords: keywords, associatedApps: apps)
            }
        }
        .confirmationDialog(
            "プロジェクトを削除しますか？",
            isPresented: Binding(
                get: { deletingProject != nil },
                set: { if !$0 { deletingProject = nil } }
            ),
            presenting: deletingProject
        ) { project in
            Button("「\(project.name)」と記録を削除", role: .destructive) {
                viewModel.deleteProject(id: project.id)
                deletingProject = nil
            }
            Button("キャンセル", role: .cancel) {
                deletingProject = nil
            }
        } message: { project in
            Text("「\(project.name)」に紐づく計測履歴もすべて削除されます。この操作は元に戻せません。")
        }
    }

    private var projectsTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                summaryCard(
                    title: "総積み上げ時間（延べ）",
                    value: viewModel.snapshot.formattedGrandTotal,
                    subtitle: "\(viewModel.snapshot.projects.count) プロジェクト（全件表示）",
                    accent: .accentColor
                )

                summaryCard(
                    title: "現在稼働中（並行対応）",
                    value: "\(viewModel.snapshot.activeSessions.count) 件",
                    subtitle: activeSubtitle,
                    accent: viewModel.snapshot.activeSessions.isEmpty ? .secondary : .green
                )

                summaryCard(
                    title: "自動制御・同期",
                    value: viewModel.syncStatus.settings.enabled ? "GitHub 同期 ON" : "ローカル保存",
                    subtitle: "無操作 \(viewModel.snapshot.idleTimeoutSeconds / 60)分 / API :\(viewModel.serverPort)",
                    accent: viewModel.serverRunning ? .purple : .red
                )
            }

            HStack(spacing: 8) {
                Text("プロジェクト一覧 (\(displayedProjects.count)/\(viewModel.snapshot.projects.count))")
                    .font(.title3.bold())

                Spacer()

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("検索...", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .frame(width: 130)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))

                Picker("並び替え", selection: $sortMode) {
                    ForEach(ProjectSortMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 120)

                if !viewModel.snapshot.activeSessions.isEmpty {
                    Button("すべて停止") {
                        viewModel.stopAll()
                    }
                    .tint(.red)
                }
                Button {
                    showingCreateSheet = true
                } label: {
                    Label("新規プロジェクト", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }

            if viewModel.snapshot.projects.isEmpty {
                ContentUnavailableView(
                    "プロジェクトがまだありません",
                    systemImage: "timer",
                    description: Text("「新規プロジェクト」から追加するか、AI から作業を開始すると自動で登録されます。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if displayedProjects.isEmpty {
                ContentUnavailableView(
                    "一致するプロジェクトがありません",
                    systemImage: "magnifyingglass",
                    description: Text("検索条件「\(searchText)」をクリアすると全件表示されます。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(displayedProjects) { summary in
                        projectRow(summary)
                            .listRowInsets(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
                    }
                }
                .listStyle(.inset)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                )
            }
        }
    }

    private func stopBannerTitle(_ reason: StopReason) -> String {
        switch reason {
        case .sleep: return "スリープにより自動停止したプロジェクトがあります"
        case .screenLock: return "画面ロックにより自動停止したプロジェクトがあります"
        default: return "無操作により自動停止したプロジェクトがあります"
        }
    }

    private var activeSubtitle: String {
        let aiCount = viewModel.snapshot.activeSessions.filter(\.isAIWorking).count
        if viewModel.snapshot.activeSessions.isEmpty {
            return "待機中"
        }
        if aiCount > 0 {
            return "うち AI 作業中 \(aiCount) 件"
        }
        return "手動 / 自動継続計測中"
    }

    private func summaryCard(title: String, value: String, subtitle: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(accent)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func projectRow(_ summary: ProjectSummary) -> some View {
        let ratio = CGFloat(summary.totalSeconds) / CGFloat(maxProjectSeconds)
        let grandShare = viewModel.snapshot.grandTotalSeconds > 0
            ? Int(round(Double(summary.totalSeconds) / Double(viewModel.snapshot.grandTotalSeconds) * 100))
            : 0

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(hex: summary.project.colorHex))
                    .frame(width: 5, height: 38)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(summary.project.name)
                            .font(.headline)
                        if summary.isRunning {
                            Text(summary.isAIWorking ? "AI稼働中" : "計測中")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background((summary.isAIWorking ? Color.purple : Color.green).opacity(0.18), in: Capsule())
                                .foregroundStyle(summary.isAIWorking ? .purple : .green)
                        } else if let lastUsed = summary.lastUsedAt {
                            Text("最終: \(relativeLastUsed(lastUsed))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 8) {
                        if !summary.project.workspacePaths.isEmpty {
                            Label("\(summary.project.workspacePaths.count) フォルダ", systemImage: "folder")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if !summary.project.associatedApps.isEmpty {
                            Label(summary.project.associatedApps.joined(separator: ", "), systemImage: "app.badge")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if !summary.project.keywords.isEmpty {
                            Label(summary.project.keywords.joined(separator: ", "), systemImage: "tag")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if summary.isRunning {
                            Text("今回: \(summary.formattedActiveElapsed)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(summary.formattedTotal)
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                    if viewModel.snapshot.grandTotalSeconds > 0 {
                        Text("全体の \(grandShare)%")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 100, alignment: .trailing)

                HStack(spacing: 6) {
                    Button {
                        viewModel.toggleProject(id: summary.id)
                    } label: {
                        Label(summary.isRunning ? "停止" : "開始", systemImage: summary.isRunning ? "stop.fill" : "play.fill")
                            .frame(minWidth: 56)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(summary.isRunning ? .red : .accentColor)
                    .controlSize(.small)

                    if !summary.isRunning && !viewModel.snapshot.activeSessions.isEmpty {
                        Button {
                            viewModel.switchExclusive(to: summary.id)
                        } label: {
                            Image(systemName: "arrow.triangle.swap")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("他を止めてこのプロジェクトに切替")
                    }

                    Button {
                        editingProject = summary.project
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("編集")

                    Button(role: .destructive) {
                        deletingProject = summary.project
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("削除")
                }
            }

            // Inline proportional bar so every project's cumulative effort is visually comparable without relying on color alone
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.secondary.opacity(0.12))
                    if summary.totalSeconds > 0 {
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(Color(hex: summary.project.colorHex).opacity(0.78))
                            .frame(width: max(3, geo.size.width * ratio))
                    }
                }
            }
            .frame(height: 5)
            .padding(.leading, 17)
        }
    }

    private func relativeLastUsed(_ date: Date) -> String {
        let diff = Date().timeIntervalSince(date)
        if diff < 60 { return "たった今" }
        if diff < 3600 { return "\(Int(diff / 60))分前" }
        if diff < 86400 { return "\(Int(diff / 3600))時間前" }
        let df = DateFormatter()
        df.dateFormat = "MM/dd HH:mm"
        return df.string(from: date)
    }
}
