//
//  OpenSessionBoard.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation
import Observation

/// The sessions open right now, each with its overview. One instance feeds
/// every surface that lists them.
@MainActor
@Observable
final class OpenSessionBoard {

    struct Entry: Equatable, Sendable, Identifiable {
        let session: OpenSession
        let title: String
        /// nil until the index has the session's first ask.
        let overview: SessionOverview?

        var id: String { session.id }

        /// `Session.id` of the same conversation in the index.
        var scopedSessionId: String {
            ProviderScopedID(provider: .claudeCode, rawSessionId: session.sessionId).value
        }

        var state: SessionOverview.State {
            if let overview { return overview.state }
            switch session.activity {
            case .working: return .working
            case .waitingForInput, .waitingForPermission: return .waiting
            case .finished, .unknown: return .done
            }
        }

        @MainActor var agentName: String { SessionOverviewWording.agentName(for: scopedSessionId) }

        var lastAskedAt: Date {
            overview?.lastAsk.askedAt ?? session.startedAt ?? .distantPast
        }
    }

    /// In the order the sessions were opened. nil until they are loaded, and
    /// while the status files cannot be read — hide the surface instead of
    /// showing an empty list.
    private(set) var entries: [Entry]?
    /// Tells the two apart: loading takes seconds while the index is busy.
    private(set) var isUnreadable = false

    /// The index of the open sessions, for as long as the app runs.
    struct Index {
        let source: SQLiteConversationSource
        /// Imports what this session, or every one if nil, changed lately.
        let importDelayedChanges: (String?) -> Void
    }

    @ObservationIgnored let loader: SessionOverviewLoader
    @ObservationIgnored private let store: AppStateStore
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let watcher: OpenSessionWatcher
    @ObservationIgnored private var listing: OpenSessionListing = .unreadable
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var isStarted = false
    /// The dashboard may show another source. Open sessions are Claude Code's
    /// all the same, and its index goes on in the background.
    @ObservationIgnored private var knownIndex: Index?
    /// Opens it when the app started with another source on screen.
    @ObservationIgnored var openIndex: (() -> Index?)?
    @ObservationIgnored private var knownSessions: [String: Session] = [:]

    init(
        store: AppStateStore,
        settings: AppSettings,
        reader: OpenSessionReader = OpenSessionReader(),
        loader: SessionOverviewLoader = SessionOverviewLoader()
    ) {
        self.store = store
        self.settings = settings
        self.loader = loader
        self.watcher = OpenSessionWatcher(reader: reader)
    }

    /// Safe to call from every surface that shows the board.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        watcher.start { [weak self] listing in
            Task { @MainActor in self?.apply(listing) }
        }
        observeIndex()
        observeSettings()
    }

    /// `.unknown` for a session that is not open.
    func activity(sessionId: String) -> SessionActivity {
        guard case .sessions(let sessions) = listing else { return .unknown }
        let rawId = ProviderScopedID.rawID(from: sessionId)
        return sessions.first { $0.sessionId == rawId }?.activity ?? .unknown
    }

    /// All of an answer, as it was written.
    func text(of answer: SessionOverview.Answer, in entry: Entry) async -> String? {
        guard let source = claudeCodeSource() else { return nil }
        return await loader.text(of: answer, sessionId: entry.scopedSessionId, source: source)
    }

    private func claudeCodeSource() -> SQLiteConversationSource? {
        if let current = store.sqliteConversationSource, current.provider == .claudeCode,
           // Another folder of Claude Code's does not hold the open sessions.
           knownIndex == nil || current.sourceId == ProviderKind.claudeCode.rawValue {
            knownIndex = Index(source: current, importDelayedChanges: store.importDelayedChanges ?? { _ in })
        } else if knownIndex == nil, settings.floatingSessions.isShown, let index = openIndex?() {
            knownIndex = index
            // It has yet to import what changed since the app last ran, large
            // sessions last.
            refreshLater(after: [3, 10, 30, 120, 600])
        }
        return knownIndex?.source
    }

    /// An index that is not on screen does not tell when it has changed.
    private func refreshLater(after delays: [Int]) {
        Task { [weak self] in
            for delay in delays {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !isIndexOnScreen else { return }
                refresh()
            }
        }
    }

    private var isIndexOnScreen: Bool {
        store.sqliteConversationSource.map { $0.sourceId == knownIndex?.source.sourceId } ?? false
    }

    /// A name someone gave the session, then what the sidebar calls it, then
    /// the folder-made name.
    static func title(for session: OpenSession, indexed: Session?) -> String {
        let name = session.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty, !session.isNameDerived { return name }
        if let indexed {
            let resolved = SessionTitleResolver.resolve(session: indexed, firstTurnPreview: nil)
            if resolved.origin != .idPrefix { return resolved.text }
        }
        return name.isEmpty ? String(session.sessionId.prefix(8)) : name
    }

    // MARK: - Refreshing

    private func apply(_ listing: OpenSessionListing) {
        importTurnBoundaries(from: self.listing, to: listing)
        self.listing = listing
        isUnreadable = listing == .unreadable
        refresh()
    }

    /// The index puts off a large session that is being written to. Its new
    /// ask and its answer should not wait.
    private func importTurnBoundaries(from old: OpenSessionListing, to new: OpenSessionListing) {
        guard case .sessions(let before) = old, case .sessions(let after) = new else { return }
        let wasWorking = Dictionary(
            before.map { ($0.sessionId, $0.activity == .working) }, uniquingKeysWith: { first, _ in first }
        )
        let turned = after.filter { session in
            // One that has just been opened may be at work already.
            (wasWorking[session.sessionId] ?? false) != (session.activity == .working)
        }
        guard !turned.isEmpty else { return }
        Task { [weak self] in
            // The status can change a moment before the line is written.
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            _ = claudeCodeSource()
            for session in turned { knownIndex?.importDelayedChanges(session.sessionId) }
            refreshLater(after: [2, 5])
        }
    }

    private func observeIndex() {
        withObservationTracking {
            _ = store.sqliteConversationGeneration
            _ = store.sessions
            _ = store.sqliteConversationSource?.sourceId
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.refresh()
                self?.observeIndex()
            }
        }
    }

    private func observeSettings() {
        withObservationTracking {
            let prefs = settings.floatingSessions
            watcher.setReadsBranches(prefs.isShown && prefs[.branch])
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.observeSettings()
                if self.knownIndex == nil { self.refresh() }
            }
        }
    }

    /// Waits for the index, which tells a new conversation from an old one.
    private func followTitles() {
        guard !settings.sessionTitles.isEmpty, case .sessions(let sessions) = listing,
              store.sessions.contains(where: { $0.provider == .claudeCode }) else { return }
        func indexed(_ id: String) -> Session? {
            store.sessions.first { $0.provider == .claudeCode && $0.rawSessionId == id }
        }
        var titles = settings.sessionTitles
        titles.follow(sessions) { old, new in
            guard let start = indexed(new)?.startTime, let end = indexed(old)?.endTime else { return true }
            return start >= end
        }
        if titles != settings.sessionTitles { settings.sessionTitles = titles }
    }

    /// One pass at a time; changes that arrive meanwhile start one more.
    private func refresh() {
        followTitles()
        needsRefresh = true
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while let self, self.needsRefresh {
                self.needsRefresh = false
                let entries = await self.loadEntries()
                if self.entries != entries { self.entries = entries }
            }
            self?.refreshTask = nil
        }
    }

    private func loadEntries() async -> [Entry]? {
        guard case .sessions(let sessions) = listing else { return nil }
        let source = claudeCodeSource()
        let openIds = Set(sessions.map(\.sessionId))
        var current = store.sessions.filter { $0.provider == .claudeCode && openIds.contains($0.rawSessionId) }
        if let source, !isIndexOnScreen { current += await Self.sessions(openIds, in: source.store) }
        let indexed = Dictionary(current.map { ($0.rawSessionId, $0) }, uniquingKeysWith: { first, _ in first })
            .merging(knownSessions.filter { openIds.contains($0.key) }) { current, _ in current }
        knownSessions = indexed
        var entries: [Entry] = []
        for session in sessions {
            var overview: SessionOverview?
            if let source {
                overview = await loader.load(
                    sessionId: ProviderScopedID(provider: .claudeCode, rawSessionId: session.sessionId).value,
                    source: source,
                    activity: session.activity
                )
            }
            entries.append(Entry(
                session: session,
                title: Self.title(for: session, indexed: indexed[session.sessionId]),
                overview: overview
            ))
        }
        return entries
    }

    @concurrent
    private nonisolated static func sessions(_ rawIds: Set<String>, in store: ProviderStore) async -> [Session] {
        rawIds.compactMap { rawId in
            let id = ProviderScopedID(provider: .claudeCode, rawSessionId: rawId).value
            return (try? store.session(id: id)).map { SessionShellProjection.session($0, provider: .claudeCode) }
        }
    }
}
