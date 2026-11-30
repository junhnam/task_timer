import SwiftUI
import TaskTimerCore

enum LogPeriodMode: String, CaseIterable, Identifiable {
    case day = "日別"
    case week = "週別 (7日)"
    case month = "月別"
    case all = "全期間"

    var id: String { rawValue }
}

struct LogsView: View {
    @Bindable var viewModel: AppViewModel

    @State private var mode: LogPeriodMode = .week
    @State private var anchorDate: Date = Date()
    @State private var filterProjectId: UUID? = nil
    @State private var hoveredProjectId: UUID? = nil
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
        case .all:
            return (anchorDay, anchorDay)
        }
    }

    private var report: LogsReport {
        _ = viewModel.dataVersion
        _ = viewModel.snapshot.generatedAt
        if mode == .all {
            return viewModel.fetchAllTimeLogs(projectId: filterProjectId)
        }
        let r = dateRange
        return viewModel.fetchLogs(from: r.start, toInclusive: r.end, projectId: filterProjectId)
    }

    /// In "all" mode with no project filter, include zero-second projects as well so NO project is ever omitted.
    private func allProjectsBreakdown(for currentReport: LogsReport) -> [ProjectPeriodTotal] {
        guard mode == .all && filterProjectId == nil else {
            return currentReport.projectTotals
        }
        var existingIds = Set(currentReport.projectTotals.compactMap(\.projectId))
        var merged = currentReport.projectTotals
        for summary in viewModel.snapshot.projects where !existingIds.contains(summary.id) {
            existingIds.insert(summary.id)
            merged.append(
                ProjectPeriodTotal(
                    projectId: summary.id,
                    projectName: summary.project.name,
                    colorHex: summary.project.colorHex,
                    totalSeconds: 0
                )
            )
        }
        return merged
    }

    var body: some View {
        let currentReport = report
        VStack(alignment: .leading, spacing: 12) {
            // Controls bar
            HStack(spacing: 8) {
                Picker("期間", selection: $mode) {
                    ForEach(LogPeriodMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)

                if mode != .all {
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
                }

                Text(periodLabel(currentReport))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Picker("プロジェクト", selection: $filterProjectId) {
                    Text("全プロジェクト (\(viewModel.snapshot.projects.count))").tag(UUID?.none)
                    ForEach(viewModel.snapshot.projects) { item in
                        Text(item.project.name).tag(UUID?.some(item.project.id))
                    }
                }
                .labelsHidden()
                .frame(width: 165)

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

            // Visualization:
            // - Day & All-time: Full scrollable horizontal bar chart comparing ALL projects with explicit name labels (never color-dependent, never omitted)
            // - Week & Month: Daily stacked bar chart with hover-highlight & full tooltip + scrollable labeled project breakdown bars below
            if mode == .day || mode == .all {
                projectBreakdownSection(
                    items: allProjectsBreakdown(for: currentReport),
                    totalSeconds: currentReport.totalSeconds,
                    maxHeight: 190,
                    title: mode == .all ? "全プロジェクト累計グラフ（全件表示・クリックで絞り込み）" : "この日のプロジェクト別内訳（クリックで絞り込み）"
                )
            } else {
                dailyBarChartSection(currentReport)
                if !currentReport.projectTotals.isEmpty {
                    projectBreakdownSection(
                        items: currentReport.projectTotals,
                        totalSeconds: currentReport.totalSeconds,
                        maxHeight: 105,
                        title: "期間内のプロジェクト別内訳（ホバーで棒グラフをハイライト・クリックで絞り込み）"
                    )
                }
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
                if filterProjectId != nil {
                    Button("絞り込みを解除") {
                        filterProjectId = nil
                    }
                    .controlSize(.mini)
                } else if mode == .week || mode == .month {
                    Text("棒グラフの日付クリックで日別表示")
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
        case .all:
            break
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
                .font(.system(size: 19, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(accent)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func dailyBarChartSection(_ report: LogsReport) -> some View {
        let maxSeconds = max(1, report.dailySummaries.map(\.totalSeconds).max() ?? 1)
        let compact = report.dailySummaries.count > 14

        return HStack(alignment: .bottom, spacing: compact ? 3 : 8) {
            ForEach(report.dailySummaries) { day in
                VStack(spacing: 3) {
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
                            // Proportional segment rendering that NEVER overflows even with 20+ projects in one day
                            VStack(spacing: 0) {
                                ForEach(day.byProject) { seg in
                                    let segRatio = CGFloat(seg.totalSeconds) / CGFloat(max(1, day.totalSeconds))
                                    let isDimmed = hoveredProjectId != nil && seg.projectId != hoveredProjectId
                                    Rectangle()
                                        .fill(Color(hex: seg.colorHex).opacity(isDimmed ? 0.2 : 1.0))
                                        .frame(height: max(0.5, totalHeight * segRatio))
                                }
                            }
                            .frame(height: day.totalSeconds > 0 ? totalHeight : 2)
                            .background(day.totalSeconds > 0 ? Color.clear : Color.secondary.opacity(0.18))
                            .clipShape(RoundedRectangle(cornerRadius: compact ? 2 : 4))
                        }
                    }
                    .frame(height: 76)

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
                .help(dayTooltip(day))
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }

    private func dayTooltip(_ day: DailyLogSummary) -> String {
        guard day.totalSeconds > 0 else {
            return "\(day.dateKey): 記録なし"
        }
        let header = "\(day.dateKey)  合計 \(day.formattedTotal)"
        let lines = day.byProject.map { "・\($0.projectName): \($0.formattedTotal)" }
        return ([header] + lines).joined(separator: "\n")
    }

    private func projectBreakdownSection(
        items: [ProjectPeriodTotal],
        totalSeconds: Int,
        maxHeight: CGFloat,
        title: String
    ) -> some View {
        let maxItemSeconds = max(1, items.map(\.totalSeconds).max() ?? 1)
        let denomTotal = max(1, totalSeconds)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(title) (\(items.count)件)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if items.isEmpty {
                Text("プロジェクト別の記録はまだありません")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(items) { item in
                            let pct = totalSeconds > 0
                                ? Int(round(Double(item.totalSeconds) / Double(denomTotal) * 100))
                                : 0
                            let isSelected = (filterProjectId != nil && filterProjectId == item.projectId)
                            let isHovered = (hoveredProjectId != nil && hoveredProjectId == item.projectId)

                            HStack(spacing: 8) {
                                // Initial badge + color dot: clearly identifiable even when palette wraps across dozens of projects
                                Text(projectInitial(item.projectName))
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .frame(width: 18, height: 18)
                                    .background(Color(hex: item.colorHex), in: RoundedRectangle(cornerRadius: 4))

                                Text(item.projectName)
                                    .font(.caption.weight(isSelected || isHovered ? .bold : .medium))
                                    .frame(width: 145, alignment: .leading)
                                    .lineLimit(1)

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 4)
                                            .fill(Color.secondary.opacity(0.14))
                                        if item.totalSeconds > 0 {
                                            RoundedRectangle(cornerRadius: 4)
                                                .fill(Color(hex: item.colorHex))
                                                .frame(width: max(4, geo.size.width * CGFloat(item.totalSeconds) / CGFloat(maxItemSeconds)))
                                        }
                                    }
                                }
                                .frame(height: 10)

                                Text("\(item.formattedTotal) (\(pct)%)")
                                    .font(.system(.caption, design: .monospaced))
                                    .monospacedDigit()
                                    .frame(width: 112, alignment: .trailing)
                            }
                            .padding(.vertical, 2)
                            .padding(.horizontal, 4)
                            .background(
                                (isSelected || isHovered) ? Color.accentColor.opacity(0.1) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                hoveredProjectId = hovering ? item.projectId : nil
                            }
                            .onTapGesture {
                                if let pid = item.projectId {
                                    filterProjectId = (filterProjectId == pid) ? nil : pid
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: maxHeight)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }

    private func projectInitial(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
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
            .frame(maxHeight: 80)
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
