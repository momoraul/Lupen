//
//  SessionOverviewViewController.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit
import Observation

/// The Overview side of the dashboard's right pane: where the selected session
/// stands, and the work that led there.
@MainActor
final class SessionOverviewViewController: NSViewController {

    /// (session id, turn id) of the prompt that was clicked.
    var onTurnSelected: ((String, String) -> Void)?

    /// Nothing is read while the pane is on Turns.
    var isActive = false {
        didSet { if isActive, !oldValue { reload() } }
    }

    private let store: AppStateStore
    private let board: OpenSessionBoard?
    private let loader: SessionOverviewLoader

    private let scrollView = NSScrollView()
    private let documentView = OverviewDocumentView()
    private let stack = NSStackView()
    private let placeholderTitle = NSTextField(labelWithString: "")
    private let placeholderSubtitle = NSTextField(labelWithString: "")
    private let placeholder = NSStackView()

    private var sessionId: String?
    /// The day is part of it: rows say "Today" and "Yesterday".
    private var rendered: (sessionId: String, overview: SessionOverview, day: Date)?
    private var loadTask: Task<Void, Never>?
    private var loadingNoticeTask: Task<Void, Never>?
    private var recheckTask: Task<Void, Never>?
    private var openedChapters: Set<ChapterList.Row.ID> = []
    private var showsAllChapters = false
    private var showsAllCurrentPrompts = false
    private var fittedWidth: CGFloat = 0

    private static let horizontalInset: CGFloat = 24
    /// Longer lines are hard to follow back to their start.
    private static let maximumWidth: CGFloat = 720
    private static let chapterLimit = 12
    private static let currentPromptLimit = 4
    private static let loadingNoticeDelay: Duration = .milliseconds(300)
    private static let clockCheckInterval: Duration = .seconds(60)

    init(store: AppStateStore, board: OpenSessionBoard?) {
        self.store = store
        self.board = board
        self.loader = board?.loader ?? SessionOverviewLoader()
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - View

    override func loadView() {
        let container = NSView()
        view = container
        setupScrollView(in: container)
        setupPlaceholder(in: container)
        showPlaceholder("No Session Selected", "Select a session to see where it stands.")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        observe()
        NotificationCenter.default.addObserver(
            self, selector: #selector(dayChanged), name: .NSCalendarDayChanged, object: nil
        )
    }

    /// Posted on any thread.
    @objc private nonisolated func dayChanged() {
        DispatchQueue.main.async { [weak self] in self?.reload() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = contentWidth
        guard width > 0, abs(width - fittedWidth) > 0.5 else { return }
        fittedWidth = width
        for case let row as OverviewWrappingRow in stack.arrangedSubviews { row.fit(width: width) }
    }

    private var contentWidth: CGFloat {
        min(Self.maximumWidth, scrollView.contentView.bounds.width - 2 * Self.horizontalInset)
    }

    private func setupScrollView(in container: NSView) {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 0, bottom: 24, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(stack)

        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scrollView)

        let fillsWidth = stack.trailingAnchor.constraint(
            equalTo: documentView.trailingAnchor, constant: -Self.horizontalInset
        )
        // With the maximum below, anything stronger than what holds the split
        // view and the window caps the width of the window.
        fillsWidth.priority = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.defaultLow.rawValue - 1)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),

            stack.topAnchor.constraint(equalTo: documentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: Self.horizontalInset),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maximumWidth),
            fillsWidth,
            stack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
        ])
    }

    private func setupPlaceholder(in container: NSView) {
        placeholderTitle.font = .systemFont(ofSize: 13, weight: .medium)
        placeholderTitle.textColor = .secondaryLabelColor
        placeholderSubtitle.font = .systemFont(ofSize: 11)
        placeholderSubtitle.textColor = .tertiaryLabelColor
        placeholder.orientation = .vertical
        placeholder.spacing = 4
        placeholder.addArrangedSubview(placeholderTitle)
        placeholder.addArrangedSubview(placeholderSubtitle)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
    }

    private func showPlaceholder(_ title: String, _ subtitle: String) {
        placeholderTitle.stringValue = title
        placeholderSubtitle.stringValue = subtitle
        placeholder.isHidden = false
        scrollView.isHidden = true
        rendered = nil
    }

    // MARK: - Session

    func showSession(sessionId: String) {
        guard sessionId != self.sessionId else { return }
        self.sessionId = sessionId
        openedChapters = []
        showsAllChapters = false
        showsAllCurrentPrompts = false
        reload()
    }

    func clear() {
        sessionId = nil
        cancelTasks()
        showPlaceholder("No Session Selected", "Select a session to see where it stands.")
    }

    private func observe() {
        withObservationTracking {
            _ = store.sqliteConversationGeneration
            _ = store.sqliteConversationSource?.sourceId
            _ = board?.entries
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.reload()
                self?.observe()
            }
        }
    }

    private func reload() {
        guard isActive, let sessionId else { return }
        cancelTasks()
        guard let source = store.sqliteConversationSource else {
            showPlaceholder("Loading Session", "Preparing the index…")
            return
        }
        let activity = board?.activity(sessionId: sessionId) ?? .unknown
        // The previous session's text must not pass for this one's.
        if rendered?.sessionId != sessionId { hideContentUntilLoaded() }
        loadTask = Task { [weak self, loader] in
            let overview = await loader.load(sessionId: sessionId, source: source, activity: activity)
            guard let self, !Task.isCancelled else { return }
            self.loadingNoticeTask?.cancel()
            self.show(overview, sessionId: sessionId, activity: activity)
        }
    }

    private func cancelTasks() {
        loadTask?.cancel()
        loadingNoticeTask?.cancel()
        recheckTask?.cancel()
    }

    private func hideContentUntilLoaded() {
        scrollView.isHidden = true
        placeholder.isHidden = true
        loadingNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.loadingNoticeDelay)
            guard !Task.isCancelled else { return }
            self?.showPlaceholder("Loading Session", "Reading the conversation…")
        }
    }

    private func show(_ overview: SessionOverview?, sessionId: String, activity: SessionActivity) {
        guard let overview else {
            showPlaceholder("Nothing to Show Yet", "This session has no prompt from you in the index.")
            return
        }
        if activity == .unknown, overview.state == .working {
            recheckTask = Task { [weak self] in
                try? await Task.sleep(for: Self.clockCheckInterval)
                if !Task.isCancelled { self?.reload() }
            }
        }
        let isSameSession = rendered?.sessionId == sessionId
        let today = Calendar.current.startOfDay(for: Date())
        if isSameSession, rendered?.overview == overview, rendered?.day == today { return }
        rendered = (sessionId, overview, today)
        placeholder.isHidden = true
        scrollView.isHidden = false
        render(overview, keepingScroll: isSameSession)
    }

    // MARK: - Rendering

    private func render(_ overview: SessionOverview, keepingScroll: Bool) {
        let origin = scrollView.contentView.bounds.origin
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        addHeadline(of: overview)
        addCurrentPrompts(of: overview)
        addChapters(of: overview)

        view.layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(to: keepingScroll ? origin : .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func add(_ row: NSView) {
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if contentWidth > 0 { (row as? OverviewWrappingRow)?.fit(width: contentWidth) }
    }

    private func rerender(_ change: () -> Void) {
        change()
        if let rendered { render(rendered.overview, keepingScroll: true) }
    }

    private func open(_ exchange: SessionOverview.Exchange) {
        guard let sessionId else { return }
        onTurnSelected?(sessionId, exchange.turnId)
    }

    // MARK: Where it stands

    private func addHeadline(of overview: SessionOverview) {
        var headline = [OverviewRowStyle.text(
            overview.subject, font: OverviewRowStyle.headingFont, color: .labelColor
        )]
        if let status = overview.status { headline.append(body(status)) }
        let heading = OverviewTextRow(
            headline, firstTextLines: 3, insets: .init(top: 0, left: 0, bottom: 12, right: 0), spacing: 6
        )
        heading.toolTip = overview.subject
        add(heading)

        var highlights = OverviewHighlight.highlights(of: overview)
        if let first = highlights.first, first.captionDetail == nil {
            highlights[0].captionDetail = SessionOverviewWording.time(overview.stateSince)
        }
        for highlight in highlights { add(block(highlight)) }
        // The last answer is in the list right below.
        let answerBefore = overview.chapters.last?.exchanges.dropLast().last?.outcome
        if let status = overview.statusBefore, status != answerBefore {
            add(OverviewTextRow([
                OverviewRowStyle.text("Before this", font: OverviewRowStyle.detailFont, color: .secondaryLabelColor),
                body(status, color: .secondaryLabelColor),
            ], insets: .init(top: 2, left: 0, bottom: 8, right: 0), spacing: 2))
        }
    }

    private func block(_ highlight: OverviewHighlight) -> NSView {
        let color = highlight.state.map(SessionOverviewWording.stateColor) ?? .secondaryLabelColor
        let caption = NSMutableAttributedString(attributedString: OverviewRowStyle.text(
            highlight.caption, font: OverviewRowStyle.captionFont, color: color
        ))
        if let detail = highlight.captionDetail {
            caption.append(OverviewRowStyle.text(
                "  \(detail)", font: OverviewRowStyle.detailFont, color: .secondaryLabelColor
            ))
        }
        var texts: [NSAttributedString] = [caption]
        let lines = [highlight.text].filter { !$0.isEmpty } + highlight.items.map { "• \($0)" }
        if !lines.isEmpty {
            texts.append(OverviewRowStyle.text(
                lines.joined(separator: "\n"), font: OverviewRowStyle.strongFont, color: .labelColor
            ))
        }
        texts += [highlight.aside, highlight.latest].compactMap(\.self).map { body($0, color: .secondaryLabelColor) }
        return OverviewTextRow(
            texts, insets: .init(top: 0, left: 0, bottom: 10, right: 0), spacing: 3, blockColor: color
        )
    }

    private func body(_ text: String, color: NSColor = .labelColor) -> NSAttributedString {
        OverviewRowStyle.text(text, font: OverviewRowStyle.bodyFont, color: color)
    }

    private func addSectionTitle(_ title: String, detail: String) {
        let text = NSMutableAttributedString(attributedString: OverviewRowStyle.text(
            title, font: .systemFont(ofSize: 13.5, weight: .semibold), color: .labelColor
        ))
        text.append(OverviewRowStyle.text(
            "   \(detail)", font: OverviewRowStyle.detailFont, color: .secondaryLabelColor
        ))
        add(OverviewTextRow([text], insets: .init(top: 22, left: 0, bottom: 4, right: 0)))
    }

    // MARK: How it got there

    private func addCurrentPrompts(of overview: SessionOverview) {
        guard let current = overview.chapters.last else { return }
        addSectionTitle("Now", detail: SessionOverviewWording.amount(of: current))
        let hidden = current.exchanges.count - Self.currentPromptLimit
        let showsAll = showsAllCurrentPrompts || hidden <= 1
        let count = showsAll ? current.exchanges.count : Self.currentPromptLimit
        addPrompts(current.exchanges.suffix(count), under: Date(), of: overview)
        if !showsAll {
            let more = OverviewMoreRowView(count: hidden)
            more.onClick = { [weak self] in self?.rerender { self?.showsAllCurrentPrompts = true } }
            add(more)
        }
    }

    private func addChapters(of overview: SessionOverview) {
        let list = ChapterList(overview, limit: Self.chapterLimit, showsAll: showsAllChapters)
        guard !list.rows.isEmpty else { return }
        let prompts = overview.exchangeCount - (overview.chapters.last?.exchanges.count ?? 0)
        addSectionTitle("Earlier", detail: SessionOverviewWording.count(prompts, "prompt"))
        for row in list.rows {
            let isExpanded = openedChapters.contains(row.id)
            let view = OverviewChapterRowView(row: row, isExpanded: isExpanded)
            view.onClick = { [weak self] in
                self?.rerender { self?.openedChapters.formSymmetricDifference([row.id]) }
            }
            // Days stand apart, so the eye finds one without reading.
            if row.day != nil, let above = stack.arrangedSubviews.last { stack.setCustomSpacing(8, after: above) }
            add(view)
            guard isExpanded else { continue }
            if let status = row.chapter.status {
                add(OverviewTextRow(
                    [body(status, color: .secondaryLabelColor)],
                    insets: .init(top: 0, left: OverviewEntryRow.textLeading, bottom: 6, right: 6)
                ))
            }
            addPrompts(row.chapter.exchanges[...], under: row.chapter.lastAskedAt, of: overview)
        }
        if list.hiddenCount > 0 {
            let more = OverviewMoreRowView(count: list.hiddenCount)
            more.onClick = { [weak self] in self?.rerender { self?.showsAllChapters = true } }
            add(more)
        }
    }

    /// - Parameter shown: a date of the day the prompts stand under.
    private func addPrompts(
        _ exchanges: ArraySlice<SessionOverview.Exchange>, under shown: Date, of overview: SessionOverview
    ) {
        let times = SessionOverviewWording.times(newestFirst: exchanges.reversed().map(\.askedAt), under: shown)
        for (exchange, time) in zip(exchanges.reversed(), times) {
            let isPending = overview.now == .working && exchange == overview.lastAsk
            let row = OverviewExchangeRowView(exchange: exchange, time: time, pending: isPending ? (
                SessionOverviewWording.stateName(overview.state, waiting: overview.waiting),
                SessionOverviewWording.stateColor(overview.state)
            ) : nil, isQuoted: isPending && overview.waiting == nil)
            row.onClick = { [weak self] in self?.open(exchange) }
            add(row)
        }
    }
}

/// Flipped so the newest content starts at the top.
private final class OverviewDocumentView: NSView {
    override var isFlipped: Bool { true }
}

#if DEBUG
extension SessionOverviewViewController {
    var rowsForTesting: [NSView] { stack.arrangedSubviews }
    var isShowingOverviewForTesting: Bool { !scrollView.isHidden && rendered != nil }
}
#endif
