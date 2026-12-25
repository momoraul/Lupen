import Foundation
import Observation

enum UsageVerificationError: Error, LocalizedError, Sendable {
    case source(VerificationSourceError)
    case indexUnavailable(VerificationSourceIdentity)
    case sourceChanged(VerificationSourceIdentity)
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .source(let error):
            return error.localizedDescription
        case .indexUnavailable(let source):
            return "The index for \(source.name) is not available yet."
        case .sourceChanged(let source):
            return "The active source changed while \(source.name) was being verified. Run verification again."
        case .unexpected(let message):
            return "Verification failed: \(message)"
        }
    }
}

@Observable
final class AppStateStore: @unchecked Sendable {

    // MARK: - Observable State

    var sessions: [Session] = []
    var isLoading: Bool = true
    var loadingProgress: String = ""
    /// Launch progress. `loadingProgress: String` above is kept for
    /// backward compatibility; UI should prefer this observable.
    /// See `LaunchProgress` for details.
    var launchProgress: LaunchProgress = LaunchProgress()
    /// True once the store has *any* usable data to display — set by the
    /// SQLite-first projection (and `performInitialParse()` in tests). Distinct from
    /// `isLoading`, which stays true during the background reparse even after the
    /// cache has already populated the UI. The menu bar uses this flag (not
    /// `isLoading`) to decide between the placeholder "..." and the real token count,
    /// so cache-hit launches show the number immediately.
    var hasInitialData: Bool = false
    /// True when THIS launch rebuilt or freshly created the index (schema
    /// bump → wipe-and-reindex, or first run). Set once at startup from the
    /// bootstrap outcome; gates the menu-bar "still building" placeholder so
    /// a warm launch (index already present) never dims its cost.
    var didRebuildThisLaunch: Bool = false
    /// One-way latch: flips true the first time the launch indexing settles
    /// (`launchProgress.phase == .done`). Once set it never clears, so later
    /// incremental imports (a single file change re-queuing one unit) do NOT
    /// re-trigger the full-rebuild treatment in the menu bar.
    var hasCompletedInitialIndex: Bool = false
    var activeSessionId: String? = nil
    var activeSessionLastAppend: Date? = nil

    /// Any active scan/import is in flight — drives the sidebar footer and
    /// the Verify Costs "preliminary" banner (both honest during ordinary
    /// background imports too).
    var isIndexing: Bool {
        launchProgress.phase == .scanningFiles || launchProgress.phase == .indexing
    }

    /// The heavyweight case: this launch is (re)building the whole index and
    /// hasn't finished its first full backfill yet. Drives the menu-bar cost
    /// placeholder so a partially-imported total isn't mistaken for final.
    var isInitialBackfill: Bool {
        didRebuildThisLaunch && !hasCompletedInitialIndex && isIndexing
    }

    /// Currently-viewed session id as reported by the UI
    /// (`TurnOutlineViewController.showSession` writes here). Used
    /// strictly for **diagnostic logging** — specifically to surface
    /// "you are viewing session X but new appends are landing on
    /// session Y" in the file log. Not `@Observable` and has no
    /// behavioural consumers; setting it wrong cannot break the UI.
    ///
    /// Plan 17 follow-up: the "list not updating" symptom is usually
    /// caused by the user's currently-selected session not being the
    /// one Claude Code is appending to (e.g. they ran `claude` instead
    /// of `claude --resume`, spawning a new JSONL). This field lets
    /// the `handleNewData` / `scheduleRebuild` logs call that out
    /// explicitly so the discrepancy is visible without live
    /// observation.
    var uiViewedSessionId: String? = nil
    /// Observable accumulator of JSONL parse rejections. Subscribed by
    /// the status-bar badge and Diagnostics window. See
    /// `docs/PARSE-DIAGNOSTICS.md`. Producer under SQLite-first lands
    /// with plan 5.3c (DB diagnostics projection).
    let diagnostics = ParseDiagnostics()

    // MARK: - Private State

    /// The currently-projected session source — the authority for which
    /// source's data is in `sessions` and is being verified/rendered. A
    /// `SessionSource` (not a bare `ProviderKind`) so the store carries the
    /// source's stable id and root, which the per-source DB / pipeline layers
    /// consume. Today only built-in sources are ever active; the projection
    /// swap maps a `ProviderKind` to its built-in source.
    private(set) var activeSource: SessionSource

    /// Parser kind of the active source. Read-only back-compat accessor over
    /// `activeSource` — the many call sites that branch on Claude vs Codex
    /// keep reading `activeProvider` unchanged; the authority moved to
    /// `activeSource`. Observation still fires here because the getter reads
    /// the observed `activeSource`.
    var activeProvider: ProviderKind { activeSource.kind }

    private let claudeProvider: ClaudeProvider

    private let projectsDirectoryOverride: URL?
    var effectiveProjectsDirectory: URL {
        projectsDirectoryOverride ?? claudeProvider.defaultSourceRoot
    }
    var codexHomeForSkillCatalog: URL {
        CodexSessionDiscovery().codexHome.standardizedFileURL
    }

    private let launchDiagnosticsConfig: LaunchDiagnosticsConfig
    private let usageVerificationQueue: DispatchQueue

    // MARK: - Init

    init(
        projectsDirectory: URL? = nil,
        launchDiagnosticsConfig: LaunchDiagnosticsConfig = .current(),
        claudeProvider: ClaudeProvider = ClaudeProvider(),
        usageVerificationQueue: DispatchQueue = DispatchQueue(
            label: "io.lupen.usage-verification",
            qos: .userInitiated
        )
    ) {
        self.projectsDirectoryOverride = projectsDirectory
        self.claudeProvider = claudeProvider
        self.launchDiagnosticsConfig = launchDiagnosticsConfig
        self.usageVerificationQueue = usageVerificationQueue
        // Default active source = the Claude Code built-in. Roots are derived
        // from the init params (not `self`'s computed accessors, which aren't
        // usable until init completes); `effectiveProjectsDirectory` honours
        // the test override the same way.
        self.activeSource = SessionSourceRegistry.builtinSource(
            for: .claudeCode,
            claudeRoot: projectsDirectory ?? claudeProvider.defaultSourceRoot,
            codexRoot: CodexSessionDiscovery().codexHome
        )
    }

    /// The built-in source for `provider`, with roots faithful to what this
    /// store scans (Claude honours the projects-directory test override;
    /// Codex's root is the codexHome, parent of sessions/).
    private func builtinSource(for provider: ProviderKind) -> SessionSource {
        SessionSourceRegistry.builtinSource(
            for: provider,
            claudeRoot: effectiveProjectsDirectory,
            codexRoot: CodexSessionDiscovery().codexHome
        )
    }

    private func scopedClaudeSessionId(_ sessionId: String) -> String {
        ProviderScopedID.normalize(sessionId, defaultProvider: .claudeCode)
    }

    private func rawSessionId(from sessionId: String) -> String {
        ProviderScopedID.rawID(from: sessionId)
    }

    private func recordLaunchMemory(
        _ label: String,
        metadata: [String: String] = [:]
    ) {
        LaunchMemoryCheckpoint.record(
            label,
            config: launchDiagnosticsConfig,
            metadata: metadata
        )
    }

    // MARK: - Provider Mode

    /// Plan 3.5 (SQLite-first): a provider switch is a projection swap —
    /// the driver flips the active provider and re-projects from SQLite.
    /// The legacy `switchProvider` graph capture/restore was deleted in
    /// Phase 5.1.
    func setActiveProviderForProjectionSwap(_ provider: ProviderKind) {
        setActiveSourceForProjectionSwap(builtinSource(for: provider))
    }

    /// Projection swap to an arbitrary session source (built-in or not). The
    /// driver layer flips which source's index is projected; this records the
    /// active source so `activeProvider`, the per-source DB id, and the picker
    /// selection all agree.
    func setActiveSourceForProjectionSwap(_ source: SessionSource) {
        if activeSource != source {
            // A newly selected source may need a new driver and is read in the
            // background. Nothing of the previous one may pass for its own
            // meanwhile, and the sidebar cannot tell two sources of one kind apart.
            sqliteConversationSource = nil
            clearProjection()
            hasInitialData = false
            loadingProgress = ""
        }
        activeSource = source
    }

    /// Leaves nothing of an index on screen until a driver shows one again.
    func clearProjection() {
        sessions = []
        sessionListAggregates = [:]
        sqliteTodayUsage = nil
        diagnostics.restore(.empty)
        isLoading = true
    }

    /// Public entry point for the active source usage audit. The source and its
    /// index store are captured together before background work starts; a
    /// source swap can therefore cancel a stale result but can never redirect
    /// it to another source's database.
    @MainActor
    func verifyActiveProviderUsage(
        completion: @escaping @MainActor (Result<VerifyCostsResult, UsageVerificationError>) -> Void
    ) {
        let log = LoggerService.shared
        let source = activeSource
        let identity = VerificationSourceIdentity(source: source)
        guard let indexSource = sqliteConversationSource,
              indexSource.provider == source.kind,
              indexSource.sourceId == source.id,
              indexSource.indexedRoot == source.root else {
            completion(.failure(.indexUnavailable(identity)))
            return
        }
        importDelayedChanges?(nil)
        let sessionsAwaitingImport = sessionsAwaitingImport
        let indexStore = indexSource.store
        let verifier = usageVerifier(for: source.kind)
        let providerName = source.kind.descriptor.displayName
        let startedAt = Date()

        log.logFromAnyThread(
            .info,
            "Verify Usage (\(providerName), source=\(source.id)): starting background scan…",
            context: "UsageVerification"
        )

        usageVerificationQueue.async { [weak self, verifier, source, indexStore] in
            let scanStart = CFAbsoluteTimeGetCurrent()
            do {
                let scan = try verifier.scan(source: source)
                let scanElapsed = CFAbsoluteTimeGetCurrent() - scanStart
                log.logFromAnyThread(
                    .info,
                    String(
                        format: "Verify Usage (%@, source=%@): scan complete in %.2fs (%d files, %d usage lines, %d sessions, %d source issues). Verifying against index…",
                        providerName, source.id, scanElapsed, scan.filesScanned,
                        scan.report.usageLines.count, scan.report.perSession.count,
                        scan.report.issues.count
                    ),
                    context: "UsageVerification"
                )

                let verifyStart = CFAbsoluteTimeGetCurrent()
                let awaitingImport = try sessionsAwaitingImport?() ?? []
                let verification = try verifier.verify(
                    report: scan.report,
                    againstSQLite: indexStore
                ).treatingAsPending(awaitingImport, provider: source.kind)
                try verifier.validateSourceUnchanged(scan: scan, source: source)
                let verifyElapsed = CFAbsoluteTimeGetCurrent() - verifyStart
                let completedAt = Date()
                let totalElapsed = completedAt.timeIntervalSince(startedAt)
                let divergences = verification.divergences
                let summary = String(
                    format: "Verify Usage (%@): COMPLETE in %.2fs (scan=%.2fs verify=%.2fs) — %d divergences, %d sessions pending import",
                    providerName, totalElapsed, scanElapsed, verifyElapsed,
                    divergences.count, verification.pendingSessionIds.count
                )
                log.logFromAnyThread(
                    divergences.isEmpty ? .success : .warning,
                    summary,
                    context: "UsageVerification"
                )

                let result = VerifyCostsResult(
                    source: scan.source,
                    startedAt: startedAt,
                    completedAt: completedAt,
                    scanElapsed: scanElapsed,
                    verifyElapsed: verifyElapsed,
                    filesScanned: scan.filesScanned,
                    report: scan.report,
                    divergences: divergences,
                    viewSessionIds: verification.indexedSessionIds,
                    pendingSessionIds: verification.pendingSessionIds,
                    sessionUsageAggregatesById: verification.sessionUsageAggregatesById
                )

                DispatchQueue.main.async {
                    guard let self else { return }
                    guard self.isActiveVerificationTarget(
                        source: source,
                        store: indexStore
                    ) else {
                        completion(.failure(.sourceChanged(scan.source)))
                        return
                    }
                    completion(.success(result))
                }
            } catch let error as VerificationSourceError {
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard self.isActiveVerificationTarget(
                        source: source,
                        store: indexStore
                    ) else {
                        completion(.failure(.sourceChanged(identity)))
                        return
                    }
                    completion(.failure(.source(error)))
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard self.isActiveVerificationTarget(
                        source: source,
                        store: indexStore
                    ) else {
                        completion(.failure(.sourceChanged(identity)))
                        return
                    }
                    completion(.failure(.unexpected(error.localizedDescription)))
                }
            }
        }
    }

    @MainActor
    private func isActiveVerificationTarget(
        source: SessionSource,
        store: ProviderStore
    ) -> Bool {
        guard activeSource == source,
              let indexSource = sqliteConversationSource else {
            return false
        }
        return indexSource.provider == source.kind
            && indexSource.sourceId == source.id
            && indexSource.indexedRoot == source.root
            && indexSource.store === store
    }

    @MainActor
    func verifyAgainstGroundTruth(
        completion: @escaping @MainActor (Result<VerifyCostsResult, UsageVerificationError>) -> Void
    ) {
        verifyActiveProviderUsage(completion: completion)
    }

    private func usageVerifier(for provider: ProviderKind) -> any ProviderUsageVerifier {
        switch provider {
        case .claudeCode:
            return ClaudeUsageVerifier()
        case .codex:
            return CodexUsageVerifier()
        }
    }

    // MARK: - Lazy rawJSON loader (Plan 13 Phase 8)

    /// In-memory cache of lazily-loaded JSONL lines keyed by Step uuid.
    /// Bounded via simple drop-all-on-overflow — the Raw / Usage tabs are
    /// click-driven so hundreds of distinct lookups per session is rare.
    private var rawJSONCache: [String: Data] = [:]
    private let rawJSONCacheCapacity = 256
    private var rawJSONCacheBytes = 0
    private let rawJSONCacheByteCapacity = 8 * 1024 * 1024

    /// Returns the original JSONL line bytes for `step`, scanning the
    /// session's file on disk if the Step's in-memory `rawJSON` is nil
    /// (the case after a snapshot-restored launch).
    ///
    /// Resolution order:
    ///   1. `step.rawJSON` (live-parsed Steps still carry it in memory)
    ///   2. `rawJSONCache[step.uuid]` (previously loaded on this run)
    ///   3. Parent file: `<projects>/<projectPath>/<sessionId>.jsonl`
    ///   4. Sub-agent files: `<projects>/<projectPath>/<sessionId>/subagents/*.jsonl`
    ///      (iterated only when the parent file doesn't contain the uuid —
    ///      sidechain Steps carry the parent sessionId, so the parent
    ///      attempt is the common path and bails quickly on miss)
    ///
    /// Returns nil if the file is missing, unreadable, or the uuid isn't
    /// present (most likely: the JSONL was rotated / edited out-of-band
    /// between snapshot save and this call).
    ///
    /// Plan 13 Phase 8 rationale: `Step.rawJSON` is excluded from snapshot
    /// serialisation because the base64-encoded raw bytes made up 90% of
    /// the 1.15 GB snapshot file. This lazy loader keeps the Raw / Usage
    /// detail tabs functional after a snapshot-restored launch without
    /// paying the disk / decode cost up-front.
    func rawJSON(for step: Step) -> Data? {
        if let inline = step.rawJSON { return inline }
        if let cached = rawJSONCache[step.uuid] { return cached }
        if let locator = step.rawJSONLocator,
           let bytes = JSONLLineReader.readLine(at: locator) {
            cacheRawJSON(uuid: step.uuid, data: bytes)
            return bytes
        }
        // SQLite-first materialization attaches a locator to every step
        // (plan 4.2) — a miss here means the source file was rewritten
        // under us; the next rescan re-imports and refreshes locators.
        LoggerService.shared.logFromAnyThread(
            .debug,
            "rawJSON lazy-load: no locator for uuid \(step.uuid)",
            context: "RawJSON"
        )
        return nil
    }

    private func cacheRawJSON(uuid: String, data: Data) {
        if let old = rawJSONCache.removeValue(forKey: uuid) {
            rawJSONCacheBytes = max(0, rawJSONCacheBytes - old.count)
        }
        guard data.count <= rawJSONCacheByteCapacity else { return }
        if rawJSONCache.count >= rawJSONCacheCapacity
            || rawJSONCacheBytes + data.count > rawJSONCacheByteCapacity {
            rawJSONCache.removeAll(keepingCapacity: true)
            rawJSONCacheBytes = 0
        }
        rawJSONCache[uuid] = data
        rawJSONCacheBytes += data.count
    }

    private func clearRawJSONCache() {
        rawJSONCache.removeAll(keepingCapacity: true)
        rawJSONCacheBytes = 0
    }



    // MARK: - Convenience Accessors

    func projectLabel(for sessionId: String) -> String? {
        let key = scopedClaudeSessionId(sessionId)
        guard let raw = sessions.first(where: { $0.id == sessionId || $0.id == key })?.projectPath,
              !raw.isEmpty else { return nil }
        return ProjectLabelFormatter.decode(raw)
    }

    /// Returns the JSONL file URL for a given sessionId, or nil if not found.
    func jsonlFileURL(for sessionId: String) -> URL? {
        // SQLite-first: the index knows every session's source files;
        // serve the primary one (newest non-subagent).
        if let source = sqliteConversationSource,
           let path = try? source.store.primarySourcePath(
               sessionRawId: ProviderScopedID.rawID(from: sessionId)
           ) {
            return URL(fileURLWithPath: path)
        }
        // Last resort (Claude layout): construct from the shell's
        // project path — covers a not-yet-indexed source.
        let key = scopedClaudeSessionId(sessionId)
        guard let session = sessions.first(where: { $0.id == sessionId || $0.id == key }),
              let projectPath = session.projectPath else { return nil }
        let dir = effectiveProjectsDirectory.appendingPathComponent(projectPath)
        return dir.appendingPathComponent("\(session.rawSessionId).jsonl")
    }

    /// SQLite-first today usage (plan 3.3), written by
    /// `SQLiteFirstStartup` on the main actor. Non-nil routes the
    /// menu-bar aggregates below to SQL; nil keeps the legacy
    /// in-memory computation.
    var sqliteTodayUsage: TodayUsageSnapshot?

    /// Plan 5.3: sidebar cell metrics projected from SQL on the same
    /// throttled cadence as `sessions` — requests/tokens/cost/Codex
    /// confidence/subagent badge per session. Replaces the legacy
    /// per-cell sums over `session.requests` + `costsByRequestId`.
    var sessionListAggregates: [String: StoreSessionListAggregate] = [:]

    /// Matching rows per session for the active content search, keyed by
    /// session id. Written by `filteredSessions` from the same FTS probe
    /// that decides which sessions pass, so the sidebar can show how
    /// strongly each one matched without a second query. Empty whenever
    /// the search is not looking at conversation content.
    var searchHitCounts: [String: Int] = [:]

    /// SQLite-first conversation reads (plan 4.1), installed by the
    /// ACTIVE provider's `SQLiteFirstStartup` on the main actor.
    /// Non-nil routes `TurnOutlineViewController` to turn-header stubs
    /// from the aggregate columns + per-turn scoped step decode; nil
    /// keeps the legacy in-memory turn graph.
    var sqliteConversationSource: SQLiteConversationSource?

    /// Bumped by the active driver on its throttled refresh cadence so
    /// the conversation outline re-snapshots after imports land.
    var sqliteConversationGeneration: Int = 0

    /// UI → driver channel (plan §1 import priority ②): selecting a
    /// session jumps its atomic unit to the front of the import queue.
    /// Installed by the ACTIVE provider's `SQLiteFirstStartup` alongside
    /// `sqliteConversationSource`; the argument is the raw session id.
    var prioritizeSessionImport: ((String) -> Void)?

    /// Imports what a live session changed and the index has put off. nil
    /// stands for every session. Installed alongside.
    var importDelayedChanges: ((String?) -> Void)?

    /// Raw ids of the sessions whose files hold more than the index does.
    /// Reads the index, so not for the main thread. Installed alongside.
    var sessionsAwaitingImport: (@Sendable () throws -> Set<String>)?

    /// True while today's numbers are known-incomplete (sources touched
    /// today still importing) — the status bar shows its placeholder
    /// instead of an undercounted figure.
    var isTodayUsagePending: Bool {
        sqliteTodayUsage.map { !$0.isComplete } ?? false
    }

    var todayAggregateCost: Double {
        sqliteTodayUsage?.costUSD ?? 0
    }

    var todayAggregateTokens: Int {
        sqliteTodayUsage?.contextTokens ?? 0
    }

    var isRenderingActiveProviderSessions: Bool {
        sessions.allSatisfy { $0.provider == activeProvider }
    }

    /// Window during which the sidebar's green "active" dot stays lit for a
    /// session. 10 minutes matches user intuition for a Claude Code session
    /// that might be thinking, rendering a long tool result, or briefly
    /// paused between prompts — short enough that the dot doesn't linger
    /// forever on a truly idle row, long enough that a normal
    /// think-and-respond cycle doesn't flicker it off/on.
    ///
    /// The activity signal is the session's **endTime** (= timestamp of its
    /// last parsed request). Not file-append activity, which used to be the
    /// signal via `activeSessionId` / `activeSessionLastAppend` but caused
    /// the dot to land on a session whose parent JSONL was receiving
    /// auxiliary lines (tool results, carry-forward custom-title, filtered
    /// summaries) even though no new assistant completion had been recorded
    /// there — meaning the top-of-list session (sorted by endTime DESC)
    /// didn't get the dot. endTime keeps the dot aligned with the sort
    /// order and with what the user actually sees as "new activity."
    static let idleThreshold: TimeInterval = 600

    /// True iff this session had a parsed request within the last
    /// `idleThreshold` seconds. Drives the sidebar's green dot.
    ///
    /// Pure function of `session.endTime` and the wall clock; multiple
    /// sessions can be active simultaneously (one Claude Code window per
    /// terminal is a real pattern). Callers that want a consistent snapshot
    /// across a single UI pass should evaluate once at reload-time and
    /// cache the result.
    func isSessionActive(_ session: Session, now: Date = Date()) -> Bool {
        guard let endTime = session.endTime else { return false }
        return now.timeIntervalSince(endTime) <= Self.idleThreshold
    }

    /// Legacy diagnostic accessor. The UI no longer consults this for the
    /// green dot (endTime-based `isSessionActive(_:)` replaced it), but the
    /// `handleNewData` logs still surface `activeSessionId` / `viewed ≠
    /// target` mismatches for debugging "list not updating" complaints —
    /// keeping this property keeps those logs' semantics intact.
    var activeSession: Session? {
        guard let id = activeSessionId else { return nil }
        if let lastAppend = activeSessionLastAppend,
           Date().timeIntervalSince(lastAppend) > Self.idleThreshold { return nil }
        return sessions.first { $0.id == id }
    }

    // MARK: - Filter

    /// Return the sessions that match `filter`, sorted by `startTime`
    /// descending (matches sidebar default ordering).
    ///
    /// The implementation is an in-memory linear scan — fine for the
    /// current Lupen scale (hundreds of sessions, thousands of
    /// turns). If scale grows into tens of thousands, we'd add a
    /// precomputed index for query text and model, but that's a
    /// premature optimization today.
    ///
    /// Filter evaluation order (each stage further narrows the set):
    ///   1. `projectFilter` — equality on raw encoded `projectPath`.
    ///   2. `dateRange` — inclusive `[start, end]` against `startTime`
    ///      (both bounds count as in-range).
    ///   3. `models` — intersection non-empty between the session's
    ///      requests and the filter set. A session passes if *any* of
    ///      its requests is one of the allowed models.
    ///   4. `query` — case-insensitive substring, searched (in order of
    ///      match priority): project label, session slug, then *every*
    ///      Turn's `promptStep.text` in the session (not just the first
    ///      Turn — users want to find sessions by what they asked at
    ///      any point during the conversation). Short-circuits at first
    ///      hit per session. Assistant reply text is deliberately not
    ///      searched — we're answering "what did I ask about" not
    ///      "what did Claude say" (Plan 3 Open Question #2).
    ///
    /// An empty `filter` short-circuits past all four stages and just
    /// returns a sorted copy of `sessions`.
    func filteredSessions(
        _ filter: SessionFilter,
        provider: ProviderKind? = nil,
        titles: [SessionTitle] = [],
        now: Date = Date(),
        includeHiddenBillingSessions: Bool = false
    ) -> [Session] {
        let providerScoped = provider.map { provider in
            sessions.filter { $0.provider == provider }
        } ?? sessions
        let source = includeHiddenBillingSessions
            ? providerScoped
            : providerScoped.filter(\.isVisibleInSessionList)
        // Empty-filter fast path: still needs the DESC sort, but skips
        // every per-session predicate evaluation.
        let base: [Session]
        if filter.isEmpty {
            base = source
        } else {
            // Pre-resolve the dateRange bounds once so we don't pay the
            // Calendar lookup per session for presets like `.last30days`.
            let resolvedBounds = filter.dateRange?.resolveBounds(now: now)

            // SQLite-first content search (4.3): one FTS probe per
            // filter pass replaces the per-session Turn scan —
            // `turnsBySession` is empty when shells come from SQLite.
            // Skipped entirely when the scope is session-level only
            // (`.sessions`): with `contentMatchIds == nil`,
            // `sessionMatchesQuery` matches project / slug / title and
            // never dives into conversation content.
            let hitCounts = (filter.query.isEmpty || !filter.searchScope.searchesContent)
                ? nil
                : sqliteConversationSource?.sessionHitCounts(
                    filter.query, scope: filter.searchScope.textScope ?? .everything
                )
            // Published so the sidebar can show how strongly each session
            // matched without paying for a second FTS probe.
            searchHitCounts = hitCounts ?? [:]
            let contentMatchIds = hitCounts.map { Set($0.keys) }

            base = source.filter { session in
                // Stage 1: project equality.
                if let projectFilter = filter.projectFilter,
                   session.projectPath != projectFilter {
                    return false
                }
                // Stage 2: date range. Sessions without any requests have
                // no `startTime` and can't be in any window — exclude.
                if let bounds = resolvedBounds {
                    guard let startTime = session.startTime,
                          startTime >= bounds.start,
                          startTime <= bounds.end
                    else { return false }
                }
                // Stage 3: model set. Empty set means "all models" so
                // the intersection check is skipped. Shells have no
                // request rows (6.2) — their models come from the SQL
                // sidebar aggregates instead.
                if !filter.models.isEmpty {
                    let sessionModels = session.requests.isEmpty
                        ? (sessionListAggregates[session.id]?.models ?? [])
                        : Set(session.requests.compactMap { $0.model })
                    if sessionModels.isDisjoint(with: filter.models) {
                        return false
                    }
                }
                // Stage 4: free-text query. Short-circuits at the first
                // match across project label, slug, and first Turn
                // prompt text.
                if !filter.query.isEmpty {
                    return sessionMatchesQuery(
                        session, title: titles.text(for: session),
                        query: filter.query, contentMatchIds: contentMatchIds
                    )
                }
                return true
            }
        }
        // Sort descending by startTime; sessions without a startTime
        // sink to the bottom (treat as `.distantPast`).
        return base.sorted { lhs, rhs in
            (lhs.startTime ?? .distantPast) > (rhs.startTime ?? .distantPast)
        }
    }

    /// Per-session match for `filter.query`. Split out so the outer
    /// filter loop reads linearly and the match policy can evolve
    /// without rewriting the loop.
    ///
    /// Search priority (short-circuits on first hit):
    ///   1. Project label (cheap, reflects the sidebar header).
    ///   2. Session slug (`harmonic-nibbling-meerkat`-style).
    ///   3. *Every* Turn's `promptStep.text`. This is the whole point
    ///      of sidebar search — users ask "which session was that cache
    ///      thing I asked about?" and the answer is rarely in the very
    ///      first Turn. An earlier revision only checked `firstTurn`
    ///      for a false perf win; that matched the type-level shape
    ///      but lost most of the search's practical value.
    ///
    /// Assistant reply text is *not* searched. Plan 3 Open Question #2
    /// came down on "what did I ask" over "what did Claude answer" —
    /// searching replies would flood the result list with tool-call
    /// noise every time a common word appeared in an answer.
    private func sessionMatchesQuery(
        _ session: Session,
        title: String?,
        query: String,
        contentMatchIds: Set<String>? = nil
    ) -> Bool {
        // Project label — short, user-recognizable form.
        let projectLabel = ProjectLabelFormatter.decode(session.projectPath ?? "")
        if !projectLabel.isEmpty,
           projectLabel.localizedCaseInsensitiveContains(query) {
            return true
        }
        // Claude Code slug — a power user may remember the slug of a
        // particular session.
        if let slug = session.slug,
           slug.localizedCaseInsensitiveContains(query) {
            return true
        }
        if let title, title.localizedCaseInsensitiveContains(query) { return true }
        if let customTitle = session.customTitle,
           customTitle.localizedCaseInsensitiveContains(query) {
            return true
        }
        if let cachedTitle = session.cachedTitle,
           cachedTitle.localizedCaseInsensitiveContains(query) {
            return true
        }
        // Every Turn's user prompt. `turnsBySession[id]` is an already-
        // sorted array — O(1) dict lookup + linear scan over the
        // session's Turns. For a typical Lupen workload (hundreds
        // of sessions × ~20 Turns on avg) that's ~20k substring checks
        // per `filteredSessions` call, well inside the typing-debounce
        // budget.
        // SQLite-first: prompt content matched via one FTS probe for
        // the whole filter pass (4.3) — supersedes the Turn scan.
        if let contentMatchIds {
            return contentMatchIds.contains(session.id)
        }
        return false
    }

    // MARK: - Testing Support

    func setActiveSessionForTesting(id: String?, lastAppend: Date?) {
        activeSessionId = id; activeSessionLastAppend = lastAppend
    }

    /// Exposes the live-update path so tests can exercise file-append
    /// semantics without spinning up the real FileWatcher. Routes through
    /// `handleNewData`, meaning all the production guards (the
    /// `customTitlesUpdated` early-return escape, the bookmark update,
    /// and the debounced `scheduleRebuild`) run verbatim.
    ///
    /// Paired with `flushPendingRebuildForTesting` so a test can drive
    /// one full append → rebuild → cache-save cycle synchronously.
    func rawJSONCacheStatsForTesting() -> (count: Int, bytes: Int) {
        (rawJSONCache.count, rawJSONCacheBytes)
    }

    func injectSessionsForTesting(_ newSessions: [Session]) {
        sessions = newSessions.map { $0.withProviderScopedIdentity() }
    }

    func injectProviderLoadingForTesting(
        provider: ProviderKind,
        isLoading: Bool,
        loadingProgress: String = ""
    ) {
        activeSource = builtinSource(for: provider)
        self.isLoading = isLoading
        self.loadingProgress = loadingProgress
        launchProgress = isLoading ? .transition(to: .scanningFiles) : .transition(to: .done)
    }
}
