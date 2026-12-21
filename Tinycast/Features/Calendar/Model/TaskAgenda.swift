import Foundation

/// One day of the agenda: the meetings and the tasks that share a date.
struct AgendaDayGroup: Identifiable, Equatable, Sendable {
    let day: MeetingDay
    let meetings: [MeetingEvent]
    let tasks: [AgendaTask]

    var id: MeetingDay { day }
}

/// Everything the calendar popover shows: what is late, then the days ahead.
struct CalendarAgenda: Equatable, Sendable {
    let overdueTasks: [AgendaTask]
    let days: [AgendaDayGroup]

    var isEmpty: Bool { overdueTasks.isEmpty && days.isEmpty }
}

/// The menu bar's task count, worded exactly as the label shows it.
struct TaskMenuBarSummary: Equatable, Sendable {
    let overdueCount: Int
    let todayCount: Int

    var totalCount: Int { overdueCount + todayCount }
    var isEmpty: Bool { totalCount == 0 }

    var titleText: String? {
        if overdueCount > 0 { return "\(overdueCount) overdue" }
        if todayCount == 1 { return "1 task today" }
        if todayCount > 1 { return "\(todayCount) tasks today" }
        return nil
    }

    var sfSymbol: String { "checklist" }
}

enum TaskAgenda {
    static func combined(
        meetings: [MeetingEvent], tasks: [AgendaTask], span: MeetingSpan, now: Date,
        calendar: Calendar
    ) -> CalendarAgenda {
        let today = TaskDay.today(now: now, calendar: calendar)
        let meetingGroups = MeetingDayGroup.grouping(
            UpcomingWindow.agenda(from: meetings, now: now), now: now, calendar: calendar)

        var overdue: [AgendaTask] = []
        var tasksByDay: [MeetingDay: [AgendaTask]] = [:]
        for task in tasks {
            guard let day = task.effectiveDay else { continue }
            if task.isOverdue(relativeTo: today) {
                overdue.append(task)
                continue
            }
            guard let offset = day.dayOffset(from: now, calendar: calendar), offset >= 0,
                offset < span.rawValue, let meetingDay = day.meetingDay(now: now, calendar: calendar)
            else { continue }
            tasksByDay[meetingDay, default: []].append(task)
        }

        let meetingsByDay = Dictionary(
            meetingGroups.map { ($0.day, $0.meetings) }, uniquingKeysWith: { first, _ in first })
        let days =
            Set(meetingsByDay.keys)
            .union(tasksByDay.keys)
            .sorted { ($0.offset, $0.start) < ($1.offset, $1.start) }
            .map { day in
                AgendaDayGroup(
                    day: day, meetings: meetingsByDay[day] ?? [],
                    tasks: (tasksByDay[day] ?? []).sorted(by: precedes))
            }
        return CalendarAgenda(
            overdueTasks: overdue.sorted { precedesOverdue($0, $1, today: today) }, days: days)
    }

    static func menuBarSummary(
        from tasks: [AgendaTask], now: Date, calendar: Calendar
    ) -> TaskMenuBarSummary {
        let today = TaskDay.today(now: now, calendar: calendar)
        var overdue = 0
        var dueToday = 0
        for task in tasks {
            if task.isOverdue(relativeTo: today) {
                overdue += 1
            } else if task.effectiveDay == today {
                dueToday += 1
            }
        }
        return TaskMenuBarSummary(overdueCount: overdue, todayCount: dueToday)
    }

    // MARK: - Ordering

    private static func precedesOverdue(
        _ lhs: AgendaTask, _ rhs: AgendaTask, today: TaskDay
    ) -> Bool {
        let left = lhs.overdueDay(relativeTo: today)
        let right = rhs.overdueDay(relativeTo: today)
        if left != right {
            guard let left else { return true }
            guard let right else { return false }
            return left < right
        }
        return precedes(lhs, rhs)
    }

    /// Stable to the last tiebreak, because two lists can hold identically titled tasks.
    private static func precedes(_ lhs: AgendaTask, _ rhs: AgendaTask) -> Bool {
        let titles = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if titles != .orderedSame { return titles == .orderedAscending }
        let lists = lhs.listTitle.localizedCaseInsensitiveCompare(rhs.listTitle)
        if lists != .orderedSame { return lists == .orderedAscending }
        if lhs.id.listID != rhs.id.listID { return lhs.id.listID < rhs.id.listID }
        return lhs.id.taskID < rhs.id.taskID
    }
}
