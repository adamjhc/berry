import Foundation

public enum Scheduling {
    /// The next time a heartbeat is due after `last` (nil = never ran → due now).
    /// Returns nil if the schedule has no heartbeat at all.
    public static func nextHeartbeat(schedule: Schedule, last: Date?, calendar: Calendar = .current, now: Date = Date()) -> Date? {
        guard let last else {
            return (schedule.everyMinutes != nil || !schedule.dailyAt.isEmpty) ? now : nil
        }
        var candidates: [Date] = []
        if let m = schedule.everyMinutes, m > 0 {
            candidates.append(last.addingTimeInterval(TimeInterval(m * 60)))
        }
        if let daily = nextDaily(times: schedule.dailyAt, after: last, calendar: calendar) {
            candidates.append(daily)
        }
        return candidates.min()
    }

    /// The first "HH:mm" occurrence strictly after `date`.
    public static func nextDaily(times: [String], after date: Date, calendar: Calendar = .current) -> Date? {
        let parsed = times.compactMap(parseTime)
        guard !parsed.isEmpty else { return nil }
        var best: Date?
        for (h, m) in parsed {
            var comps = calendar.dateComponents([.year, .month, .day], from: date)
            comps.hour = h
            comps.minute = m
            comps.second = 0
            guard var candidate = calendar.date(from: comps) else { continue }
            if candidate <= date { candidate = calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate }
            if best == nil || candidate < best! { best = candidate }
        }
        return best
    }

    public static func parseTime(_ s: String) -> (Int, Int)? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return (h, m)
    }

    /// Clamp for schedule_next_wake: 1 minute to 7 days.
    public static func clampWakeMinutes(_ minutes: Double) -> Double {
        min(max(minutes, 1), 7 * 24 * 60)
    }
}
