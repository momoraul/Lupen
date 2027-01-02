//
//  ReplyTextView.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit
import SwiftUI

/// Reply box: Return sends, Shift-Return adds a line, Escape gives the
/// keyboard back to the app in use.
///
/// AppKit rather than `TextField`: clearing a `TextField` while an input
/// method is still composing leaves the last Korean syllable behind.
struct ReplyTextView: NSViewRepresentable {

    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void

    static let font = NSFont.systemFont(ofSize: 12.5)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = PlaceholderTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = Self.font
        textView.textColor = .labelColor
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: 4)
        textView.textContainer?.lineFragmentPadding = 2
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = .width
        textView.setAccessibilityLabel("Reply")

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? PlaceholderTextView else { return }
        textView.placeholder = placeholder
        guard textView.string != text else { return }
        context.coordinator.isReplacingText = true
        defer { context.coordinator.isReplacingText = false }
        // What is being composed belongs to the text that goes away.
        if textView.hasMarkedText() {
            textView.inputContext?.discardMarkedText()
            textView.unmarkText()
        }
        textView.string = text
        textView.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite,
              let textView = nsView.documentView as? NSTextView,
              let container = textView.textContainer, let layoutManager = textView.layoutManager
        else { return nil }
        layoutManager.ensureLayout(for: container)
        let line = layoutManager.defaultLineHeight(for: Self.font)
        let content = layoutManager.usedRect(for: container).height
        let inset = textView.textContainerInset.height * 2
        return CGSize(width: width, height: ceil(min(max(content, line), line * 5) + inset))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ReplyTextView
        /// Ending a composition reports its text, which is no longer wanted.
        var isReplacingText = false

        init(_ parent: ReplyTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            textView.needsDisplay = true
            guard !isReplacingText else { return }
            parent.text = textView.string
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }
                parent.text = textView.string
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                (textView.window as? FloatingPanel)?.giveBackKeyboard()
                return true
            default:
                return false
            }
        }
    }
}

private final class PlaceholderTextView: NSTextView {

    /// The panel is usually not key yet; without this the first click only
    /// makes it key and typing needs a second one.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// AppKit reports a syllable only once it is finished. The Send button
    /// would leave the last one out.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        didChangeText()
    }

    var placeholder = "" {
        didSet {
            guard oldValue != placeholder else { return }
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let origin = NSPoint(
            x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
            y: textContainerInset.height
        )
        (placeholder as NSString).draw(at: origin, withAttributes: [
            .font: ReplyTextView.font,
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }
}
