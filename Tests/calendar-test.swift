// Meeting links, the agenda and menu-bar windows, day groups and span.
import Foundation

@main
@MainActor
struct CalendarTests {
    static var failures = 0
    static var passes = 0

    /// Injected everywhere a date is built, so no assertion depends on the machine's zone.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    static func main() {
        providerDetection()
        rejectsNonMeetingPages()
        fieldPrecedence()
        linkScanning()
        agendaFiltering()
        countdownStrings()
        dayBuckets()
        dayGroups()
        readSpan()
        menuBarWindow()
        menuBarDismissal()
        menuBarFiltering()
        menuBarToday()
        menuBarTitles()
        taskDayParsing()
        taskDayOffsets()
        taskDayZones()
        taskDayDST()
        agendaTaskOverdue()
        taskFeedDecoding()
        combinedAgenda()
        taskMenuBarSummary()
        oauthConfigParsing()

        print("\(passes)/\(passes + failures) passed")
        if failures > 0 { exit(1) }
    }

    // MARK: - Provider detection

    static func providerDetection() {
        expect(provider("https://us02web.zoom.us/j/8901234567") == .zoom, "a Zoom /j/ link is Zoom")
        expect(provider("https://zoom.us/w/123?pwd=xy") == .zoom, "a Zoom webinar link is Zoom")
        expect(provider("https://acme.zoomgov.com/j/55") == .zoom, "zoomgov is Zoom")
        expect(
            provider("https://meet.google.com/abc-defg-hij") == .googleMeet,
            "a Meet code is Google Meet")
        expect(
            provider("https://teams.microsoft.com/l/meetup-join/19%3ameeting_Zm8") == .teams,
            "a Teams meetup-join link is Teams")
        expect(provider("https://teams.live.com/meet/9312") == .teams, "a Teams personal link is Teams")
        expect(provider("https://acme.webex.com/acme/j.php?MTID=m1") == .webex, "a Webex site is Webex")
        expect(provider("https://meet.jit.si/DailyStandup") == .jitsi, "meet.jit.si is Jitsi")
        expect(provider("https://8x8.vc/room") == .jitsi, "8x8.vc is Jitsi")
        expect(provider("https://whereby.com/acme") == .whereby, "whereby.com is Whereby")
        expect(provider("https://chime.aws/1234567890") == .chime, "chime.aws is Amazon Chime")
        expect(
            provider("https://global.gotomeeting.com/join/123456789") == .gotoMeeting,
            "gotomeeting.com is GoTo Meeting")
        expect(provider("https://app.goto.com/meeting/xy") == .gotoMeeting, "app.goto.com is GoTo")
        expect(provider("https://bluejeans.com/123456") == .blueJeans, "bluejeans.com is BlueJeans")
        expect(provider("https://join.skype.com/abcdef") == .skype, "join.skype.com is Skype")
        expect(
            provider("https://example.com/rooms/standup") == .generic,
            "an unknown host is still a joinable link")
        expect(MeetingLink.detect(in: "no links here at all") == nil, "plain prose has no link")
        expect(
            MeetingLink.detect(in: "mailto:someone@example.com") == nil,
            "a mailto address is not a join link")
    }

    static func rejectsNonMeetingPages() {
        expect(
            MeetingLink.detect(in: "https://zoom.us/download") == nil,
            "a Zoom download page is not a meeting, and does not fall back to a bare link")
        expect(
            MeetingLink.detect(in: "https://meet.google.com/tel/123") == nil,
            "a Meet dial-in helper is not a meeting")
        expect(
            MeetingLink.detect(in: "https://teams.microsoft.com/downloads") == nil,
            "a Teams download page is not a meeting")
        expect(
            MeetingLink.detect(in: "Join: https://zoom.us/download or https://zoom.us/j/42")?.provider
                == .zoom,
            "a rejected page does not stop the real link being found")
    }

    // MARK: - Where the link comes from

    static func fieldPrecedence() {
        let link = MeetingLink.detect(fields: [
            "https://example.com/first", "https://meet.google.com/abc-defg-hij"
        ])
        expect(link?.provider == .googleMeet, "a named provider beats a bare link found earlier")
        let bare = MeetingLink.detect(fields: [nil, "https://example.com/room", "https://other.test/x"])
        expect(
            bare?.url.absoluteString == "https://example.com/room",
            "with no named provider the earliest bare link wins")
        expect(MeetingLink.detect(fields: [nil, nil]) == nil, "empty fields yield no link")
    }

    static func linkScanning() {
        expect(
            MeetingLink.detect(in: "Dial in (https://whereby.com/acme).")?.url.absoluteString
                == "https://whereby.com/acme",
            "trailing punctuation is not part of the URL")
        expect(
            MeetingLink.detect(in: "<a href=\"https://whereby.com/acme\">join</a>")?.url
                .absoluteString == "https://whereby.com/acme",
            "a quoted href yields the URL alone")
        expect(
            MeetingLink.detect(in: "line one\nhttps://whereby.com/acme\nline three")?.url
                .absoluteString == "https://whereby.com/acme",
            "a newline ends the URL")
        expect(
            MeetingLink.detect(in: "line one\r\nhttps://whereby.com/acme\r\nline three")?.url
                .absoluteString == "https://whereby.com/acme",
            "a CRLF line break ends the URL")
        expect(
            MeetingLink.detect(in: "HTTPS://WHEREBY.COM/Acme")?.provider == .whereby,
            "the scheme and host match case-insensitively")
    }

    // MARK: - The agenda

    static func agendaFiltering() {
        let events = [
            event(id: "late", start: 60), event(id: "early", start: 0),
            event(id: "allday", start: 30, isAllDay: true),
            event(id: "declined", start: 30, isDeclined: true)
        ]
        let agenda = UpcomingWindow.agenda(from: events, now: at(0))
        expect(agenda.map(\.id) == ["early", "late"], "the agenda is timed, accepted and in start order")

        let over = event(id: "over", start: 0, minutes: 30)
        expect(
            UpcomingWindow.agenda(from: [over], now: at(30)).isEmpty,
            "a meeting is off the agenda the moment it ends, the way it leaves the menu bar")
        expect(
            UpcomingWindow.agenda(from: [over], now: at(29)).map(\.id) == ["over"],
            "one still running stays, however long ago it started")
    }

    static func countdownStrings() {
        let start = at(60)
        expect(
            UpcomingWindow.countdown(to: start, now: start.addingTimeInterval(-240)) == "in 4 min",
            "four minutes out reads as in 4 min")
        expect(
            UpcomingWindow.countdown(to: start, now: start.addingTimeInterval(-60)) == "in 1 min",
            "one minute out reads as in 1 min")
        expect(
            UpcomingWindow.countdown(to: start, now: start.addingTimeInterval(-1)) == "in 1 min",
            "a partial minute rounds up rather than reading as now")
        expect(UpcomingWindow.countdown(to: start, now: start) == "Now", "the start reads as Now")
        expect(
            UpcomingWindow.countdown(to: start, now: start.addingTimeInterval(299)) == "Now",
            "the first five minutes after the start still read as Now")
        expect(
            UpcomingWindow.countdown(to: start, now: start.addingTimeInterval(301)) == "Now",
            "a started event stays Now outside the menu-bar-specific timer")
        expect(
            UpcomingWindow.countdown(to: start, now: start.addingTimeInterval(-70.5 * 60))
                == "in 1 hr 11 min",
            "a wait past the hour keeps its minutes rather than rounding to the nearest hour")
        expect(
            UpcomingWindow.countdown(to: start, now: start.addingTimeInterval(-120 * 60)) == "in 2 hr",
            "a whole number of hours drops the minutes")

        let meeting = event(id: "standup", start: 60, minutes: 30)
        expect(
            UpcomingWindow.menuBarCountdown(for: meeting, now: start.addingTimeInterval(299)) == "Now",
            "the menu bar says Now during the first five minutes")
        expect(
            UpcomingWindow.menuBarCountdown(for: meeting, now: start.addingTimeInterval(301))
                == "24 min left",
            "the menu bar switches to time left after five minutes")
    }

    // MARK: - The menu bar

    static let automatic = MenuBarSummary(
        leadMinutes: 5, hideAfterMinutes: nil, linkedOnly: false, hideCurrentAtStart: true)

    static func menuBarWindow() {
        let meeting = event(id: "standup", start: 60, minutes: 30)
        let start = at(60)
        expect(
            automatic.event(from: [meeting], now: start.addingTimeInterval(-300))?.id == "standup",
            "the menu bar picks the event up exactly at the lead time")
        expect(
            automatic.event(from: [meeting], now: start.addingTimeInterval(-301)) == nil,
            "one second earlier it is not there yet")
        expect(
            automatic.event(from: [meeting], now: start.addingTimeInterval(-1))?.id == "standup",
            "it is still there a second before the start")
        expect(
            automatic.event(from: [meeting], now: start) == nil,
            "Automatically clears it exactly at the start")

        let showTimeLeft = MenuBarSummary(leadMinutes: 5, linkedOnly: false)
        expect(
            showTimeLeft.event(from: [meeting], now: start)?.id == "standup",
            "Keep visible leaves the current event available for its time left")

        let lingering = MenuBarSummary(leadMinutes: 5, hideAfterMinutes: 5, linkedOnly: false)
        expect(
            lingering.event(from: [meeting], now: start.addingTimeInterval(299))?.id == "standup",
            "a five-minute grace keeps it up counting past the start")
        expect(
            lingering.event(from: [meeting], now: start.addingTimeInterval(300)) == nil,
            "and clears it when the grace runs out")

        let brief = event(id: "brief", start: 60, minutes: 3)
        expect(
            lingering.event(from: [brief], now: start.addingTimeInterval(180)) == nil,
            "the grace never outlives the meeting")

        let next = event(id: "next", start: 62)
        expect(
            automatic.event(from: [meeting, next], now: start)?.id == "next",
            "when the current one hides, the next inside its lead time takes the space")
    }

    static func menuBarDismissal() {
        let meeting = event(id: "standup", start: 60, minutes: 30)
        let next = event(id: "next", start: 62)
        let now = at(60).addingTimeInterval(-60)
        expect(
            automatic.event(from: [meeting, next], now: now, dismissed: [])?.id == "standup",
            "nothing dismissed leaves the earliest event in the menu bar")
        expect(
            automatic.event(from: [meeting, next], now: now, dismissed: ["standup"])?.id == "next",
            "dismissing the displayed event hands the space to the next one inside its lead")
        expect(
            automatic.event(from: [meeting], now: now, dismissed: ["standup"]) == nil,
            "with nothing behind it the menu bar clears instead")
        expect(
            automatic.event(from: [meeting, next], now: now, dismissed: ["next"])?.id == "standup",
            "dismissing an event that is not displayed leaves the displayed one alone")
        expect(
            automatic.event(from: [meeting, next], now: now, dismissed: ["standup", "next"]) == nil,
            "dismissing both clears the menu bar")

        let later = at(62).addingTimeInterval(-60)
        expect(
            automatic.event(from: [meeting, next], now: later, dismissed: ["standup"])?.id == "next",
            "a dismissal is per occurrence, so the next event still arrives on its own lead")
    }

    static func menuBarFiltering() {
        let linkless = event(id: "linkless", start: 60, link: nil)
        let linked = event(id: "linked", start: 61)
        let now = at(60).addingTimeInterval(-120)
        expect(
            automatic.event(from: [linkless, linked], now: now)?.id == "linkless",
            "with the filter off an appointment can hold the menu bar")
        let linkedOnly = MenuBarSummary(leadMinutes: 5, hideAfterMinutes: nil, linkedOnly: true)
        expect(
            linkedOnly.event(from: [linkless, linked], now: now)?.id == "linked",
            "Only show events with meetings skips the one there is nothing to join")
        expect(
            linkedOnly.event(from: [linkless], now: now) == nil,
            "and shows nothing when no event has a link")
        expect(
            automatic.event(from: [event(id: "allday", start: 60, isAllDay: true)], now: now) == nil,
            "the menu bar reads the same agenda as everything else, so all-day events are out")
    }

    static func menuBarToday() {
        let summary = MenuBarSummary(
            leadMinutes: nil, hideAfterMinutes: nil, linkedOnly: false, calendar: calendar)
        let morning = date(year: 2026, month: 8, day: 23, hour: 10)
        let laterToday = event(id: "later", starting: date(year: 2026, month: 8, day: 23, hour: 15))
        expect(
            summary.event(from: [laterToday], now: morning)?.id == "later",
            "Today carries an event later on the same day")

        let justBeforeMidnight = date(year: 2026, month: 8, day: 23, hour: 23, minute: 30)
        let midnight = event(id: "midnight", starting: date(year: 2026, month: 8, day: 24, hour: 0))
        expect(
            summary.event(from: [midnight], now: justBeforeMidnight)?.id == "midnight",
            "Today keeps a meeting that starts exactly thirty minutes after midnight")
        expect(
            MenuBarSummary.hasUpcomingEvent(from: [midnight], now: justBeforeMidnight, calendar: calendar),
            "the empty label agrees with the midnight grace")

        let thirtyOneMinutesOut = date(year: 2026, month: 8, day: 23, hour: 23, minute: 29)
        expect(
            summary.event(from: [midnight], now: thirtyOneMinutesOut) == nil,
            "Today does not keep tomorrow's event more than thirty minutes away")
        expect(
            !MenuBarSummary.hasUpcomingEvent(
                from: [midnight], now: thirtyOneMinutesOut, calendar: calendar),
            "the empty label appears once today is over and tomorrow is not imminent")
    }

    static func menuBarTitles() {
        expect(MenuBarSummary.title("Standup") == "Standup", "a short title is untouched")
        let long = String(repeating: "a", count: MenuBarSummary.titleCap + 5)
        let capped = MenuBarSummary.title(long)
        expect(capped.count == MenuBarSummary.titleCap, "a long title is capped")
        expect(capped.hasSuffix("…"), "and says it was cut")
        expect(
            MenuBarSummary.title(String(repeating: "b", count: MenuBarSummary.titleCap))
                == String(repeating: "b", count: MenuBarSummary.titleCap),
            "a title exactly at the cap keeps every character")
    }

    // MARK: - Day buckets

    static func dayBuckets() {
        var calendar = Self.calendar
        calendar.locale = Locale(identifier: "en_US")
        let now = date(year: 2026, month: 8, day: 23, hour: 22)
        func day(_ hours: Double) -> MeetingDay {
            MeetingDay(for: now.addingTimeInterval(hours * 3600), now: now, calendar: calendar)
        }
        expect(day(1).offset == 0, "an hour before midnight is still today")
        expect(day(2).offset == 1, "an hour past midnight is tomorrow")
        expect(
            day(48).offset == 2 && day(48).start == date(year: 2026, month: 8, day: 25, hour: 0),
            "the day after tomorrow is its own day, keyed by its midnight")
        expect(day(-24) == day(1), "a meeting still running from yesterday is happening today")
        expect(
            day(1).title(calendar: calendar) == "Today, Aug 23"
                && day(2).title(calendar: calendar) == "Tomorrow, Aug 24"
                && day(48).title(calendar: calendar) == "Tuesday, Aug 25",
            "a day is named relative to today while it can be, then by weekday, always dated")
    }

    static func dayGroups() {
        let now = at(9 * 60)
        let agenda = [
            event(id: "standup", start: 10 * 60), event(id: "review", start: 14 * 60),
            event(id: "kickoff", start: 33 * 60), event(id: "offsite", start: 81 * 60)
        ]
        let groups = MeetingDayGroup.grouping(agenda, now: now, calendar: calendar)
        expect(
            groups.map(\.day.offset) == [0, 1, 3],
            "one group per day, in start order")
        expect(
            groups.map { $0.meetings.map(\.id) } == [["standup", "review"], ["kickoff"], ["offsite"]],
            "a day's meetings stay together and in order")
        expect(
            MeetingDayGroup.grouping([], now: now, calendar: calendar).isEmpty,
            "an empty agenda has no days")
    }

    // MARK: - The read span

    static func readSpan() {
        let now = date(year: 2026, month: 8, day: 23, hour: 22)
        let midnight = date(year: 2026, month: 8, day: 23, hour: 0)
        expect(
            MeetingSpan.today.interval(from: now, calendar: calendar)
                == DateInterval(start: midnight, end: date(year: 2026, month: 8, day: 24, hour: 0)),
            "today alone runs midnight to midnight, from an evening `now`")
        expect(
            MeetingSpan.todayAndTomorrow.interval(from: now, calendar: calendar)
                == DateInterval(start: midnight, end: date(year: 2026, month: 8, day: 25, hour: 0)),
            "tomorrow adds a second day to the same start")
        expect(
            MeetingSpan.nextSevenDays.interval(from: now, calendar: calendar)
                == DateInterval(start: midnight, end: date(year: 2026, month: 8, day: 30, hour: 0)),
            "the week runs seven days from the same start, today included")
        expect(
            MeetingSpan.today.possessivePhrase == "today's"
                && MeetingSpan.nextSevenDays.possessivePhrase == "the next 7 days'",
            "the wording follows the span")
    }

    // MARK: - Task days

    static func taskDayParsing() {
        expect(day(2026, 12, 21) < day(2026, 12, 22), "days compare by date")
        expect(day(2025, 12, 31) < day(2026, 1, 1), "a January day is after the December before it")
        expect(taskDay(2026, 0, 1) == nil, "month 0 is not a day")
        expect(taskDay(2026, 13, 1) == nil, "month 13 is not a day")
        expect(taskDay(2026, 12, 0) == nil, "day 0 is not a day")
        expect(taskDay(2026, 12, 32) == nil, "day 32 is not a day")
        expect(taskDay(2026, 2, 29) == nil, "2026 has no 29 February")
        expect(taskDay(2024, 2, 29) != nil, "2024, a leap year, has a 29 February")
        expect(taskDay(2000, 2, 29) != nil, "2000 is a leap year")
        expect(taskDay(1900, 2, 29) == nil, "1900 is not a leap year")
        expect(taskDay(2026, 4, 31) == nil, "April has no 31st")
        expect(taskDay(2026, 6, 30) != nil, "June has a 30th")
        expect(taskDay(0, 1, 1) == nil, "there is no year zero")

        expect(prefix("2026-12-21") == day(2026, 12, 21), "a bare date reads as its day")
        expect(
            prefix("2026-12-21T00:00:00.000Z") == day(2026, 12, 21),
            "a UTC midnight keeps the day it names, never the day before in the west")
        expect(
            prefix("2026-12-21T23:30:00-05:00") == day(2026, 12, 21),
            "a zoned timestamp keeps its leading day")
        expect(prefix("2026-12-2") == nil, "a short date is not a day")
        expect(prefix("2026/12/21") == nil, "slashes are not a date prefix")
        expect(prefix("2026-13-01") == nil, "a bogus month in a prefix is rejected")
        expect(prefix("2026-02-30") == nil, "a bogus day in a prefix is rejected")
        expect(prefix("") == nil, "an empty string has no day")
        expect(prefix("２０２６-12-21") == nil, "full-width digits are not ASCII")
    }

    static func taskDayOffsets() {
        let now = date(year: 2026, month: 12, day: 21, hour: 22)
        expect(day(2026, 12, 21).dayOffset(from: now, calendar: calendar) == 0, "today is offset 0")
        expect(day(2026, 12, 20).dayOffset(from: now, calendar: calendar) == -1, "yesterday is one behind")
        expect(day(2026, 12, 24).dayOffset(from: now, calendar: calendar) == 3, "three days out is 3")
        expect(
            day(2027, 1, 1).dayOffset(from: now, calendar: calendar) == 11,
            "the offset runs across the year boundary")
        expect(
            day(2026, 12, 21).startOfDay(in: calendar)
                == date(year: 2026, month: 12, day: 21, hour: 0),
            "a day starts at its own midnight")
        expect(
            day(2026, 12, 21).meetingDay(now: now, calendar: calendar)?.offset == 0,
            "today makes a MeetingDay at offset 0")
        expect(
            day(2026, 12, 22).meetingDay(now: now, calendar: calendar)?.offset == 1,
            "tomorrow makes a MeetingDay at offset 1")
        expect(
            day(2026, 12, 20).meetingDay(now: now, calendar: calendar) == nil,
            "a past day has no agenda group")
    }

    static func taskDayZones() {
        let newYork = zoneCalendar("America/New_York")
        let evening = date(year: 2026, month: 12, day: 21, hour: 23, minute: 30)
        expect(
            TaskDay.today(now: evening, calendar: newYork) == day(2026, 12, 21),
            "a late New York evening is still the same day")
        let utcMidnight = date(year: 2026, month: 12, day: 22, hour: 0)
        expect(
            TaskDay.today(now: utcMidnight, calendar: newYork) == day(2026, 12, 21),
            "UTC midnight is still the evening before in New York")
        expect(
            prefix("2026-12-22T00:00:00.000Z") == day(2026, 12, 22),
            "a UTC midnight task keeps the day Google named, not New York's")
        expect(
            day(2026, 12, 22).dayOffset(from: utcMidnight, calendar: newYork) == 1,
            "tomorrow is one day out from a New York evening")
        expect(
            day(2026, 12, 21).dayOffset(from: utcMidnight, calendar: newYork) == 0,
            "the New York day of a UTC midnight is still today")
        let expectedStart = newYork.date(
            from: DateComponents(year: 2026, month: 12, day: 21, hour: 0))
        expect(
            day(2026, 12, 21).startOfDay(in: newYork) == expectedStart,
            "the day starts at New York midnight")
        expect(
            day(2026, 12, 21).shortLabel(calendar: newYork) == "Dec 21",
            "the short label names the month and day")
    }

    static func taskDayDST() {
        let newYork = zoneCalendar("America/New_York")
        let spring = date(year: 2026, month: 3, day: 8, hour: 12)
        expect(
            day(2026, 3, 8).dayOffset(from: spring, calendar: newYork) == 0,
            "the twenty-three-hour spring-forward day is still today")
        expect(
            day(2026, 3, 9).dayOffset(from: spring, calendar: newYork) == 1,
            "the day after spring-forward is one day out, not zero")
        expect(
            day(2026, 3, 7).dayOffset(from: spring, calendar: newYork) == -1,
            "the day before spring-forward is one behind")
        expect(
            day(2026, 3, 8).startOfDay(in: newYork) == date(year: 2026, month: 3, day: 8, hour: 5),
            "the DST day starts at New York midnight, five hours into UTC")
        let fall = date(year: 2026, month: 11, day: 1, hour: 16)
        expect(
            day(2026, 11, 2).dayOffset(from: fall, calendar: newYork) == 1,
            "the twenty-five-hour fall-back day still counts as one day")
    }

    // MARK: - Tasks

    static func agendaTaskOverdue() {
        let today = day(2026, 12, 21)
        expect(!task("milk", due: today).isOverdue(relativeTo: today), "a task due today is not overdue")
        expect(
            task("late", due: day(2026, 12, 20)).isOverdue(relativeTo: today),
            "a task due yesterday is overdue")
        expect(
            task("late", deadline: day(2026, 12, 20)).isOverdue(relativeTo: today),
            "a deadline that has passed is overdue")
        expect(
            !task("open", deadline: day(2026, 12, 22)).isOverdue(relativeTo: today),
            "a future deadline is not overdue")
        expect(!task("undated").isOverdue(relativeTo: today), "an undated task is never overdue")
        expect(
            task("both", due: day(2026, 12, 20), deadline: day(2026, 12, 19))
                .overdueDay(relativeTo: today) == day(2026, 12, 19),
            "the deadline is what an overdue row is filed under")
        expect(
            task("scheduled", due: day(2026, 12, 20)).overdueDay(relativeTo: today)
                == day(2026, 12, 20),
            "with no deadline the scheduled day is the overdue day")
        expect(
            task("open", due: today).overdueDay(relativeTo: today) == nil, "today is not overdue")
        expect(
            task("both", due: day(2026, 12, 22), deadline: day(2026, 12, 20)).effectiveDay
                == day(2026, 12, 22),
            "the scheduled day leads the effective day")
        expect(
            task("only", deadline: day(2026, 12, 20)).effectiveDay == day(2026, 12, 20),
            "a deadline alone is the effective day")
        expect(task("undated").effectiveDay == nil, "an undated task has no effective day")
    }

    static let listsJSON = """
        {"items": [
            {"id": "l1", "title": "Groceries"},
            {"id": "l2", "title": "   "},
            {"id": "", "title": "Orphan"},
            {"title": "No ID"}
        ], "nextPageToken": "page2"}
        """

    static let tasksJSON = """
        {"items": [
            {"id": "t1", "title": "  Buy milk  ", "due": "2026-12-21T00:00:00.000Z"},
            {"id": "t2", "title": "File taxes", "deadline": {"date": "2026-12-19"},
             "webViewLink": "https://tasks.google.com/t2"},
            {"id": "t3", "title": "Plain deadline", "deadline": "2026-12-20"},
            {"id": "t4", "title": "Done", "status": "completed", "due": "2026-12-21T00:00:00.000Z"},
            {"id": "t5", "title": "Deleted", "deleted": true},
            {"id": "t6", "title": "Hidden", "hidden": true},
            {"id": "", "title": "No id"},
            {"id": "t7", "title": "   "},
            {"id": "t8", "title": "Bad link", "webViewLink": "javascript:alert(1)"},
            {"id": "t9", "title": "Bad deadline", "deadline": 12, "due": "2026-12-22"}
        ], "nextPageToken": "next"}
        """

    static func taskFeedDecoding() {
        let lists = try? GoogleTasksFeed.decodeTaskLists(from: Data(listsJSON.utf8))
        expect(
            lists?.lists.map(\.title) == ["Groceries", "Untitled List"],
            "lists keep their order and name the unnamed")
        expect(lists?.lists.map(\.id) == ["l1", "l2"], "lists keep their ids and skip the id-less")
        expect(lists?.nextPageToken == "page2", "a list page token is carried")

        let page = try? GoogleTasksFeed.decodeTasks(
            from: Data(tasksJSON.utf8), listID: "l1", listTitle: "Groceries")
        expect(
            page?.tasks.map(\.id.taskID) == ["t1", "t2", "t3", "t7", "t8", "t9"],
            "completed, deleted, hidden and id-less tasks are skipped, the rest stay in order")
        expect(page?.tasks.first?.title == "Buy milk", "a title is trimmed")
        expect(
            page?.tasks.allSatisfy { $0.listTitle == "Groceries" } == true,
            "every task carries its list title")
        expect(page?.tasks[0].scheduledDay == day(2026, 12, 21), "due becomes the scheduled day")
        expect(page?.tasks[1].deadline == day(2026, 12, 19), "an object deadline reads its date")
        expect(page?.tasks[2].deadline == day(2026, 12, 20), "a string deadline reads the same way")
        expect(
            page?.tasks[5].deadline == nil,
            "a malformed deadline is ignored rather than failing the page")
        expect(page?.tasks[3].title == "(No Title)", "a blank title is named")
        expect(
            page?.tasks[1].webURL?.absoluteString == "https://tasks.google.com/t2",
            "an https link is kept")
        expect(
            page?.tasks.first(where: { $0.id.taskID == "t8" })?.webURL == nil,
            "a non-http link is dropped")
        expect(page?.nextPageToken == "next", "a task page token is carried")

        let empty = try? GoogleTasksFeed.decodeTasks(
            from: Data("{}".utf8), listID: "l1", listTitle: "Groceries")
        expect(empty?.tasks.isEmpty == true, "a page with no items is empty")
        expect(empty?.nextPageToken == nil, "a page with no token ends pagination")
        expect(
            (try? GoogleTasksFeed.decodeTaskLists(from: Data("not json".utf8))) == nil,
            "junk is not a list page")
        expect(
            (try? GoogleTasksFeed.decodeTasks(from: Data("[]".utf8), listID: "l1", listTitle: "L"))
                == nil,
            "a bare array is not a task page")
    }

    static func combinedAgenda() {
        let now = date(year: 2026, month: 12, day: 21, hour: 9)
        let today = day(2026, 12, 21)
        let meetings = [
            event(id: "standup", starting: date(year: 2026, month: 12, day: 21, hour: 10)),
            event(id: "review", starting: date(year: 2026, month: 12, day: 23, hour: 14))
        ]
        let tasks = [
            task("milk", due: today),
            task("taxes", deadline: day(2026, 12, 19)),
            task("later", due: day(2026, 12, 22)),
            task("too far", due: day(2026, 12, 30)),
            task("undated")
        ]
        let agenda = TaskAgenda.combined(
            meetings: meetings, tasks: tasks, span: .nextSevenDays, now: now, calendar: calendar)
        expect(agenda.overdueTasks.map(\.title) == ["taxes"], "only the passed deadline is overdue")
        expect(agenda.days.map(\.day.offset) == [0, 1, 2], "meeting and task days merge in order")
        expect(agenda.days[0].meetings.map(\.id) == ["standup"], "the first day keeps its meeting")
        expect(agenda.days[0].tasks.map(\.title) == ["milk"], "and gains its task")
        expect(
            agenda.days[1].meetings.isEmpty && agenda.days[1].tasks.map(\.title) == ["later"],
            "a task-only day still appears")
        expect(
            agenda.days[2].meetings.map(\.id) == ["review"] && agenda.days[2].tasks.isEmpty,
            "a meeting-only day keeps an empty task list")
        expect(
            !agenda.days.contains { group in group.tasks.contains { $0.title == "taxes" } },
            "an overdue task is not repeated under a day")
        expect(
            !agenda.days.contains { group in group.tasks.contains { $0.title == "too far" } },
            "a task past the span is left out")
        expect(
            !agenda.days.contains { group in group.tasks.contains { $0.title == "undated" } },
            "an undated task is left out of the days")

        let todayMeetings = [meetings[0]]
        let narrow = TaskAgenda.combined(
            meetings: todayMeetings, tasks: tasks, span: .today, now: now, calendar: calendar)
        expect(narrow.days.map(\.day.offset) == [0], "today alone hides tomorrow's task")
        expect(narrow.days[0].tasks.map(\.title) == ["milk"], "today's task stays")
        expect(narrow.overdueTasks.map(\.title) == ["taxes"], "overdue is shown whatever the span")
        let twoDays = TaskAgenda.combined(
            meetings: todayMeetings, tasks: tasks, span: .todayAndTomorrow, now: now,
            calendar: calendar)
        expect(twoDays.days.map(\.day.offset) == [0, 1], "two days keeps tomorrow and drops day 2")

        let ordered = TaskAgenda.combined(
            meetings: [],
            tasks: [
                task("zebra", due: today), task("Apple", due: today),
                task("apple", list: "Zed", due: today), task("beta", due: today, taskID: "b")
            ],
            span: .today, now: now, calendar: calendar)
        expect(
            ordered.days[0].tasks.map(\.title) == ["Apple", "apple", "beta", "zebra"],
            "a day's tasks sort by title, then list")
        let overdue = TaskAgenda.combined(
            meetings: [],
            tasks: [
                task("old", due: day(2026, 12, 18)), task("recent", due: day(2026, 12, 20)),
                task("older", deadline: day(2026, 12, 17))
            ],
            span: .today, now: now, calendar: calendar)
        expect(
            overdue.overdueTasks.map(\.title) == ["older", "old", "recent"],
            "overdue tasks sort by the day they went late")
        expect(
            TaskAgenda.combined(
                meetings: [], tasks: [], span: .today, now: now, calendar: calendar).isEmpty,
            "nothing to show is an empty agenda")
    }

    static func taskMenuBarSummary() {
        let now = date(year: 2026, month: 12, day: 21, hour: 9)
        let today = day(2026, 12, 21)
        func summary(_ tasks: [AgendaTask]) -> TaskMenuBarSummary {
            TaskAgenda.menuBarSummary(from: tasks, now: now, calendar: calendar)
        }
        let one = summary([task("milk", due: today)])
        expect(one.todayCount == 1 && one.overdueCount == 0, "one task today counts once")
        expect(one.titleText == "1 task today", "one task reads as a singular")
        let two = summary([
            task("a", due: today), task("b", deadline: today), task("c", due: day(2026, 12, 25))
        ])
        expect(two.todayCount == 2, "a deadline today counts as today, and a later day does not")
        expect(two.titleText == "2 tasks today", "two tasks read as plural")
        expect(summary([]).titleText == nil && summary([]).isEmpty, "no tasks say nothing")
        let late = summary([task("late", due: day(2026, 12, 19)), task("milk", due: today)])
        expect(late.overdueCount == 1 && late.todayCount == 1, "an overdue task is counted apart")
        expect(late.titleText == "1 overdue", "overdue leads the label")
        expect(late.totalCount == 2 && late.sfSymbol == "checklist", "the total and symbol follow")
        let twoLate = summary([
            task("late", deadline: day(2026, 12, 20)), task("late2", due: day(2026, 12, 18))
        ])
        expect(twoLate.titleText == "2 overdue", "two late tasks read as plural overdue")
        expect(summary([task("undated")]).isEmpty, "an undated task is not in the menu bar")
    }

    static func oauthConfigParsing() {
        let desktop = """
            {"installed": {
                "client_id": "  abc.apps.googleusercontent.com  ",
                "client_secret": "  ",
                "auth_uri": "https://accounts.google.com/o/oauth2/v2/auth",
                "token_uri": "https://oauth2.googleapis.com/token",
                "redirect_uris": ["http://localhost"]
            }}
            """
        let config = try? GoogleOAuthConfig.parseDesktopClientJSON(Data(desktop.utf8))
        expect(config?.clientID == "abc.apps.googleusercontent.com", "the client id is trimmed")
        expect(config?.clientSecret == nil, "a blank secret is no secret")
        expect(config?.authURI == GoogleOAuthConfig.defaultAuthURI, "the auth endpoint is kept")
        expect(config?.tokenURI == GoogleOAuthConfig.defaultTokenURI, "the token endpoint is kept")
        expect(
            config?.revokeURI == GoogleOAuthConfig.defaultRevokeURI,
            "the revoke endpoint is the default")

        let minimal = #"{"installed": {"client_id": "id", "client_secret": "shh"}}"#
        let defaults = try? GoogleOAuthConfig.parseDesktopClientJSON(Data(minimal.utf8))
        expect(defaults?.clientID == "id" && defaults?.clientSecret == "shh", "fields are kept")
        expect(
            defaults?.authURI == GoogleOAuthConfig.defaultAuthURI
                && defaults?.tokenURI == GoogleOAuthConfig.defaultTokenURI,
            "missing endpoints fall back to the defaults")

        let custom = """
            {"installed": {
                "client_id": "id",
                "token_uri": "https://custom.example/token"
            }}
            """
        let customConfig = try? GoogleOAuthConfig.parseDesktopClientJSON(Data(custom.utf8))
        expect(customConfig?.authURI == GoogleOAuthConfig.defaultAuthURI, "missing auth URI uses default")
        expect(
            customConfig?.tokenURI.absoluteString == "https://custom.example/token",
            "an https token URI is used")
        let insecure = """
            {"installed": {
                "client_id": "id",
                "auth_uri": "http://auth.example/auth"
            }}
            """
        expect(oauthError(insecure) == .invalidEndpointURI, "an http auth URI is rejected")
        let hostless = #"{"installed": {"client_id": "id", "token_uri": "https://"}}"#
        expect(oauthError(hostless) == .invalidEndpointURI, "a hostless endpoint is rejected")
        expect(
            config?.clientIDPreview == "abc.apps.g…rcontent.com",
            "a long client id produces a shortened preview")

        let web = #"{"web": {"client_id": "id"}}"#
        expect(oauthError(web) == .unsupportedClientType, "a web client is refused")
        expect(oauthError("not json") == .invalidJSON, "junk is not a client file")
        expect(oauthError("{}") == .invalidJSON, "a client file needs an installed key")
        expect(oauthError(#"{"installed": "nope"}"#) == .invalidJSON, "a non-object is not a client")
        expect(
            oauthError(#"{"installed": {"client_id": "   "}}"#) == .missingClientID,
            "a blank client id is refused")
        expect(oauthError(#"{"installed": {}}"#) == .missingClientID, "a missing id is refused")
        let errors: [GoogleOAuthConfig.ParseError] = [
            .invalidJSON, .unsupportedClientType, .missingClientID, .invalidEndpointURI
        ]
        expect(
            errors.allSatisfy { $0.errorDescription?.isEmpty == false },
            "every parse error explains itself")
    }

    // MARK: - Helpers

    static func taskDay(_ year: Int, _ month: Int, _ day: Int) -> TaskDay? {
        TaskDay(year: year, month: month, day: day)
    }

    static func day(_ year: Int, _ month: Int, _ day: Int) -> TaskDay {
        guard let day = TaskDay(year: year, month: month, day: day) else {
            fail("\(year)-\(month)-\(day) is not a real day")
            return TaskDay.today(now: epoch, calendar: calendar)
        }
        return day
    }

    static func prefix(_ string: String) -> TaskDay? {
        TaskDay(rfc3339DatePrefix: string)
    }

    static func zoneCalendar(_ identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier)!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    static func task(
        _ title: String, list: String = "Inbox", due: TaskDay? = nil, deadline: TaskDay? = nil,
        taskID: String? = nil
    ) -> AgendaTask {
        AgendaTask(
            id: AgendaTask.ID(listID: list, taskID: taskID ?? title), title: title, listTitle: list,
            scheduledDay: due, deadline: deadline, webURL: nil)
    }

    static func oauthError(_ json: String) -> GoogleOAuthConfig.ParseError? {
        do {
            _ = try GoogleOAuthConfig.parseDesktopClientJSON(Data(json.utf8))
            return nil
        } catch let error as GoogleOAuthConfig.ParseError {
            return error
        } catch {
            return nil
        }
    }

    static let epoch = Date(timeIntervalSinceReferenceDate: 0)

    static func at(_ minutes: Int) -> Date {
        epoch.addingTimeInterval(TimeInterval(minutes * 60))
    }

    static func date(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0) -> Date {
        calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    static func link(_ text: String) -> MeetingLink? { MeetingLink.detect(in: text) }

    static func provider(_ text: String) -> MeetingLink.Provider? { link(text)?.provider }

    static func event(
        id: String, start minutes: Int, minutes duration: Int = 30, isAllDay: Bool = false,
        isDeclined: Bool = false, link: MeetingLink? = MeetingLink.detect(in: "https://example.com/x")
    ) -> MeetingEvent {
        MeetingEvent(
            id: id, title: id, start: at(minutes),
            end: at(minutes).addingTimeInterval(TimeInterval(duration * 60)),
            isAllDay: isAllDay, isDeclined: isDeclined, calendarColor: nil, calendarItemID: id,
            link: link)
    }

    static func event(
        id: String, starting start: Date, minutes duration: Int = 30,
        link: MeetingLink? = MeetingLink.detect(in: "https://example.com/x")
    ) -> MeetingEvent {
        MeetingEvent(
            id: id, title: id, start: start,
            end: start.addingTimeInterval(TimeInterval(duration * 60)),
            isAllDay: false, isDeclined: false, calendarColor: nil, calendarItemID: id, link: link)
    }

    static func expect(_ condition: Bool, _ label: String) {
        if condition {
            passes += 1
        } else {
            fail(label)
        }
    }

    static func fail(_ label: String) {
        print("FAIL: \(label)")
        failures += 1
    }
}
