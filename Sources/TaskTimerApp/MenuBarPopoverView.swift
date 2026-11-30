import AppKit
import SwiftUI
import TaskTimerCore

struct MenuBarPopoverView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.openWindow) private var openWindow

    @State private var quickProjectName: String = ""
    @State private var searchText: String = ""

    private var filteredProjects: [ProjectSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return viewModel.snapshot.projects }
        return viewModel.snapshot.projects.filter { summary in
            summary.project.name.lowercased().contains(query)
                || summary.project.keywords.contains(where: { $0.lowercased().contains(query) })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header with grand total & quick tabs
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("TaskTimer")
                        .font(.headline)
                    Text("延べ積み上げ: \(viewModel.snapshot.formattedGrandTotal)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("ログ") {
                    viewModel.selectedDashboardTab = .logs
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "dashboard")
                }
                .controlSize(.small)

                Button("一覧") {
                    viewModel.selectedDashboardTab = .projects
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "dashboard")
                }
                .controlSize(.small)
            }

            // Recent Auto-Resume Banner
            if let autoResumed = viewModel.recentAutoResume {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.circle.fill")
                            .foregroundStyle(.green)
                        Text(autoResumed.triggerSource == .appSwitch ? "関連アプリで自動開始" : "操作復帰で自動再開")
                            .font(.caption.bold())
                    }
                    Text(autoResumed.projectNames.joined(separator: " / "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Button("取り消す") {
                            viewModel.undoAutoResume(projectIds: autoResumed.projectIds)
                        }
                        .controlSize(.mini)
                        Button("OK") {
                            viewModel.dismissAutoResumeBanner()
                        }
                        .controlSize(.mini)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            // Resume Offer Banner
            if let offer = viewModel.snapshot.resumeOffer {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "bell.badge.fill")
                            .foregroundStyle(.orange)
                        Text(offerReasonLabel(offer.stopReason))
                            .font(.caption.bold())
                    }
                    Text(offer.projectNames.joined(separator: " / "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        Button("再開する") {
                            viewModel.resumeFromOffer()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("閉じる") {
                            viewModel.dismissResumeOffer()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            // Active Sessions Section
            if !viewModel.snapshot.activeSessions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("計測中 (\(viewModel.snapshot.activeSessions.count))")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("すべて停止") {
                            viewModel.stopAll()
                        }
                        .controlSize(.mini)
                    }

                    ForEach(viewModel.snapshot.activeSessions) { session in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color(hex: session.colorHex))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(session.projectName)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    if session.isAIWorking {
                                        Text("AI稼働中")
                                            .font(.system(size: 9, weight: .bold))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Color.purple.opacity(0.2), in: Capsule())
                                            .foregroundStyle(.purple)
                                    }
                                }
                                if let remaining = session.secondsUntilIdleStop {
                                    Text("待機中・自動停止まで \(formatCountdown(remaining))")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Text(session.formattedElapsed)
                                .font(.system(.subheadline, design: .monospaced))
                                .monospacedDigit()
                            if let pid = session.projectId {
                                Button {
                                    viewModel.stopProject(id: pid)
                                } label: {
                                    Image(systemName: "stop.circle.fill")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                                .help("停止")
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            Divider()

            // Quick search when multiple projects exist (never omits any project)
            if viewModel.snapshot.projects.count >= 5 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("プロジェクトを検索 (\(viewModel.snapshot.projects.count)件)...", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }

            // Projects list (sorted: running first -> most recently used at top)
            if viewModel.snapshot.projects.isEmpty {
                Text("プロジェクトがまだありません。下から作成してください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else if filteredProjects.isEmpty {
                Text("「\(searchText)」に一致するプロジェクトはありません")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(filteredProjects) { summary in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(Color(hex: summary.project.colorHex))
                                    .frame(width: 8, height: 8)
                                Text(summary.project.name)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Spacer()
                                Text(summary.formattedTotal)
                                    .font(.system(.caption, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)

                                Button {
                                    viewModel.toggleProject(id: summary.id)
                                } label: {
                                    Image(systemName: summary.isRunning ? "stop.fill" : "play.fill")
                                        .frame(width: 14, height: 14)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .tint(summary.isRunning ? .red : .accentColor)
                                .help(summary.isRunning ? "停止" : "開始（並行稼働）")

                                if !summary.isRunning && !viewModel.snapshot.activeSessions.isEmpty {
                                    Button {
                                        viewModel.switchExclusive(to: summary.id)
                                    } label: {
                                        Image(systemName: "arrow.triangle.swap")
                                            .frame(width: 14, height: 14)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .help("他を止めてこのプロジェクトに切替")
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
                .frame(maxHeight: 240)
            }

            Divider()

            // Quick add project
            HStack(spacing: 6) {
                TextField("新しいプロジェクト名...", text: $quickProjectName)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit { addQuickProject() }

                Button("追加") {
                    addQuickProject()
                }
                .controlSize(.small)
                .disabled(quickProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack {
                HStack(spacing: 4) {
                    Circle()
                        .fill(viewModel.serverRunning ? Color.green : Color.red)
                        .frame(width: 6, height: 6)
                    Text(viewModel.serverRunning ? "API :\(viewModel.serverPort)" : "API停止")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("設定") {
                    viewModel.selectedDashboardTab = .settings
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "dashboard")
                }
                .controlSize(.mini)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Button("終了") {
                    viewModel.shutdown()
                    NSApp.terminate(nil)
                }
                .controlSize(.mini)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let m = clamped / 60
        let s = clamped % 60
        return String(format: "%d:%02d", m, s)
    }

    private func offerReasonLabel(_ reason: StopReason) -> String {
        switch reason {
        case .sleep: return "スリープで自動停止しました"
        case .screenLock: return "画面ロックで自動停止しました"
        default: return "無操作で自動停止しました"
        }
    }

    private func addQuickProject() {
        let trimmed = quickProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.createProject(name: trimmed)
        quickProjectName = ""
    }
}
