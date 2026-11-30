import Foundation

public enum LogAnalytics {
    public static func dateKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    public static func parseDateKey(_ key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        return calendar.date(from: comps)
    }

    /// Extracts concise task summary bullet candidates from shell commands (git commit, gh pr create, gh repo create).
    public static func extractTaskSummary(fromCommand command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. gh pr create --title "..." / -t "..."
        if trimmed.contains("gh pr create") {
            if let title = extractFlagValue(from: trimmed, flags: ["--title", "-t"]) {
                return "PR: \(title)"
            }
        }

        // 2. git commit -m "..." / -am "..."
        if trimmed.contains("git") && trimmed.contains("commit") {
            if let msg = extractFlagValue(from: trimmed, flags: ["-m", "-am", "--message"]) {
                let firstLine = msg.components(separatedBy: .newlines).first ?? msg
                return "Commit: \(firstLine.prefix(80))"
            }
        }

        // 3. gh repo create <name>
        if let range = trimmed.range(of: "gh repo create ") {
            let rest = trimmed[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if let repoName = rest.split(separator: " ").first, !repoName.hasPrefix("-") {
                return "GitHub repo作成: \(repoName)"
            }
        }

        return nil
    }

    /// Extracts a concise single-line task summary candidate from a user prompt (ignoring trivial short replies).
    public static func extractTaskSummary(fromPrompt prompt: String) -> String? {
        let cleaned = prompt
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("/") }) ?? ""

        // Ignore short acknowledgements or generic replies
        let trivialPhrases: Set<String> = [
            "はい、おねがいします。", "はい、お願いします。", "はいお願いします",
            "修正をお願いします。", "修正をお願いします", "お願いします。", "お願いします",
            "ありがとう", "ありがとうございます", "ありがとうございます。",
            "pushして", "ok", "okay", "yes", "done", "continue", "続けて", "一旦続けてください。"
        ]
        guard cleaned.count >= 14, !trivialPhrases.contains(cleaned.lowercased()) else {
            return nil
        }
        let limit = 60
        if cleaned.count > limit {
            return String(cleaned.prefix(limit)) + "…"
        }
        return cleaned
    }

    private static func extractFlagValue(from text: String, flags: [String]) -> String? {
        for flag in flags {
            let patterns = [
                "\(NSRegularExpression.escapedPattern(for: flag))\\s+\"([^\"]+)\"",
                "\(NSRegularExpression.escapedPattern(for: flag))\\s+'([^']+)'"
            ]
            for pattern in patterns {
                if let regex = try? NSRegularExpression(pattern: pattern),
                   let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                   match.numberOfRanges >= 2,
                   let valueRange = Range(match.range(at: 1), in: text) {
                    let val = String(text[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !val.isEmpty { return val }
                }
            }
        }
        return nil
    }

    /// Builds a complete date-range log report, accurately splitting midnight-crossing sessions per calendar day
    /// and aggregating per-project bullet-point task summaries.
    public static func buildReport(
        from startDate: Date,
        toInclusive endDate: Date,
        sessions: [TimeSession],
        projects: [Project],
        now: Date,
        calendar: Calendar = .current
    ) -> LogsReport {
        let rangeStart = calendar.startOfDay(for: min(startDate, endDate))
        let lastDayStart = calendar.startOfDay(for: max(startDate, endDate))
        let rangeEndExclusive = calendar.date(byAdding: .day, value: 1, to: lastDayStart) ?? lastDayStart.addingTimeInterval(86400)

        let projectMap = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })

        let spanDays = calendar.dateComponents([.day], from: rangeStart, to: rangeEndExclusive).day ?? 0
        let fillEmptyDays = spanDays <= 366

        var dayStarts: [Date] = []
        if fillEmptyDays {
            var cursor = rangeStart
            while cursor < rangeEndExclusive {
                dayStarts.append(cursor)
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
            }
        }

        var dailyProjectSeconds: [String: [UUID?: Int]] = [:]
        var dailySessionIds: [String: Set<UUID>] = [:]
        var dailySummaryBullets: [String: [UUID?: [String]]] = [:]
        var overallProjectSeconds: [UUID?: Int] = [:]
        var overallSummaryBullets: [UUID?: [String]] = [:]
        var entries: [SessionLogEntry] = []

        func appendUniqueBullets(_ bullets: [String], into map: inout [UUID?: [String]], projectId: UUID?) {
            guard !bullets.isEmpty else { return }
            var current = map[projectId] ?? []
            for item in bullets {
                let clean = item.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty && !current.contains(clean) {
                    current.append(clean)
                }
            }
            map[projectId] = current
        }

        for session in sessions {
            let isRunning = (session.endedAt == nil)
            let sessionStart = session.startedAt
            let sessionEnd: Date = session.endedAt.map { max(sessionStart, $0) } ?? max(sessionStart, now)

            let clippedStart = max(sessionStart, rangeStart)
            let clippedEnd = min(sessionEnd, rangeEndExclusive)
            let sessionBullets = session.effectiveSummaryItems

            guard clippedEnd > clippedStart else {
                if sessionStart >= rangeStart && sessionStart < rangeEndExclusive {
                    let key = dateKey(for: sessionStart, calendar: calendar)
                    dailySessionIds[key, default: []].insert(session.id)
                    var dayBullets = dailySummaryBullets[key] ?? [:]
                    appendUniqueBullets(sessionBullets, into: &dayBullets, projectId: session.projectId)
                    dailySummaryBullets[key] = dayBullets
                    appendUniqueBullets(sessionBullets, into: &overallSummaryBullets, projectId: session.projectId)

                    let proj = session.projectId.flatMap { projectMap[$0] }
                    entries.append(
                        SessionLogEntry(
                            session: session,
                            projectName: proj?.name ?? (session.isPending ? "AI判定中" : "未分類"),
                            colorHex: proj?.colorHex ?? "#6B7280",
                            effectiveDurationSeconds: 0,
                            isRunning: isRunning
                        )
                    )
                }
                continue
            }

            var segStart = clippedStart
            var totalClippedSeconds = 0
            while segStart < clippedEnd {
                let dayStart = calendar.startOfDay(for: segStart)
                let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
                let segEnd = min(clippedEnd, nextDayStart)
                let segSeconds = max(0, Int(floor(segEnd.timeIntervalSince(segStart))))
                let key = dateKey(for: dayStart, calendar: calendar)
                if segSeconds > 0 {
                    dailyProjectSeconds[key, default: [:]][session.projectId, default: 0] += segSeconds
                    overallProjectSeconds[session.projectId, default: 0] += segSeconds
                    totalClippedSeconds += segSeconds
                }
                dailySessionIds[key, default: []].insert(session.id)
                var dayBullets = dailySummaryBullets[key] ?? [:]
                appendUniqueBullets(sessionBullets, into: &dayBullets, projectId: session.projectId)
                dailySummaryBullets[key] = dayBullets
                segStart = segEnd
            }

            appendUniqueBullets(sessionBullets, into: &overallSummaryBullets, projectId: session.projectId)

            let proj = session.projectId.flatMap { projectMap[$0] }
            entries.append(
                SessionLogEntry(
                    session: session,
                    projectName: proj?.name ?? (session.isPending ? "AI判定中" : "未分類"),
                    colorHex: proj?.colorHex ?? "#6B7280",
                    effectiveDurationSeconds: totalClippedSeconds,
                    isRunning: isRunning
                )
            )
        }

        func makeProjectTotal(projectId: UUID?, seconds: Int) -> ProjectPeriodTotal {
            if let pid = projectId, let proj = projectMap[pid] {
                return ProjectPeriodTotal(projectId: pid, projectName: proj.name, colorHex: proj.colorHex, totalSeconds: seconds)
            }
            return ProjectPeriodTotal(projectId: projectId, projectName: "未分類", colorHex: "#6B7280", totalSeconds: seconds)
        }

        func makeSummaryGroups(_ map: [UUID?: [String]], orderMap: [UUID?: Int]) -> [ProjectTaskSummaryGroup] {
            map.compactMap { pid, items -> ProjectTaskSummaryGroup? in
                guard !items.isEmpty else { return nil }
                if let pid, let proj = projectMap[pid] {
                    return ProjectTaskSummaryGroup(projectId: pid, projectName: proj.name, colorHex: proj.colorHex, items: items)
                }
                return ProjectTaskSummaryGroup(projectId: pid, projectName: "未分類", colorHex: "#6B7280", items: items)
            }.sorted { (orderMap[$0.projectId] ?? 0) > (orderMap[$1.projectId] ?? 0) }
        }

        if !fillEmptyDays {
            let activeKeys = Set(dailyProjectSeconds.keys).union(dailySessionIds.keys).sorted()
            dayStarts = activeKeys.compactMap { parseDateKey($0, calendar: calendar) }
        }

        var dailySummaries: [DailyLogSummary] = []
        var grandPeriodSeconds = 0
        var activeDays = 0

        for dayStart in dayStarts {
            let key = dateKey(for: dayStart, calendar: calendar)
            let byProjMap = dailyProjectSeconds[key] ?? [:]
            let byProject = byProjMap
                .map { makeProjectTotal(projectId: $0.key, seconds: $0.value) }
                .sorted { $0.totalSeconds > $1.totalSeconds }
            let dayTotal = byProject.reduce(0) { $0 + $1.totalSeconds }
            if dayTotal > 0 {
                activeDays += 1
            }
            grandPeriodSeconds += dayTotal
            let daySummaryGroups = makeSummaryGroups(dailySummaryBullets[key] ?? [:], orderMap: byProjMap)
            dailySummaries.append(
                DailyLogSummary(
                    dateKey: key,
                    date: dayStart,
                    totalSeconds: dayTotal,
                    sessionCount: dailySessionIds[key]?.count ?? 0,
                    byProject: byProject,
                    taskSummaries: daySummaryGroups
                )
            )
        }

        let projectTotals = overallProjectSeconds
            .map { makeProjectTotal(projectId: $0.key, seconds: $0.value) }
            .sorted { $0.totalSeconds > $1.totalSeconds }

        let periodSummaryGroups = makeSummaryGroups(overallSummaryBullets, orderMap: overallProjectSeconds)
        let avgActiveDay = activeDays > 0 ? grandPeriodSeconds / activeDays : 0

        return LogsReport(
            fromDateKey: dateKey(for: rangeStart, calendar: calendar),
            toDateKey: dateKey(for: lastDayStart, calendar: calendar),
            totalSeconds: grandPeriodSeconds,
            activeDays: activeDays,
            averageActiveDaySeconds: avgActiveDay,
            dailySummaries: dailySummaries,
            projectTotals: projectTotals,
            taskSummaries: periodSummaryGroups,
            sessions: entries.sorted { $0.session.startedAt > $1.session.startedAt }
        )
    }
}
