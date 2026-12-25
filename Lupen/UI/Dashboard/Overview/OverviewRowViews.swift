//
//  OverviewRowViews.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit

/// Something laid out by hand for a width it is given. Nothing of it reaches
/// Auto Layout, so wrapping text cannot hold on to the width of the window.
@MainActor
protocol WidthFitting: NSView {
    /// Places everything in it and says how tall that is.
    func fit(width: CGFloat) -> CGFloat
}

@MainActor
enum OverviewRowStyle {
    /// Three sizes: the heading, what is read, and what names it.
    static let headingFont: NSFont = .systemFont(ofSize: 20, weight: .semibold)
    static let bodyFont: NSFont = .systemFont(ofSize: 13)
    static let strongFont: NSFont = .systemFont(ofSize: 13, weight: .semibold)
    static let captionFont: NSFont = .systemFont(ofSize: 11.5, weight: .semibold)
    static let detailFont: NSFont = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    static func label(_ text: NSAttributedString, lines: Int = 0) -> NSTextField {
        let label = NSTextField(labelWithAttributedString: text)
        label.maximumNumberOfLines = lines
        label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        label.cell?.wraps = lines != 1
        label.cell?.truncatesLastVisibleLine = true
        return label
    }

    static func text(_ string: String, font: NSFont, color: NSColor, wraps: Bool = true) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        paragraph.lineBreakStrategy = .hangulWordPriority
        paragraph.lineSpacing = wraps ? 3 : 0
        let text = NSMutableAttributedString(attributedString: InlineImageSymbol.promotingImageGlyphs(
            string, font: font, color: color, attachmentColor: InlineImageSymbol.defaultDimTint
        ))
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return text
    }

    static func symbol(_ name: String) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(
                .init(pointSize: 9, weight: .semibold).applying(.init(hierarchicalColor: .tertiaryLabelColor))
            )
        return NSAttributedString(attachment: attachment)
    }
}

extension NSTextField {
    /// Gives a label its place.
    /// - Returns: its height.
    @discardableResult
    fileprivate func place(x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let width = max(20, width)
        let height = ceil(sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
        frame = NSRect(x: x, y: y, width: width, height: height)
        return height
    }

    /// Puts a one-line label on the first line of another.
    fileprivate func place(x: CGFloat, onFirstLineOf other: NSTextField, width: CGFloat) {
        let height = ceil(sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
        let y = other.frame.minY + other.firstBaselineOffsetFromTop - firstBaselineOffsetFromTop
        frame = NSRect(x: x, y: y, width: width, height: height)
    }
}

class OverviewRow: NSView, WidthFitting {
    override var isFlipped: Bool { true }

    /// Left free above it. The first row ignores it.
    var spacingAbove: CGFloat = 0

    func fit(width: CGFloat) -> CGFloat { 0 }
}

// MARK: - Text

/// Texts under one another that can be selected.
final class OverviewTextRow: OverviewRow {
    private let labels: [NSTextField]
    private let leading: CGFloat
    private let spacing: CGFloat

    /// - Parameter firstTextLines: 0 for as many as it takes.
    init(_ texts: [NSAttributedString], firstTextLines: Int = 0, leading: CGFloat = 6, spacing: CGFloat = 5) {
        labels = texts.enumerated().map { OverviewRowStyle.label($1, lines: $0 == 0 ? firstTextLines : 0) }
        self.leading = leading
        self.spacing = spacing
        super.init(frame: .zero)
        for label in labels {
            // Keeps fonts and colors when a click turns the label into an editor.
            label.allowsEditingTextAttributes = true
            label.isSelectable = true
            addSubview(label)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func fit(width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        for label in labels { y += label.place(x: leading, y: y, width: width - leading - 6) + spacing }
        return max(0, y - spacing)
    }
}

// MARK: - Clickable rows

/// Hover, click and VoiceOver press for a row that is a button in all but
/// looks. The keyboard goes through the list.
class OverviewClickableRow: OverviewRow {
    /// - Parameter clicks: 2 for a double click.
    var onClick: ((_ clicks: Int) -> Void)?
    var makeMenu: (() -> NSMenu)?

    /// Where the keyboard is.
    var hasCursor = false { didSet { if oldValue != hasCursor { needsDisplay = true } } }
    var isChosen = false {
        didSet {
            guard oldValue != isChosen else { return }
            needsDisplay = true
            setAccessibilitySelected(isChosen)
        }
    }
    private(set) var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Under the row's own drawing.
    func drawBackground() {
        let opacity: CGFloat = isChosen ? 0.09 : isHovered ? 0.05 : 0
        guard opacity > 0 else { return }
        NSColor.labelColor.withAlphaComponent(opacity).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        drawBackground()
        guard hasCursor else { return }
        NSColor.controlAccentColor.setStroke()
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        outline.lineWidth = 2
        outline.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    // The labels cover most of the row and would swallow the click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?(event.clickCount) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

    override func accessibilityPerformPress() -> Bool {
        onClick?(1)
        return onClick != nil
    }
}

/// What was asked and answered at one time. The last exchange is a tinted
/// block headed by the state of the session.
final class OverviewExchangeRow: OverviewClickableRow {

    struct Header {
        let state: SessionOverview.State
        let name: String
        let detail: String
    }

    static let linesLeading: CGFloat = 46
    private static let timeLeading: CGFloat = 6

    let exchange: SessionOverview.Exchange
    /// Not where it follows a heading or the block.
    var hasSeparator = false

    private let lines: DialogueLinesView
    private let captions: [NSTextField]
    private let tint: NSColor?
    /// Gray glares where a color of the same strength does not.
    private var tintStrength: CGFloat = 1

    /// - Parameter isOpen: all of the answer follows, so all of the ask is shown.
    init(
        exchange: SessionOverview.Exchange, lines: [DialogueLine], isOpen: Bool, stamp: SessionOverviewWording.TimeStamp
    ) {
        self.exchange = exchange
        self.lines = DialogueLinesView(lines, askLimit: isOpen ? 0 : 2)
        captions = [stamp.day, stamp.clock].compactMap(\.self).map {
            OverviewRowStyle.label(OverviewRowStyle.text(
                $0, font: OverviewRowStyle.detailFont, color: .secondaryLabelColor, wraps: false
            ), lines: 1)
        }
        tint = nil
        super.init(frame: .zero)
        finish(describing: lines, after: [stamp.day, stamp.clock].compactMap(\.self).joined(separator: " "))
    }

    /// - Parameter hint: what a click does, where that does not show already.
    init(exchange: SessionOverview.Exchange, lines: [DialogueLine], isOpen: Bool, hint: String?, header: Header) {
        self.exchange = exchange
        self.lines = DialogueLinesView(lines, askLimit: isOpen ? 0 : 5, hint: hint)
        let color = SessionOverviewWording.stateColor(header.state)
        captions = [
            (header.name, OverviewRowStyle.captionFont, color),
            (header.detail, OverviewRowStyle.detailFont, NSColor.secondaryLabelColor),
        ].map { text, font, color in
            OverviewRowStyle.label(OverviewRowStyle.text(text, font: font, color: color, wraps: false), lines: 1)
        }
        tint = color
        tintStrength = header.state == .done ? 0.5 : 1
        super.init(frame: .zero)
        finish(describing: lines, after: "\(header.name) \(header.detail)")
    }

    private func finish(describing lines: [DialogueLine], after caption: String) {
        captions.forEach(addSubview)
        addSubview(self.lines)
        toolTip = lines.map { "\($0.label): \($0.allText)" }.joined(separator: "\n\n")
        setAccessibilityLabel(([caption] + lines.map { "\($0.label): \($0.allText)" }).joined(separator: ", "))
        setAccessibilityHelp("Shows the full answer")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func fit(width: CGFloat) -> CGFloat {
        tint == nil ? fitUnderTime(width: width) : fitBlock(width: width)
    }

    private func fitUnderTime(width: CGFloat) -> CGFloat {
        let height = lines.fit(width: width - Self.linesLeading - 6)
        lines.frame = NSRect(x: Self.linesLeading, y: 9, width: width - Self.linesLeading - 6, height: height)
        var y = lines.frame.minY + lines.firstBaseline - (captions.first?.firstBaselineOffsetFromTop ?? 0)
        for caption in captions {
            y += caption.place(x: Self.timeLeading, y: y, width: Self.linesLeading - Self.timeLeading) + 1
        }
        return max(lines.frame.maxY, y) + 9
    }

    private func fitBlock(width: CGFloat) -> CGFloat {
        let leading: CGFloat = 8
        var x = leading + DialogueLinesView.inset
        for caption in captions {
            let size = caption.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude))
            if let first = captions.first, first !== caption {
                caption.place(x: x, onFirstLineOf: first, width: max(20, width - x - 8))
            } else {
                caption.place(x: x, y: 9, width: ceil(size.width))
            }
            x += ceil(size.width) + 4
        }
        let top = (captions.first?.frame.maxY ?? 0) + 5
        let height = lines.fit(width: width - leading - 8)
        lines.frame = NSRect(x: leading, y: top, width: width - leading - 8, height: height)
        return lines.frame.maxY + 9
    }

    override func drawBackground() {
        guard let tint else {
            super.drawBackground()
            if hasSeparator, !isChosen {
                NSColor.separatorColor.setFill()
                NSRect(x: 6, y: 0, width: bounds.width - 12, height: DetailStyles.hairlineWidth(for: self)).fill()
            }
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).addClip()
        tint.withAlphaComponent((isChosen ? 0.2 : isHovered ? 0.14 : 0.1) * tintStrength).setFill()
        bounds.fill()
        tint.setFill()
        NSRect(x: 0, y: 0, width: 3.5, height: bounds.height).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// `You | what was asked`, one under another. What the user said has a band.
final class DialogueLinesView: OverviewRow {
    static let inset: CGFloat = 8
    private static let labelWidth: CGFloat = 86

    private struct Entry {
        let kind: DialogueLine.Kind
        let label: NSTextField
        let text: NSTextField
    }

    private let entries: [Entry]
    private var bands: [NSRect] = []

    private let hint: NSTextField?
    /// How many entries stand above the hint: it goes with the answer.
    private let hintIndex: Int

    /// - Parameter askLimit: in lines. 0 shows all of it.
    init(_ lines: [DialogueLine], askLimit: Int, hint: String? = nil) {
        self.hint = hint.map {
            OverviewRowStyle.label(OverviewRowStyle.text(
                $0, font: .systemFont(ofSize: 12), color: .linkColor, wraps: false
            ), lines: 1)
        }
        hintIndex = (lines.lastIndex { [.question, .ask, .answer].contains($0.kind) } ?? -1) + 1
        entries = lines.map { line in
            let look = Self.look(of: line, askLimit: askLimit)
            return Entry(
                kind: line.kind,
                label: OverviewRowStyle.label(OverviewRowStyle.text(
                    line.label, font: OverviewRowStyle.captionFont, color: look.labelColor, wraps: false
                ), lines: 1),
                text: OverviewRowStyle.label(
                    OverviewRowStyle.text(line.allText, font: look.font, color: look.color),
                    lines: look.lines + line.items.count
                )
            )
        }
        super.init(frame: .zero)
        for entry in entries {
            addSubview(entry.label)
            addSubview(entry.text)
        }
        self.hint.map(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func look(
        of line: DialogueLine, askLimit: Int
    ) -> (labelColor: NSColor, font: NSFont, color: NSColor, lines: Int) {
        switch line.kind {
        case .question: (.secondaryLabelColor, OverviewRowStyle.bodyFont, .secondaryLabelColor, 2)
        case .ask:
            (
                SessionOverviewWording.askColor,
                // Bold is hard to read at length.
                askLimit == 0 && DialogueLine.isLong(ask: line.text) ? OverviewRowStyle.bodyFont : OverviewRowStyle.strongFont,
                .labelColor, askLimit
            )
        case .answer: (.secondaryLabelColor, OverviewRowStyle.bodyFont, .labelColor, 3)
        case .decision:
            (SessionOverviewWording.stateColor(.waiting), OverviewRowStyle.strongFont, .labelColor, 4)
        case .next: (.secondaryLabelColor, OverviewRowStyle.strongFont, .labelColor, 4)
        case .stopped: (SessionOverviewWording.stateColor(.stopped), OverviewRowStyle.strongFont, .labelColor, 4)
        case .commits: (.secondaryLabelColor, OverviewRowStyle.bodyFont, .secondaryLabelColor, 1)
        }
    }

    /// From the top of the view.
    var firstBaseline: CGFloat {
        entries.first.map { $0.text.frame.minY + $0.text.firstBaselineOffsetFromTop } ?? 0
    }

    override func fit(width: CGFloat) -> CGFloat {
        bands = []
        var y: CGFloat = 0
        let textLeading = Self.inset + Self.labelWidth
        for (index, entry) in entries.enumerated() {
            let padding: CGFloat = entry.kind == .ask ? 4 : 1
            let height = entry.text.place(x: textLeading, y: y + padding, width: width - textLeading - Self.inset)
            entry.label.place(x: Self.inset, onFirstLineOf: entry.text, width: Self.labelWidth)
            let row = NSRect(x: 0, y: y, width: width, height: height + 2 * padding)
            if entry.kind == .ask { bands.append(row) }
            y = row.maxY + 2
            if let hint, index + 1 == hintIndex {
                y += hint.place(x: textLeading, y: y, width: width - textLeading - Self.inset) + 4
            }
        }
        needsDisplay = true
        return max(0, y - 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        SessionOverviewWording.askBandColor.setFill()
        for band in bands { NSBezierPath(roundedRect: band, xRadius: 6, yRadius: 6).fill() }
    }
}

/// `Yesterday | what the work was about | 3 commits ›`
final class OverviewChapterRow: OverviewClickableRow {
    /// Wide enough for "Yesterday".
    static let textLeading: CGFloat = 76

    private let day: NSTextField
    private let subject: NSTextField
    private let trailing: NSTextField

    init(row: ChapterList.Row, isExpanded: Bool) {
        let chapter = row.chapter
        let isNamedBelow = isExpanded && chapter.isNamedByOnlyAsk
        let commits = chapter.commits.isEmpty ? "" : SessionOverviewWording.count(chapter.commits.count, "commit")
        day = OverviewRowStyle.label(OverviewRowStyle.text(
            row.day.map { SessionOverviewWording.dayName($0) } ?? "",
            font: OverviewRowStyle.detailFont, color: .secondaryLabelColor, wraps: false
        ), lines: 1)
        subject = OverviewRowStyle.label(OverviewRowStyle.text(
            isNamedBelow ? SessionOverviewWording.count(1, "prompt") : chapter.subject,
            font: isExpanded && !isNamedBelow ? OverviewRowStyle.strongFont : OverviewRowStyle.bodyFont,
            color: isNamedBelow ? .secondaryLabelColor : .labelColor
        ), lines: isExpanded ? 0 : 2)
        let detail = NSMutableAttributedString(attributedString: OverviewRowStyle.text(
            commits.isEmpty || isNamedBelow ? "" : "\(commits)  ",
            font: OverviewRowStyle.detailFont, color: .secondaryLabelColor, wraps: false
        ))
        detail.append(OverviewRowStyle.symbol(isExpanded ? "chevron.down" : "chevron.right"))
        trailing = OverviewRowStyle.label(detail, lines: 1)
        super.init(frame: .zero)
        for label in [day, subject, trailing] { addSubview(label) }
        toolTip = chapter.subject
        setAccessibilityRole(.disclosureTriangle)
        // Without one, the tooltip is read after the label, which says the same.
        setAccessibilityHelp(isExpanded ? "Hides its prompts" : "Shows its prompts")
        setAccessibilityLabel([
            SessionOverviewWording.dayName(chapter.lastAskedAt), chapter.subject, commits,
        ].filter { !$0.isEmpty }.joined(separator: ", "))
        setAccessibilityExpanded(isExpanded)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func fit(width: CGFloat) -> CGFloat {
        let trailingWidth = ceil(trailing.sizeThatFits(NSSize(width: width, height: 100)).width)
        subject.place(x: Self.textLeading, y: 5, width: width - Self.textLeading - trailingWidth - 18)
        day.place(x: 6, onFirstLineOf: subject, width: Self.textLeading - 8)
        trailing.place(x: width - trailingWidth - 6, onFirstLineOf: subject, width: trailingWidth)
        return subject.frame.maxY + 5
    }
}

/// `12 more`
final class OverviewMoreRow: OverviewClickableRow {
    private let label: NSTextField
    private let leading: CGFloat

    init(count: Int, leading: CGFloat) {
        label = OverviewRowStyle.label(OverviewRowStyle.text(
            "\(count) more", font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wraps: false
        ), lines: 1)
        self.leading = leading
        super.init(frame: .zero)
        addSubview(label)
        setAccessibilityLabel("Show \(count) more")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func fit(width: CGFloat) -> CGFloat {
        5 + label.place(x: leading, y: 5, width: width - leading - 6) + 5
    }
}
