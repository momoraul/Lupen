import AppKit
import Observation

@MainActor
final class DashboardWindowController: NSWindowController, NSWindowDelegate {

    private let store: AppStateStore
    private let settings: AppSettings
    private let autoSelectFirstSessionOnShow: Bool
    private let autoSelectAction: (DashboardSplitViewController) -> Void
    /// Opens the Logs window. Owned by AppDelegate so the main-menu
    /// `Window ▸ Logs…` item and the Dashboard toolbar button route
    /// through the same controller instead of constructing two
    /// separate windows.
    private let openLogsAction: () -> Void
    /// Passed through to the split controller, which reads the persisted
    /// pane arrangement from it. Injectable so a test run neither reads nor
    /// writes the developer's real window state.
    private let defaults: UserDefaults
    /// Frame autosave bypasses `defaults`; nil turns it off.
    private let frameAutosaveName: String?
    private let detailWindowFrameAutosaveName: String?
    /// nil hides the sidebar's Open now group.
    private let openSessionBoard: OpenSessionBoard?
    private let expandedGroupsStorage: ExpandedGroupsStorage
    private var isSetUp = false

    init(
        store: AppStateStore,
        settings: AppSettings,
        openSessionBoard: OpenSessionBoard? = nil,
        expandedGroupsStorage: ExpandedGroupsStorage = ExpandedGroupsStorage(),
        autoSelectFirstSessionOnShow: Bool = true,
        defaults: UserDefaults = .standard,
        frameAutosaveName: String? = DashboardWindow.defaultFrameAutosaveName,
        detailWindowFrameAutosaveName: String? = DetailPaneWindowController.defaultFrameAutosaveName,
        openLogsAction: @escaping () -> Void,
        autoSelectAction: @escaping (DashboardSplitViewController) -> Void = { splitVC in
            splitVC.selectFirstSessionIfNeeded()
        }
    ) {
        self.store = store
        self.settings = settings
        self.openSessionBoard = openSessionBoard
        self.expandedGroupsStorage = expandedGroupsStorage
        self.autoSelectFirstSessionOnShow = autoSelectFirstSessionOnShow
        self.defaults = defaults
        self.frameAutosaveName = frameAutosaveName
        self.detailWindowFrameAutosaveName = detailWindowFrameAutosaveName
        self.openLogsAction = openLogsAction
        self.autoSelectAction = autoSelectAction
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showDashboard() {
        if !isSetUp {
            let splitVC = DashboardSplitViewController(
                store: store,
                settings: settings,
                openSessionBoard: openSessionBoard,
                expandedGroupsStorage: expandedGroupsStorage,
                automaticSessionSelectionEnabled: autoSelectFirstSessionOnShow,
                defaults: defaults,
                detailWindowFrameAutosaveName: detailWindowFrameAutosaveName
            )
            let window = DashboardWindow()
            window.contentViewController = splitVC
            let isRestored = frameAutosaveName.map { window.restoreFrame(autosaveName: $0) } ?? false
            if !isRestored { window.center() }
            window.delegate = self
            window.onOpenLogs = { [openLogsAction] in
                openLogsAction()
            }
            let modeAccessory = DashboardPaneModeAccessory(mode: splitVC.paneMode) { [weak splitVC] mode in
                splitVC?.setPaneMode(mode)
            }
            splitVC.onPaneModeChanged = { [weak modeAccessory] mode in
                modeAccessory?.mode = mode
            }
            window.addTitlebarAccessoryViewController(modeAccessory)
            self.window = window
            updateWindowTitle()
            startObservingModeTitle()
            isSetUp = true
        }

        // Surface reliably from the status-item click context. The click
        // leaves the app inactive, so `bringToFront()`'s `orderFrontRegardless`
        // is what actually pulls the window forward instead of leaving it
        // hidden behind the frontmost app. See `NSWindow.bringToFront`.
        showWindow(nil)
        window?.bringToFront()

        // Defer auto-selection to the next runloop tick. Running it inline
        // mutates the outline during the window's first layout pass (right
        // after makeKeyAndOrderFront) and trips `_NSDetectedLayoutRecursion`;
        // deferring lets the first layout settle, then claims selection/focus.
        if autoSelectFirstSessionOnShow {
            DispatchQueue.main.async { [weak self] in
                guard let splitVC = self?.window?.contentViewController
                    as? DashboardSplitViewController else { return }
                self?.autoSelectAction(splitVC)
            }
        }

        // Put the detail pane back in its own window if that is where the
        // user left it. Deferred for the same reason as auto-selection —
        // moving views during the window's first layout pass trips
        // `_NSDetectedLayoutRecursion`. Restoring here rather than at
        // launch matters too: Lupen usually launches straight to the menu
        // bar, and a detail window with no dashboard behind it would be
        // baffling.
        DispatchQueue.main.async { [weak self] in
            guard let splitVC = self?.window?.contentViewController
                as? DashboardSplitViewController else { return }
            splitVC.detachCoordinator.restoreIfNeeded()
        }
    }

    /// Bring the dashboard forward on one session's overview. A session the
    /// index does not have yet is selected once it arrives, unless the user
    /// picks another one first.
    ///
    /// - Parameters:
    ///   - sessionId: provider-scoped id (`claudeCode:<uuid>`).
    ///   - sourceId: the source that has it, when the caller knows.
    func showOverview(sessionId: String, sourceId: String? = nil) {
        showDashboard()
        (window?.contentViewController as? DashboardSplitViewController)?
            .showOverview(sessionId: sessionId, sourceId: sourceId)
    }

    func windowWillClose(_ notification: Notification) {
        // App stays .regular — Dock icon persists for easy re-access
    }

    private func startObservingModeTitle() {
        withObservationTracking {
            _ = settings.activeProvider
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.updateWindowTitle()
                self?.startObservingModeTitle()
            }
        }
    }

    private func updateWindowTitle() {
        window?.title = "Lupen - \(settings.activeProvider.descriptor.displayName)"
    }
}
