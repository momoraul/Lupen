//
//  MarkdownTableView.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import AppKit

/// A Markdown table whose long cells wrap, so all of it can be read at any
/// width.
///
/// Laid out by hand: like `ConversationBodyTextView`, it follows the width it
/// is given and only asks for a height, so it can never widen what it is in.
@MainActor
final class MarkdownTableView: NSView {

    private static let cellPadding = NSSize(width: 10, height: 6)
    private static let font: NSFont = .systemFont(ofSize: 12)
    private static let headerFont: NSFont = .systemFont(ofSize: 12, weight: .semibold)

    /// The header row first.
    private let rows: [[NSTextField]]
    private let columns: [Column]
    private var rowHeights: [CGFloat] = []
    private var fittedWidth: CGFloat = 0

    init(headers: [String], rows: [[String]]) {
        let count = max(headers.count, rows.map(\.count).max() ?? 0)
        let cells = ([headers] + rows).enumerated().map { index, row in
            (0..<count).map { Self.cell($0 < row.count ? row[$0] : "", isHeader: index == 0) }
        }
        self.rows = cells
        columns = (0..<count).map { column in Column(cells.map { $0[column].attributedStringValue }) }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cells.joined().forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private static func cell(_ text: String, isHeader: Bool) -> NSTextField {
        let text = NSMutableAttributedString(attributedString: ConversationInlineText.markdownInline(
            text.replacingOccurrences(of: "<br>", with: "\n"),
            font: isHeader ? headerFont : font, color: .labelColor, lineHeight: 1.2
        ))
        // A label opens links on its own, and only web pages open anywhere.
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { link, range, _ in
            guard let url = link as? URL, url.scheme?.hasPrefix("http") != true else { return }
            text.removeAttribute(.link, range: range)
        }
        let label = NSTextField(labelWithAttributedString: text)
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.cell?.wraps = true
        label.allowsEditingTextAttributes = true
        label.isSelectable = true
        return label
    }

    // MARK: - Layout

    override var intrinsicContentSize: NSSize {
        guard bounds.width > 0 else { return NSSize(width: NSView.noIntrinsicMetric, height: 0) }
        fit()
        return NSSize(width: NSView.noIntrinsicMetric, height: rowHeights.reduce(0, +))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { invalidateIntrinsicContentSize() }
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        fit()
    }

    private func fit() {
        guard bounds.width > 0, abs(bounds.width - fittedWidth) > 0.5 else { return }
        fittedWidth = bounds.width
        let padding = Self.cellPadding
        let widths = Self.widths(of: columns, in: bounds.width - CGFloat(2 * columns.count) * padding.width)
        var y: CGFloat = 0
        rowHeights = rows.map { row in
            let heights = zip(row, widths).map { cell, width in
                ceil(cell.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0)
            }
            let height = (heights.max() ?? 0) + 2 * padding.height
            var x = padding.width
            for (index, cell) in row.enumerated() {
                cell.frame = NSRect(x: x, y: y + padding.height, width: widths[index], height: heights[index])
                x += widths[index] + 2 * padding.width
            }
            y += height
            return height
        }
    }

    struct Column: Equatable {
        /// With every cell on one line.
        let natural: CGFloat
        /// Below this, words are cut.
        let minimum: CGFloat

        private static let longestWord: CGFloat = 130

        init(natural: CGFloat, minimum: CGFloat) {
            self.natural = natural
            self.minimum = minimum
        }

        fileprivate init(_ cells: [NSAttributedString]) {
            // What a text field keeps free on its sides.
            let margin: CGFloat = 5
            var natural: CGFloat = 0, minimum: CGFloat = 0
            for cell in cells {
                natural = max(natural, cell.size().width)
                let text = cell.string as NSString
                text.enumerateSubstrings(
                    in: NSRange(location: 0, length: text.length), options: [.byWords, .substringNotRequired]
                ) { _, range, _, _ in
                    minimum = max(minimum, cell.attributedSubstring(from: range).size().width)
                }
            }
            self.natural = ceil(natural) + margin
            self.minimum = min(ceil(minimum), Self.longestWord) + margin
        }
    }

    /// Short columns stay on one line; the long ones share the rest by how
    /// much they have to say.
    static func widths(of columns: [Column], in available: CGFloat) -> [CGFloat] {
        var widths = columns.map(\.natural)
        var flexible = Array(columns.indices)
        var room = available
        while !flexible.isEmpty {
            let share = room / CGFloat(flexible.count)
            guard let fitting = flexible.first(where: { columns[$0].natural <= share }) else { break }
            room -= columns[fitting].natural
            flexible.removeAll { $0 == fitting }
        }
        while !flexible.isEmpty {
            let total = flexible.reduce(0) { $0 + columns[$1].natural }
            func share(_ index: Int) -> CGFloat { max(20, floor(room * columns[index].natural / total)) }
            guard let cramped = flexible.first(where: { share($0) < columns[$0].minimum }), flexible.count > 1 else {
                flexible.forEach { widths[$0] = share($0) }
                break
            }
            widths[cramped] = min(columns[cramped].minimum, max(20, room / CGFloat(flexible.count)))
            room -= widths[cramped]
            flexible.removeAll { $0 == cramped }
        }
        return widths
    }

    // MARK: - Lines

    override func draw(_ dirtyRect: NSRect) {
        let hairline = DetailStyles.hairlineWidth(for: self)
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: hairline / 2, dy: hairline / 2), xRadius: 6, yRadius: 6)
        border.lineWidth = hairline
        NSGraphicsContext.saveGraphicsState()
        border.addClip()
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: rowHeights.first ?? 0).fill()
        NSColor.separatorColor.setFill()
        var y: CGFloat = 0
        for height in rowHeights.dropLast() {
            y += height
            NSRect(x: 0, y: y, width: bounds.width, height: hairline).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        border.stroke()
    }
}
