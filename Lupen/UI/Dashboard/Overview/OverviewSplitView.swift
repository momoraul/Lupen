//
//  OverviewSplitView.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import AppKit

/// A scroll view that hands its width down to what it shows.
final class OverviewScrollView: NSScrollView {
    private var fittedWidth: CGFloat = 0

    func setUp(document: WidthFitting) {
        documentView = document
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        borderType = .noBorder
    }

    override func tile() {
        super.tile()
        if abs(contentSize.width - fittedWidth) > 0.5 { refit() }
    }

    /// For when the content has changed.
    func refit() {
        guard let document = documentView as? WidthFitting, contentSize.width > 0 else { return }
        fittedWidth = contentSize.width
        document.setFrameSize(NSSize(width: fittedWidth, height: document.fit(width: fittedWidth)))
    }
}

/// The exchanges on the left and the answer on the right or, in a narrow
/// window, the exchanges alone.
///
/// Its parts get frames, not constraints, so neither can keep the window from
/// taking any width.
final class OverviewSplitView: NSView {

    /// Below this, two columns of text are both too narrow to read.
    static let widthForTwoColumns: CGFloat = 860
    private static let listWidths: ClosedRange<CGFloat> = 380...640
    private static let standardShare: CGFloat = 0.46
    private static let shareKey = "Lupen.OverviewListShare"

    private(set) var hasTwoColumns = false
    var onColumnsChanged: (() -> Void)?

    private let list: NSView
    private let reader: NSView
    private let divider = OverviewDivider()
    private let defaults: UserDefaults
    private var share: CGFloat

    init(list: NSView, reader: NSView, defaults: UserDefaults) {
        self.list = list
        self.reader = reader
        self.defaults = defaults
        share = (defaults.object(forKey: Self.shareKey) as? Double).map { CGFloat($0) } ?? Self.standardShare
        super.init(frame: .zero)
        for view in [list, reader, divider] { addSubview(view) }
        divider.onDrag = { [weak self] in self?.moveDivider(to: $0) }
        divider.onReset = { [weak self] in self?.resetDivider() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var listWidth: CGFloat {
        min(max((bounds.width * share).rounded(), Self.listWidths.lowerBound), Self.listWidths.upperBound)
    }

    override func layout() {
        super.layout()
        let hadTwoColumns = hasTwoColumns
        hasTwoColumns = bounds.width >= Self.widthForTwoColumns
        let width = hasTwoColumns ? listWidth : bounds.width
        reader.isHidden = !hasTwoColumns
        divider.isHidden = !hasTwoColumns
        list.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        if hasTwoColumns {
            reader.frame = NSRect(x: width, y: 0, width: bounds.width - width, height: bounds.height)
            divider.frame = NSRect(x: width - 2, y: 0, width: OverviewDivider.thickness, height: bounds.height)
            divider.setAccessibilityValue(Int(width))
        }
        if hasTwoColumns != hadTwoColumns { onColumnsChanged?() }
    }

    // MARK: - Divider

    /// - Parameter x: in this view.
    private func moveDivider(to x: CGFloat) {
        guard bounds.width > 0 else { return }
        share = min(max(x, Self.listWidths.lowerBound), Self.listWidths.upperBound) / bounds.width
        defaults.set(Double(share), forKey: Self.shareKey)
        needsLayout = true
    }

    private func resetDivider() {
        share = Self.standardShare
        defaults.removeObject(forKey: Self.shareKey)
        needsLayout = true
    }

    #if DEBUG
    func moveDividerForTesting(to x: CGFloat) { moveDivider(to: x) }
    #endif
}

/// A thin line with room around it to take hold of.
private final class OverviewDivider: NSView {
    static let thickness: CGFloat = 7

    var onDrag: ((CGFloat) -> Void)?
    var onReset: (() -> Void)?

    init() {
        super.init(frame: .zero)
        toolTip = "Drag to resize. Double-click for the standard width."
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Answer divider")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 2, y: 0, width: 1, height: bounds.height).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let superview else { return }
        onDrag?(superview.convert(event.locationInWindow, from: nil).x)
    }

    override func accessibilityPerformIncrement() -> Bool { step(20) }
    override func accessibilityPerformDecrement() -> Bool { step(-20) }

    private func step(_ distance: CGFloat) -> Bool {
        onDrag?(frame.minX + 2 + distance)
        return true
    }
}
