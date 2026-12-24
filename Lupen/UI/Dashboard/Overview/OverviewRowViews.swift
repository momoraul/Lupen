//
//  OverviewRowViews.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit

/// A row whose labels wrap. The owner knows the content width, so it hands it
/// down instead of letting every label discover its own over several passes.
@MainActor
protocol OverviewWrappingRow: NSView {
    func fit(width: CGFloat)
}

@MainActor
enum OverviewRowStyle {
    /// Three sizes: the heading, what is read, and what names it.
    static let headingFont: NSFont = .systemFont(ofSize: 20, weight: .semibold)
    static let bodyFont: NSFont = .systemFont(ofSize: 13.5)
    static let strongFont: NSFont = .systemFont(ofSize: 13.5, weight: .medium)
    static let captionFont: NSFont = .systemFont(ofSize: 11, weight: .semibold)
    static let detailFont: NSFont = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    static func label(_ text: NSAttributedString, lines: Int = 0) -> NSTextField {
        let label = NSTextField(labelWithAttributedString: text)
        label.maximumNumberOfLines = lines
        label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        label.cell?.wraps = lines != 1
        label.cell?.truncatesLastVisibleLine = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    static func text(_ string: String, font: NSFont, color: NSColor, wraps: Bool = true) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        paragraph.lineBreakStrategy = .hangulWordPriority
        paragraph.lineSpacing = wraps ? 2 : 0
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

    /// `ok ↪ “the question it answers”`
    @MainActor static func ask(_ exchange: SessionOverview.Exchange, font: NSFont) -> NSAttributedString {
        let result = NSMutableAttributedString(
            attributedString: text(exchange.ask, font: font, color: .labelColor)
        )
        if let question = SessionOverviewWording.repliesTo(exchange) {
            result.append(text(" \(question)", font: font, color: .secondaryLabelColor))
        }
        return result
    }
}

// MARK: - Text

/// Texts under one another, in a tinted block when they are the thing to look
/// at first.
final class OverviewTextRow: NSView, OverviewWrappingRow {
    private static let blockPadding = NSEdgeInsets(top: 8, left: 14, bottom: 9, right: 12)

    private let labels: [NSTextField]
    private let insets: NSEdgeInsets
    private let blockColor: NSColor?

    /// - Parameters:
    ///   - firstTextLines: 0 for as many as it takes.
    ///   - insets: outside the block.
    init(
        _ texts: [NSAttributedString], firstTextLines: Int = 0, insets: NSEdgeInsets, spacing: CGFloat = 4,
        blockColor: NSColor? = nil
    ) {
        labels = texts.enumerated().map { OverviewRowStyle.label($1, lines: $0 == 0 ? firstTextLines : 0) }
        self.insets = insets
        self.blockColor = blockColor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for label in labels {
            // Keeps fonts and colors when a click turns the label into an editor.
            label.allowsEditingTextAttributes = true
            label.isSelectable = true
        }

        let stack = NSStackView(views: labels)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let padding = padding
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: padding.top),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding.left),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -padding.right),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding.bottom),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var padding: NSEdgeInsets {
        guard blockColor != nil else { return insets }
        let block = Self.blockPadding
        return NSEdgeInsets(
            top: insets.top + block.top, left: insets.left + block.left,
            bottom: insets.bottom + block.bottom, right: insets.right + block.right
        )
    }

    func fit(width: CGFloat) {
        for label in labels { label.preferredMaxLayoutWidth = max(80, width - padding.left - padding.right) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let blockColor else { return }
        let block = NSRect(
            x: insets.left, y: insets.bottom,
            width: bounds.width - insets.left - insets.right,
            height: bounds.height - insets.top - insets.bottom
        )
        NSBezierPath(roundedRect: block, xRadius: 7, yRadius: 7).addClip()
        blockColor.withAlphaComponent(0.1).setFill()
        block.fill()
        blockColor.setFill()
        NSRect(x: block.minX, y: block.minY, width: 3.5, height: block.height).fill()
    }
}

// MARK: - Clickable rows

/// Hover, click, Space/Return and VoiceOver press for a row that is a button
/// in all but looks.
class OverviewClickableRow: NSView {
    var onClick: (() -> Void)?

    private var isHovered = false {
        didSet { if oldValue != isHovered { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered else { return }
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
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
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled && !isHiddenOrHasHiddenAncestor }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " || event.charactersIgnoringModifiers == "\r" {
            onClick?()
        } else {
            super.keyDown(with: event)
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }
}

/// A time or a day on the left, what it is about, and a detail on the right.
class OverviewEntryRow: OverviewClickableRow, OverviewWrappingRow {
    /// Wide enough for "Yesterday", and the same for every row so that all
    /// texts start at one edge.
    static let textLeading: CGFloat = 84
    private static let inset: CGFloat = 6
    private static let gap: CGFloat = 12

    private let labels: [NSTextField]
    private let trailing: NSView?

    init(leading: String, texts: [(NSAttributedString, lines: Int)], trailing: NSView? = nil) {
        labels = texts.map { OverviewRowStyle.label($0.0, lines: $0.lines) }
        self.trailing = trailing
        super.init(frame: .zero)

        let leadingLabel = OverviewRowStyle.label(OverviewRowStyle.text(
            leading, font: OverviewRowStyle.detailFont, color: .secondaryLabelColor, wraps: false
        ), lines: 1)
        let stack = NSStackView(views: labels)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(leadingLabel)
        addSubview(stack)
        var constraints = [
            leadingLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            leadingLabel.widthAnchor.constraint(equalToConstant: Self.textLeading - 2 * Self.inset),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.textLeading),
            stack.trailingAnchor.constraint(
                lessThanOrEqualTo: trailing?.leadingAnchor ?? trailingAnchor,
                constant: trailing == nil ? -Self.inset : -Self.gap
            ),
        ]
        if let first = labels.first {
            constraints.append(leadingLabel.firstBaselineAnchor.constraint(equalTo: first.firstBaselineAnchor))
        }
        if let trailing, let first = labels.first {
            trailing.translatesAutoresizingMaskIntoConstraints = false
            addSubview(trailing)
            constraints += [
                trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
                trailing.firstBaselineAnchor.constraint(equalTo: first.firstBaselineAnchor),
            ]
        }
        NSLayoutConstraint.activate(constraints)
    }

    func fit(width: CGFloat) {
        let trailingWidth = trailing.map { $0.fittingSize.width + Self.gap } ?? 0
        for label in labels {
            label.preferredMaxLayoutWidth = max(80, width - Self.textLeading - trailingWidth - Self.inset)
        }
    }
}

/// `Yesterday | what the work was about | 3 commits ›`
final class OverviewChapterRowView: OverviewEntryRow {

    init(row: ChapterList.Row, isExpanded: Bool) {
        let subject = row.chapter.subject
        let commits = row.chapter.commits.isEmpty
            ? "" : SessionOverviewWording.count(row.chapter.commits.count, "commit")
        let trailing = NSMutableAttributedString(attributedString: OverviewRowStyle.text(
            commits.isEmpty ? "" : "\(commits)  ",
            font: OverviewRowStyle.detailFont, color: .secondaryLabelColor, wraps: false
        ))
        trailing.append(OverviewRowStyle.symbol(isExpanded ? "chevron.down" : "chevron.right"))
        let trailingLabel = OverviewRowStyle.label(trailing, lines: 1)
        trailingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        trailingLabel.setContentHuggingPriority(.required, for: .horizontal)
        super.init(
            leading: row.day.map { SessionOverviewWording.dayName($0) } ?? "",
            texts: [(OverviewRowStyle.text(
                subject,
                font: isExpanded ? .systemFont(ofSize: 13.5, weight: .semibold) : OverviewRowStyle.bodyFont,
                color: .labelColor
            ), isExpanded ? 0 : 2)],
            trailing: trailingLabel
        )
        setAccessibilityRole(.disclosureTriangle)
        let day = SessionOverviewWording.dayName(row.chapter.lastAskedAt)
        setAccessibilityLabel([day, subject, commits].filter { !$0.isEmpty }.joined(separator: ", "))
        setAccessibilityExpanded(isExpanded)
    }
}

/// `23:17 | what was asked, and below it what was answered and committed`
final class OverviewExchangeRowView: OverviewEntryRow {
    private static let commitLimit = 10

    /// - Parameters:
    ///   - pending: state of an exchange that has no outcome yet.
    ///   - isQuoted: the ask is already on screen in full.
    init(
        exchange: SessionOverview.Exchange, time: String, pending: (text: String, color: NSColor)?, isQuoted: Bool
    ) {
        let outcome = pending?.text ?? exchange.outcome ?? "No answer"
        var texts = [
            (OverviewRowStyle.ask(exchange, font: .systemFont(ofSize: 13)), lines: isQuoted ? 1 : 2),
            (OverviewRowStyle.text(
                pending == nil ? "→ \(outcome)" : outcome,
                font: .systemFont(ofSize: 13), color: pending?.color ?? .secondaryLabelColor
            ), lines: 2),
        ]
        let commits = exchange.commits.reversed()
        if !commits.isEmpty {
            let count = SessionOverviewWording.count(commits.count, "commit")
            texts.append((OverviewRowStyle.text(
                count, font: OverviewRowStyle.captionFont, color: .secondaryLabelColor
            ), lines: 1))
            texts += commits.prefix(Self.commitLimit).map {
                (OverviewRowStyle.text("• \($0.title)", font: .systemFont(ofSize: 13), color: .labelColor), lines: 1)
            }
        }
        super.init(leading: time, texts: texts)
        let titles = commits.map(\.title)
        setAccessibilityLabel(([time, exchange.ask, outcome] + titles).joined(separator: ", "))
        setAccessibilityHelp("Shows this turn in Turns")
        toolTip = (["\(exchange.ask)\n→ \(outcome)"] + titles.map { "• \($0)" }).joined(separator: "\n")
    }
}

/// `12 more`
final class OverviewMoreRowView: OverviewEntryRow {

    init(count: Int) {
        super.init(leading: "", texts: [(OverviewRowStyle.text(
            "\(count) more", font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wraps: false
        ), 1)])
        setAccessibilityLabel("Show \(count) more")
    }
}
