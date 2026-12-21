import Foundation

/// A calendar date with no zone attached: a task's day must not move with a UTC offset.
struct TaskDay: Hashable, Comparable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    init?(year: Int, month: Int, day: Int) {
        guard Self.isReal(year: year, month: month, day: day) else { return nil }
        self.init(uncheckedYear: year, month: month, day: day)
    }

    /// Reads only the leading `YYYY-MM-DD`, so no zone conversion can shift the day.
    init?(rfc3339DatePrefix string: String) {
        let bytes = Array(string.utf8)
        guard bytes.count >= 10, bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"),
            let year = Self.number(bytes[0..<4]), let month = Self.number(bytes[5..<7]),
            let day = Self.number(bytes[8..<10])
        else { return nil }
        self.init(year: year, month: month, day: day)
    }

    /// A date the calendar has already resolved, so there is nothing left to reject.
    private init(uncheckedYear year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    static func today(now: Date, calendar: Calendar) -> TaskDay {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return TaskDay(
            uncheckedYear: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    func startOfDay(in calendar: Calendar) -> Date? {
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components) else { return nil }
        return calendar.startOfDay(for: date)
    }

    func dayOffset(from now: Date, calendar: Calendar) -> Int? {
        guard let start = startOfDay(in: calendar) else { return nil }
        let today = calendar.startOfDay(for: now)
        return calendar.dateComponents([.day], from: today, to: start).day
    }

    func shortLabel(calendar: Calendar) -> String {
        guard let date = startOfDay(in: calendar) else { return "\(year)-\(month)-\(day)" }
        return date.formatted(calendar.formatStyle.month(.abbreviated).day())
    }

    func meetingDay(now: Date, calendar: Calendar) -> MeetingDay? {
        guard let start = startOfDay(in: calendar),
            let offset = dayOffset(from: now, calendar: calendar), offset >= 0
        else { return nil }
        return MeetingDay(for: start, now: now, calendar: calendar)
    }

    static func < (lhs: TaskDay, rhs: TaskDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    // MARK: - Validation

    private static let gregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Round-tripped through Calendar, because it normalises 31 April into May instead of failing.
    private static func isReal(year: Int, month: Int, day: Int) -> Bool {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            return false
        }
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = gregorian.date(from: components) else { return false }
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return parts.year == year && parts.month == month && parts.day == day
    }

    private static func number(_ bytes: ArraySlice<UInt8>) -> Int? {
        var value = 0
        for byte in bytes {
            guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { return nil }
            value = value * 10 + Int(byte - UInt8(ascii: "0"))
        }
        return value
    }
}
