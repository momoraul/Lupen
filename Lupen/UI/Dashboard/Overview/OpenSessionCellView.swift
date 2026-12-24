//
//  OpenSessionCellView.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit

/// Sidebar row of a session that is open right now: name and cost, state in
/// words, and one line of context.
final class OpenSessionCellView: NSTableCellView {
    static let rowHeight: CGFloat = 64

    private let dot = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let costLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    private let contextLabel = NSTextField(labelWithString: "")

    private var stateColor: NSColor = .secondaryLabelColor
    private var costColor: NSColor = .labelColor

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // AppKit repaints only labels in system colors when the row is selected.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func setupSubviews() {
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3

        costLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        stateLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        for label in [titleLabel, stateLabel, contextLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        costLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        costLabel.setContentHuggingPriority(.required, for: .horizontal)

        for view in [dot, titleLabel, costLabel, stateLabel, contextLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            dot.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),

            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            titleLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: costLabel.leadingAnchor, constant: -8),
            costLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            costLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),

            stateLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            stateLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            stateLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),

            contextLabel.topAnchor.constraint(equalTo: stateLabel.bottomAnchor, constant: 2),
            contextLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            contextLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
    }

    func configure(entry: OpenSessionBoard.Entry, title: String, cost: (text: String, color: NSColor)) {
        let state = SessionOverviewWording.stateLine(for: entry)
        let context = SessionOverviewWording.contextLine(for: entry)
        titleLabel.attributedStringValue = OverviewRowStyle.text(
            title, font: .systemFont(ofSize: 13, weight: .semibold), color: .labelColor, wraps: false
        )
        costLabel.stringValue = cost.text
        costColor = cost.color
        stateLabel.stringValue = state
        stateColor = SessionOverviewWording.stateColor(entry.state)
        dot.isHidden = entry.state == .done
        contextLabel.attributedStringValue = OverviewRowStyle.text(
            context, font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor, wraps: false
        )
        toolTip = "\(title)\n\(state)\n\(context)"
        setAccessibilityLabel([title, state, context, cost.text].joined(separator: ", "))
        applyColors()
    }

    private func applyColors() {
        let isSelected = backgroundStyle == .emphasized
        stateLabel.textColor = isSelected ? .alternateSelectedControlTextColor : stateColor
        costLabel.textColor = isSelected ? .alternateSelectedControlTextColor : costColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dot.layer?.backgroundColor = (isSelected ? .alternateSelectedControlTextColor : stateColor).cgColor
        }
    }

    #if DEBUG
    var textsForTesting: [String] {
        [titleLabel.stringValue, stateLabel.stringValue, contextLabel.stringValue]
    }
    #endif
}
