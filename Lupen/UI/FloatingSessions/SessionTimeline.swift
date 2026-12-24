//
//  SessionTimeline.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// The steps that led to where a session stands, newest first: the latest in
/// full, days further back as one line each.
struct SessionTimeline: Equatable {

    struct Section: Equatable {
        let date: Date
        /// What the day came to. Shown while its steps are not.
        let headline: String
        let steps: [SessionOverview.Step]
        /// Prompts of the day in steps older than those in `steps`.
        let hiddenPromptCount: Int

        var isClosed: Bool { steps.isEmpty }
    }

    let sections: [Section]
    let hiddenDayCount: Int

    /// Enough to see how the current step came about.
    static let minimumSteps = 3
    static let maximumStepsPerDay = 5
    static let maximumDays = 7

    /// - Parameter openedDays: shown in full because the user opened them.
    init(_ overview: SessionOverview, openedDays: Set<Date> = [], showsAllDays: Bool = false) {
        var sections: [Section] = []
        var shownCount = 0
        for (index, day) in overview.days.reversed().enumerated() {
            // The newest step is what the session is at now.
            let steps = Array((index == 0 ? day.steps.dropLast() : day.steps[...]).reversed())
            guard !steps.isEmpty else { continue }
            var visible = 0
            if shownCount < Self.minimumSteps {
                // A line that says "1 more" is no shorter than the one it hides.
                visible = steps.count <= Self.maximumStepsPerDay + 1 ? steps.count : Self.maximumStepsPerDay
            }
            shownCount += visible
            if openedDays.contains(day.date) { visible = steps.count }
            sections.append(Section(
                date: day.date,
                headline: day.headline,
                steps: Array(steps.prefix(visible)),
                hiddenPromptCount: steps.dropFirst(visible).reduce(0) { $0 + $1.exchanges.count }
            ))
        }
        let isCut = !showsAllDays && sections.count > Self.maximumDays + 1
        self.sections = isCut ? Array(sections.prefix(Self.maximumDays)) : sections
        hiddenDayCount = isCut ? sections.count - Self.maximumDays : 0
    }
}

extension SessionOverview {
    /// Asks before the step the session is at now.
    var earlierExchangeCount: Int { exchangeCount - (days.last?.steps.last?.exchanges.count ?? 0) }
}

extension SessionOverview.Step {

    /// Two asks sent before an answer share a turn.
    var id: String { "\(exchanges.last?.turnId ?? "") \(date.timeIntervalSinceReferenceDate)" }

    var date: Date { exchanges.last?.askedAt ?? .distantPast }

    var title: String? { recap?.title ?? exchanges.last?.outcome }

    /// The ask that says most about the step. Words such as "ok" say nothing
    /// next to a recap.
    var leadAsk: SessionOverview.Exchange? {
        guard let longest = exchanges.max(by: { $0.ask.count < $1.ask.count }) else { return nil }
        return recap != nil && OverviewText.isShortReply(longest.ask) ? nil : longest
    }
}
