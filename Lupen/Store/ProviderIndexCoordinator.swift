//
//  ProviderIndexCoordinator.swift
//  Lupen
//
//  Created by jaden on 2026/06/10.
//

import Foundation

/// Where one provider's source logs live on disk.
enum ProviderIndexSource: Sendable, Equatable {
    case claude(projectsDirectory: URL)
    case codex(codexHome: URL)

    var provider: ProviderKind {
        switch self {
        case .claude: return .claudeCode
        case .codex: return .codex
        }
    }

    /// Normalized root this driver scans. Verification compares this value
    /// with the active `SessionSource.root` so an id reused for another folder
    /// cannot make an older index look like the selected source's index.
    var root: URL {
        let value: URL
        switch self {
        case .claude(let projectsDirectory): value = projectsDirectory
        case .codex(let codexHome): value = codexHome
        }
        return SessionSource.normalizedRoot(value)
    }

    /// Build the index source a session source feeds the pipeline: the
    /// scanner reads `source.root` keyed by `source.kind` — Claude scans the
    /// projects directory directly, Codex uses the codexHome (parent of
    /// `sessions/`, also holding `session_index.jsonl`). `SessionSource.root`
    /// already carries the right base directory per kind, so no derivation.
    init(_ source: SessionSource) {
        switch source.kind {
        case .claudeCode: self = .claude(projectsDirectory: source.root)
        case .codex: self = .codex(codexHome: source.root)
        }
    }
}

/// Events a coordinator delivers to the main actor (plan §5: progress /
/// coverage snapshots into `AppStateStore`; UI refreshes by re-querying
/// the store after a change notification — never by receiving graphs).
enum ProviderIndexEvent: Sendable {
    /// Metadata scan finished — session shells are queryable, the
    /// sidebar can render, and `pendingUnits` detail imports were queued.
    case metadataScanCompleted(provider: ProviderKind, pendingUnits: Int, coverage: StoreCoverage)
    /// Sessions that were already listed changed, and `pendingUnits` of them
    /// were queued. The shells are the same as before.
    case liveChangesQueued(provider: ProviderKind, pendingUnits: Int)
    /// One atomic unit landed; affected scoped session id + fresh
    /// coverage for invalidation-by-event (sidebar row, open
    /// conversation, today cost).
    case unitImported(provider: ProviderKind, scopedSessionId: String, coverage: StoreCoverage)
    /// A unit failed to import; its sources keep their non-imported
    /// state and will be retried on the next scan.
    case unitFailed(provider: ProviderKind, sessionRawId: String, message: String)
    /// The import queue drained for the current generation.
    case idle(provider: ProviderKind, coverage: StoreCoverage)
}

/// Phase 3.1: per-provider SQLite-first index coordinator, generalized
/// from the `CodexProviderRuntime` shape (serial worker queue, lifecycle
/// generations, main-actor event delivery) — but feeding the Phase 2
/// scoped importers instead of a provider-wide load.
///
/// Import priority after a metadata scan (plan Target Architecture §1):
/// ① sources touched today (menu-bar today cost becomes correct within
/// seconds), ② the selected/visible session (`prioritize`), ③ background
/// backfill, newest first / oldest last. Units are deduplicated by
/// session, cancellation is generation-based and lands at the batch
/// boundaries 2.8 built, and every write goes through the store's
/// repositories — no `AppStateStore`, no in-memory graphs (Rule 2).
final class ProviderIndexCoordinator: @unchecked Sendable {

    typealias EventSink = @Sendable (ProviderIndexEvent) -> Void

    struct Configuration: Sendable {
        /// "Today" boundary for the priority split.
        var calendar: Calendar = .current
        /// Forwarded to the detail importers.
        var writeBatchRowLimit: Int = 2_000
        /// Units whose sources total more than this are demoted to the
        /// END of their queue. The worker is serial and units are
        /// non-preemptive, so a giant identity group at the head
        /// blocks every later unit — including user-selected ones —
        /// for its whole import (the 109 GB jumbo group measured in
        /// the wild held "7 of 383" for tens of minutes).
        var largeUnitDemoteBytes: Int64 = 1 << 30   // 1 GiB
        /// Forwarded to the Codex detail importer: a non-duplicated piece
        /// at least this large imports via the memory-bounded projection
        /// (user prompts kept, non-user body clipped). Overridable so the
        /// safety floor can be tuned per environment rather than baked in.
        var oversizedPieceByteThreshold: Int64 = CodexDetailImporter.defaultOversizedPieceByteThreshold
        /// Include stale costs in the initial queue for one-shot consumers.
        var refreshStaleCosts = false
        var livePace = LiveChanges.Pace()
        init() {}
    }

    let source: ProviderIndexSource
    let store: ProviderStore
    var configuration = Configuration()

    private let queue: DispatchQueue
    private let stateLock = NSLock()
    private var eventSink: EventSink?
    private var lifecycleGeneration: UInt64 = 0
    private var isRunning = false
    private var isWorking = false
    /// Prevents a failed or partial metadata scan from turning an empty/stale
    /// store into an apparently settled index via the queue's idle event.
    private var hasCompleteMetadataScan = false
    private var isPumpSuspended = false
    private var isScanSuspended = false
    private var parkedScanRequests: [(generation: UInt64, requestId: UInt64)] = []
    private var latestMetadataScanRequestId: UInt64 = 0
    private var pendingMetadataScanRequests = 0
    /// Priority buckets, drained in order; FIFO within a bucket.
    private var selectedQueue: [String] = []
    private var todayQueue: [String] = []
    private var backfillQueue: [String] = []
    private var pendingIds: Set<String> = []
    private var live = LiveChanges()
    private var scheduledPass: Date?
    /// What the last scan found, by path. nil unless that scan was complete:
    /// changed files can only be looked at alone when the rest is known.
    private var inventory: [String: FileDiscovery.DiscoveredFile]?
    /// Both are touched on `queue` only.
    private lazy var recentFiles = RecentFiles(window: configuration.livePace.recentWindow)
    /// The generation that the next look at them belongs to.
    private var scheduledRecentCheck: UInt64?
    private let idleGroup = DispatchGroup()
    /// 5.2b: consecutive scan/unit failures classified as storage
    /// failures (vanished/corrupt DB file, foreign rebuild of the same
    /// path, closed pool). At the threshold the queue would spin
    /// forever (3.8 run-3), so the coordinator rebuilds the storage
    /// underneath the pool and rescans.
    private var consecutiveStorageFailures = 0
    private let storageFailureRecoveryThreshold = 3
    /// When to look for space again. nil unless the disk was full.
    private var fullDiskRetry: Date?

    init(source: ProviderIndexSource, store: ProviderStore) {
        self.source = source
        self.store = store
        self.queue = DispatchQueue(
            label: "io.lupen.provider-index.\(source.provider.rawValue)",
            qos: .utility
        )
        // A Codex session is read as a whole each time. Gigabytes take
        // minutes, so the usual limit would not let it rest for long enough.
        if case .codex = source { configuration.livePace.longestRest = 600 }
    }

    // MARK: - Lifecycle

    /// Starts a fresh generation: metadata scan, then priority-ordered
    /// detail imports. Safe to call again (rescan); stale work from the
    /// previous generation stops at its next cancellation boundary.
    func start(eventSink: @escaping EventSink) {
        withState {
            lifecycleGeneration += 1
            isRunning = true
            hasCompleteMetadataScan = false
            latestMetadataScanRequestId &+= 1
            pendingMetadataScanRequests = 1
            self.eventSink = eventSink
            selectedQueue.removeAll()
            todayQueue.removeAll()
            backfillQueue.removeAll()
            pendingIds.removeAll()
            forgetLiveChanges()
            queueLatestScan()
        }
    }

    /// Re-runs the metadata scan and queues whatever it left
    /// non-imported (changed sources were demoted by the scanner).
    /// Same generation — in-flight units keep running.
    func requestRescan() {
        withState {
            live.endAllRests(now: Date())
            enqueueFullScan()
        }
    }

    /// Call with `stateLock` held.
    private func enqueueFullScan() {
        guard isRunning else { return }
        latestMetadataScanRequestId &+= 1
        pendingMetadataScanRequests += 1
        hasCompleteMetadataScan = false
        queueLatestScan()
    }

    /// Call with `stateLock` held.
    ///
    /// While the Mac is busy, macOS holds back the file access of low priority
    /// work. Listing the folder then takes minutes instead of a second, and no
    /// session is imported in the meantime. Codex scans at every change, which
    /// is too often for more than low priority.
    private func queueLatestScan() {
        let generation = lifecycleGeneration
        let requestId = latestMetadataScanRequestId
        let qos: DispatchQoS = if case .claude = source { .default } else { .utility }
        idleGroup.enter()
        queue.async(qos: qos, flags: .enforceQoS) { [weak self] in
            defer { self?.idleGroup.leave() }
            self?.scanAndEnqueue(generation: generation, requestId: requestId)
        }
    }

    /// Jump a session to the front of the import queue (user selected
    /// it). No-op when its sources are already imported or in flight.
    func prioritize(sessionRawId: String) {
        let shouldPump: Bool = withState {
            guard isRunning else { return false }
            if let index = todayQueue.firstIndex(of: sessionRawId) {
                todayQueue.remove(at: index)
            } else if let index = backfillQueue.firstIndex(of: sessionRawId) {
                backfillQueue.remove(at: index)
            } else if pendingIds.contains(sessionRawId) {
                return false   // already selected-queued or in flight
            } else {
                pendingIds.insert(sessionRawId)
            }
            selectedQueue.append(sessionRawId)
            return true
        }
        if shouldPump { pump() }
    }

    /// Stops the worker: queued units are dropped, the in-flight unit
    /// cancels at its next batch boundary (its source stays
    /// `incomplete`; restart is idempotent — 2.8).
    func stop() {
        withState {
            lifecycleGeneration += 1
            isRunning = false
            hasCompleteMetadataScan = false
            pendingMetadataScanRequests = 0
            eventSink = nil
            selectedQueue.removeAll()
            todayQueue.removeAll()
            backfillQueue.removeAll()
            pendingIds.removeAll()
            forgetLiveChanges()
        }
    }

    /// Blocks until queued work for the current generation drains.
    /// Test seam — production callers consume events instead.
    @discardableResult
    func waitUntilIdle(timeout: TimeInterval = 30) -> Bool {
        idleGroup.wait(timeout: .now() + timeout) == .success
    }

    /// Test seam: hold the pump so queue order can be arranged
    /// deterministically before any unit starts.
    func suspendPumpingForTesting() {
        withState { isPumpSuspended = true }
    }

    func resumePumpingForTesting() {
        withState { isPumpSuspended = false }
        pump()
    }

    /// Test seam: hold metadata scans (initial and rescans) so pre-scan
    /// behavior — e.g. the warm-index projection at driver start — is
    /// observable deterministically.
    func suspendScanningForTesting() {
        withState { isScanSuspended = true }
    }

    func resumeScanningForTesting() {
        withState {
            isScanSuspended = false
            let requests = parkedScanRequests
            parkedScanRequests.removeAll()
            for request in requests {
                idleGroup.enter()
                queue.async { [weak self] in
                    defer { self?.idleGroup.leave() }
                    self?.scanAndEnqueue(
                        generation: request.generation,
                        requestId: request.requestId
                    )
                }
            }
        }
    }

    // MARK: - Scan + enqueue

    private func scanAndEnqueue(generation: UInt64, requestId: UInt64) {
        let parked: Bool = withState {
            guard isScanSuspended else { return false }
            parkedScanRequests.append((generation, requestId))
            return true
        }
        if parked { return }
        var supersededCurrentGeneration = false
        let shouldScan: Bool = withState {
            guard isRunning, lifecycleGeneration == generation else { return false }
            guard requestId == latestMetadataScanRequestId else {
                pendingMetadataScanRequests = max(0, pendingMetadataScanRequests - 1)
                supersededCurrentGeneration = true
                return false
            }
            hasCompleteMetadataScan = false
            return true
        }
        guard shouldScan else {
            if supersededCurrentGeneration { pump() }
            return
        }
        let touchedPaths: Set<String> = withState { live.paths }
        do {
            let inventoryComplete: Bool
            switch source {
            case .claude(let projectsDirectory):
                inventoryComplete = try scanClaude(projectsDirectory, generation: generation)
            case .codex(let codexHome):
                inventoryComplete = try scanCodex(codexHome, generation: generation)
            }
            guard inventoryComplete else {
                guard let sink = metadataScanEventSink(
                    generation: generation,
                    requestId: requestId,
                    complete: false
                ) else { return }
                sink(.unitFailed(
                    provider: source.provider,
                    sessionRawId: "(metadata-scan)",
                    message: "Source inventory could not be scanned completely."
                ))
                withState { schedulePass() }
                pump()
                return
            }

            let sources = try store.allSourceFiles()
            let stale = configuration.refreshStaleCosts
                ? try Set(store.sessionIdsWithStaleCosts().map { ProviderScopedID.rawID(from: $0) })
                : []
            let pendingUnits = enqueueUnits(from: sources, generation: generation, stale: stale)
            prioritizeQueued(owning: touchedPaths, in: sources)
            followRecentFiles(among: sources, generation: generation)
            let coverage = try store.coverage()
            guard let sink = metadataScanEventSink(
                generation: generation,
                requestId: requestId,
                complete: true
            ) else { return }
            sink(.metadataScanCompleted(
                provider: source.provider,
                pendingUnits: pendingUnits,
                coverage: coverage
            ))
            withState { schedulePass() }
        } catch {
            withState { inventory = nil }
            guard let sink = metadataScanEventSink(
                generation: generation,
                requestId: requestId,
                complete: false
            ) else { return }
            sink(.unitFailed(
                provider: source.provider,
                sessionRawId: "(metadata-scan)",
                message: String(describing: error)
            ))
            noteFailureAndRecoverIfPersistent(error, generation: generation)
        }
        pump()
    }

    private func scanClaude(_ projectsDirectory: URL, generation: UInt64) throws -> Bool {
        defer { withState { self.live.didLook() } }
        let now = Date()
        let live: LiveChanges = withState {
            self.live.didStartFullScan(now: now)
            return self.live
        }
        let discovery = FileDiscovery().discoverJSONLFilesWithDiagnostics(in: projectsDirectory)
        let summary = try ClaudeMetadataScanner(writer: store).scan(
            discovery, under: projectsDirectory, isResting: { live.isResting($0, now: now) }
        )
        let files = Dictionary(
            discovery.files.map { ($0.url.standardizedFileURL.path, $0) }, uniquingKeysWith: { $1 }
        )
        withState {
            guard lifecycleGeneration == generation else { return }
            inventory = summary.inventoryComplete ? files : nil
            self.live.add(summary.restingPaths)
        }
        return summary.inventoryComplete
    }

    /// Codex groups files by facts of the whole set. So there is no
    /// `inventory` to look at changed files alone with: every pass ends up
    /// here.
    private func scanCodex(_ codexHome: URL, generation: UInt64) throws -> Bool {
        defer { withState { self.live.didLook() } }
        let now = Date()
        let live: LiveChanges = withState {
            self.live.didStartFullScan(now: now)
            return self.live
        }
        let summary = try CodexMetadataScanner(writer: store).scan(
            codexHome: codexHome, isResting: { live.isResting($0, now: now) }
        )
        withState {
            guard lifecycleGeneration == generation else { return }
            self.live.add(summary.restingPaths)
        }
        return summary.inventoryComplete
    }

    // MARK: - Live changes

    /// The watcher saw these files change. `filesCameOrWent` also stands for
    /// events that were lost.
    func noteChanges(paths: Set<String>, filesCameOrWent: Bool) {
        // A workflow keeps a log next to its transcripts. The index has no
        // use for it, and would take it for a new file every time.
        let transcripts = paths.filter {
            !FileDiscovery.isNonTranscriptWorkflowJSONL(URL(fileURLWithPath: $0))
        }
        withState {
            live.add(transcripts)
            if filesCameOrWent { live.requireFullScan() }
            if case .claude = source, inventory == nil { live.requireFullScan() }
            schedulePass()
        }
    }

    /// Imports what this session changed while it was resting.
    func endRest(sessionRawId: String) {
        let generation = withState {
            live.endRest(sessionRawId, now: Date())
            schedulePass()
            return lifecycleGeneration
        }
        // The event for its last change may still be on its way.
        queue.async { [weak self] in self?.lookAtFiles(ofSession: sessionRawId, generation: generation) }
        // A turn that starts is known a moment before its prompt is written.
        queue.asyncAfter(deadline: .now() + configuration.livePace.recentCheckInterval) { [weak self] in
            self?.lookAtFiles(ofSession: sessionRawId, generation: generation)
        }
    }

    func endAllRests() {
        withState {
            live.endAllRests(now: Date())
            schedulePass()
        }
    }

    /// Sessions whose files hold more than the index does.
    func sessionsAwaitingImport() throws -> Set<String> {
        let changed = withState { live.unregistered }
        return Set(try store.allSourceFiles().lazy.filter { source in
            changed.contains(source.path) || [.pending, .metadata, .incomplete].contains(source.parseState)
        }.compactMap(\.sessionRawId))
    }

    /// Call with `stateLock` held.
    private func forgetLiveChanges() {
        live = LiveChanges(pace: configuration.livePace)
        scheduledPass = nil
        inventory = nil
        fullDiskRetry = nil
    }

    /// Call with `stateLock` held.
    private func schedulePass() {
        guard isRunning, let next = live.nextPass(now: Date()) else { return }
        if let scheduledPass, scheduledPass <= next { return }
        scheduledPass = next
        let generation = lifecycleGeneration
        // Wall time goes on while the Mac sleeps, like the dates it is from.
        queue.asyncAfter(wallDeadline: .now() + max(0, next.timeIntervalSinceNow)) { [weak self] in
            self?.runPass(scheduledFor: next, generation: generation)
        }
    }

    private func runPass(scheduledFor time: Date, generation: UInt64) {
        defer { withState { live.didLook() } }
        let changed: [String: FileDiscovery.DiscoveredFile]? = withState {
            guard isRunning, lifecycleGeneration == generation, scheduledPass == time else { return nil }
            scheduledPass = nil
            // A full scan is on its way and looks at all of it.
            guard pendingMetadataScanRequests == 0, fullDiskRetry == nil else { return nil }
            let now = Date()
            guard !live.isFullScanDue(now: now) else {
                enqueueFullScan()
                return nil
            }
            let due = live.takeDue(now: now)
            let files = (inventory ?? [:]).filter { due.contains($0.key) }
            guard files.count == due.count else {
                live.add(due)
                enqueueFullScan()
                return nil
            }
            return files
        }
        guard let changed else { return }
        do {
            let summary = try ClaudeMetadataScanner(writer: store).scan(changed: Array(changed.values))
            guard summary.inventoryComplete else {
                // One of them is gone.
                withState {
                    live.add(Set(changed.keys))
                    enqueueFullScan()
                }
                return
            }
            if summary.newSources + summary.changedSources > 0 {
                let sources = try store.allSourceFiles()
                let pendingUnits = enqueueUnits(from: sources, generation: generation)
                prioritizeQueued(owning: Set(changed.keys), in: sources)
                followRecentFiles(among: sources, generation: generation)
                if pendingUnits > 0, isCurrent(generation) {
                    emit(.liveChangesQueued(provider: source.provider, pendingUnits: pendingUnits))
                }
                pump()
            }
            withState { schedulePass() }
        } catch {
            guard isCurrent(generation) else { return }
            withState {
                inventory = nil
                hasCompleteMetadataScan = false
            }
            emit(.unitFailed(
                provider: source.provider,
                sessionRawId: "(metadata-scan)",
                message: String(describing: error)
            ))
            noteFailureAndRecoverIfPersistent(error, generation: generation)
            pump()
        }
    }

    // MARK: - Changes without events

    private func followRecentFiles(among sources: [StoreSourceFile], generation: UInt64) {
        guard case .claude = source else { return }
        recentFiles.follow(sources, now: Date())
        scheduleRecentCheck(generation: generation)
    }

    private func scheduleRecentCheck(generation: UInt64) {
        guard !recentFiles.fingerprints.isEmpty, scheduledRecentCheck != generation, isCurrent(generation) else {
            return
        }
        scheduledRecentCheck = generation
        queue.asyncAfter(deadline: .now() + configuration.livePace.recentCheckInterval) { [weak self] in
            guard let self, scheduledRecentCheck == generation else { return }
            scheduledRecentCheck = nil
            lookAtRecentFiles(generation: generation)
        }
    }

    private func lookAtRecentFiles(generation: UInt64) {
        guard isCurrent(generation) else { return }
        // nil: a full scan is on its way and looks at all of it.
        if let inventory = withState({ inventory }) {
            let found = recentFiles.look(isKnown: { inventory[$0] != nil }, now: Date())
            withState {
                live.add(found.changed)
                if found.hasNewFile { live.requireFullScan() }
                schedulePass()
            }
        }
        scheduleRecentCheck(generation: generation)
    }

    private func lookAtFiles(ofSession sessionRawId: String, generation: UInt64) {
        guard case .claude(let projects) = source, isCurrent(generation),
              let sources = try? store.sourceFiles(sessionRawId: sessionRawId) else { return }
        recentFiles.add(sources)
        if sources.isEmpty, let path = FileDiscovery().transcriptPath(ofSession: sessionRawId, in: projects) {
            withState { if inventory?[path] == nil { live.requireFullScan() } }
        }
        lookAtRecentFiles(generation: generation)
    }

    /// Puts the sessions that just changed ahead of the backlog.
    private func prioritizeQueued(owning paths: Set<String>, in sources: [StoreSourceFile]) {
        let owners = Set(sources.lazy.filter { paths.contains($0.path) }.compactMap(\.sessionRawId))
        for sessionRawId in withState({ owners.intersection(pendingIds) }).sorted() {
            prioritize(sessionRawId: sessionRawId)
        }
    }

    /// Splits non-imported sources into today/backfill unit queues,
    /// newest first within each. Returns the number of queued units.
    private func enqueueUnits(
        from sources: [StoreSourceFile], generation: UInt64, stale: Set<String> = []
    ) -> Int {
        let startOfToday = configuration.calendar.startOfDay(for: Date())

        struct Candidate {
            var latestModified: Date = .distantPast
            var totalBytes: Int64 = 0
            var needsImport = false
        }
        var candidates: [String: Candidate] = [:]
        for sourceFile in sources {
            guard let sessionRawId = sourceFile.sessionRawId else { continue }
            var candidate = candidates[sessionRawId] ?? Candidate()
            if let modified = sourceFile.modifiedAt, modified > candidate.latestModified {
                candidate.latestModified = modified
            }
            candidate.totalBytes += sourceFile.byteSize
            switch sourceFile.parseState {
            case .pending, .metadata, .incomplete:
                candidate.needsImport = true
            case .imported:
                if stale.contains(sessionRawId),
                   source.provider != .codex || !CodexSessionDiscovery.isCompressed(sourceFile.path) {
                    candidate.needsImport = true
                }
            case .failed:
                break   // Unreadable metadata is retried by the scanner.
            }
            candidates[sessionRawId] = candidate
        }

        // Newest-first, but demoted large units sort behind everything
        // small — a giant group at the head would block the serial
        // worker (and any selected-session jump) for its whole import.
        let demoteBytes = configuration.largeUnitDemoteBytes
        let work = candidates
            .filter { $0.value.needsImport }
            .sorted { lhs, rhs in
                let lhsLarge = lhs.value.totalBytes > demoteBytes
                let rhsLarge = rhs.value.totalBytes > demoteBytes
                if lhsLarge != rhsLarge { return rhsLarge }
                if lhs.value.latestModified != rhs.value.latestModified {
                    return lhs.value.latestModified > rhs.value.latestModified
                }
                return lhs.key < rhs.key
            }

        return withState {
            guard isRunning, lifecycleGeneration == generation else { return 0 }
            var queued = 0
            for (sessionRawId, candidate) in work where !pendingIds.contains(sessionRawId) {
                pendingIds.insert(sessionRawId)
                // Demoted large units never take the today lane either:
                // the lane exists so today's cost firms up in seconds,
                // and a giant unit there defeats every later jump.
                if candidate.totalBytes <= demoteBytes,
                   candidate.latestModified >= startOfToday {
                    todayQueue.append(sessionRawId)
                } else {
                    backfillQueue.append(sessionRawId)
                }
                queued += 1
            }
            return queued
        }
    }

    // MARK: - Worker pump

    private func pump() {
        let next: (sessionRawId: String, generation: UInt64)? = withState {
            guard isRunning, !isWorking, !isPumpSuspended else { return nil }
            let sessionRawId: String?
            if !selectedQueue.isEmpty {
                sessionRawId = selectedQueue.removeFirst()
            } else if !todayQueue.isEmpty {
                sessionRawId = todayQueue.removeFirst()
            } else if !backfillQueue.isEmpty {
                sessionRawId = backfillQueue.removeFirst()
            } else {
                sessionRawId = nil
            }
            guard let sessionRawId else { return nil }
            isWorking = true
            return (sessionRawId, lifecycleGeneration)
        }
        guard let next else {
            emitIdleIfDrained()
            return
        }

        idleGroup.enter()
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.idleGroup.leave() }
            // Per-unit autorelease drain (5.7): on a continuously busy
            // serial queue libdispatch may not pop its pool until the
            // queue idles — at ~24 units/s the transient read buffers
            // accumulated to 6.5 GB across a 10 GB-corpus backfill
            // (the scanners learned the same lesson per file at the
            // Phase 3 gate).
            autoreleasepool {
                self.importUnit(sessionRawId: next.sessionRawId, generation: next.generation)
            }
            self.withState {
                self.isWorking = false
                self.pendingIds.remove(next.sessionRawId)
            }
            self.pump()
        }
    }

    private func importUnit(sessionRawId: String, generation: UInt64) {
        guard isCurrent(generation) else { return }
        let isCancelled: @Sendable () -> Bool = { [weak self] in
            !(self?.isCurrent(generation) ?? false)
        }
        do {
            // Unit-scoped fetch (5.7): the full-table fetch here made
            // import throughput quadratic in source count.
            let sources = try store.sourceFiles(sessionRawId: sessionRawId)
            let started = Date()
            var readTailOnly = false
            defer {
                withState {
                    if lifecycleGeneration == generation {
                        live.rest(
                            sessionRawId, paths: sources.map(\.path), importedSince: started,
                            tailOnly: readTailOnly, now: Date()
                        )
                        schedulePass()
                    }
                }
            }
            switch source {
            case .claude:
                var importerConfiguration = ClaudeDetailImporter.Configuration()
                importerConfiguration.writeBatchRowLimit = configuration.writeBatchRowLimit
                let importer = ClaudeDetailImporter(
                    writer: store, configuration: importerConfiguration
                )
                let outcome = try importer.importUnit(
                    ClaudeImportUnit.unit(
                        forSessionRawId: sessionRawId, projectPath: nil, sources: sources
                    ),
                    isCancelled: isCancelled
                )
                readTailOnly = outcome.tailOffset != nil
            case .codex(let codexHome):
                var importerConfiguration = CodexDetailImporter.Configuration()
                importerConfiguration.writeBatchRowLimit = configuration.writeBatchRowLimit
                importerConfiguration.oversizedPieceByteThreshold = configuration.oversizedPieceByteThreshold
                let importer = CodexDetailImporter(
                    writer: store, configuration: importerConfiguration
                )
                try importer.importUnit(
                    CodexImportUnit.unit(
                        forSessionRawId: sessionRawId, codexHome: codexHome, sources: sources
                    ),
                    isCancelled: isCancelled
                )
            }
            guard isCurrent(generation) else { return }
            withState { consecutiveStorageFailures = 0 }
            emit(.unitImported(
                provider: source.provider,
                scopedSessionId: ProviderScopedID(
                    provider: source.provider, rawSessionId: sessionRawId
                ).value,
                coverage: (try? store.coverage())
                    ?? StoreCoverage(
                        totalSources: 0, importedSources: 0,
                        incompleteSources: 0, pendingSources: 0, failedSources: 0
                    )
            ))
        } catch {
            guard isCurrent(generation) else { return }
            // A deterministic per-unit failure (bad bytes, a
            // constraint bug) would otherwise re-queue on every rescan
            // and fail forever — the perpetually-pending sessions of
            // 6.10. Park the unit's unimported sources as `failed`; a
            // file change flips them back to `metadata` via the
            // scanner's fingerprint check, which is exactly the
            // existing "rescan owns retries" contract. Cancellation is
            // NOT an error path (G13) — cancelled sources stay
            // `incomplete` and re-queue freely.
            // Neither is a full disk: the file is as good as it was.
            if !ProviderDatabase.isDiskFull(error) {
                try? store.markUnimportedSourcesFailed(sessionRawId: sessionRawId)
            }
            emit(.unitFailed(
                provider: source.provider,
                sessionRawId: sessionRawId,
                message: String(describing: error)
            ))
            noteFailureAndRecoverIfPersistent(error, generation: generation)
        }
    }

    // MARK: - Storage failure recovery (plan 5.2b)

    /// 3.8 run-3: when the DB file vanishes (or a foreign instance
    /// rebuilds the same path) every subsequent write fails with an
    /// I/O-class error and the import loop spins — failed units retry
    /// on each rescan against a pool whose storage is gone. After
    /// `storageFailureRecoveryThreshold` CONSECUTIVE storage-classified
    /// failures, rebuild the storage in place (pool swap keeps every
    /// `ProviderStore` reference valid) and rescan from the source
    /// logs. Non-storage failures reset nothing here — they stay
    /// per-unit problems owned by the next rescan.
    private func noteFailureAndRecoverIfPersistent(_ error: Error, generation: UInt64) {
        if ProviderDatabase.isDiskFull(error) { return waitForDiskSpace(generation: generation) }
        guard ProviderDatabase.isStorageFailure(error) else { return }
        let shouldRecover: Bool = withState {
            consecutiveStorageFailures += 1
            return consecutiveStorageFailures >= storageFailureRecoveryThreshold
        }
        guard shouldRecover, isCurrent(generation) else { return }

        LoggerService.shared.logFromAnyThread(
            .error,
            "Provider index storage failing persistently (\(source.provider.rawValue)) — "
                + "rebuilding \(store.database.fileURL.path) and re-scanning. Last error: \(error)",
            context: "Store"
        )
        withState {
            consecutiveStorageFailures = 0
            selectedQueue.removeAll()
            todayQueue.removeAll()
            backfillQueue.removeAll()
            pendingIds.removeAll()
        }
        do {
            try store.database.rebuildStorage()
        } catch {
            LoggerService.shared.logFromAnyThread(
                .error,
                "Provider index storage rebuild FAILED (\(source.provider.rawValue)) — "
                    + "imports stay parked until the next rescan: \(error)",
                context: "Store"
            )
            return
        }
        LoggerService.shared.logFromAnyThread(
            .warning,
            "Provider index storage rebuilt fresh (\(source.provider.rawValue)) — re-indexing from source logs",
            context: "Store"
        )
        requestRescan()
    }

    /// Everything that is queued would fail as well, after reading its files.
    private func waitForDiskSpace(generation: UInt64) {
        let retry = Date().addingTimeInterval(configuration.livePace.fullDiskInterval)
        withState {
            guard isRunning, lifecycleGeneration == generation else { return }
            fullDiskRetry = retry
            hasCompleteMetadataScan = false
            inventory = nil
            selectedQueue.removeAll()
            todayQueue.removeAll()
            backfillQueue.removeAll()
            pendingIds.removeAll()
        }
        queue.asyncAfter(deadline: .now() + configuration.livePace.fullDiskInterval) { [weak self] in
            guard let self else { return }
            withState {
                guard lifecycleGeneration == generation, fullDiskRetry == retry else { return }
                fullDiskRetry = nil
                enqueueFullScan()
            }
        }
    }

    private func emitIdleIfDrained() {
        let shouldEmit: Bool = withState {
            isRunning && hasCompleteMetadataScan && !isWorking && !isPumpSuspended
                && pendingMetadataScanRequests == 0
                && selectedQueue.isEmpty && todayQueue.isEmpty && backfillQueue.isEmpty
        }
        guard shouldEmit, let coverage = try? store.coverage() else { return }
        emit(.idle(provider: source.provider, coverage: coverage))
    }

    // MARK: - Plumbing

    private func emit(_ event: ProviderIndexEvent) {
        let sink: EventSink? = withState { eventSink }
        sink?(event)
    }

    /// Atomically rejects stale scans before they can overwrite a newer
    /// generation's completeness state or emit into its event sink.
    private func metadataScanEventSink(
        generation: UInt64,
        requestId: UInt64,
        complete: Bool
    ) -> EventSink? {
        withState {
            guard isRunning, lifecycleGeneration == generation else { return nil }
            pendingMetadataScanRequests = max(0, pendingMetadataScanRequests - 1)
            guard requestId == latestMetadataScanRequestId else { return nil }
            hasCompleteMetadataScan = complete
            return eventSink
        }
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        withState { isRunning && lifecycleGeneration == generation }
    }

    private func withState<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }
}
