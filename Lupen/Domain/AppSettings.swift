import Foundation
import Observation

/// How the sidebar organises its session list.
///
/// `grouped` mirrors the original Mail-like design — sessions nested under
/// collapsible project headers. `flat` collapses the hierarchy into a single
/// 1-depth list sorted by most-recent activity (see
/// `SessionGrouping.flatSorted`) with the project name surfaced in the cell's
/// meta row so rows from different projects are still distinguishable.
///
/// Stored verbatim in `app_settings.json` — the raw string is the persistence
/// key, so renaming a case is a file-format break.
enum SessionListLayoutMode: String, Codable, CaseIterable, Sendable {
    case grouped
    case flat

    /// Human-readable label shown in Preferences and the View menu. Kept on
    /// the enum (rather than a separate formatter) so there's one place to
    /// update if we ever add a third mode.
    var localizedTitle: String {
        switch self {
        case .grouped: return "Group by Project"
        case .flat:    return "Flat List (Recent First)"
        }
    }
}

/// User-chosen app appearance override.
///
/// `system` follows the macOS Appearance setting (the default and prior
/// behaviour); `light`/`dark` pin Lupen to that appearance regardless of the
/// system. Applied app-wide via `NSApp.appearance` (see AppDelegate), so every
/// window and the menu-bar item track it. The raw string is the persistence
/// key in `app_settings.json` — renaming a case is a file-format break.
///
/// The `NSAppearance` mapping lives in the App layer (AppKit), not here, to
/// keep this Domain type free of UI-framework dependencies.
enum AppearanceMode: String, Codable, CaseIterable, Sendable {
    case system
    case light
    case dark

    var localizedTitle: String {
        switch self {
        case .system: return "System"
        case .light:  return "Light"
        case .dark:   return "Dark"
        }
    }
}

/// App-wide user preferences that outlive a single window lifetime.
///
/// `@Observable` so SwiftUI forms, AppKit menus, and the sidebar can share a
/// single source of truth — any mutation fires observation and the sidebar
/// rebuilds on the same run-loop tick. Persistence is debounced
/// (`persistDebounce`) so a burst of pin toggles or rapid picker flips
/// produces a single disk write after the user settles.
///
/// All mutation must happen on the main actor. Background threads that need
/// a read-only snapshot should hop via `DispatchQueue.main.async`.
@Observable
@MainActor
final class AppSettings {

    // MARK: - Observable fields

    var sessionListLayout: SessionListLayoutMode {
        didSet {
            guard oldValue != sessionListLayout else { return }
            schedulePersist()
        }
    }

    /// App-wide appearance override. Observed by `AppDelegate`, which mirrors
    /// it onto `NSApp.appearance` and recomposes the menu-bar item, so picking
    /// Light/Dark applies to every window and the status item promptly.
    var appearanceMode: AppearanceMode {
        didSet {
            guard oldValue != appearanceMode else { return }
            schedulePersist()
        }
    }

    /// Stable id of the active session source — the persisted authority for
    /// which source is shown. Built-in source ids equal `ProviderKind.rawValue`
    /// so `activeProvider` below round-trips through it losslessly.
    var activeSourceId: String {
        didSet {
            guard oldValue != activeSourceId else { return }
            schedulePersist()
        }
    }

    /// Global provider mode. Every user-visible surface should render data
    /// for this provider only. Projection of `activeSourceId`: the getter
    /// resolves the active source's parser kind, the setter maps a kind to its
    /// built-in source id. Keeps the many call sites that read/write
    /// `activeProvider` working unchanged; observation still fires because the
    /// accessors touch the observed `activeSourceId` (and `sessionSources`
    /// only for non-built-in ids).
    var activeProvider: ProviderKind {
        get {
            ProviderKind(rawValue: activeSourceId)
                ?? sessionSources.source(id: activeSourceId)?.kind
                ?? .claudeCode
        }
        set { activeSourceId = newValue.rawValue }
    }

    /// IDs of sessions the user has pinned to the top of the Flat layout.
    /// Grouped layout ignores these at sort time (see
    /// `SessionGrouping.groupByProject`) but the cell still renders a pin
    /// icon so the state is visible.
    var pinnedSessionIds: Set<String> {
        didSet {
            guard oldValue != pinnedSessionIds else { return }
            schedulePersist()
        }
    }

    var claudeCodeRootPath: String? {
        didSet {
            guard oldValue != claudeCodeRootPath else { return }
            schedulePersist()
        }
    }

    var codexRootPath: String? {
        didSet {
            guard oldValue != codexRootPath else { return }
            schedulePersist()
        }
    }

    var providerConfigurations: ProviderConfigurationStore {
        didSet {
            guard oldValue != providerConfigurations else { return }
            schedulePersist()
        }
    }

    /// Whether the status-bar item renders the today's-cost string next
    /// to the icon. Observed by `StatusBarController` so flipping the
    /// toggle in Preferences takes effect instantly.
    var showTodayCostInMenuBar: Bool {
        didSet {
            guard oldValue != showTodayCostInMenuBar else { return }
            schedulePersist()
        }
    }

    /// Whether the menu-bar cost rounds to whole dollars (`$23`) or
    /// shows cents (`$23.47`). Observed by `StatusBarController` so the
    /// toggle takes effect immediately. Only honoured when
    /// `showTodayCostInMenuBar` is true.
    var compactCurrencyInMenuBar: Bool {
        didSet {
            guard oldValue != compactCurrencyInMenuBar else { return }
            schedulePersist()
        }
    }

    /// Whether `applicationDidFinishLaunching` should open the Dashboard
    /// window automatically. Off by default — the typical menu-bar
    /// idle state is no-window.
    var openDashboardOnLaunch: Bool {
        didSet {
            guard oldValue != openDashboardOnLaunch else { return }
            schedulePersist()
        }
    }

    /// Mirror of the `SMAppService.mainApp` state; the `didSet` on this
    /// property calls into the `LaunchAtLoginService` to bring the
    /// system state in line, then persists the new value so the
    /// Preferences toggle survives relaunches even if the system
    /// `.status` lookup is slow on next boot.
    var startAtLogin: Bool {
        didSet {
            guard oldValue != startAtLogin else { return }
            LaunchAtLoginService.setEnabled(startAtLogin)
            schedulePersist()
        }
    }

    /// Whether the menu-bar icon should overlay a yellow warning badge
    /// when `ParseDiagnostics.warningCount > 0`. Default is on in DEBUG
    /// (the maintainer wants the regression signal) and off in
    /// RELEASE (most warnings — Claude Code added a new tool / block /
    /// stop_reason — are only actionable for the Lupen developer; end
    /// users either can't act or don't care). The Diagnostics window
    /// is always available regardless of this toggle.
    var showParseWarningBadge: Bool {
        didSet {
            guard oldValue != showParseWarningBadge else { return }
            schedulePersist()
        }
    }

    /// Whether the menu-bar icon should overlay a red error badge when
    /// `ParseDiagnostics.errorCount > 0`. Same default rule as
    /// `showParseWarningBadge` — DEBUG=on, RELEASE=off. Errors are
    /// rarer and usually indicate malformed JSONL, but off-by-default
    /// in release keeps the menu bar visually quiet on first launch.
    var showParseErrorBadge: Bool {
        didSet {
            guard oldValue != showParseErrorBadge else { return }
            schedulePersist()
        }
    }

    /// Phase 8.8 — statusline integration prefs. Persisted as a single
    /// nested object inside `app_settings.json` so a Connect that
    /// flips half a dozen fields in one shot only triggers one debounced
    /// write. Mutate via `updateStatuslinePrefs(_:)` to keep the
    /// persist path coherent.
    var statuslinePrefs: StatuslinePrefsData {
        didSet {
            guard oldValue != statuslinePrefs else { return }
            schedulePersist()
        }
    }

    var floatingSessions: FloatingSessionsPrefs {
        didSet {
            guard oldValue != floatingSessions else { return }
            schedulePersist()
        }
    }

    /// Titles the user gave sessions in Lupen.
    var sessionTitles: [SessionTitle] {
        didSet {
            guard oldValue != sessionTitles else { return }
            schedulePersist()
        }
    }

    /// User's session-source overrides (added folders + enable/name changes).
    /// Built-in and auto-detected sources are layered on at resolve time; this
    /// stores only what the user customised. Observed so the picker/indexing
    /// react when a source is added/activated.
    var sessionSources: [SessionSource] {
        didSet {
            guard oldValue != sessionSources else { return }
            recomputeResolvedSources()
            schedulePersist()
        }
    }

    /// The composed, canonical source list — built-in defaults + auto-detected
    /// candidates + the user's `sessionSources` overrides — recomputed only
    /// when `sessionSources` changes (the composition runs `detect()`, which
    /// stats the filesystem, so it is cached here rather than recomputed per
    /// read). The mode picker and the indexing lifecycle read from this SSOT.
    private(set) var resolvedSources: [SessionSource]

    /// Whitelist projection of `resolvedSources` — only enabled sources are
    /// indexed and shown in the picker.
    var enabledResolvedSources: [SessionSource] { resolvedSources.enabledSources }

    private func recomputeResolvedSources() {
        resolvedSources = SessionSourceRegistry.resolve(saved: sessionSources)
    }

    // MARK: - Session source management
    //
    // The Settings UI drives these; each mutates the `sessionSources` override
    // list (or `activeSourceId`), which recomputes `resolvedSources` and
    // persists. Built-in and auto-detected sources are enabled/renamed by
    // writing an override carrying their id; only user-added sources are
    // removable.

    /// Register a user folder as a new enabled source. Returns nil if the
    /// normalized root duplicates an existing source. Name defaults to a
    /// suggestion and is made unique.
    @discardableResult
    func addSource(root: URL, kind: ProviderKind, name: String? = nil) -> SessionSource? {
        let normalizedRoot = SessionSource.normalizedRoot(root)
        guard SessionSourceInference.duplicateRootSource(normalizedRoot, in: resolvedSources) == nil
        else { return nil }
        let base = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggested = (base?.isEmpty == false ? base! :
            SessionSourceInference.suggestName(forRoot: normalizedRoot, kind: kind))
        let uniqueName = SessionSourceInference.uniqueName(
            suggested, existingNames: resolvedSources.map(\.name)
        )
        let source = SessionSource(
            id: makeUserSourceId(forRoot: normalizedRoot, kind: kind),
            name: uniqueName, kind: kind, root: normalizedRoot,
            origin: .userAdded, enabled: true
        )
        sessionSources = sessionSources + [source]
        return source
    }

    /// Remove a user-added source. Built-in and auto-detected sources are not
    /// removable (disable them instead). If it was active, falls back to the
    /// first remaining enabled source.
    func removeSource(id: String) {
        guard resolvedSources.source(id: id)?.origin == .userAdded else { return }
        let next = sessionSources.filter { $0.id != id }
        guard next.count != sessionSources.count else { return }
        if activeSourceId == id { activeSourceId = fallbackActiveSourceId(excluding: id) }
        sessionSources = next
    }

    /// Enable/disable a source (whitelist toggle). Refuses to disable the last
    /// enabled source; disabling the active source falls back to another
    /// still-enabled source (never to a disabled one).
    func setSourceEnabled(id: String, _ enabled: Bool) {
        guard let current = resolvedSources.source(id: id), current.enabled != enabled else { return }
        if !enabled, resolvedSources.enabledSources.count <= 1 { return }
        if !enabled, activeSourceId == id { activeSourceId = fallbackActiveSourceId(excluding: id) }
        var updated = current
        updated.enabled = enabled
        upsertSourceOverride(updated)
    }

    /// The id to make active when the current active source is being removed or
    /// disabled: the first still-enabled source other than `id`. The Claude
    /// built-in is only a last-resort default (unreachable while the
    /// min-one-enabled guard holds), so the active source is always enabled.
    private func fallbackActiveSourceId(excluding id: String) -> String {
        resolvedSources.enabledSources.first { $0.id != id }?.id
            ?? SessionSourceRegistry.claudeBuiltinID
    }

    /// Rename a source. Rejects an empty name or one already used by a
    /// different source. Returns whether the rename was applied.
    @discardableResult
    func renameSource(id: String, to newName: String) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let current = resolvedSources.source(id: id), !trimmed.isEmpty else { return false }
        // Check both the visible sources AND saved overrides: a saved source can
        // be shadowed out of `resolvedSources` by a root collision yet still
        // persist in `sessionSources`, so comparing only the visible set could
        // let two persisted sources share a name.
        let otherNames = (resolvedSources + sessionSources).filter { $0.id != id }.map(\.name)
        guard !otherNames.contains(trimmed) else { return false }
        guard current.name != trimmed else { return true }
        var updated = current
        updated.name = trimmed
        upsertSourceOverride(updated)
        return true
    }

    /// Change a source's parser kind (the Settings kind-badge menu) — the
    /// escape hatch when `SessionSourceInference` guessed wrong or a future
    /// directory-layout change breaks the heuristics. User-added sources only;
    /// built-in and auto-detected sources have their kind fixed by their known
    /// location. Re-derives the root for the new kind (Claude scans
    /// `projects/`, Codex the codexHome) and refuses when that root would
    /// collide with another source. The index invalidation (the old index was
    /// built with the other parser) is handled by AppDelegate observing
    /// `resolvedSources`. Returns whether the change was applied.
    @discardableResult
    func setSourceKind(id: String, to kind: ProviderKind) -> Bool {
        guard let current = resolvedSources.source(id: id),
              current.origin == .userAdded else { return false }
        guard current.kind != kind else { return true }
        let newRoot = SessionSourceInference.convertedRoot(current.root, to: kind)
        if let duplicate = SessionSourceInference.duplicateRootSource(newRoot, in: resolvedSources),
           duplicate.id != id {
            return false
        }
        let updated = SessionSource(
            id: current.id, name: current.name, kind: kind, root: newRoot,
            origin: current.origin, enabled: current.enabled
        )
        upsertSourceOverride(updated)
        return true
    }

    /// Make `id` the active (projected) source. Only enabled sources can be
    /// activated. Returns whether it was applied.
    @discardableResult
    func setActiveSource(id: String) -> Bool {
        guard let source = resolvedSources.source(id: id), source.enabled else { return false }
        activeSourceId = id
        return true
    }

    private func upsertSourceOverride(_ source: SessionSource) {
        var next = sessionSources
        if let index = next.firstIndex(where: { $0.id == source.id }) {
            next[index] = source
        } else {
            next.append(source)
        }
        sessionSources = next
    }

    private func makeUserSourceId(forRoot root: URL, kind: ProviderKind) -> String {
        let tail = root.standardizedFileURL.pathComponents
            .filter { $0 != "/" }
            .suffix(2)
            .joined(separator: "-")
        var slug = tail
            .replacingOccurrences(of: ProviderScopedID.separator, with: "-")
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "/", with: "-")
        if slug.isEmpty { slug = kind.rawValue }
        let base = "user-\(slug)"
        // Include saved ids too: a source shadowed out of `resolvedSources` by a
        // root collision still lives in `sessionSources`, and a new id must not
        // collide with it (else two persisted sources would share an id).
        let existingIds = Set(resolvedSources.map(\.id)).union(sessionSources.map(\.id))
        guard existingIds.contains(base) else { return base }
        var suffix = 2
        while existingIds.contains("\(base)-\(suffix)") { suffix += 1 }
        return "\(base)-\(suffix)"
    }

    // MARK: - Dependencies

    private let storage: AppSettingsStorage

    // MARK: - Persistence debounce

    private var pendingPersist: DispatchWorkItem?
    private static let persistDebounce: TimeInterval = 0.25

    // MARK: - Init

    init(storage: AppSettingsStorage = AppSettingsStorage()) {
        self.storage = storage
        let loaded = storage.load()
        self.sessionListLayout = loaded.sessionListLayout
        self.appearanceMode = loaded.appearanceMode
        self.activeSourceId = loaded.activeSourceId
        self.pinnedSessionIds = Set(loaded.pinnedSessionIds)
        self.claudeCodeRootPath = loaded.claudeCodeRootPath
        self.codexRootPath = loaded.codexRootPath
        self.providerConfigurations = loaded.providerConfigurations
        self.showTodayCostInMenuBar = loaded.showTodayCostInMenuBar
        self.compactCurrencyInMenuBar = loaded.compactCurrencyInMenuBar
        self.openDashboardOnLaunch = loaded.openDashboardOnLaunch
        // Prefer the system's current SMAppService status over the
        // persisted value so a user who disabled "Open at Login" in
        // System Settings → General → Login Items doesn't see the
        // toggle re-enable itself next launch. The persisted value is
        // only used as a fallback until macOS reports its state.
        self.startAtLogin = LaunchAtLoginService.currentStatus() ?? loaded.startAtLogin
        self.showParseWarningBadge = loaded.showParseWarningBadge
        self.showParseErrorBadge = loaded.showParseErrorBadge
        self.statuslinePrefs = loaded.statuslinePrefs
        self.sessionSources = loaded.sessionSources
        self.floatingSessions = loaded.floatingSessions
        self.sessionTitles = loaded.sessionTitles
        // didSet doesn't fire during init, so seed the composed list here.
        self.resolvedSources = SessionSourceRegistry.resolve(saved: loaded.sessionSources)
    }

    // Note: no `deinit { pendingPersist?.cancel() }` — the scheduled
    // work item captures `self` weakly, so a deallocated AppSettings
    // makes the closure body's `guard let self` no-op and the work item
    // drops out of the main run loop after firing once. Short-lived test
    // instances therefore don't leak or mis-write.

    // MARK: - Pin API

    func isPinned(_ sessionId: String) -> Bool {
        pinnedSessionIds.contains(sessionId)
            || pinnedSessionIds.contains(normalizedPinId(sessionId))
    }

    /// Toggle membership of `sessionId` in the pinned set. Idempotent at the
    /// semantic level — a second call with the same id just flips back.
    func togglePin(sessionId: String) {
        let normalized = normalizedPinId(sessionId)
        if pinnedSessionIds.contains(sessionId) {
            pinnedSessionIds.remove(sessionId)
        } else if pinnedSessionIds.contains(normalized) {
            pinnedSessionIds.remove(normalized)
        } else {
            pinnedSessionIds.insert(normalized)
        }
    }

    /// Drop every pinned id. Called from the Preferences "Unpin All" button.
    func unpinAll() {
        guard !pinnedSessionIds.isEmpty else { return }
        pinnedSessionIds.removeAll()
    }

    /// Override provider only for the current process. Used by launch
    /// smoke tests so they can exercise Claude/Codex startup without
    /// mutating the user's persisted app mode.
    func setActiveProviderForCurrentLaunch(_ provider: ProviderKind) {
        guard activeProvider != provider else { return }
        activeProvider = provider
        pendingPersist?.cancel()
        pendingPersist = nil
    }

    /// Remove pinned ids that no longer correspond to a live session.
    /// Intended for the one-shot launch-time prune; safe to call with an
    /// empty set (no-op). Takes a `Set` so the caller can build it once from
    /// `store.sessions.map(\.id)` and reuse for other prune passes.
    func prunePins(keepingLiveIds liveIds: Set<String>) {
        let providerToPrune = activeProvider
        let scopedLiveIds = Set(liveIds.map {
            ProviderScopedID.normalize($0, defaultProvider: providerToPrune)
        })
        let intersected = Set(pinnedSessionIds.filter { id in
            guard let scoped = ProviderScopedID(value: id) else {
                return liveIds.contains(id)
                    || scopedLiveIds.contains(ProviderScopedID.normalize(id, defaultProvider: providerToPrune))
            }
            guard scoped.provider == providerToPrune else {
                return true
            }
            return scopedLiveIds.contains(id)
        })
        guard intersected != pinnedSessionIds else { return }
        pinnedSessionIds = intersected
    }

    private func normalizedPinId(_ sessionId: String) -> String {
        ProviderScopedID.normalize(sessionId, defaultProvider: activeProvider)
    }

    // MARK: - Persistence

    /// Cancel any scheduled write and reschedule one `persistDebounce`
    /// seconds out. The work item reads the live properties at fire time,
    /// so whichever values happen to be set when the timer elapses are
    /// what land on disk — even if the user flipped things again between
    /// schedule and fire.
    private func schedulePersist() {
        pendingPersist?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let snapshot = self.currentSnapshot()
            let storage = self.storage
            DispatchQueue.global(qos: .utility).async {
                storage.save(snapshot)
            }
        }
        pendingPersist = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.persistDebounce,
            execute: work
        )
    }

    /// Synchronous flush. Exposed for tests that need to assert "disk
    /// matches in-memory right now" without waiting out the debounce.
    func persistNow() {
        pendingPersist?.cancel()
        pendingPersist = nil
        storage.save(currentSnapshot())
    }

    /// Build an `AppSettingsData` from every observable property the
    /// file format knows about. Single source of truth for
    /// `schedulePersist` and `persistNow` so new fields only need to be
    /// added in one place.
    private func currentSnapshot() -> AppSettingsData {
        AppSettingsData(
            sessionListLayout: sessionListLayout,
            appearanceMode: appearanceMode,
            activeProvider: activeProvider,
            activeSourceId: activeSourceId,
            pinnedSessionIds: Array(pinnedSessionIds).sorted(),
            claudeCodeRootPath: claudeCodeRootPath,
            codexRootPath: codexRootPath,
            providerConfigurations: providerConfigurations,
            showTodayCostInMenuBar: showTodayCostInMenuBar,
            compactCurrencyInMenuBar: compactCurrencyInMenuBar,
            openDashboardOnLaunch: openDashboardOnLaunch,
            startAtLogin: startAtLogin,
            showParseWarningBadge: showParseWarningBadge,
            showParseErrorBadge: showParseErrorBadge,
            statuslinePrefs: statuslinePrefs,
            sessionSources: sessionSources,
            floatingSessions: floatingSessions,
            sessionTitles: sessionTitles
        )
    }

    // MARK: - Statusline prefs API

    /// Mutate the statusline prefs through this helper so the closure
    /// receives an inout reference and the resulting struct gets
    /// assigned in one go (triggers a single Observation event +
    /// debounced persist).
    func updateStatuslinePrefs(_ mutate: (inout StatuslinePrefsData) -> Void) {
        var copy = statuslinePrefs
        mutate(&copy)
        statuslinePrefs = copy
    }
}
