import AppKit
import SwiftUI

/// Hosts `DiagnosticsView` inside a regular titled NSWindow. Created lazily
/// by `AppDelegate` the first time the user opens Diagnostics, then reused
/// (brought forward) for subsequent openings so the user sees the same
/// scroll/selection state.
@MainActor
final class DiagnosticsWindowController: NSWindowController, NSWindowDelegate {

    static let defaultFrameAutosaveName = "ParseDiagnosticsWindow"

    private let diagnostics: ParseDiagnostics

    init(diagnostics: ParseDiagnostics, frameAutosaveName: String? = defaultFrameAutosaveName) {
        self.diagnostics = diagnostics

        let size = NSSize(width: 620, height: 460)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Parse Diagnostics"
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self

        let root = DiagnosticsView(diagnostics: diagnostics) { [weak self] in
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
        window?.bringToFront()
    }
}
