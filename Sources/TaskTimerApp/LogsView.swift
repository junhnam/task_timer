import SwiftUI
import TaskTimerCore

enum LogPeriodMode: String, CaseIterable, Identifiable {
    case day = "日別"
    case week = "週別 (7日)"
    case month = "月別"

    var id: String { rawValue }
}

struct LogsView: View {
    @Bindable var viewModel: AppViewModel

    @State private var mode: LogPeriodMode = .week
    @State private var anchorDate: Date = Date()
    @State private var filterProjectId: UUID? = nil
    @State private var showingAddSession = false
    @State private var editingEntry: SessionLogEntry?
    @State private var deletingEntry: SessionLogEntry?

    private var dateRange: (start: Date, end: Date) {
        let cal = Calendar.current
        let anchorDay = cal.startOfDay(for: anchorDate)
        switch mode {
        case .day:
            return (anchorDay, anchorDay)
        case .week:
            let start = cal.date(byAdding: .day, value: -6, to: anchorDay) ?? anchorDay
            return (start, anchorDay)
        case .month:
            let comps = cal.dateComponents([.year, .month], from: anchorDay)
            let start = cal.date(from: comps) ?? anchorDay
            let nextMonth = cal.date(byAdding: .month, value: 1, to: start) ?? start
            let end = cal.date(byAdding: .day, value: -1, to: nextMonth) ?? anchorDay
            return (start, end)
        }
    }

    private var report: LogsReport {
        _ = viewModel.dataVersion
        _ = viewModel.snapshot.generatedAt
        let r = dateRange
        return viewModel.fetchLogs(from: r.start, toInclusive: r.end, projectId: filterProjectId)
    }

    var body: some View {
        let currentReport = report
        VStack(alignment: .leading, spacing: 14) {
            // Controls bar
            HStack(spacing: 10) {
                Picker("期間", selection: $mode) {
                    ForEach(LogPeriodMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)

                HStack(spacing: 4) {
                    Button { shiftRange(-1) } label: {
                        Image(systemName: "chevron.left")
                    }
                    .controlSize(.small)

                    Button("今日") {
                        anchorDate = Date()
                    }
                    .controlSize(.small)

                    Button { shiftRange(1) } label: {
                        Image(systemName: "chevron.right")
                    }
                    .controlSize(.small)
                }

                Text(periodLabel(currentReport))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                Spacer()

                Picker("プロジェクト", selection: $filterProjectId) {
                    Text("全プロジェクト").tag(UUID?.none)
                    ForEach(viewModel.snapshot.projects) { item in
                        Text(item.project.name).tag(UUID?.some(item.project.id))
                    }
                }
                .labelsHidden()
                .frame(width: 150)

                Button {
                    showingAddSession = true
                } label: {
                    Label("ログ追加", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(viewModel.snapshot.projects.isEmpty)
            }

            // Period summary metrics
            HStack(spacing: 12) {
                metricCard(title: "期間合計（延べ）", value: currentReport.formattedTotal, accent: .accentColor)
                metricCard(title: "稼働日数", value: "\(currentReport.activeDays) 日", accent: .green)
                metricCard(title: "稼働日平均", value: currentReport.formattedAverageActiveDay, accent: .purple)
            }

            // Visualization: Stacked bar chart (week/month) or project breakdown (day)
            if mode == .day {
                projectBreakdownSection(currentReport)
            } else {
                dailyBarChartSection(currentReport)
            }

            // Bullet-point Task Summary for the selected period/day
            if !currentReport.taskSummaries.isEmpty {
                taskSummarySection(currentReport.taskSummaries)
            }

            // Session detail list
            HStack {
                Text("作業セッション明細 (\(currentReport.sessions.count) 件)")
                    .font(.subheadline.bold())
                Spacer()
                if mode != .day {
                    Text("棒グラフの日付をクリックすると日別表示に切替できます")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if currentReport.sessions.isEmpty {
                ContentUnavailableView(
                    "この期間の作業ログはありません",
                    systemImage: "calendar.badge.clock",
                    description: Text("タイマーを計測するか「ログ追加」から記録できます。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(currentReport.sessions) { entry in
                        sessionRow(entry)
                            .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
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
        .sheet(isPresented: $showingAddSession) {
            SessionEditorSheet(
                projects: viewModel.snapshot.projects.map(\.project),
                defaultDate: mode == .day ? anchorDate : Date()
            ) { projectId, start, end, items in
                viewModel.addManualSession(projectId: projectId, startedAt: start, endedAt: end, note: nil, summaryItems: items)
            }
        }
        .sheet(item: $editingEntry) { entry in
            SessionEditorSheet(
                projects: viewModel.snapshot.projects.map(\.project),
                existingEntry: entry
            ) { projectId, start, end, items in
                viewModel.updateSession(
                    sessionId: entry.id,
                    projectId: projectId,
                    startedAt: entry.isRunning ? nil : start,
                    endedAt: entry.isRunning ? nil : end,
                    note: nil,
                    summaryItems: items
                )
            }
        }
        .confirmationDialog(
            "この作業ログを削除しますか？",
            isPresented: Binding(
                get: { deletingEntry != nil },
                set: { if !$0 { deletingEntry = nil } }
            ),
            presenting: deletingEntry
        ) { entry in
            Button("削除する", role: .destructive) {
                viewModel.deleteSession(sessionId: entry.id)
                deletingEntry = nil
            }
            Button("キャンセル", role: .cancel) {
                deletingEntry = nil
            }
        } message: { entry in
            Text("\(entry.projectName)（\(entry.formattedDuration)）のセッション記録を削除します。")
        }
    }

    private func shiftRange(_ delta: Int) {
        let cal = Calendar.current
        switch mode {
        case .day:
            anchorDate = cal.date(byAdding: .day, value: delta, to: anchorDate) ?? anchorDate
        case .week:
            anchorDate = cal.date(byAdding: .day, value: delta * 7, to: anchorDate) ?? anchorDate
        case .month:
            anchorDate = cal.date(byAdding: .month, value: delta, to: anchorDate) ?? anchorDate
        }
    }

    private func periodLabel(_ report: LogsReport) -> String {
        if report.fromDateKey == report.toDateKey {
            return report.fromDateKey
        }
        return "\(report.fromDateKey) 〜 \(report.toDateKey)"
    }

    private func metricCard(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(accent)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func dailyBarChartSection(_ report: LogsReport) -> some View {
        let maxSeconds = max(1, report.dailySummaries.map(\.totalSeconds).max() ?? 1)
        let compact = report.dailySummaries.count > 14

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: compact ? 3 : 8) {
                ForEach(report.dailySummaries) { day in
                    VStack(spacing: 4) {
                        if !compact && day.totalSeconds > 0 {
                            Text(shortDuration(day.totalSeconds))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        GeometryReader { geo in
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                let totalRatio = CGFloat(day.totalSeconds) / CGFloat(maxSeconds)
                                let totalHeight = day.totalSeconds > 0 ? max(4, geo.size.height * totalRatio) : 2
                                VStack(spacing: 1) {
                                    ForEach(day.byProject) { seg in
                                        let segHeight = totalHeight * (CGFloat(seg.totalSeconds) / CGFloat(max(1, day.totalSeconds)))
                                        Rectangle()
                                            .fill(Color(hex: seg.colorHex))
                                            .frame(height: max(2, segHeight))
                                    }
                                }
                                .frame(height: day.totalSeconds > 0 ? totalHeight : 2)
                                .background(day.totalSeconds > 0 ? Color.clear : Color.secondary.opacity(0.18))
                                .clipShape(RoundedRectangle(cornerRadius: compact ? 2 : 4))
                            }
                        }
                        .frame(height: 82)

                        Text(shortDayLabel(day.dateKey, compact: compact))
                            .font(.system(size: compact ? 8 : 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        anchorDate = day.date
                        mode = .day
                    }
                    .help("\(day.dateKey): \(day.formattedTotal)")
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))

            // Legend for top projects in period
            if !report.projectTotals.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(report.projectTotals) { item in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Color(hex: item.colorHex))
                                    .frame(width: 8, height: 8)
                                Text("\(item.projectName) \(item.formattedTotal)")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func projectBreakdownSection(_ report: LogsReport) -> some View {
        let total = max(1, report.totalSeconds)
        return VStack(alignment: .leading, spacing: 6) {
            if report.projectTotals.isEmpty {
                Text("プロジェクト別の記録はまだありません")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
            } else {
                ForEach(report.projectTotals) { item in
                    let pct = Int(round(Double(item.totalSeconds) / Double(total) * 100))
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color(hex: item.colorHex))
                            .frame(width: 8, height: 8)
                        Text(item.projectName)
                            .font(.caption.weight(.medium))
                            .frame(width: 130, alignment: .leading)
                            .lineLimit(1)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.secondary.opacity(0.15))
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color(hex: item.colorHex))
                                    .frame(width: max(4, geo.size.width * CGFloat(item.totalSeconds) / CGFloat(total)))
                            }
                        }
                        .frame(height: 10)
                        Text("\(item.formattedTotal) (\(pct)%)")
                            .font(.system(.caption, design: .monospaced))
                            .monospacedDigit()
                            .frame(width: 110, alignment: .trailing)
                    }
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }

    private func taskSummarySection(_ groups: [ProjectTaskSummaryGroup]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(mode == .day ? "この日のタスク内容サマリ" : "期間のタスク内容サマリ")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(Color(hex: group.colorHex))
                                    .frame(width: 7, height: 7)
                                Text(group.projectName)
                                    .font(.caption.weight(.semibold))
                            }
                            ForEach(group.items, id: \.self) { bullet in
                                Text("・\(bullet)")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .padding(.leading, 12)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 90)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }

    private func sessionRow(_ entry: SessionLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(hex: entry.colorHex))
                    .frame(width: 4, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.projectName)
                            .font(.subheadline.weight(.semibold))
                        Text(triggerBadgeLabel(entry.session.triggerSource))
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                        if let reason = entry.session.stopReason {
                            Text(stopReasonLabel(reason))
                                .font(.system(size: 10))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                                .foregroundStyle(.secondary)
                        } else if entry.isRunning {
                            Text("計測中")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.2), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }

                    Text(timeRangeLabel(entry.session))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(entry.formattedDuration)
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .monospacedDigit()

                Button {
                    editingEntry = entry
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("編集・タスクサマリ追記")

                Button(role: .destructive) {
                    deletingEntry = entry
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("削除")
            }

            if !entry.summaryItems.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(entry.summaryItems, id: \.self) { bullet in
                        Text("・\(bullet)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 14)
            }
        }
    }

    private func shortDayLabel(_ key: String, compact: Bool) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 3 else { return key }
        if compact {
            return String(parts[2])
        }
        return "\(parts[1])/\(parts[2])"
    }

    private func shortDuration(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        if h > 0 { return "\(h)h\(m)m" }
        if m > 0 { return "\(m)m" }
        return "\(seconds)s"
    }

    private func timeRangeLabel(_ session: TimeSession) -> String {
        let df = DateFormatter()
        df.dateFormat = "MM/dd HH:mm:ss"
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm:ss"
        let start = df.string(from: session.startedAt)
        let end = session.endedAt.map { tf.string(from: $0) } ?? "計測中"
        return "\(start) 〜 \(end)"
    }

    private func triggerBadgeLabel(_ source: TriggerSource) -> String {
        switch source {
        case .manual: return "手動"
        case .aiHook: return "AIフック"
        case .aiMcp: return "AI判定"
        case .autoResume: return "自動再開"
        case .appSwitch: return "アプリ連携"
        }
    }

    private func stopReasonLabel(_ reason: StopReason) -> String {
        switch reason {
        case .manual: return "手動停止"
        case .idleTimeout: return "無操作停止"
        case .sleep: return "スリープ停止"
        case .screenLock: return "画面ロック停止"
        case .switched: return "切替停止"
        case .crashRecovery: return "復旧クローズ"
        }
    }
}
