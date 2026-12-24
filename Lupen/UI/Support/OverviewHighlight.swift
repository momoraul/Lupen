//
//  OverviewHighlight.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import AppKit

/// The one or two things to look at right after what a session is about: what
/// it waits for, what it is working on, or what comes next.
@MainActor
struct OverviewHighlight: Equatable {
    let caption: String
    /// Follows the caption where there is room.
    var captionDetail: String?
    /// nil when nothing about it is urgent.
    let state: SessionOverview.State?
    let text: String
    /// What to decide, when there are several things.
    var items: [String] = []
    /// Said after `text`, less loudly.
    var aside: String?
    /// What it said last while it works on this.
    var latest: String?

    static func highlights(of overview: SessionOverview) -> [OverviewHighlight] {
        var list: [OverviewHighlight] = []
        if let reason = overview.stopReason { list.append(stopped(reason)) }
        switch overview.now {
        case .recap(let recap):
            list += next(after: recap, waiting: overview.waiting)
        case .working:
            list.append(overview.waiting.map(question) ?? working(on: overview))
        case .reply(let text):
            if let waiting = overview.waiting { list.append(question(waiting)) }
            if !text.isEmpty, text != overview.waiting?.sentence {
                list.append(.init(caption: "Answer", state: nil, text: text))
            }
        case .stopped:
            break
        }
        return list
    }

    /// The last ask, unless a highlight or the subject already says it.
    static func showsLastAsk(of overview: SessionOverview) -> Bool {
        if overview.now == .working, overview.waiting == nil { return false }
        let ask = OverviewText.withoutImageMarks(overview.lastAsk.ask)
        return overview.subject != ask || ask.count > subjectCharacterLimit
    }

    /// About as much as three lines of a heading hold.
    private static let subjectCharacterLimit = 90

    // MARK: - Kinds

    /// A next step that asks for something takes in the question the answer
    /// ended with, and makes sense without it. A list of decisions says more
    /// than either.
    private static func next(after recap: RecapParts, waiting: SessionOverview.Waiting?) -> [OverviewHighlight] {
        let next = recap.next.map { OverviewHighlight(caption: "Next", state: nil, text: $0) }
        guard let waiting else { return [next].compactMap(\.self) }
        if !recap.asksUser { return [question(waiting), next].compactMap(\.self) }
        if waiting.items.count > 1 { return [question(waiting)] }
        return recap.next.map { [.init(caption: caption(for: waiting), state: .waiting, text: $0)] } ?? []
    }

    private static func question(_ waiting: SessionOverview.Waiting) -> OverviewHighlight {
        guard waiting.items.count > 1 else {
            return .init(caption: caption(for: waiting), state: .waiting, text: SessionOverviewWording.text(for: waiting))
        }
        return .init(
            caption: caption(for: waiting), state: .waiting, text: waiting.sentence ?? "", items: waiting.items
        )
    }

    private static func caption(for waiting: SessionOverview.Waiting) -> String {
        SessionOverviewWording.stateName(.waiting, waiting: waiting)
    }

    private static func working(on overview: SessionOverview) -> OverviewHighlight {
        let ask = overview.lastAsk
        let (lead, rest) = OverviewText.lead(of: ask.ask)
        // No recap has named the work, so the ask itself heads the session.
        let isSubject = overview.subject == lead
        return .init(
            caption: isSubject ? "Working" : "Working on",
            captionDetail: "asked \(SessionOverviewWording.time(ask.askedAt))",
            state: .working,
            text: isSubject
                ? rest ?? "" : [lead, SessionOverviewWording.repliesTo(ask)].compactMap(\.self).joined(separator: " "),
            aside: isSubject ? nil : rest,
            latest: overview.progress.map { "Latest: \($0)" }
        )
    }

    private static func stopped(_ reason: SessionOverview.StopReason) -> OverviewHighlight {
        .init(
            caption: "Stopped", state: .stopped, text: SessionOverviewWording.summary(of: reason),
            aside: SessionOverviewWording.detail(of: reason)
        )
    }
}

private extension SessionOverview.Waiting {
    var items: [String] {
        if case .question(let question) = self { question.items } else { [] }
    }

    var sentence: String? {
        if case .question(let question) = self { question.sentence } else { nil }
    }
}
