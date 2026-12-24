//
//  SessionOverviewViewController.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit
import Observation

/// The Overview side of the dashboard's right pane: where the selected session
/// stands, and the asks and outcomes that led there.
@MainActor
final class SessionOverviewViewController: NSViewController {

    /// (session id, turn id) of the flow row that was clicked.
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
    private var rendered: (sessionId: String, overview: SessionOverview)?
    private var loadTask: Task<Void, Never>?
    private var loadingNoticeTask: Task<Void, Never>?
    private var recheckTask: Task<Void, Never>?
    /// Days the user opened or closed, against the default of newest-only.
    private var dayOverrides: [Date: Bool] = [:]
    private var fittedWidth: CGFloat = 0

    private static let horizontalInset: CGFloat = 18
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
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = contentWidth
        guard width > 0, abs(width - fittedWidth) > 0.5 else { return }
        fittedWidth = width
        for case let row as OverviewWrappingRow in stack.arrangedSubviews { row.fit(width: width) }
    }

    private var contentWidth: CGFloat {
        scrollView.contentView.bounds.width - 2 * Self.horizontalInset
    }

    private func setupScrollView(in container: NSView) {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 0, bottom: 20, right: 0)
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
            stack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -Self.horizontalInset),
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
        dayOverrides = [:]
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
        if isSameSession, rendered?.overview == overview { return }
        rendered = (sessionId, overview)
        placeholder.isHidden = true
        scrollView.isHidden = false
        render(overview, keepingScroll: isSameSession)
    }

    // MARK: - Rendering

    private func render(_ overview: SessionOverview, keepingScroll: Bool) {
        let origin = scrollView.contentView.bounds.origin
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        summaryRows(for: overview).forEach(add)
        add(flowHeader(for: overview))
        for (offset, day) in overview.days.reversed().enumerated() {
            let isExpanded = dayOverrides[day.date] ?? (offset == 0)
            let header = OverviewDayHeaderView(day: day, isExpanded: isExpanded)
            header.onClick = { [weak self] in self?.toggle(day, isExpanded: isExpanded) }
            add(header)
            guard isExpanded else { continue }
            for exchange in day.exchanges.reversed() {
                let isPending = overview.now == .working && exchange == overview.lastAsk
                let row = OverviewExchangeRowView(exchange: exchange, pending: isPending ? (
                    SessionOverviewWording.stateName(overview.state, waiting: overview.waiting),
                    SessionOverviewWording.stateColor(overview.state)
                ) : nil)
                row.onClick = { [weak self] in self?.open(exchange) }
                add(row)
            }
        }

        view.layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(to: keepingScroll ? origin : .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func add(_ row: NSView) {
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if contentWidth > 0 { (row as? OverviewWrappingRow)?.fit(width: contentWidth) }
    }

    private func toggle(_ day: SessionOverview.Day, isExpanded: Bool) {
        dayOverrides[day.date] = !isExpanded
        if let rendered { render(rendered.overview, keepingScroll: true) }
    }

    private func open(_ exchange: SessionOverview.Exchange) {
        guard let sessionId else { return }
        onTurnSelected?(sessionId, exchange.turnId)
    }

    private func summaryRows(for overview: SessionOverview) -> [NSView] {
        var rows: [NSView] = [OverviewSummaryRowView(
            caption: "You asked",
            detail: SessionOverviewWording.time(overview.lastAsk.askedAt),
            text: OverviewRowStyle.ask(overview.lastAsk, font: OverviewRowStyle.bodyFont)
        )]

        switch overview.now {
        case .recap(let recap, let createdAt):
            rows.append(OverviewSummaryRowView(
                caption: "So far", detail: "Recap · \(SessionOverviewWording.time(createdAt))",
                text: OverviewRowStyle.text(recap.progress, font: OverviewRowStyle.bodyFont, color: .labelColor)
            ))
            if let next = recap.next {
                rows.append(OverviewSummaryRowView(caption: "Next", detail: nil, text: lead(next, rest: "")))
            }
            if let reason = overview.stopReason { rows.append(stoppedRow(reason, overview)) }
        case .reply(let text):
            rows.append(nowRow(text, detail: "Start of the answer"))
        case .stopped(let reason):
            rows.append(stoppedRow(reason, overview))
        case .working where overview.waiting == nil:
            rows.append(OverviewSummaryRowView(
                caption: "Working",
                captionColor: SessionOverviewWording.stateColor(.working),
                detail: "since \(SessionOverviewWording.time(overview.stateSince))",
                text: OverviewRowStyle.text(
                    "The answer isn’t finished yet.", font: OverviewRowStyle.bodyFont, color: .labelColor
                )
            ))
        case .working:
            break
        }

        if let waiting = overview.waiting { rows.append(waitingRow(waiting)) }
        if let recap = overview.earlierRecap { rows.append(earlierRow(recap)) }
        return rows
    }

    private func nowRow(_ text: String, detail: String) -> NSView {
        let sentences = OverviewText.splitSentences(text)
        return OverviewSummaryRowView(
            caption: "Now", detail: detail,
            text: lead(sentences.first ?? text, rest: sentences.dropFirst().joined(separator: " "))
        )
    }

    private func stoppedRow(_ reason: SessionOverview.StopReason, _ overview: SessionOverview) -> NSView {
        OverviewSummaryRowView(
            caption: "Stopped",
            captionColor: SessionOverviewWording.stateColor(.stopped),
            detail: SessionOverviewWording.time(overview.stateSince),
            text: lead(
                SessionOverviewWording.summary(of: reason),
                rest: SessionOverviewWording.detail(of: reason) ?? ""
            )
        )
    }

    private func waitingRow(_ waiting: SessionOverview.Waiting) -> NSView {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let text: NSAttributedString
        if case .question(let question) = waiting, !question.items.isEmpty {
            let lines = [question.sentence].compactMap { $0 } + question.items.map { "• \($0)" }
            text = OverviewRowStyle.text(lines.joined(separator: "\n"), font: font, color: .labelColor)
        } else {
            text = OverviewRowStyle.text(
                SessionOverviewWording.text(for: waiting), font: font, color: .labelColor
            )
        }
        return OverviewSummaryRowView(
            caption: SessionOverviewWording.stateName(.waiting, waiting: waiting),
            captionColor: SessionOverviewWording.stateColor(.waiting),
            detail: nil,
            text: text
        )
    }

    private func earlierRow(_ recap: SessionOverview.EarlierRecap) -> NSView {
        let detail = switch recap.exchangesBefore {
        case 0: "Recap · \(SessionOverviewWording.time(recap.createdAt))"
        case 1: "1 prompt earlier"
        default: "\(recap.exchangesBefore) prompts earlier"
        }
        return OverviewSummaryRowView(
            caption: "Before this", detail: detail,
            text: OverviewRowStyle.text(
                recap.parts.text, font: OverviewRowStyle.bodyFont, color: .secondaryLabelColor
            )
        )
    }

    private func lead(_ first: String, rest: String) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: OverviewRowStyle.text(
            first, font: OverviewRowStyle.leadFont, color: .labelColor
        ))
        if !rest.isEmpty {
            text.append(OverviewRowStyle.text(
                " \(rest)", font: .systemFont(ofSize: 13.5), color: .secondaryLabelColor
            ))
        }
        return text
    }

    private func flowHeader(for overview: SessionOverview) -> NSView {
        let prompts = overview.exchangeCount
        let days = overview.days.count
        let text = NSMutableAttributedString(attributedString: OverviewRowStyle.text(
            "Flow", font: OverviewRowStyle.captionFont, color: .secondaryLabelColor, wraps: false
        ))
        text.append(OverviewRowStyle.text(
            "   \(prompts) \(prompts == 1 ? "prompt" : "prompts") · \(days) \(days == 1 ? "day" : "days")",
            font: OverviewRowStyle.detailFont, color: .secondaryLabelColor, wraps: false
        ))
        let label = OverviewRowStyle.label(text, lines: 1)
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: row.topAnchor, constant: 16),
            label.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -5),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
        ])
        return row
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
