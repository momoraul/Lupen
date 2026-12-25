import AppKit

/// Verify Costs window controller. Opened via Window menu →
/// "Verify Costs…" (⌘⇧V). Same lifecycle as the Diagnostics / Reports
/// windows — `AppDelegate` caches the instance.
@MainActor
final class VerifyCostsWindowController: NSWindowController {

    static let defaultFrameAutosaveName = "VerifyCostsWindow"

    private let store: AppStateStore

    init(store: AppStateStore, frameAutosaveName: String? = defaultFrameAutosaveName) {
        self.store = store
        let size = NSSize(width: 960, height: 560)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = VerifyCostsViewController.windowTitle(
            for: VerificationSourceIdentity(source: store.activeSource)
        )
        window.minSize = NSSize(width: 720, height: 420)
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let vc = VerifyCostsViewController(store: store)
        window.contentViewController = vc
        if !window.restoreFrame(autosaveName: frameAutosaveName) {
            window.setContentSize(size)
            window.center()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported — code-only window")
    }

    func show() {
        window?.title = VerifyCostsViewController.windowTitle(
            for: VerificationSourceIdentity(source: store.activeSource)
        )
        showWindow(nil)
        window?.bringToFront()
    }
}
