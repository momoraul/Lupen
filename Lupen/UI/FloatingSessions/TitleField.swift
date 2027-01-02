//
//  TitleField.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit
import SwiftUI

/// Edits a title in its row. Return, Tab, a click elsewhere or a switch to
/// another app saves; Escape cancels.
struct TitleField: NSViewRepresentable {

    let initialText: String
    /// nil when cancelled. Called once.
    let onFinish: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeNSView(context: Context) -> NSTextField {
        let field = SelfFocusingField(string: initialText)
        field.onClickElsewhere = { [weak field, coordinator = context.coordinator] in
            guard let field else { return }
            coordinator.finish(field, text: field.currentEditor()?.string ?? field.stringValue)
        }
        field.delegate = context.coordinator
        field.font = .systemFont(ofSize: 12.5, weight: .medium)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Title")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {}

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        (field as? SelfFocusingField)?.stopWatching()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        private var onFinish: ((String?) -> Void)?

        init(onFinish: @escaping (String?) -> Void) {
            self.onFinish = onFinish
        }

        func finish(_ field: NSTextField, text: String?) {
            guard let onFinish else { return }
            self.onFinish = nil
            onFinish(text)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let field = control as? NSTextField else { return false }
            let text: String?
            switch selector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): text = textView.string
            case #selector(NSResponder.cancelOperation(_:)): text = nil
            default: return false
            }
            let panel = field.window as? FloatingPanel
            finish(field, text: text)
            panel?.giveBackKeyboard()
            return true
        }
    }
}

private final class SelfFocusingField: NSTextField {

    var onClickElsewhere: (() -> Void)?

    private var clickMonitor: Any?
    private var resignObserver: (any NSObjectProtocol)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopWatching()
        guard let window else { return }
        // Not before the menu that asked for this has closed.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window else { return }
            window.makeKey()
            window.makeFirstResponder(self)
            self.startWatching(window)
        }
    }

    /// SwiftUI buttons take no focus, so clicking one does not end editing.
    private func startWatching(_ window: NSWindow) {
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            let isInside = event.window === self.window
                && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
            if !isInside { self.onClickElsewhere?() }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onClickElsewhere?() }
        }
    }

    func stopWatching() {
        clickMonitor.map(NSEvent.removeMonitor)
        clickMonitor = nil
        resignObserver.map(NotificationCenter.default.removeObserver)
        resignObserver = nil
    }
}
