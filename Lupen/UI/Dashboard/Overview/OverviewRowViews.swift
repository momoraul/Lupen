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
    static let captionFont: NSFont = .systemFont(ofSize: 11, weight: .semibold)
    static let detailFont: NSFont = .systemFont(ofSize: 11)
    static let bodyFont: NSFont = .systemFont(ofSize: 13)
    static let leadFont: NSFont = .systemFont(ofSize: 13.5, weight: .semibold)
    static let flowFont: NSFont = .systemFont(ofSize: 12.5)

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
        paragraph.lineSpacing = wraps ? 1.5 : 0
        let text = NSMutableAttributedString(attributedString: InlineImageSymbol.promotingImageGlyphs(
            string, font: font, color: color, attachmentColor: InlineImageSymbol.defaultDimTint
        ))
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return text
    }

    /// `ok ↪ the question it answers`
    static func ask(_ exchange: SessionOverview.Exchange, font: NSFont) -> NSAttributedString {
        let result = NSMutableAttributedString(
            attributedString: text(exchange.ask, font: font, color: .labelColor)
        )
        if let question = exchange.repliesTo {
            result.append(text(" ↪ \(question)", font: font, color: .tertiaryLabelColor))
        }
        return result
    }
}

// MARK: - Summary row

/// `Now | Recap · 14:00` on the left, the text on the right.
final class OverviewSummaryRowView: NSView, OverviewWrappingRow {
    private static let captionWidth: CGFloat = 126
    private static let gap: CGFloat = 12

    private let textLabel: NSTextField

    init(caption: String, captionColor: NSColor = .secondaryLabelColor, detail: String?, text: NSAttributedString) {
        textLabel = OverviewRowStyle.label(text)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        // Keeps fonts and colors when a click turns the label into an editor.
        textLabel.allowsEditingTextAttributes = true
        textLabel.isSelectable = true

        let captionStack = NSStackView(views: [OverviewRowStyle.label(OverviewRowStyle.text(
            caption, font: OverviewRowStyle.captionFont, color: captionColor
        ))])
        captionStack.orientation = .vertical
        captionStack.alignment = .leading
        captionStack.spacing = 1
        captionStack.translatesAutoresizingMaskIntoConstraints = false
        if let detail {
            captionStack.addArrangedSubview(OverviewRowStyle.label(OverviewRowStyle.text(
                detail, font: OverviewRowStyle.detailFont, color: .secondaryLabelColor
            )))
        }
        for label in captionStack.arrangedSubviews.compactMap({ $0 as? NSTextField }) {
            label.preferredMaxLayoutWidth = Self.captionWidth
        }

        addSubview(captionStack)
        addSubview(textLabel)
        NSLayoutConstraint.activate([
            captionStack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            captionStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            captionStack.widthAnchor.constraint(equalToConstant: Self.captionWidth),
            captionStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -5),

            textLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            textLabel.leadingAnchor.constraint(equalTo: captionStack.trailingAnchor, constant: Self.gap),
            textLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            textLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -5),
        ])
        let hugsContent = heightAnchor.constraint(equalToConstant: 0)
        hugsContent.priority = .fittingSizeCompression
        hugsContent.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func fit(width: CGFloat) {
        textLabel.preferredMaxLayoutWidth = max(80, width - Self.captionWidth - Self.gap)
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

/// `▸ 12/23 Wed   headline   11`
final class OverviewDayHeaderView: OverviewClickableRow {

    init(day: SessionOverview.Day, isExpanded: Bool) {
        super.init(frame: .zero)

        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false

        let chevron = NSImageView()
        chevron.image = NSImage(
            systemSymbolName: isExpanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        chevron.contentTintColor = .secondaryLabelColor
        chevron.translatesAutoresizingMaskIntoConstraints = false

        let dateText = SessionOverviewWording.day.string(from: day.date)
        let date = OverviewRowStyle.label(OverviewRowStyle.text(
            dateText, font: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold), color: .labelColor, wraps: false
        ), lines: 1)
        date.setContentCompressionResistancePriority(.required, for: .horizontal)
        date.setContentHuggingPriority(.required, for: .horizontal)

        let headline = OverviewRowStyle.label(OverviewRowStyle.text(
            day.headline, font: OverviewRowStyle.bodyFont, color: .secondaryLabelColor, wraps: false
        ), lines: 1)
        headline.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let count = OverviewRowStyle.label(OverviewRowStyle.text(
            "\(day.exchanges.count)", font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            color: .secondaryLabelColor, wraps: false
        ), lines: 1)
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        count.setContentHuggingPriority(.required, for: .horizontal)

        for view in [line, chevron, date, headline, count] { addSubview(view) }
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),

            chevron.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            chevron.centerYAnchor.constraint(equalTo: date.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 12),

            date.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            date.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            date.leadingAnchor.constraint(equalTo: chevron.trailingAnchor, constant: 6),
            date.widthAnchor.constraint(greaterThanOrEqualToConstant: 62),

            headline.leadingAnchor.constraint(equalTo: date.trailingAnchor, constant: 8),
            headline.firstBaselineAnchor.constraint(equalTo: date.firstBaselineAnchor),
            headline.trailingAnchor.constraint(lessThanOrEqualTo: count.leadingAnchor, constant: -8),

            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            count.firstBaselineAnchor.constraint(equalTo: date.firstBaselineAnchor),
        ])

        setAccessibilityRole(.disclosureTriangle)
        setAccessibilityLabel("\(dateText), \(day.exchanges.count) prompts, \(day.headline)")
        setAccessibilityExpanded(isExpanded)
        toolTip = day.headline
    }
}

/// `23:17 | what was asked | what came of it`
final class OverviewExchangeRowView: OverviewClickableRow, OverviewWrappingRow {
    private static let leading: CGFloat = 22
    private static let timeWidth: CGFloat = 38
    private static let gap: CGFloat = 10
    private static let trailing: CGFloat = 4
    private static let outcomeShare: CGFloat = 1.15

    private let askLabel: NSTextField
    private let outcomeLabel: NSTextField

    /// - Parameter pending: state of an exchange that has no outcome yet.
    init(exchange: SessionOverview.Exchange, pending: (text: String, color: NSColor)?) {
        let outcome = pending?.text ?? exchange.outcome ?? "No answer"
        askLabel = OverviewRowStyle.label(
            OverviewRowStyle.ask(exchange, font: OverviewRowStyle.flowFont), lines: 2
        )
        outcomeLabel = OverviewRowStyle.label(OverviewRowStyle.text(
            outcome,
            font: OverviewRowStyle.flowFont,
            color: pending?.color ?? .secondaryLabelColor
        ), lines: 2)
        super.init(frame: .zero)

        let time = SessionOverviewWording.clock.string(from: exchange.askedAt)
        let timeLabel = OverviewRowStyle.label(OverviewRowStyle.text(
            time, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
            color: .secondaryLabelColor, wraps: false
        ), lines: 1)

        for view in [timeLabel, askLabel, outcomeLabel] { addSubview(view) }
        let columnRatio = outcomeLabel.widthAnchor.constraint(
            equalTo: askLabel.widthAnchor, multiplier: Self.outcomeShare
        )
        NSLayoutConstraint.activate([
            timeLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            timeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leading),
            timeLabel.widthAnchor.constraint(equalToConstant: Self.timeWidth),

            askLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            askLabel.leadingAnchor.constraint(equalTo: timeLabel.trailingAnchor, constant: Self.gap),
            askLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -5),

            outcomeLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            outcomeLabel.leadingAnchor.constraint(equalTo: askLabel.trailingAnchor, constant: Self.gap),
            outcomeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.trailing),
            outcomeLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -5),
            columnRatio,
        ])
        let hugsContent = heightAnchor.constraint(equalToConstant: 0)
        hugsContent.priority = .fittingSizeCompression
        hugsContent.isActive = true

        setAccessibilityLabel("\(time), \(exchange.ask), \(outcome)")
        setAccessibilityHelp("Shows this turn in Turns")
        toolTip = "\(exchange.ask)\n→ \(outcome)"
    }

    func fit(width: CGFloat) {
        let columns = max(120, width - Self.leading - Self.timeWidth - Self.trailing - 2 * Self.gap)
        let askWidth = (columns / (1 + Self.outcomeShare)).rounded(.down)
        askLabel.preferredMaxLayoutWidth = askWidth
        outcomeLabel.preferredMaxLayoutWidth = (columns - askWidth).rounded(.down)
    }
}
