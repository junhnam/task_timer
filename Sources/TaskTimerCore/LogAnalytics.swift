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

    /// Builds a complete date-range log report, accurately splitting midnight-crossing sessions per calendar day.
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

        // Prepare empty buckets for every day in [rangeStart, lastDayStart]
        var dayStarts: [Date] = []
        var cursor = rangeStart
        while cursor < rangeEndExclusive {
            dayStarts.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }

        // Keyed by dateKey -> (projectId? -> seconds)
        var dailyProjectSeconds: [String: [UUID?: Int]] = [:]
        var dailySessionIds: [String: Set<UUID>] = [:]
        var overallProjectSeconds: [UUID?: Int] = [:]
        var entries: [SessionLogEntry] = []

        for session in sessions {
            let isRunning = (session.endedAt == nil)
            let sessionStart = session.startedAt
            let sessionEnd: Date
            if let ended = session.endedAt {
                // Respect stored duration when endedAt matches normal close
                sessionEnd = max(sessionStart, ended)
            } else {
                sessionEnd = max(sessionStart, now)
            }

            let clippedStart = max(sessionStart, rangeStart)
            let clippedEnd = min(sessionEnd, rangeEndExclusive)
            guard clippedEnd > clippedStart else {
                // Include 0-second sessions if they started inside the range
                if sessionStart >= rangeStart && sessionStart < rangeEndExclusive {
                    let key = dateKey(for: sessionStart, calendar: calendar)
                    dailySessionIds[key, default: []].insert(session.id)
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

            // Split [clippedStart, clippedEnd) across local midnight boundaries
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
                segStart = segEnd
            }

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
            dailySummaries.append(
                DailyLogSummary(
                    dateKey: key,
                    date: dayStart,
                    totalSeconds: dayTotal,
                    sessionCount: dailySessionIds[key]?.count ?? 0,
                    byProject: byProject
                )
            )
        }

        let projectTotals = overallProjectSeconds
            .map { makeProjectTotal(projectId: $0.key, seconds: $0.value) }
            .sorted { $0.totalSeconds > $1.totalSeconds }

        let avgActiveDay = activeDays > 0 ? grandPeriodSeconds / activeDays : 0

        return LogsReport(
            fromDateKey: dateKey(for: rangeStart, calendar: calendar),
            toDateKey: dateKey(for: lastDayStart, calendar: calendar),
            totalSeconds: grandPeriodSeconds,
            activeDays: activeDays,
            averageActiveDaySeconds: avgActiveDay,
            dailySummaries: dailySummaries,
            projectTotals: projectTotals,
            sessions: entries.sorted { $0.session.startedAt > $1.session.startedAt }
        )
    }
}
