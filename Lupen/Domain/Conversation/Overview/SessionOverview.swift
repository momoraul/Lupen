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
    /// Where the session was working.
    var folder: String?
}

struct Commit: Equatable, Sendable {
    /// Without the bracketed tags some teams put first.
    let title: String
    let date: Date

    init(title: String, date: Date) {
        self.title = OverviewText.replace(Self.tags, in: title, with: "")
        self.date = date
    }

    /// Meant to be folded into another commit.
    var isFixup: Bool { ["fixup! ", "squash! ", "amend! "].contains(where: title.hasPrefix) }

    private static let tags = OverviewText.pattern(#"^(?:\[[^\]]*\]\s*)+(?=\S)"#)
}

/// A prompt, answer or interruption in a session, tools left out.
struct DialogueStep: Equatable, Sendable {
    var id = ""
    let turnId: String
    let kind: StepKind
    let timestamp: Date
    var text: String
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
/// what it waits for, and the work that led here.
///
/// Built only from what the conversation already contains. No model is called.
struct SessionOverview: Equatable, Sendable {

    struct Exchange: Equatable, Sendable, Identifiable {
        let turnId: String
        let askedAt: Date
        let ask: String
        /// The question it answers, when it says too little without it.
        let repliesTo: String?
        /// The last one before the next ask or, while it is worked on, what
        /// was said last.
        let answer: Answer?
        /// Made between the ask and the end of its answer.
        var commits: [Commit] = []

        /// Asks sent one after another share a turn.
        var id: String { "\(turnId) \(askedAt.timeIntervalSinceReferenceDate)" }
    }

    /// Its beginning, and where to find the rest: a long session has megabytes
    /// of answers.
    struct Answer: Equatable, Sendable {
        /// Its first sentences. Empty when it is only a table or code.
        let opening: String
        let hasMore: Bool
        let stepId: String
        let givenAt: Date

        fileprivate init(_ step: DialogueStep) {
            opening = OverviewText.opening(of: step.text) ?? ""
            hasMore = OverviewText.visibleLength(of: step.text) > opening.count
            stepId = step.id
            givenAt = step.timestamp
        }
    }

    /// Everything done about one piece of work before the next.
    struct Chapter: Equatable, Sendable {
        /// What the work is about, in the words of its last recap or, without
        /// one, of the ask.
        let subject: String
        /// Whether that is its only ask, so that both next to each other say
        /// the same twice.
        let isNamedByOnlyAsk: Bool
        /// How far it had got by the last recap.
        let status: String?
        /// Oldest first. Never empty.
        let exchanges: [Exchange]

        var lastAskedAt: Date { exchanges.last?.askedAt ?? .distantPast }
        var commits: [Commit] { exchanges.flatMap(\.commits) }
    }

    enum StopReason: Equatable, Sendable {
        /// What the transcript says, e.g. a usage limit or an API error.
        case message(String)
        case interrupted
        case unfinished
    }

    enum Now: Equatable, Sendable {
        case recap(RecapParts)
        case answered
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

    let state: State
    /// When the state began: the ask while working, the answer otherwise.
    let stateSince: Date
    let lastAsk: Exchange
    let now: Now
    let waiting: Waiting?
    let stopReason: StopReason?
    /// Oldest first. The last one is what the session is on.
    let chapters: [Chapter]
    /// Where the current work stood before the last ask. nil while a recap
    /// covers all of it.
    let statusBefore: String?

    var subject: String { chapters.last?.subject ?? lastAsk.ask }
    var exchangeCount: Int { chapters.reduce(0) { $0 + $1.exchanges.count } }

    /// How far the current work has got. Nothing while a later ask is being
    /// worked on: see `statusBefore`.
    var status: String? {
        if case .recap = now { chapters.last?.status } else { nil }
    }

    /// The newest one that has its final answer. nil before the first.
    var lastAnswered: Exchange? {
        chapters.reversed().lazy.flatMap { $0.exchanges.reversed() }
            .first { $0.answer != nil && (now != .working || $0 != lastAsk) }
    }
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
        commits: [Commit] = [],
        activity: SessionActivity,
        now currentDate: Date = Date()
    ) -> SessionOverview? {
        var drafts = Self.drafts(from: steps)
        guard !drafts.isEmpty else { return nil }
        attach(recaps, to: &drafts)

        let last = drafts[drafts.count - 1]
        let isWorking = Self.isWorking(last, activity: activity, currentDate: currentDate)
        var exchanges = drafts.indices.map { index in
            exchange(
                from: drafts[index], after: index > 0 ? drafts[index - 1] : nil,
                isWorking: isWorking && index == drafts.count - 1
            )
        }
        for commit in commits {
            guard let index = drafts.lastIndex(where: { $0.askedAt <= commit.date }) else { continue }
            let next = index + 1 < drafts.count ? drafts[index + 1].askedAt : isWorking ? currentDate : nil
            if commit.date <= drafts[index].workEnd(before: next) { exchanges[index].commits.append(commit) }
        }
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

        let chapters = Self.chapters(of: exchanges, drafts: drafts)
        return SessionOverview(
            state: state,
            stateSince: since,
            lastAsk: exchanges[exchanges.count - 1],
            now: now,
            waiting: waiting,
            stopReason: stopReason,
            chapters: chapters,
            statusBefore: statusBefore(now: now, chapters: chapters, drafts: drafts)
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

        var lastSaid: DialogueStep? {
            [answer, lastThought].compactMap(\.self).max { $0.timestamp < $1.timestamp }
        }

        /// Work on it goes on until it is answered. When the next ask came
        /// first, the tool calls up to then are not among the steps.
        func workEnd(before next: Date?) -> Date {
            guard let next, endedAt == nil else { return lastStepAt }
            return min(next, lastStepAt.addingTimeInterval(Self.longestSilence))
        }

        /// Past this, the session was closed rather than at work.
        private static let longestSilence: TimeInterval = 3_600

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
            if step.kind == .prompt, let ask = OverviewText.humanAsk(from: step.text),
               !isCommandBody(step, after: drafts.last) {
                let draft = Draft(
                    turnId: step.turnId, askedAt: step.timestamp, ask: ask, lastStepAt: step.timestamp
                )
                if let previous = drafts.last, previous.ask == ask, previous.answer == nil,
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

    /// What a slash command stands for, written down with the command itself.
    private static func isCommandBody(_ step: DialogueStep, after previous: Draft?) -> Bool {
        guard let previous, previous.ask.hasPrefix("/") else { return false }
        return previous.turnId == step.turnId && previous.askedAt == step.timestamp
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
                if !step.text.isEmpty, step.text != "No response requested." {
                    draft.answer = step
                    draft.answer?.text = OverviewText.answer(from: step.text)
                }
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

    private static func exchange(from draft: Draft, after previous: Draft?, isWorking: Bool) -> Exchange {
        var repliesTo: String?
        if OverviewText.leansOnQuestion(draft.ask), let answer = previous?.answer {
            let isShort = OverviewText.isShortReply(draft.ask)
            repliesTo = (isShort ? ClosingQuestion.find(in: answer.text)?.summary : nil)
                ?? ClosingQuestion.plainQuestion(in: answer.text)
        }
        return Exchange(
            turnId: draft.turnId,
            askedAt: draft.askedAt,
            ask: draft.ask,
            repliesTo: repliesTo,
            answer: (isWorking ? draft.lastSaid : draft.answer ?? draft.lastThought).map(Answer.init)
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
            return .recap(RecapParts(recap.text))
        }
        return stopReason.map(Now.stopped) ?? .answered
    }

    /// A recap says more than an answer, but only until the next answer.
    private static func statusBefore(now: Now, chapters: [Chapter], drafts: [Draft]) -> String? {
        if case .recap = now { return nil }
        return drafts.suffix(2).contains { !$0.recaps.isEmpty } ? chapters.last?.status : nil
    }

    // MARK: Chapters

    /// A stretch of the conversation before it is joined with its neighbours.
    private struct Stretch {
        let subject: String
        let recap: RecapParts?
        var exchanges: [Exchange]
        var asksSinceRecap = 0
    }

    /// Past this many asks a recap no longer says what the session is on.
    private static let recapReach = 5
    /// After a night away, asks no longer belong to the recap that comes next.
    private static let sittingGap: TimeInterval = 6 * 3_600

    private static func chapters(of exchanges: [Exchange], drafts: [Draft]) -> [Chapter] {
        var stretches: [Stretch] = []
        var start = 0
        for index in drafts.indices {
            if index > start, drafts[index].askedAt.timeIntervalSince(drafts[index - 1].lastStepAt) > sittingGap {
                addAsks(exchanges[start..<index], to: &stretches)
                start = index
            }
            // The last one covers those written before it.
            guard let recap = drafts[index].recaps.last.map({ RecapParts($0.text) }) else { continue }
            stretches.append(Stretch(subject: recap.subject, recap: recap, exchanges: Array(exchanges[start...index])))
            start = index + 1
        }
        addAsks(exchanges[start...], to: &stretches)
        return ChapterGrouping.groups(of: stretches.map { $0.recap?.subject }).map { group in
            let members = stretches[group.members]
            let last = members.last?.recap
            let exchanges = members.flatMap(\.exchanges)
            return Chapter(
                subject: stretches[group.lead].subject,
                isNamedByOnlyAsk: exchanges.count == 1 && stretches[group.lead].recap == nil,
                // All that a recap which did not name the work has to say.
                status: group.lead == group.members.upperBound - 1 ? last?.status : last?.progress,
                exchanges: exchanges
            )
        }
    }

    /// Asks no recap was written about: each is a piece of work of its own,
    /// except for those that only carry on ("ok", "commit it").
    private static func addAsks(_ asks: ArraySlice<Exchange>, to stretches: inout [Stretch]) {
        let continues = stretches.last.map {
            $0.recap != nil && $0.asksSinceRecap + asks.count <= recapReach
        } ?? false
        for ask in asks {
            if !stretches.isEmpty, continues || OverviewText.isShortReply(ask.ask) {
                stretches[stretches.count - 1].exchanges.append(ask)
                stretches[stretches.count - 1].asksSinceRecap += 1
            } else {
                stretches.append(Stretch(subject: OverviewText.subject(of: ask.ask), recap: nil, exchanges: [ask]))
            }
        }
    }
}
