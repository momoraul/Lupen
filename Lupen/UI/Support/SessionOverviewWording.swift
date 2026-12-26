//
//  SessionOverviewWording.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit

/// How a session's state reads on screen. Every surface that shows an
/// overview takes its words and colors from here.
@MainActor
enum SessionOverviewWording {

    // MARK: - State

    static func stateName(_ state: SessionOverview.State, waiting: SessionOverview.Waiting? = nil) -> String {
        switch state {
        case .working: "Working"
        case .waiting: waiting == .permission ? "Permission" : "Waiting on you"
        case .stopped: "Stopped"
        case .done: "Done"
        }
    }

    /// `Waiting on you · 14:51`
    static func stateLine(for entry: OpenSessionBoard.Entry, now: Date = Date()) -> String {
        let waiting = entry.overview?.waiting ?? liveWaiting(entry.session.activity)
        let name = stateName(entry.state, waiting: waiting)
        guard entry.state != .working, let since = since(entry, waiting: waiting) else { return name }
        return "\(name) · \(time(since, relativeTo: now))"
    }

    static func stateColor(_ state: SessionOverview.State) -> NSColor {
        switch state {
        case .working: adaptive(dark: 0x4CD964, light: 0x1B7F36)
        case .waiting: adaptive(dark: 0xFFB340, light: 0x9A5B00)
        case .stopped: adaptive(dark: 0xFF7A70, light: 0xB3261E)
        case .done: .secondaryLabelColor
        }
    }

    /// The transcript goes quiet while a prompt is open in the terminal, so
    /// the live status knows better when that wait began.
    private static func since(
        _ entry: OpenSessionBoard.Entry, waiting: SessionOverview.Waiting?
    ) -> Date? {
        switch waiting {
        case .input, .permission: entry.session.statusUpdatedAt ?? entry.overview?.stateSince
        case .question, nil: entry.overview?.stateSince ?? entry.session.statusUpdatedAt
        }
    }

    private static func liveWaiting(_ activity: SessionActivity) -> SessionOverview.Waiting? {
        switch activity {
        case .waitingForPermission: .permission
        case .waitingForInput: .input
        case .working, .finished, .unknown: nil
        }
    }

    // MARK: - One line of context

    /// What to know first: the question while it waits, the ask while it
    /// works, what the session is about otherwise.
    static func contextLine(for entry: OpenSessionBoard.Entry) -> String {
        guard let overview = entry.overview else {
            // Codex's transcript is read directly.
            return entry.session.provider == .codex ? "No prompts yet" : "Not indexed yet"
        }
        if let waiting = overview.waiting { return text(for: waiting) }
        switch overview.now {
        case .stopped(let reason): return summary(of: reason)
        case .working where !OverviewText.isShortReply(overview.lastAsk.ask):
            return OverviewText.withoutImageMarks(overview.lastAsk.ask)
        case .working, .recap, .answered: return overview.subject
        }
    }

    static func agentName(for sessionId: String) -> String {
        ProviderScopedID(value: sessionId)?.provider == .codex ? "Codex" : "Claude"
    }

    static func count(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }

    static func text(for waiting: SessionOverview.Waiting) -> String {
        switch waiting {
        case .question(let question): question.summary
        case .input: "A question is open in the terminal."
        case .permission: "Claude Code is asking for permission in the terminal."
        }
    }

    static func summary(of reason: SessionOverview.StopReason) -> String {
        switch reason {
        case .message(let text) where text.localizedCaseInsensitiveContains("limit"):
            "The answer was cut off by the usage limit."
        case .message, .unfinished: "The answer stopped before it finished."
        case .interrupted: "You interrupted the answer."
        }
    }

    /// What the transcript says about it, when it says anything.
    static func detail(of reason: SessionOverview.StopReason) -> String? {
        if case .message(let text) = reason { return OverviewText.cleanLine(text) }
        return nil
    }

    // MARK: - Dates

    /// `14:51` today, `12/23 14:51` before that.
    static func time(_ date: Date, relativeTo now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? clock.string(from: date)
            : dayAndClock.string(from: date)
    }

    /// `at 14:51`, `on 12/23 at 14:51`
    static func timePhrase(_ date: Date, relativeTo now: Date = Date()) -> String {
        let time = "at \(clock.string(from: date))"
        return Calendar.current.isDate(date, inSameDayAs: now) ? time : "on \(day.string(from: date)) \(time)"
    }

    struct TimeStamp: Equatable {
        /// Only where it changes.
        let day: String?
        let clock: String
    }

    /// For a list that runs back in time.
    /// - Parameter shown: a date of the day that the list stands under.
    static func times(newestFirst dates: [Date], under shown: Date) -> [TimeStamp] {
        zip(dates, [shown] + dates).map { date, above in
            TimeStamp(
                day: Calendar.current.isDate(date, inSameDayAs: above) ? nil : day.string(from: date),
                clock: clock.string(from: date)
            )
        }
    }

    static func dayName(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return day.string(from: date)
    }

    static let clock = formatter("HH:mm")
    private static let day = formatter("MM/dd")
    private static let dayAndClock = formatter("MM/dd HH:mm")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return formatter
    }

    // MARK: - Colors

    /// What the user said, wherever it stands among other lines.
    static let askColor = adaptive(dark: 0x8CC2FF, light: 0x0B57B7)
    static let askBandColor = adaptive(dark: 0x4C96FF, light: 0x1F74E8, darkAlpha: 0.17, lightAlpha: 0.11)

    private static func adaptive(
        dark: Int, light: Int, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: isDark ? darkAlpha : lightAlpha
            )
        }
    }
}
