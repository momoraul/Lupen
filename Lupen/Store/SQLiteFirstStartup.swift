//
//  SQLiteFirstStartup.swift
//  Lupen
//
//  Created by jaden on 2026/06/10.
//

import Foundation

/// Maps SQLite session shells onto the `[Session]` surface the sidebar
/// already consumes (plan 3.2): titles, project, visibility, and the
/// request-derived time range — but never request rows or turns. The
/// sidebar's title chain (custom → cached → slug → id prefix) keeps
/// working; conversation/detail surfaces stay on their own queries.
enum SessionShellProjection {

    static func sessions(
        store: ProviderStore,
        provider: ProviderKind,
        pageSize: Int = 500
    ) throws -> [Session] {
        var rows: [StoreSessionRow] = []
        var cursor: StoreSessionPageCursor?
        repeat {
            let page = try store.sessionPage(
                visibleOnly: false, projectPath: nil, limit: pageSize, cursor: cursor
            )
            rows.append(contentsOf: page.rows)
            cursor = page.nextCursor
        } while cursor != nil

        return rows.map { session($0, provider: provider) }
    }

    static func session(_ row: StoreSessionRow, provider: ProviderKind) -> Session {
        Session(
            id: row.id,
            provider: provider,
            rawSessionId: row.rawId,
            requests: [],
            projectPath: row.projectPath,
            isVisibleInSessionList: row.visible,
            cachedTitle: row.cachedTitle,
            customTitle: row.customTitle,
            shellStartTime: row.startTime,
            shellEndTime: row.endTime,
            shellSlug: row.slug,
            shellGitBranch: row.lastGitBranch,
            shellFirstPrompt: row.firstPrompt
        )
    }
}

/// Phase 3.2 startup v2 driver, owned by `AppDelegate` (the ONLY
/// startup path since 5.1; the legacy in-memory startup flag was removed
/// in 5.5): opens the provider's index database, runs
/// the `ProviderIndexCoordinator` (metadata scan → priority imports),
/// and applies sidebar projections into `AppStateStore` on the main
/// actor. The store mutates ONLY here, never from importer threads
/// (plan Rule 2); refreshes are throttled so a long backfill doesn't
/// re-project on every unit.
final class SQLiteFirstStartup: @unchecked Sendable {

    let coordinator: ProviderIndexCoordinator
    private weak var appStore: AppStateStore?
    private let source: ProviderIndexSource
    private let provider: ProviderKind
    private let sourceId: String
    /// Whether this launch wiped-and-rebuilt (schema bump) or created the
    /// index fresh — surfaced to `AppStateStore.didRebuildThisLaunch` so the
    /// UI can flag the full backfill (menu-bar placeholder, sidebar footer).
    private let bootstrapOutcome: ProviderDatabase.BootstrapOutcome
    private let refreshThrottle: TimeInterval
    private let rescanDebounce: TimeInterval
    private let isFileWatchingEnabled: Bool
    private let fileWatcher = FileWatcher()
    private var wallClockObserver: NSObjectProtocol?
    private var lastRefresh: Date = .distantPast
    /// Refreshes are numbered as they start, so one that was overtaken while
    /// it read is not shown over a newer one. Main-actor access only.
    private var startedRefreshes = 0
    private var shownRefresh = 0
    /// The step being taken: an event being applied, or a first read.
    /// Main-actor access only.
    private var applying: Task<Void, Never>?
    private var refreshScheduled = false
    private var rescanScheduled = false
    /// Convergence guard for the menu-bar today snapshot (3.3 stale-flag
    /// fix). `TodayUsageSnapshot.isComplete` latches whatever the pending
    /// source count was at computation time; if the import queue settles
    /// without a further coordinator event, the stale `false` would
    /// otherwise keep the status bar's "…" placeholder up until the next
    /// hourly wall-clock tick. A single self-terminating retry re-checks
    /// until coverage is complete. Main-actor access only.
    private var todayUsageConvergenceScheduled = false
    /// Steady-state anti-flicker for the menu-bar today number: once
    /// today's total converges, later transient "still importing" reads
    /// (a live append) keep showing the number instead of the "…"
    /// placeholder. Resets on day rollover. Main-actor access only.
    private var todayUsageLatch = TodayUsageLatch()
    private var selectedRawSessionId: String?
    private var changedPaths: Set<String> = []
    private var filesCameOrWent = false
    /// The index held everything once, so later imports are routine. Main-actor
    /// access only.
    private var didFinishIndexing = false
    /// More sessions than anyone works in at a time are worth showing.
    private static let routineUnitLimit = 20
    /// Plan 3.5: provider switch = projection swap. An inactive driver
    /// keeps scanning/importing its database but never writes into
    /// `AppStateStore`; activating it shows what it showed last and reads
    /// again in the background. Main-actor access only.
    private var isProjectionActive = true
    private var lastShown: Projection?
    private var metadataInventoryIncomplete = false
    private var didRecordSidebarReady = false
    /// The issue counts that `ParseDiagnostics` shows. Main-actor access only.
    private var shownIssues: StoreSeverityCounts?

    init(
        source: ProviderIndexSource,
        appStore: AppStateStore,
        sourceId: String? = nil,
        databaseURL: URL? = nil,
        appSupportRoot: URL = LupenPaths.applicationSupportRoot(),
        refreshThrottle: TimeInterval = 0.5,
        rescanDebounce: TimeInterval = 0.5,
        isFileWatchingEnabled: Bool = true
    ) throws {
        // The index DB folder is keyed by the session source's stable id so
        // sibling sources index in isolation. Defaulting to the provider's
        // rawValue (== the built-in source id) keeps a built-in launch on its
        // existing `providers/<rawValue>/index.sqlite3` file — byte-identical
        // to the pre-multi-source layout, no rebuild.
        let resolvedSourceId = sourceId ?? source.provider.rawValue
        let resolvedURL = databaseURL ?? LupenPaths.indexDatabaseURL(
            forSourceId: resolvedSourceId, appSupportRoot: appSupportRoot
        )
        try FileManager.default.createDirectory(
            at: resolvedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let database = try ProviderDatabase.open(at: resolvedURL)
        self.bootstrapOutcome = database.outcome
        self.coordinator = ProviderIndexCoordinator(
            source: source,
            store: ProviderStore(database: database)
        )
        self.appStore = appStore
        self.source = source
        self.provider = source.provider
        self.sourceId = resolvedSourceId
        self.refreshThrottle = refreshThrottle
        self.rescanDebounce = rescanDebounce
        self.isFileWatchingEnabled = isFileWatchingEnabled
    }

    deinit {
        if let wallClockObserver {
            NotificationCenter.default.removeObserver(wallClockObserver)
        }
    }

    func start() {
        Task { @MainActor [weak self] in
            guard let self, self.isProjectionActive, let appStore = self.appStore else { return }
            self.installConversationSource()
            // A schema bump (wipe-and-reindex) or first run backfills the
            // whole corpus; the UI uses this to show "rebuilding" instead of
            // a silently partial total.
            appStore.didRebuildThisLaunch = self.bootstrapOutcome != .opened
            var progress = LaunchProgress()
            progress.phase = .scanningFiles
            progress.startedAt = Date()
            appStore.launchProgress = progress
            // Warm index: serve the existing shells before the rescan
            // finishes — a daily launch must not hold the sidebar blank
            // behind tens of thousands of file stats. A fresh index has
            // no rows yet; it becomes ready at the first scan completion.
            self.serveIndexInBackground()
        }
        coordinator.start { [weak self] event in
            Task { @MainActor [weak self] in
                self?.inTurn { await $0.apply(event) }
            }
        }
        if isFileWatchingEnabled {
            startWatching()
        }
        observeWallClock()
    }

    @MainActor
    private func serveIndexInBackground() {
        inTurn {
            await $0.refreshSessions(force: true)
            guard $0.isProjectionActive, let appStore = $0.appStore,
                  $0.didFinishIndexing || !appStore.sessions.isEmpty else { return }
            appStore.hasInitialData = true
            appStore.isLoading = false
            $0.recordSidebarReadyIfNeeded(appStore: appStore, pendingUnits: nil)
        }
    }

    func stop() {
        fileWatcher.stopAll()
        coordinator.stop()
    }

    /// Stop the coordinator and tear down this driver's index storage — close
    /// the pool, then delete the DB files — before the driver is discarded.
    /// Used when a source's kind changes (its rows came from the other parser
    /// and must not survive the flip): `close()` drains any in-flight batch on
    /// GRDB's serialized writer before the files are unlinked, so the delete
    /// never races a live writer — unlike a bare `FileManager.removeItem` after
    /// the non-blocking `stop()`. A stray access on the closed pool afterwards
    /// throws and is absorbed by the stale `lifecycleGeneration`. Main-actor
    /// callers only.
    func discardIndexStorage() {
        stop()
        try? coordinator.store.database.closeAndDeleteFiles()
    }

    // MARK: - Projection swap (plan 3.5)

    /// Makes this driver the one rendering into `AppStateStore`. Never reads
    /// while the caller waits: with a cold disk cache that takes seconds.
    @MainActor
    func activateProjection() {
        isProjectionActive = true
        installConversationSource()
        shownIssues = nil   // The other driver has shown its own since.
        guard let appStore else { return }
        if let lastShown {
            appStore.sessions = lastShown.sessions
            appStore.sessionListAggregates = lastShown.aggregates
            appStore.isLoading = false
        }
        // The progress on screen is the other driver's.
        appStore.launchProgress = .transition(to: didFinishIndexing ? .done : .indexing)
        if metadataInventoryIncomplete {
            presentIncompleteMetadataState(on: appStore)
        }
        serveIndexInBackground()
    }

    /// Background indexing continues; only the store writes stop.
    @MainActor
    func deactivateProjection() {
        isProjectionActive = false
    }

    /// A-1: user-triggered integrity check — runs `PRAGMA quick_check` on this
    /// source's index. Returns true when healthy. Safe to call off the main
    /// thread (the pool is thread-safe). A `false` is repaired by `rebuildIndex()`.
    func checkIntegrity() -> Bool {
        coordinator.store.database.integrityCheck()
    }

    /// Plan 5.2: user-triggered "Rebuild Index" — wipe every derived
    /// row and re-scan the source logs in the background. The wipe runs
    /// against the open pool (never delete DB files under a live writer
    /// — the 3.8 run-3 disk-I/O lesson); the next scan re-registers all
    /// sources as new and imports re-run in the usual priority order.
    /// Source JSONL logs are never touched.
    @MainActor
    func rebuildIndex() {
        resetProjectionForRebuild()
        let store = coordinator.store
        let coordinator = self.coordinator
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try store.wipeAllIndexedData()
            } catch {
                LoggerService.shared.logFromAnyThread(
                    .error,
                    "Rebuild index: wipe failed — \(error)",
                    context: "Store"
                )
                return
            }
            coordinator.requestRescan()
        }
    }

    /// A-1 repair path for a *corrupt* index. Unlike `rebuildIndex()` — which
    /// wipes rows through the open pool and would itself throw on a corrupt
    /// b-tree — this deletes the database files and bootstraps a fresh pool
    /// (`rebuildStorage()`, the same recovery the coordinator uses on a
    /// persistent storage failure), then re-scans the source logs. The only
    /// reliable recovery when the file is structurally damaged.
    @MainActor
    func repairCorruptIndex() {
        resetProjectionForRebuild()
        let database = coordinator.store.database
        let coordinator = self.coordinator
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try database.rebuildStorage()
            } catch {
                LoggerService.shared.logFromAnyThread(
                    .error,
                    "Repair corrupt index: rebuildStorage failed — \(error)",
                    context: "Store"
                )
                return
            }
            coordinator.requestRescan()
        }
    }

    /// Reset the live sidebar projection to an empty "scanning" state before a
    /// rebuild/repair re-scans (shared by `rebuildIndex()` and
    /// `repairCorruptIndex()`).
    @MainActor
    private func resetProjectionForRebuild() {
        didFinishIndexing = false
        lastShown = nil
        shownRefresh = startedRefreshes   // One that is reading still has the old rows.
        guard isProjectionActive, let appStore else { return }
        appStore.clearProjection()
        shownIssues = nil
        var progress = LaunchProgress()
        progress.phase = .scanningFiles
        progress.startedAt = Date()
        appStore.launchProgress = progress
    }

    var conversationSource: SQLiteConversationSource {
        SQLiteConversationSource(
            store: coordinator.store,
            provider: provider,
            sourceId: sourceId,
            indexedRoot: source.root
        )
    }

    /// Ends the rest of a session, or of all of them.
    var importDelayedChanges: (String?) -> Void {
        { [coordinator] rawSessionId in
            if let rawSessionId {
                coordinator.endRest(sessionRawId: rawSessionId)
            } else {
                coordinator.endAllRests()
            }
        }
    }

    /// Routes the conversation outline to this driver's index
    /// (plan 4.1). Called on activation and at `start()` — the
    /// projection-active driver owns the store's conversation reads.
    @MainActor
    private func installConversationSource() {
        appStore?.sqliteConversationSource = conversationSource
        appStore?.prioritizeSessionImport = { [weak self] rawSessionId in
            self?.prioritizeSelectedSession(rawSessionId)
        }
        appStore?.importDelayedChanges = importDelayedChanges
        let coordinator = coordinator
        appStore?.sessionsAwaitingImport = { try coordinator.sessionsAwaitingImport() }
    }

    /// Plan §1 import priority ② — the user selected a session, so its
    /// atomic unit jumps the queue. Guarded by the same needs-import
    /// predicate as the scan's queue builder (pending/metadata/
    /// incomplete): `prioritize` alone would re-queue ALREADY-imported
    /// units and re-import a session on every click.
    func prioritizeSelectedSession(_ rawSessionId: String) {
        // The list selects its row again whenever it reloads.
        if rawSessionId != selectedRawSessionId {
            selectedRawSessionId = rawSessionId
            coordinator.endRest(sessionRawId: rawSessionId)
        }
        let store = coordinator.store
        let coordinator = self.coordinator
        DispatchQueue.global(qos: .userInitiated).async {
            guard let sources = try? store.sourceFiles(sessionRawId: rawSessionId),
                  !sources.isEmpty,
                  sources.contains(where: { source in
                      switch source.parseState {
                      case .pending, .metadata, .incomplete: return true
                      case .imported, .failed: return false
                      }
                  })
            else { return }
            coordinator.prioritize(sessionRawId: rawSessionId)
        }
    }

    // MARK: - Live updates (plan 3.4)

    /// FSEvents → debounced note to the coordinator: it demotes exactly the
    /// changed sources, re-queues their units, and lets the touched session
    /// jump the queue so an open conversation updates first. Re-import is
    /// idempotent: a unit restarts from byte 0 (G13) unless the index shows that
    /// only the end of a session is new (`ClaudeTailImporter`).
    private func startWatching() {
        let directory: URL
        switch source {
        case .claude(let projectsDirectory): directory = projectsDirectory
        case .codex(let codexHome): directory = codexHome
        }
        fileWatcher.setCallbacks(
            onFileAppend: { [weak self] url, _ in
                self?.handleFileEvent(url: url)
            },
            onDirectoryChange: { [weak self] in
                self?.handleFileEvent(url: nil)
            }
        )
        fileWatcher.startWatching(directory: directory, followsFolders: provider == .claudeCode)
    }

    private func handleFileEvent(url: URL?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let url {
                self.changedPaths.insert(url.standardizedFileURL.path)
            } else {
                self.filesCameOrWent = true
            }
            self.scheduleRescan()
        }
    }

    @MainActor
    private func scheduleRescan() {
        guard !rescanScheduled else { return }
        rescanScheduled = true
        let delay = rescanDebounce
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self else { return }
            self.rescanScheduled = false
            self.coordinator.noteChanges(
                paths: self.changedPaths, filesCameOrWent: self.filesCameOrWent
            )
            self.changedPaths = []
            self.filesCameOrWent = false
        }
    }

    /// Sessions already queued for a stale-pricing re-import this run —
    /// a session whose sources vanished can never refresh its rows, so
    /// without this guard every idle tick would re-queue it forever.
    /// Main-actor access only.
    private var staleCostRequeueAttempted: Set<String> = []
    /// Prices come with the app, and what it imports gets the current ones.
    /// So once a look at all requests finds nothing to do, no later one will.
    /// Main-actor access only.
    private var areCostsCurrent = false

    /// 6.8: `requests.pricing_version` rows older than the current
    /// `PricingTable.version` get their whole unit re-imported (turn
    /// aggregate columns reprice too — a row-level finalize would leave
    /// the turn headers at the old totals). Bare `prioritize` is the
    /// right tool here: unlike the selection path, re-importing an
    /// already-imported unit is exactly the point.
    /// Compact-continuation lineage collapse. Re-homes redundant snapshot
    /// sessions onto their canonical leaf and stamps `superseded_by` so the
    /// sidebar shows one session per conversation and Verify Costs stops
    /// flagging the replay overlap. DB-only and idempotent; the file reads
    /// touch only the few sessions carrying a `logical_parent_uuid`.
    /// Coalesces overlapping resolve passes: now that re-home fires on BOTH
    /// `.idle` AND coverage-complete (not just idle), rapid events could
    /// otherwise stack concurrent whole-corpus resolves. The in-flight run
    /// reads the latest membership when it starts, so a skipped trigger is
    /// covered by the next event (idle / next settled scan).
    @MainActor private var lineageResolveInFlight = false

    @MainActor
    private func resolveContinuationLineages() {
        guard !lineageResolveInFlight else { return }
        lineageResolveInFlight = true
        let store = coordinator.store
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let didChange = (try? ClaudeContinuationResolver.run(store: store))?.didChange ?? false
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lineageResolveInFlight = false
                if didChange {
                    await self.refreshSessions(force: true)
                }
            }
        }
    }

    @MainActor
    private func requeueStaleCostSessionsOnce() {
        guard !areCostsCurrent else { return }
        let store = coordinator.store
        let coordinator = self.coordinator
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let stale = try? store.sessionIdsWithStaleCosts() else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let fresh = stale.filter { !self.staleCostRequeueAttempted.contains($0) }
                guard !fresh.isEmpty else {
                    self.areCostsCurrent = true
                    return
                }
                self.staleCostRequeueAttempted.formUnion(fresh)
                LoggerService.shared.logFromAnyThread(
                    .info,
                    "Re-importing \(fresh.count) session(s) with costs from an older pricing table",
                    context: "Store"
                )
                for scopedId in fresh {
                    coordinator.prioritize(
                        sessionRawId: ProviderScopedID.rawID(from: scopedId)
                    )
                }
            }
        }
    }

    /// Midnight rollover (closes the 3.3 gap): the menu-bar today
    /// snapshot recomputes on every wall-clock hour tick, not just on
    /// coordinator events.
    private func observeWallClock() {
        wallClockObserver = NotificationCenter.default.addObserver(
            forName: WallClockCoordinator.wallClockTick,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshTodayUsage()
            }
        }
    }

    // MARK: - Main-actor projection application

    /// One event after another, although each may wait for a read: what an
    /// event says about the progress never shows before its rows do.
    @MainActor
    private func inTurn(_ step: @escaping @MainActor (SQLiteFirstStartup) async -> Void) {
        applying = Task { @MainActor [weak self, applying] in
            await applying?.value
            if let self { await step(self) }
        }
    }

    @MainActor
    private func apply(_ event: ProviderIndexEvent) async {
        if case .unitFailed(_, let sessionRawId, let message) = event {
            LoggerService.shared.logFromAnyThread(
                .warning,
                "SQLite-first import failed for \(sessionRawId): \(message)",
                context: "Store"
            )
            if sessionRawId == "(metadata-scan)" {
                metadataInventoryIncomplete = true
            }
            if metadataInventoryIncomplete,
               isProjectionActive,
               let appStore {
                // Keep the last complete projection visible, but never leave
                // a failed refresh presented as Ready. A later complete scan
                // replaces this indeterminate state through the normal event.
                presentIncompleteMetadataState(on: appStore)
            }
            return
        }
        if case .metadataScanCompleted(_, let pendingUnits, let coverage) = event {
            metadataInventoryIncomplete = false
            if pendingUnits == 0, coverage.isComplete {
                didFinishIndexing = true
            } else if coverage.importedSources == 0 {
                didFinishIndexing = false   // wiped, so it is being built again
            }
        }
        if case .idle = event {
            didFinishIndexing = true
            // Pricing-table bumps without a schema bump leave imported
            // rows priced at the old version (6.8 — the fable rows sat
            // at $0 after a v1-priced rebuild). Once the queue drains,
            // re-import any session still carrying stale pricing; runs
            // for active AND inactive drivers (it only touches the DB).
            requeueStaleCostSessionsOnce()
            // Collapse compact-continuation snapshots into their canonical
            // leaf once the imports they depend on have landed (DB-only).
            resolveContinuationLineages()
        }
        guard isProjectionActive else { return }
        switch event {
        case .metadataScanCompleted(_, let pendingUnits, let coverage):
            await refreshSessions(force: true)
            guard isProjectionActive, let appStore else { return }
            appStore.hasInitialData = true
            // Sidebar is usable from shells; detail imports continue in
            // the background with unit-counted coverage (3.6).
            appStore.isLoading = false
            appStore.loadingProgress = pendingUnits > 0
                ? "Indexing \(pendingUnits) sessions in background..."
                : ""
            // `.done` needs BOTH "this scan queued nothing new" AND
            // complete coverage — a mid-backfill rescan queues zero NEW
            // units while the in-flight ones (e.g. the jumbo group) are
            // still importing (5.7 acceptance-run finding: the launch
            // overlay flipped to done mid-jumbo on a live-corpus event).
            let isSettled = pendingUnits == 0 && coverage.isComplete
            var progress = LaunchProgress()
            progress.phase = isSettled ? .done : .indexing
            progress.pendingUnits = pendingUnits
            progress.processedUnits = 0
            progress.isRoutineUpdate = isRoutine(pendingUnits: pendingUnits, after: appStore.launchProgress)
            progress.startedAt = Date()
            appStore.launchProgress = progress
            if isSettled {
                appStore.hasCompletedInitialIndex = true
                // Re-home as soon as coverage is complete — don't wait for a
                // separate `.idle` event (which a warm launch with nothing
                // queued may never emit). Shrinks the "imported but not yet
                // re-homed" window that made Verify Costs look mismatched
                // mid-rebuild. Idempotent + in-flight-guarded.
                resolveContinuationLineages()
            }
            recordSidebarReadyIfNeeded(appStore: appStore, pendingUnits: pendingUnits)
        case .liveChangesQueued(_, let pendingUnits):
            guard let appStore else { return }
            if appStore.launchProgress.phase == .indexing {
                appStore.launchProgress.pendingUnits += pendingUnits
            } else {
                var progress = LaunchProgress.transition(to: .indexing)
                progress.pendingUnits = pendingUnits
                progress.isRoutineUpdate = isRoutine(pendingUnits: pendingUnits, after: appStore.launchProgress)
                appStore.launchProgress = progress
            }
        case .unitImported:
            if appStore?.launchProgress.isRoutineUpdate == true {
                // Mostly the only unit: `.idle` follows and refreshes.
                scheduleTrailingRefresh()
            } else {
                await refreshSessions(force: false)
            }
            if isProjectionActive, let appStore, appStore.launchProgress.phase == .indexing {
                appStore.launchProgress.processedUnits += 1
            }
        case .idle:
            await refreshSessions(force: true)
            guard isProjectionActive, let appStore else { return }
            appStore.loadingProgress = ""
            appStore.hasCompletedInitialIndex = true
            if appStore.launchProgress.phase != .done {
                var progress = appStore.launchProgress
                progress.phase = .done
                progress.processedUnits = progress.pendingUnits
                appStore.launchProgress = progress
            }
        case .unitFailed:
            break   // handled (and logged) before the projection guard
        }
    }

    /// A longer job stays one until it is done, whatever joins it.
    @MainActor
    private func isRoutine(pendingUnits: Int, after current: LaunchProgress) -> Bool {
        let isLongJobRunning = current.phase == .indexing && !current.isRoutineUpdate
        return didFinishIndexing && !isLongJobRunning && pendingUnits <= Self.routineUnitLimit
    }

    @MainActor
    private func presentIncompleteMetadataState(on appStore: AppStateStore) {
        appStore.loadingProgress = "Source scan incomplete; waiting to retry."
        appStore.launchProgress = .transition(to: .scanningFiles)
    }

    /// Phase 3 startup budget surface (plan 0.5): the first moment this
    /// driver's projection serves rows — at `start()` on a warm index,
    /// otherwise at the first completed metadata scan. Recorded once.
    @MainActor
    private func recordSidebarReadyIfNeeded(appStore: AppStateStore, pendingUnits: Int?) {
        guard !didRecordSidebarReady else { return }
        didRecordSidebarReady = true
        var metadata = [
            "provider": provider.rawValue,
            "sessions": "\(appStore.sessions.count)"
        ]
        if let pendingUnits {
            metadata["pendingUnits"] = "\(pendingUnits)"
        }
        LaunchMemoryCheckpoint.record(
            "app.sqliteFirst.sidebarReady",
            config: .current(),
            metadata: metadata
        )
    }

    /// What the store shows of the index, apart from the selected session.
    struct Projection: Sendable {
        let sessions: [Session]
        /// Sidebar cell metrics (5.3): the shells' `requests` are empty.
        let aggregates: [String: StoreSessionListAggregate]
        let today: TodayUsageSnapshot?
        let issues: StoreSeverityCounts?
        /// Nil also when the issue counts are the ones already shown.
        let diagnostics: ParseDiagnostics.Snapshot?

        init?(store: ProviderStore, provider: ProviderKind, shownIssues: StoreSeverityCounts?) {
            guard let sessions = try? SessionShellProjection.sessions(store: store, provider: provider) else {
                return nil
            }
            self.sessions = sessions
            aggregates = (try? store.sessionListAggregates()) ?? [:]
            today = TodayUsageProjection.snapshot(store: store)
            issues = try? store.severityCounts()
            // 5.3c: 3 reads + a 20-row map, only when the counts moved.
            diagnostics = issues == nil || issues == shownIssues ? nil : DiagnosticsProjection.snapshot(store: store)
        }
    }

    /// Reads in the background. All sessions together take some tenths of a
    /// second, seconds at launch, and this runs after each import while a
    /// session is at work.
    @MainActor
    private func refreshSessions(force: Bool) async {
        guard isProjectionActive else { return }
        if !force {
            guard Date().timeIntervalSince(lastRefresh) >= refreshThrottle else {
                scheduleTrailingRefresh()
                return
            }
        }
        let refresh = beginRefresh()
        let projection = await Task.detached(priority: .userInitiated) {
            [store = coordinator.store, provider, shownIssues] in
            Projection(store: store, provider: provider, shownIssues: shownIssues)
        }.value
        show(projection, of: refresh)
    }

    @MainActor
    func beginRefresh() -> Int {
        refreshScheduled = false
        lastRefresh = Date()
        startedRefreshes += 1
        return startedRefreshes
    }

    @MainActor
    func show(_ projection: Projection?, of refresh: Int) {
        guard isProjectionActive, refresh > shownRefresh, let projection, let appStore else { return }
        shownRefresh = refresh
        lastShown = projection
        appStore.sessions = projection.sessions
        appStore.sessionListAggregates = projection.aggregates
        if let diagnostics = projection.diagnostics {
            shownIssues = projection.issues
            appStore.diagnostics.restore(diagnostics)
        }
        showTodayUsage(projection.today)
        appStore.sqliteConversationGeneration &+= 1
    }

    /// Delay before re-checking an incomplete today snapshot. Long
    /// enough to let an in-flight unit finish, short enough that the
    /// menu-bar placeholder clears promptly after the queue drains.
    private static let todayUsageConvergenceDelay: TimeInterval = 3

    @MainActor
    private func refreshTodayUsage() {
        guard isProjectionActive else { return }
        showTodayUsage(TodayUsageProjection.snapshot(store: coordinator.store))
    }

    @MainActor
    private func showTodayUsage(_ projected: TodayUsageSnapshot?) {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        // Steady-state hysteresis: hold the number once today converged so
        // active Claude Code appends don't flicker the "…" placeholder.
        let snapshot = todayUsageLatch.resolve(projected, startOfToday: startOfToday)
        appStore?.sqliteTodayUsage = snapshot
        // Before the first convergence, `isComplete` is a point-in-time
        // read of the pending count. When the last of today's sources
        // finishes after this projection — and no `.idle`/import event
        // follows — the stale `false` would keep "…" up until the next
        // hourly tick. Re-check shortly so it resolves in seconds instead.
        // After convergence the latch forces `true`, so the heartbeat
        // naturally stops.
        if snapshot?.isComplete == false {
            scheduleTodayUsageConvergence()
        }
    }

    /// Re-projects the today snapshot a short moment later, but only
    /// while it stays incomplete: one retry is ever in flight, and it
    /// stops re-arming the moment coverage completes or the driver goes
    /// inactive — so active imports get a cheap 3 s heartbeat and a
    /// settled queue converges once and stops.
    @MainActor
    private func scheduleTodayUsageConvergence() {
        guard !todayUsageConvergenceScheduled else { return }
        todayUsageConvergenceScheduled = true
        let delay = Self.todayUsageConvergenceDelay
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self else { return }
            self.todayUsageConvergenceScheduled = false
            guard self.isProjectionActive else { return }
            self.refreshTodayUsage()
        }
    }

    /// Coalesces a burst of unit imports into one trailing projection.
    @MainActor
    private func scheduleTrailingRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        let delay = refreshThrottle
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, self.refreshScheduled else { return }
            await self.refreshSessions(force: true)
        }
    }
}
