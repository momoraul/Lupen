//
//  FloatingSessionsModel.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation
import Observation

/// State of the floating sessions window: which session is open, what is
/// typed for it, and whether it was delivered.
@MainActor
@Observable
final class FloatingSessionsModel {

    enum ReplyAvailability: Equatable {
        case ready
        /// Codex takes no messages from outside.
        case ownAppOnly
        /// The user has not installed the reply plugin.
        case off
        /// This version of Lupen comes with a newer plugin.
        case needsUpdate
        case connecting
        /// The session did not announce the installed plugin before the timeout.
        case needsReload
        /// The session runs a Claude Code that is too old for the plugin.
        case needsNewerClaude
        /// A dialog in the terminal has to be answered first.
        case dialogOpen
        case unavailable
    }

    enum Delivery: Equatable {
        case sending
        case sent
        /// Handed over, but not in the conversation yet.
        case queued
        case failed(String)
    }

    struct TitleEdit: Equatable {
        let id: String
        let initialText: String
    }

    let settings: AppSettings
    private let board: OpenSessionBoard
    private let codexBoard: OpenCodexBoard?
    private let reader: OpenSessionReader
    private let replies: SessionReplies
    @ObservationIgnored let openReplySettings: () -> Void

    private(set) var expandedId: String?
    /// Never saved: the list starts without its hidden sessions.
    private(set) var showsHidden = false
    private(set) var justStartedWaiting: Set<String> = []
    private(set) var deliveries: [String: Delivery] = [:]
    var drafts: [String: String] = [:]
    private(set) var titleEdit: TitleEdit?

    /// Local to this window's model. Acknowledging a prompt never sends a
    /// message or changes the session's actual waiting state.
    private var seen: [ProviderKind: [String: WaitingItem]] = [:]

    enum WaitingItem: Equatable {
        case question(exchange: String, step: String?, since: Date, question: ClosingQuestion)
        case dialog(status: OpenSession.Status, since: Date?, startedAt: Date?)

        init?(_ entry: OpenSessionBoard.Entry) {
            guard entry.state == .waiting else { return nil }
            if let overview = entry.overview, case .question(let question) = overview.waiting {
                self = .question(
                    exchange: overview.lastAsk.id, step: overview.lastAsk.answer?.stepId,
                    since: overview.stateSince, question: question
                )
            } else {
                // Some status files omit the timestamp. A new exchange must
                // still rearm the badge even if we missed the busy state.
                let session = entry.session
                self = .dialog(
                    status: session.status, since: session.statusUpdatedAt ?? entry.overview?.lastAsk.askedAt,
                    startedAt: session.startedAt
                )
            }
        }
    }

    private var isPointerInside = false
    /// Row order to keep while the user points at the window or reads a
    /// session, so nothing moves away from under a click.
    private var held: (order: FloatingSessionsPrefs.Order, ids: [String])?

    @ObservationIgnored private var lastStates: [String: SessionOverview.State] = [:]

    init(
        board: OpenSessionBoard,
        codexBoard: OpenCodexBoard? = nil,
        settings: AppSettings,
        reader: OpenSessionReader = OpenSessionReader(),
        replies: SessionReplies,
        openReplySettings: @escaping () -> Void = {}
    ) {
        self.board = board
        self.codexBoard = codexBoard
        self.settings = settings
        self.reader = reader
        self.replies = replies
        self.openReplySettings = openReplySettings
    }

    /// Top to bottom, without the hidden ones.
    var entries: [OpenSessionBoard.Entry]? {
        let hiddenIds = hiddenIds
        return allEntries?.filter { !hiddenIds.contains($0.id) }
    }

    var hiddenEntries: [OpenSessionBoard.Entry] {
        let hiddenIds = hiddenIds
        return hiddenIds.isEmpty ? [] : (allEntries ?? []).filter { hiddenIds.contains($0.id) }
    }

    var allEntries: [OpenSessionBoard.Entry]? {
        guard let entries = openEntries else { return nil }
        let prefs = settings.floatingSessions
        if prefs.order.movesOnItsOwn, let held, held.order == prefs.order {
            return SessionArrangement.sorted(entries, like: held.ids)
        }
        return SessionArrangement.arranged(entries, by: prefs.order, places: prefs.places)
    }

    /// Of every agent that is turned on, in the order they were opened. nil
    /// until they are loaded, and when none can be read.
    private var openEntries: [OpenSessionBoard.Entry]? {
        let prefs = settings.floatingSessions
        let codex = prefs[.codex] ? codexBoard?.entries : []
        guard prefs[.claudeCode] else { return codex }
        guard let claude = board.entries else {
            // One that cannot be read should not take the other one away.
            return board.isUnreadable && codex?.isEmpty == false ? codex : nil
        }
        // Not worth waiting for: Codex's take a moment, Claude Code's seconds.
        guard let codex, !codex.isEmpty else { return claude }
        return (claude + codex).sorted {
            ($0.session.startedAt ?? .distantPast) < ($1.session.startedAt ?? .distantPast)
        }
    }

    /// Why there are no entries, unless they are still being loaded.
    var isUnreadable: Bool {
        settings.floatingSessions[.claudeCode] ? board.isUnreadable : codexBoard?.isUnreadable ?? false
    }

    var providers: [ProviderKind] { settings.floatingSessions.providers }

    var level: FloatingSessionsPrefs.Level {
        get { settings.floatingSessions.level }
        set { settings.floatingSessions.level = newValue }
    }

    var isCollapsed: Bool {
        get { settings.floatingSessions.isCollapsed }
        set {
            if newValue {
                finishTitleEdit(nil)
                if let expandedId { toggle(expandedId) }
                showsHidden = false
            }
            settings.floatingSessions.isCollapsed = newValue
        }
    }

    var expandedEntry: OpenSessionBoard.Entry? {
        allEntries?.first { $0.id == expandedId }
    }

    func isSeen(_ entry: OpenSessionBoard.Entry) -> Bool {
        guard let item = seen[entry.session.provider]?[entry.id] else { return false }
        return item == WaitingItem(entry)
    }

    func toggleSeen(_ entry: OpenSessionBoard.Entry) {
        guard let item = WaitingItem(entry),
              let current = openEntries?.first(where: { $0.scopedSessionId == entry.scopedSessionId }),
              item == WaitingItem(current) else { return }
        seen[entry.session.provider, default: [:]][entry.id] = isSeen(entry) ? nil : item
        justStartedWaiting.remove(entry.id)
    }

    /// The waiting count includes only unseen prompts. Hidden rows count separately.
    func titles(of state: SessionOverview.State, isHidden: Bool = false) -> [String] {
        let labels = labels
        return (isHidden ? hiddenEntries : entries ?? [])
            .filter { $0.state == state && !isSeen($0) }.map { labels[$0.id]?.title ?? $0.title }
    }

    func toggle(_ id: String) {
        expandedId = expandedId == id ? nil : id
        updateHold()
    }

    /// All of an answer, as it was written.
    func text(of answer: SessionOverview.Answer, in entry: OpenSessionBoard.Entry) async -> String? {
        switch entry.session.provider {
        case .claudeCode: await board.text(of: answer, in: entry)
        case .codex: await codexBoard?.text(of: answer, in: entry)
        }
    }

    /// The main window shows nothing of a source that is turned off.
    func canOpenInLupen(_ entry: OpenSessionBoard.Entry) -> Bool {
        settings.enabledResolvedSources.contains { $0.id == entry.session.provider.rawValue }
    }

    // MARK: - Order

    var order: FloatingSessionsPrefs.Order {
        get { settings.floatingSessions.order }
        set {
            settings.floatingSessions.order = newValue
            held = nil
            updateHold()
        }
    }

    func pointerChanged(isInside: Bool) {
        isPointerInside = isInside
        updateHold()
    }

    private func updateHold() {
        if !isPointerInside, expandedId == nil, titleEdit == nil {
            held = nil
        } else if held?.order != order {
            held = allEntries.map { (order, $0.map(\.id)) }
        }
    }

    /// Puts a session in front of another one, or last.
    func move(_ id: String, before nextId: String?) {
        guard var sessions = allEntries?.map(\.session),
              let from = sessions.firstIndex(where: { $0.id == id }) else { return }
        let session = sessions.remove(at: from)
        sessions.insert(session, at: sessions.firstIndex { $0.id == nextId } ?? sessions.endIndex)

        var prefs = settings.floatingSessions
        prefs.places = SessionArrangement.places(
            for: sessions, keepingClosedOf: prefs.order == .manual ? prefs.places : []
        )
        prefs.order = .manual
        settings.floatingSessions = prefs
    }

    /// One step up (-1) or down (1).
    func move(_ id: String, by step: Int) {
        guard let ids = entries?.map(\.id), let from = ids.firstIndex(of: id),
              ids.indices.contains(from + step) else { return }
        let next = from + (step > 0 ? step + 1 : step)
        move(id, before: ids.indices.contains(next) ? ids[next] : nil)
    }

    private func rememberPlaces() {
        guard order == .manual, let sessions = openEntries?.map(\.session) else { return }
        let places = SessionArrangement.updated(settings.floatingSessions.places, for: sessions, now: Date())
        if places != settings.floatingSessions.places { settings.floatingSessions.places = places }
    }

    // MARK: - Hiding

    private var hiddenIds: Set<String> {
        let hidden = settings.floatingSessions.hidden
        guard !hidden.isEmpty, let sessions = openEntries?.map(\.session) else { return [] }
        return Set(SessionArrangement.updatedHidden(hidden, for: sessions, now: Date()).map(\.sessionId))
    }

    func hide(_ id: String) {
        guard let session = allEntries?.first(where: { $0.id == id })?.session else { return }
        if expandedId == id { toggle(id) }
        settings.floatingSessions.hidden = SessionArrangement.hiding(session, in: settings.floatingSessions.hidden)
    }

    func show(_ id: String) {
        guard let session = allEntries?.first(where: { $0.id == id })?.session else { return }
        settings.floatingSessions.hidden = SessionArrangement.showing(session, in: settings.floatingSessions.hidden)
        if hiddenEntries.isEmpty { showsHidden = false }
    }

    func setShowsHidden(_ showsHidden: Bool) {
        if !showsHidden {
            let hiddenIds = hiddenIds
            if let titleEdit, hiddenIds.contains(titleEdit.id) { finishTitleEdit(nil) }
            if let expandedId, hiddenIds.contains(expandedId) { toggle(expandedId) }
        }
        self.showsHidden = showsHidden
    }

    /// Turned off, the line still comes back above the hidden sessions, and in
    /// a list that would be empty without it.
    var hasHiddenLine: Bool {
        !hiddenEntries.isEmpty && (keepsHiddenLine || showsHidden || entries?.isEmpty == true)
    }

    var keepsHiddenLine: Bool {
        get { settings.floatingSessions.showsHiddenLine }
        set {
            if !newValue { setShowsHidden(false) }
            settings.floatingSessions.showsHiddenLine = newValue
        }
    }

    private func rememberHidden() {
        guard let sessions = openEntries?.map(\.session) else { return }
        let hidden = SessionArrangement.updatedHidden(settings.floatingSessions.hidden, for: sessions, now: Date())
        if hidden != settings.floatingSessions.hidden { settings.floatingSessions.hidden = hidden }
        if hiddenEntries.isEmpty { showsHidden = false }
    }

    // MARK: - Titles

    /// By session id.
    var labels: [String: SessionLabel] {
        SessionLabel.labels(
            for: allEntries ?? [], titles: settings.sessionTitles, fields: settings.floatingSessions.fields
        )
    }

    func editTitle(of id: String) {
        titleEdit = labels[id].map { TitleEdit(id: id, initialText: $0.title) }
        updateHold()
    }

    /// nil cancels. An empty title removes the one there was.
    func finishTitleEdit(_ text: String?) {
        guard let edit = titleEdit else { return }
        titleEdit = nil
        updateHold()
        // Saving an untouched folder name would freeze it.
        guard let text = text?.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces), text != edit.initialText,
            let session = allEntries?.first(where: { $0.id == edit.id })?.session else { return }
        settings.sessionTitles.set(text.isEmpty ? nil : text, for: session)
    }

    func removeTitle(of id: String) {
        settings.sessionTitles.remove(for: id)
    }

    // MARK: - Noticing changes

    static let highlightDuration: Duration = .seconds(1.6)

    func entriesChanged() {
        if let entries = board.entries {
            replies.watchForReloads(in: entries.map(\.session))
        }
        rememberPlaces()
        rememberHidden()
        if let expandedId, let allEntries, !allEntries.contains(where: { $0.id == expandedId }) {
            toggle(expandedId)
        }
        if let titleEdit, let allEntries, !allEntries.contains(where: { $0.id == titleEdit.id }) {
            finishTitleEdit(nil)
        }
        pruneSeen(.claudeCode, entries: board.entries)
        pruneSeen(.codex, entries: codexBoard?.entries)
        highlightNewlyWaiting()
    }

    /// An unavailable or filtered provider has no listing to reconcile yet.
    private func pruneSeen(_ provider: ProviderKind, entries: [OpenSessionBoard.Entry]?) {
        guard let entries, let markers = seen[provider], !markers.isEmpty else { return }
        let current = Set(entries.filter { isSeen($0) }.map(\.id))
        if current.count != markers.count {
            seen[provider] = markers.filter { current.contains($0.key) }
        }
    }

    private func highlightNewlyWaiting() {
        let states = Dictionary(uniqueKeysWithValues: (entries ?? []).map { ($0.id, $0.state) })
        let started = states.filter { id, state in
            state == .waiting && lastStates[id].map { $0 != .waiting } ?? false
        }.map(\.key)
        lastStates = states
        guard !started.isEmpty else { return }
        justStartedWaiting.formUnion(started)
        Task {
            try? await Task.sleep(for: Self.highlightDuration)
            justStartedWaiting.subtract(started)
        }
    }

    // MARK: - Replying

    func replyAvailability(for session: OpenSession) -> ReplyAvailability {
        guard session.provider == .claudeCode else { return .ownAppOnly }
        switch replies.pluginState {
        case .notInstalled: return .off
        case .needsUpdate: return .needsUpdate
        case .installed: break
        }
        switch session.status {
        case .waiting: return .dialogOpen
        case .unknown: return .unavailable
        case .busy, .idle, .shell: break
        }
        if replies.isListening(session) { return .ready }
        if case .other = session.kind { return .unavailable }
        if let version = session.claudeVersion, !ReplyPlugin.supports(claudeVersion: version) {
            return .needsNewerClaude
        }
        return replies.reloadTimedOut(for: session) ? .needsReload : .connecting
    }

    func send(to id: String) async {
        guard deliveries[id] != .sending else { return }
        let draft = drafts[id] ?? ""
        let prompt: String
        switch ReplyCourier.validate(draft) {
        case .success(let text): prompt = text
        case .failure(let failure):
            deliveries[id] = failure == .emptyPrompt ? nil : .failed(failure.message)
            return
        }
        deliveries[id] = .sending

        // A dialog may have opened since the card was drawn, and "yes" means
        // something else there.
        replies.refresh()
        let reader = reader
        let listing = await Task.detached { reader.read() }.value
        guard case .sessions(let sessions) = listing,
              let session = sessions.first(where: { $0.id == id }),
              replyAvailability(for: session) == .ready
        else {
            deliveries[id] = .failed("Not sent: the session changed. Check the terminal.")
            return
        }

        switch await replies.send(prompt, to: session) {
        case .success(let receipt):
            if drafts[id] == draft { drafts[id] = nil }
            let delivery: Delivery = receipt == .entered ? .sent : .queued
            deliveries[id] = delivery
            Task {
                try? await Task.sleep(for: .seconds(receipt == .entered ? 3 : 8))
                if deliveries[id] == delivery { deliveries[id] = nil }
            }
        case .failure(let failure):
            deliveries[id] = .failed(failure.message)
        }
    }

    func draftChanged(_ text: String, for id: String) {
        drafts[id] = text.isEmpty ? nil : text
        if case .failed = deliveries[id] { deliveries[id] = nil }
    }
}
