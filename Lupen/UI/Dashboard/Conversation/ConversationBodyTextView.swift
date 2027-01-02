//
//  ConversationBodyTextView.swift
//  Lupen
//
//  Created by jaden on 2026/06/21.
//

import AppKit

/// Card body — a selectable `NSTextView` (multi-line drag selection and copy
/// feel natural, and selecting doesn't shift the layout. NSTextField was a poor
/// fit: its field editor can't do multi-line selection and the layout changes
/// on selection).
///
/// The past problem where NSTextView pushed its horizontal width and blocked
/// panel resizing is fixed at the root by pinning the container to the viewport
/// one-way (ConversationDetailView). As an extra guard, this view drops its
/// intrinsic horizontal size (width = noIntrinsicMetric) and lowers horizontal
/// hugging/compression so it never pushes the container width upward.
@MainActor
final class ConversationBodyTextView: NSTextView, NSTextViewDelegate {

    var onRevealFile: ((URL) -> Void)?

    /// Optional reading-width cap. When set, glyphs wrap at
    /// `min(bounds.width, maxReadingWidth)` while the *view* still fills the
    /// container width. Crucial: the cap lives in the text container, NOT in an
    /// Auto Layout width constraint — a `<=` width constraint on this view would
    /// propagate up the equality chain and lock the whole pane's max width. The
    /// container must never be width-constrained by its children.
    var maxReadingWidth: CGFloat? {
        didSet { invalidateIntrinsicContentSize() }
    }

    static func make() -> ConversationBodyTextView {
        let container = NSTextContainer(
            size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        // widthTracksTextView is OFF: leaving the container width to the text
        // system's relayout timing falls into a trap where a new card measures
        // its intrinsic height at width 0 (before it receives its frame width),
        // blowing up the line wrapping (reproduces on repeated reselection).
        // Instead, sync the container width to the current bounds width at
        // measure time (see syncContainerWidth).
        container.widthTracksTextView = false
        // lineFragmentPadding 0: drop horizontal padding so body width == container width.
        container.lineFragmentPadding = 0
        let layoutManager = CodeChipLayoutManager()
        layoutManager.addTextContainer(container)
        let storage = NSTextStorage()
        storage.addLayoutManager(layoutManager)

        let view = ConversationBodyTextView(frame: .zero, textContainer: container)
        view.configure()
        return view
    }

    private func configure() {
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        textContainerInset = .zero
        autoresizingMask = [.width]
        isAutomaticLinkDetectionEnabled = false
        linkTextAttributes = [
            .foregroundColor: NSColor.systemBlue,
            .cursor: NSCursor.pointingHand,
        ]
        translatesAutoresizingMaskIntoConstraints = false
        delegate = self
        // Lower horizontal priority so it never pushes the container width
        // upward (guarantees one-way width propagation).
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func setBody(_ attributed: NSAttributedString) {
        textStorage?.setAttributedString(attributed)
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        guard let layoutManager, let textContainer else {
            return super.intrinsicContentSize
        }
        // Measure height only after matching the container width to the current
        // bounds width. If the width is still 0 (before layout), defer and
        // return 0 — this blocks the width-0 height blow-up. Once the width is
        // set, setFrameSize calls invalidate so it re-measures on the next pass.
        guard syncContainerWidth() else {
            return NSSize(width: NSView.noIntrinsicMetric, height: 0)
        }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        // No intrinsic width (follows the container width); height only.
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(used.height))
    }

    /// Sync the text container width to the current bounds width. Returns true
    /// if the width is valid (>0). With widthTracksTextView off, matching it
    /// explicitly at measure time makes height measurement always happen at the
    /// correct width, independent of the text system's relayout timing.
    @discardableResult
    private func syncContainerWidth() -> Bool {
        guard let textContainer else { return false }
        let width = bounds.width
        guard width > 0 else { return false }
        // Wrap at the reading-width cap when set, but keep the view following the
        // real bounds width — so the container is never width-constrained by us.
        let target = min(width, maxReadingWidth ?? width)
        if textContainer.containerSize.width != target {
            textContainer.containerSize = NSSize(
                width: target, height: CGFloat.greatestFiniteMagnitude
            )
        }
        return true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        // A width change re-wraps the text, so match the container width and recompute height.
        if widthChanged {
            syncContainerWidth()
            invalidateIntrinsicContentSize()
        }
    }

    /// A floating panel is used from behind other apps, so a link has to open
    /// with the first click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        (window as? NSPanel)?.becomesKeyOnlyIfNeeded == true || super.acceptsFirstMouse(for: event)
    }

    func textView(_ view: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url: URL?
        if let fileURL = link as? URL {
            url = fileURL
        } else if let string = link as? String {
            url = URL(fileURLWithPath: string)
        } else {
            url = nil
        }
        guard let resolved = url else { return false }
        onRevealFile?(resolved)
        return true
    }
}

/// Draws the background of inline code no larger than the letters. A line is
/// half as high again, and where the code wraps it goes on to the edge.
private final class CodeChipLayoutManager: NSLayoutManager {
    // AppKit passes the origin to drawBackground, but omits it from the
    // nested fill callback. Restore the previous value for reentrant drawing.
    private var drawingOrigin = NSPoint.zero

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        let previous = drawingOrigin
        drawingOrigin = origin
        defer { drawingOrigin = previous }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor
    ) {
        // A selection comes through here too, in a color of its own.
        let attributes = charRange.location < textStorage?.length ?? 0
            ? textStorage?.attributes(at: charRange.location, effectiveRange: nil) : nil
        guard attributes?[.backgroundColor] as? NSColor == color, let font = attributes?[.font] as? NSFont
        else {
            return super.fillBackgroundRectArray(
                rectArray, count: rectCount, forCharacterRange: charRange, color: color
            )
        }
        color.setFill()
        let height = ceil(font.ascender - font.descender) + 1
        let origin = drawingOrigin
        let glyphs = glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        enumerateLineFragments(forGlyphRange: glyphs) { _, _, container, line, _ in
            let letters = self.boundingRect(forGlyphRange: NSIntersectionRange(glyphs, line), in: container)
                .offsetBy(dx: origin.x, dy: origin.y)
            let chip = NSRect(
                x: letters.minX - 1, y: max(letters.minY, letters.maxY - height), width: letters.width + 2,
                height: min(height, letters.height)
            )
            NSBezierPath(roundedRect: chip, xRadius: 3, yRadius: 3).fill()
        }
    }
}
