//
//  DialogueLine.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import Foundation

/// One line of an exchange under the name of who said it. Every surface that
/// shows an exchange takes its lines from here.
@MainActor
struct DialogueLine: Equatable {

    enum Kind {
        /// What the answer before asked, for an ask that says little without it.
        case question
        case ask
        case answer
        /// What it waits for.
        case decision
        case next
        case stopped
        case commits
    }

    let kind: Kind
    let label: String
    let text: String
    /// What to decide, when there are several things.
    var items: [String] = []

    var allText: String { ([text].filter { !$0.isEmpty } + items.map { "• \($0)" }).joined(separator: "\n") }

    /// - Parameter agent: who answers, e.g. "Claude".
    static func lines(
        of exchange: SessionOverview.Exchange, in overview: SessionOverview, agent: String
    ) -> [DialogueLine] {
        let isLast = exchange == overview.lastAsk
        var lines: [DialogueLine] = []
        if let question = exchange.repliesTo {
            lines.append(.init(kind: .question, label: "\(agent) asked", text: "“\(question)”"))
        }
        lines.append(.init(kind: .ask, label: "You", text: OverviewText.withoutImageMarks(exchange.ask)))

        let state = isLast ? stateLines(of: overview) : []
        if let answer = exchange.answer {
            let text = answer.opening.isEmpty ? "Only a table or code." : answer.opening
            // An answer that is one question is said by the line that asks it.
            if !state.contains(where: { $0.text == text }) {
                lines.append(.init(kind: .answer, label: agent, text: text))
            }
        } else if !isLast {
            lines.append(.init(kind: .answer, label: agent, text: "No answer"))
        }
        if let latest = exchange.commits.last {
            lines.append(.init(
                kind: .commits, label: SessionOverviewWording.count(exchange.commits.count, "commit"), text: latest.title
            ))
        }
        return lines + state
    }

    /// The one line to read when there is room for no more, after what the
    /// session is about.
    static func summary(of overview: SessionOverview, agent: String) -> DialogueLine? {
        let lines = lines(of: overview.lastAsk, in: overview, agent: agent)
        if overview.state == .working {
            // "ok" says nothing without the question it answers.
            let question = overview.lastAsk.repliesTo.map { " “\($0)”" } ?? ""
            return lines.first { $0.kind == .ask }.map { .init(kind: .ask, label: $0.label, text: $0.text + question) }
        }
        let order: [Kind] = [.decision, .stopped, .next, .answer]
        return order.lazy.compactMap { kind in lines.first { $0.kind == kind } }.first
    }

    /// Whether a list that gives an ask two lines is likely to cut it.
    static func isLong(ask: String) -> Bool { ask.count > 50 }

    // MARK: - Where the last exchange stands

    private static func stateLines(of overview: SessionOverview) -> [DialogueLine] {
        let waiting = overview.waiting.map(decision)
        var lines: [DialogueLine] = []
        if let reason = overview.stopReason {
            let detail = SessionOverviewWording.detail(of: reason).map { " \($0)" } ?? ""
            lines.append(.init(kind: .stopped, label: "Stopped", text: SessionOverviewWording.summary(of: reason) + detail))
        }
        guard case .recap(let recap) = overview.now else { return lines + [waiting].compactMap(\.self) }

        // A next step that asks for something takes in the question the answer
        // ended with, and makes sense without it. A list of decisions says more
        // than either.
        let next = recap.next.map { DialogueLine(kind: .next, label: "Next", text: $0) }
        if let waiting, let next, recap.asksUser {
            return lines + [waiting.items.count > 1 ? waiting : .init(kind: .decision, label: waiting.label, text: next.text)]
        }
        return lines + [waiting, next].compactMap(\.self)
    }

    private static func decision(_ waiting: SessionOverview.Waiting) -> DialogueLine {
        if case .question(let question) = waiting, question.items.count > 1 {
            return .init(kind: .decision, label: "Asks you", text: question.sentence ?? "", items: question.items)
        }
        return .init(kind: .decision, label: "Asks you", text: SessionOverviewWording.text(for: waiting))
    }
}
