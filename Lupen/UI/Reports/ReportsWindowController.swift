import AppKit
import SwiftUI

/// Hosts `ReportsView` in a titled NSWindow. Created lazily by
/// `AppDelegate` and reused on subsequent openings — same pattern as
/// `DiagnosticsWindowController`.
@MainActor
final class ReportsWindowController: NSWindowController, NSWindowDelegate {

    /// V2 so that a smaller frame saved under the first name (740×520) does not
    /// override the default size.
    static let defaultFrameAutosaveName = "ReportsWindowV2"

    private let store: AppStateStore
    private let sampleStore: RateLimitSampleStore?
    private let model = ReportsModel()

    init(
        store: AppStateStore,
        sampleStore: RateLimitSampleStore? = nil,
        frameAutosaveName: String? = defaultFrameAutosaveName
    ) {
        self.store = store
        self.sampleStore = sampleStore

        // 920×600 keeps Overview's 6 cards in a single row (single-row
        // threshold ~882pt: LazyVGrid `adaptive(minimum: 132)` × 6 +
        // 5×10 spacing + 40 horizontal padding) with the hero chart
        // (280pt) plus header/footer fitting without clipping.
        let size = NSSize(width: 920, height: 600)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Reports"
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self

        let root = ReportsView(
            store: store,
            model: model,
            sampleStore: sampleStore
        ) { [weak self] in
            self?.close()
        }
        let hosting = NSHostingController(rootView: root)
        window.contentViewController = hosting
        if !window.restoreFrame(autosaveName: frameAutosaveName) {
            window.setContentSize(size)
            window.center()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        model.isWindowOpen = true
        window?.bringToFront()
    }

    func windowWillClose(_ notification: Notification) {
        model.isWindowOpen = false
    }
}
