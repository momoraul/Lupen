//
//  SessionOverview.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// One line Claude Code writes when the user has been away: what the session
/// is about and what comes next.
struct Recap: Equatable, Sendable {
    let text: String
    let createdAt: Date
}

/// A prompt, answer or interruption in a session, tools left out.
struct DialogueStep: Equatable, Sendable {
    let turnId: String
    let kind: StepKind
    let timestamp: Date
    let text: String
}

/// What a session is doing, as far as a live source can tell.
enum SessionActivity: Equatable, Sendable {
    case working
    case finished
    case waitingForPermission
    /// A question box is open in the terminal; its text is not in the index.
    case waitingForInput
    /// No live source (closed session, Codex, unreadable status).
    case unknown
}

/// The state of a session at a glance: what was asked last, where it stands,
/// what it waits for, and the asks and outcomes that led here.
///
/// Built only from what the conversation already contains. No model is called.
struct SessionOverview: Equatable, Sendable {

    struct Exchange: Equatable, Sendable {
        let turnId: String
        let askedAt: Date
        let ask: String
        /// The question a short reply such as "ok" answers.
        let repliesTo: String?
        /// First sentence of the last answer before the next ask.
        let outcome: String?
        /// Differs from `turnId` when compaction or a notification split the
        /// work into several turns.
        let answerTurnId: String?
    }

    /// A stretch of work: the asks up to a recap, and what the recap says came
    /// of them. An ask that no recap covers is a step of its own.
    struct Step: Equatable, Sendable {
        /// Oldest first. Never empty.
        let exchanges: [Exchange]
        let recap: RecapParts?
    }

    struct Day: Equatable, Sendable {
        let date: Date
        let headline: String
        /// Oldest first.
        let steps: [Step]

        var exchanges: [Exchange] { steps.flatMap(\.exchanges) }
    }

    enum StopReason: Equatable, Sendable {
        /// What the transcript says, e.g. a usage limit or an API error.
        case message(String)
        case interrupted
        case unfinished
    }

    enum Now: Equatable, Sendable {
        case recap(RecapParts, Date)
        /// How the last answer begins.
        case reply(String)
        case stopped(StopReason)
        case working
    }

    enum Waiting: Equatable, Sendable {
        case question(ClosingQuestion)
        case input
        case permission
    }

    enum State: Equatable, Sendable {
        case working, waiting, stopped, done
    }

    struct EarlierRecap: Equatable, Sendable {
        let parts: RecapParts
        let createdAt: Date
        /// 0 when it was written during the last exchange.
        let exchangesBefore: Int
    }

    let state: State
    /// When the state began: the ask while working, the answer otherwise.
    let stateSince: Date
    let lastAsk: Exchange
    let now: Now
    let waiting: Waiting?
    let stopReason: StopReason?
    /// Context for a `now` that is not a recap.
    let earlierRecap: EarlierRecap?
    /// Oldest first.
    let days: [Day]

    var exchangeCount: Int { days.reduce(0) { $0 + $1.exchanges.count } }
}

// MARK: - Building

extension SessionOverview {

    /// Without a live source, an unanswered ask older than this is a session
    /// that was closed, not one that is still working.
    static let unknownActivityWindow: TimeInterval = 600

    /// Resending the same words this soon is a retry of the same ask.
    private static let retryWindow: TimeInterval = 600

    static func make(
        steps: [DialogueStep],
        recaps: [Recap],
        activity: SessionActivity,
        now currentDate: Date = Date(),
        calendar: Calendar = .current
    ) -> SessionOverview? {
        var drafts = Self.drafts(from: steps)
        guard !drafts.isEmpty else { return nil }
        attach(recaps, to: &drafts)

        let exchanges = drafts.indices.map { index in
            exchange(from: drafts[index], after: index > 0 ? drafts[index - 1] : nil)
        }
        let last = drafts[drafts.count - 1]
        let lastExchange = exchanges[exchanges.count - 1]
        let isWorking = Self.isWorking(last, activity: activity, currentDate: currentDate)
        let stopReason = isWorking ? nil : Self.stopReason(of: last, activity: activity)
        let waiting = Self.waiting(
            on: last, activity: activity, isWorking: isWorking, stopReason: stopReason
        )
        let now = Self.now(of: last, isWorking: isWorking, stopReason: stopReason)

        let state: State
        let since: Date
        if waiting != nil {
            state = .waiting
            since = last.endedAt ?? last.lastStepAt
        } else if isWorking {
            state = .working
            since = last.askedAt
        } else {
            state = stopReason == nil ? .done : .stopped
            since = last.endedAt ?? last.lastStepAt
        }

        return SessionOverview(
            state: state,
            stateSince: since,
            lastAsk: lastExchange,
            now: now,
            waiting: waiting,
            stopReason: stopReason,
            earlierRecap: earlierRecap(in: drafts, now: now),
            days: days(of: exchanges, drafts: drafts, calendar: calendar)
        )
    }

    // MARK: Pairing asks with answers

    private struct Draft {
        let turnId: String
        let askedAt: Date
        let ask: String
        var answer: DialogueStep?
        var lastThought: DialogueStep?
        var stopReason: StopReason?
        var endedAt: Date?
        var lastStepAt: Date
        var recaps: [Recap] = []

        /// Work picked up again: a tool call, a notification, a retry.
        mutating func reopen(at date: Date) {
            stopReason = nil
            endedAt = nil
            lastStepAt = date
        }

        mutating func close(at date: Date, reason: StopReason?) {
            stopReason = reason
            endedAt = date
            lastStepAt = date
        }
    }

    private static func drafts(from steps: [DialogueStep]) -> [Draft] {
        let ordered = steps.enumerated().sorted {
            ($0.element.timestamp, $0.offset) < ($1.element.timestamp, $1.offset)
        }.map(\.element)

        var drafts: [Draft] = []
        for step in ordered {
            if step.kind == .prompt, let ask = OverviewText.humanAsk(from: step.text) {
                let draft = Draft(
                    turnId: step.turnId, askedAt: step.timestamp, ask: ask, lastStepAt: step.timestamp
                )
                if let previous = drafts.last, previous.ask == ask,
                   step.timestamp.timeIntervalSince(previous.askedAt) < retryWindow {
                    drafts[drafts.count - 1] = draft
                } else {
                    drafts.append(draft)
                }
                continue
            }
            // Compacting an idle session is not work; the recap still stands.
            guard !drafts.isEmpty, step.kind != .prompt || !OverviewText.isCompactSummary(step.text)
            else { continue }
            apply(step, to: &drafts[drafts.count - 1])
        }
        return drafts
    }

    private static func apply(_ step: DialogueStep, to draft: inout Draft) {
        switch step.kind {
        case .prompt, .toolCall, .toolResult:
            draft.reopen(at: step.timestamp)
        case .thought:
            draft.reopen(at: step.timestamp)
            if !step.text.isEmpty { draft.lastThought = step }
        case .interruption:
            draft.close(at: step.timestamp, reason: .interrupted)
        case .reply, .stop:
            if isCutOff(step.text) {
                draft.close(at: step.timestamp, reason: .message(step.text))
            } else {
                draft.close(at: step.timestamp, reason: nil)
                if !step.text.isEmpty, step.text != "No response requested." { draft.answer = step }
            }
        }
    }

    private static func isCutOff(_ text: String) -> Bool {
        OverviewText.firstMatch(of: cutOffMessage, in: text) != nil
    }

    private static let cutOffMessage = OverviewText.pattern(
        #"^\s*(?:You(?:'|’)ve (?:hit|reached) your|You(?:'|’)re out of|Claude (?:AI )?usage limit|API Error|Request timed out|Prompt is too long)"#
    )

    private static func attach(_ recaps: [Recap], to drafts: inout [Draft]) {
        for recap in recaps.sorted(by: { $0.createdAt < $1.createdAt }) {
            guard let index = drafts.lastIndex(where: { $0.askedAt <= recap.createdAt }) else { continue }
            drafts[index].recaps.append(recap)
        }
    }

    private static func exchange(from draft: Draft, after previous: Draft?) -> Exchange {
        let source = draft.answer ?? draft.lastThought
        var repliesTo: String?
        if OverviewText.isShortReply(draft.ask), let answer = previous?.answer {
            repliesTo = ClosingQuestion.find(in: answer.text)?.summary
        }
        return Exchange(
            turnId: draft.turnId,
            askedAt: draft.askedAt,
            ask: draft.ask,
            repliesTo: repliesTo,
            outcome: source.flatMap { OverviewText.firstSentence(of: $0.text) },
            answerTurnId: source?.turnId
        )
    }

    // MARK: Where the last exchange stands

    private static func isWorking(_ draft: Draft, activity: SessionActivity, currentDate: Date) -> Bool {
        switch activity {
        case .working, .waitingForPermission, .waitingForInput:
            return true
        case .finished:
            return false
        case .unknown:
            return draft.endedAt == nil
                && currentDate.timeIntervalSince(draft.lastStepAt) < unknownActivityWindow
        }
    }

    private static func stopReason(of draft: Draft, activity: SessionActivity) -> StopReason? {
        if draft.endedAt != nil { return draft.stopReason }
        if draft.answer != nil { return nil }
        // The live status usually turns idle a moment before the index has
        // the answer, so what the session said last stands in for it.
        return activity == .finished && draft.lastThought != nil ? nil : .unfinished
    }

    private static func waiting(
        on draft: Draft, activity: SessionActivity, isWorking: Bool, stopReason: StopReason?
    ) -> Waiting? {
        switch activity {
        case .waitingForPermission: return .permission
        case .waitingForInput: return .input
        case .working, .finished, .unknown: break
        }
        guard !isWorking, stopReason == nil, let answer = draft.answer else { return nil }
        return ClosingQuestion.find(in: answer.text).map(Waiting.question)
    }

    private static func now(of draft: Draft, isWorking: Bool, stopReason: StopReason?) -> Now {
        if isWorking { return .working }
        // A recap older than the last answer describes the step before it.
        if let recap = draft.recaps.last, recap.createdAt >= draft.lastStepAt {
            return .recap(RecapParts(recap.text), recap.createdAt)
        }
        if let stopReason { return .stopped(stopReason) }
        let text = (draft.answer ?? draft.lastThought)?.text ?? ""
        return OverviewText.opening(of: text).map(Now.reply) ?? .stopped(.unfinished)
    }

    private static func earlierRecap(in drafts: [Draft], now: Now) -> EarlierRecap? {
        if case .recap = now { return nil }
        guard let index = drafts.lastIndex(where: { !$0.recaps.isEmpty }),
              let recap = drafts[index].recaps.last else { return nil }
        return EarlierRecap(
            parts: RecapParts(recap.text),
            createdAt: recap.createdAt,
            exchangesBefore: drafts.count - 1 - index
        )
    }

    // MARK: Flow

    private static func days(of exchanges: [Exchange], drafts: [Draft], calendar: Calendar) -> [Day] {
        var days: [Day] = []
        var start = 0
        for index in exchanges.indices {
            let date = calendar.startOfDay(for: exchanges[index].askedAt)
            let isLastOfDay = index == exchanges.count - 1
                || calendar.startOfDay(for: exchanges[index + 1].askedAt) != date
            guard isLastOfDay else { continue }
            let steps = steps(of: Array(exchanges[start...index]), drafts: drafts[start...index])
            days.append(Day(
                date: date,
                headline: steps.last { $0.recap != nil }?.recap?.title
                    ?? exchanges[index].outcome
                    ?? exchanges[index].ask,
                steps: steps
            ))
            start = index + 1
        }
        return days
    }

    private static func steps(of exchanges: [Exchange], drafts: ArraySlice<Draft>) -> [Step] {
        var steps: [Step] = []
        var open: [Exchange] = []
        for (exchange, draft) in zip(exchanges, drafts) {
            open.append(exchange)
            // The last one covers those written before it.
            guard let recap = draft.recaps.last else { continue }
            steps.append(Step(exchanges: open, recap: RecapParts(recap.text)))
            open = []
        }
        return steps + open.map { Step(exchanges: [$0], recap: nil) }
    }
}
