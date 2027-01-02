//
//  AnswerViews.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import AppKit

/// All of one answer, as it was written.
struct AnswerContent: Equatable {
    let exchange: SessionOverview.Exchange
    /// `Claude’s answer at 20:00`
    let title: String
    /// nil when nothing was said yet.
    let text: String?

    @MainActor
    init(exchange: SessionOverview.Exchange, in overview: SessionOverview, agent: String, text: String?) {
        self.exchange = exchange
        self.text = text
        let isUnfinished = overview.now == .working && exchange == overview.lastAsk
        title = exchange.answer.map {
            "\(isUnfinished ? "\(agent) so far," : "\(agent)’s answer") \(SessionOverviewWording.timePhrase($0.givenAt))"
        } ?? (isUnfinished ? "\(agent) has not said anything yet" : "No answer")
    }
}

/// What the answer is, and what can be done with it.
final class AnswerHeaderView: OverviewRow {
    var onOpenInTurns: (() -> Void)?

    private let title = OverviewRowStyle.label(NSAttributedString(), lines: 1)
    private let openButton = NSButton(title: "Open in Turns", target: nil, action: nil)
    private var copyButton: CardCopyButton?
    private var copyText: String?

    init() {
        super.init(frame: .zero)
        openButton.isBordered = false
        openButton.font = .systemFont(ofSize: 11.5)
        openButton.contentTintColor = .linkColor
        openButton.target = self
        openButton.action = #selector(openInTurns)
        openButton.toolTip = "Shows this prompt in Turns, with every step and its cost"
        addSubview(title)
        addSubview(openButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func openInTurns() { onOpenInTurns?() }

    func show(_ content: AnswerContent) {
        title.attributedStringValue = OverviewRowStyle.text(
            content.title, font: OverviewRowStyle.captionFont, color: .secondaryLabelColor, wraps: false
        )
        guard content.text != copyText else { return }
        copyText = content.text
        copyButton?.removeFromSuperview()
        copyButton = content.text.map { CardCopyButton.make(copyText: $0) }
        if let copyButton {
            copyButton.translatesAutoresizingMaskIntoConstraints = true
            copyButton.toolTip = "Copy the answer"
            addSubview(copyButton)
        }
        needsLayout = true
    }

    override func fit(width: CGFloat) -> CGFloat {
        let height: CGFloat = 22
        var maxX = width
        for button in [openButton, copyButton].compactMap(\.self) {
            let size = button.fittingSize
            button.frame = NSRect(
                x: maxX - ceil(size.width), y: (height - ceil(size.height)) / 2, width: ceil(size.width), height: ceil(size.height)
            )
            maxX = button.frame.minX - 10
        }
        let titleHeight = ceil(title.sizeThatFits(NSSize(width: 1_000, height: 100)).height)
        // A label insets its text by this much.
        title.frame = NSRect(x: -2, y: (height - titleHeight) / 2, width: max(20, maxX), height: titleHeight)
        return height
    }

    override func layout() {
        super.layout()
        _ = fit(width: bounds.width)
    }
}

/// The text of an answer with its tables and code, and what was committed.
final class AnswerBodyView: OverviewRow {
    /// Auto Layout stays inside it.
    private let host = OverviewRow()
    private var markdown: ConversationMarkdownView?
    private var markdownWidth: NSLayoutConstraint?
    private var commitList: OverviewTextRow?
    private var shown: (text: String?, commits: [Commit])?
    private var fitted: (width: CGFloat, height: CGFloat)?

    init() {
        super.init(frame: .zero)
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The same text again leaves the view, its selection and its scroll alone.
    func show(text: String?, commits: [Commit]) {
        if let shown, shown.text == text, shown.commits == commits { return }
        if shown?.text != text || shown == nil { showMarkdown(text) }
        commitList?.removeFromSuperview()
        commitList = commits.isEmpty ? nil : makeCommitList(commits)
        commitList.map(addSubview)
        shown = (text, commits)
        fitted = nil
    }

    private func showMarkdown(_ text: String?) {
        markdown?.removeFromSuperview()
        markdown = nil
        guard let text else { return }
        let view = ConversationMarkdownView(markdown: text, onRevealFile: { ConversationLink($0)?.open() })
        host.addSubview(view)
        let width = view.widthAnchor.constraint(equalToConstant: 100)
        NSLayoutConstraint.activate([
            width,
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
        ])
        markdown = view
        markdownWidth = width
    }

    private func makeCommitList(_ commits: [Commit]) -> OverviewTextRow {
        let caption = OverviewRowStyle.text(
            SessionOverviewWording.count(commits.count, "commit"),
            font: OverviewRowStyle.captionFont, color: .secondaryLabelColor
        )
        let titles = commits.reversed().map {
            OverviewRowStyle.text("• \($0.title)", font: OverviewRowStyle.bodyFont, color: .labelColor)
        }
        return OverviewTextRow([caption] + titles, leading: 0)
    }

    override func layout() {
        super.layout()
        if bounds.width > 0 { _ = fit(width: bounds.width) }
    }

    override func fit(width: CGFloat) -> CGFloat {
        if let fitted, abs(fitted.width - width) < 0.5 { return fitted.height }
        var y: CGFloat = 0
        if let markdown, let markdownWidth {
            markdownWidth.constant = width
            host.setFrameSize(NSSize(width: width, height: max(host.frame.height, 10)))
            // Texts know their height only once they have been given a width.
            for _ in 0..<4 {
                let before = markdown.frame.size
                host.layoutSubtreeIfNeeded()
                if markdown.frame.size == before { break }
            }
            y = ceil(markdown.frame.height)
        }
        host.frame = NSRect(x: 0, y: 0, width: width, height: y)
        if let commitList {
            let top = y == 0 ? 0 : y + 18
            commitList.frame = NSRect(x: 0, y: top, width: width, height: commitList.fit(width: width))
            y = commitList.frame.maxY
        }
        fitted = (width, y)
        return y
    }
}

/// An answer after what was asked, where the list had no room for all of that.
private final class ReadingRow: OverviewRow {
    private var prompt: DialogueLinesView?
    private var shownAsk: String?
    private let body = AnswerBodyView()

    init() {
        super.init(frame: .zero)
        addSubview(body)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ content: AnswerContent) {
        body.show(text: content.text, commits: content.exchange.commits)
        let ask = OverviewText.withoutImageMarks(content.exchange.ask)
        guard shownAsk != ask else { return }
        shownAsk = ask
        prompt?.removeFromSuperview()
        prompt = DialogueLine.isLong(ask: ask)
            ? DialogueLinesView([DialogueLine(kind: .ask, label: "You", text: ask)], askLimit: 0) : nil
        prompt.map(addSubview)
    }

    override func fit(width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        if let prompt {
            // Its text starts where that of the answer does.
            let outset = DialogueLinesView.inset
            let height = prompt.fit(width: width + 2 * outset)
            prompt.frame = NSRect(x: -outset, y: 0, width: width + 2 * outset, height: height)
            y = height + 14
        }
        body.frame = NSRect(x: 0, y: y, width: width, height: body.fit(width: width))
        return body.frame.maxY
    }
}

/// The side of the overview an answer is read on.
final class AnswerReaderView: NSView {
    /// Reading has begun, so the answer should stay.
    var onScroll: (() -> Void)?

    let header = AnswerHeaderView()
    private let content = ReadingRow()
    private let scrollView = OverviewScrollView()
    private var isScrolling = false
    private var shownStep: String?

    init() {
        super.init(frame: .zero)
        let document = InsetRow(content, insets: NSEdgeInsets(top: 6, left: 24, bottom: 28, right: 24))
        scrollView.setUp(document: document)
        addSubview(scrollView)
        addSubview(header)
        for (name, selector) in [
            (NSScrollView.willStartLiveScrollNotification, #selector(scrollStarted)),
            (NSScrollView.didLiveScrollNotification, #selector(scrolled)),
            (NSScrollView.didEndLiveScrollNotification, #selector(scrollEnded)),
        ] {
            NotificationCenter.default.addObserver(self, selector: selector, name: name, object: scrollView)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    @objc private func scrollStarted() {
        isScrolling = true
        onScroll?()
    }

    /// A mouse with a wheel does not say that it starts. What does may roll on
    /// after another answer was chosen.
    @objc private func scrolled() {
        if !isScrolling { onScroll?() }
    }

    @objc private func scrollEnded() { isScrolling = false }

    func show(_ content: AnswerContent) {
        header.show(content)
        self.content.show(content)
        scrollView.refit()
        let step = content.exchange.answer?.stepId ?? content.exchange.id
        if step != shownStep { scrollView.contentView.scroll(to: .zero) }
        shownStep = step
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func scrollPage(up: Bool) {
        onScroll?()
        if up { scrollView.pageUp(nil) } else { scrollView.pageDown(nil) }
    }

    override func layout() {
        super.layout()
        let top: CGFloat = 16
        header.frame = NSRect(x: 24, y: top, width: max(0, bounds.width - 40), height: 22)
        let below = header.frame.maxY + 6
        scrollView.frame = NSRect(x: 0, y: below, width: bounds.width, height: max(0, bounds.height - below))
    }

    override func updateLayer() { layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor }
    override var wantsUpdateLayer: Bool { true }

    #if DEBUG
    var scrollViewForTesting: NSScrollView { scrollView }
    #endif
}

/// The answer under its exchange, where there is no room beside the list.
final class OverviewInlineAnswerRow: OverviewRow {
    let header = AnswerHeaderView()
    private let body = AnswerBodyView()
    private static let leading = OverviewExchangeRow.linesLeading + DialogueLinesView.inset

    init() {
        super.init(frame: .zero)
        addSubview(header)
        addSubview(body)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ content: AnswerContent) {
        header.show(content)
        body.show(text: content.text, commits: content.exchange.commits)
    }

    override func fit(width: CGFloat) -> CGFloat {
        let leading = Self.leading + 12, inner = width - leading - 10
        header.frame = NSRect(x: leading, y: 8, width: inner, height: header.fit(width: inner))
        body.frame = NSRect(x: leading, y: header.frame.maxY + 6, width: inner, height: body.fit(width: inner))
        needsDisplay = true
        return body.frame.maxY + 14
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: Self.leading, y: 10, width: 2, height: max(0, bounds.height - 22)).fill()
    }
}

private final class InsetRow: OverviewRow {
    private let content: OverviewRow
    private let insets: NSEdgeInsets

    init(_ content: OverviewRow, insets: NSEdgeInsets) {
        self.content = content
        self.insets = insets
        super.init(frame: .zero)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func fit(width: CGFloat) -> CGFloat {
        // Tables and code end where the text does.
        let inner = min(max(40, width - insets.left - insets.right), ConversationMarkdownView.maxReadingWidth)
        content.frame = NSRect(x: insets.left, y: insets.top, width: inner, height: content.fit(width: inner))
        return content.frame.maxY + insets.bottom
    }
}
