//
//  SessionOverviewViewController.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit
import Observation

/// The Overview side of the dashboard's right pane: where the selected session
/// stands, its last exchanges, and the full text of one answer.
@MainActor
final class SessionOverviewViewController: NSViewController {

    /// (session id, turn id) of the prompt to show in Turns.
    var onTurnSelected: ((String, String) -> Void)?

    /// Nothing is read while the pane is on Turns.
    var isActive = false {
        didSet { if isActive, !oldValue { reload() } }
    }

    private let store: AppStateStore
    private let board: OpenSessionBoard?
    private let loader: SessionOverviewLoader

    private let listScrollView = OverviewScrollView()
    private let list = OverviewListView()
    private let reader = AnswerReaderView()
    private let splitView: OverviewSplitView
    private let placeholderTitle = NSTextField(labelWithString: "")
    private let placeholderSubtitle = NSTextField(labelWithString: "")
    private let placeholder = NSStackView()

    private var sessionId: String?
    /// The day is part of it: rows say "Today" and "Yesterday".
    /// Without an overview it is the note that there is nothing to show.
    private var rendered: (sessionId: String, overview: SessionOverview?, day: Date)?
    /// The answer someone went to. nil follows the newest one.
    private var pinnedId: SessionOverview.Exchange.ID?
    private var shownAnswer: AnswerContent?
    private var loadTask: Task<Void, Never>?
    private var answerTask: Task<Void, Never>?
    private var loadingNoticeTask: Task<Void, Never>?
    private var recheckTask: Task<Void, Never>?

    private static let loadingNoticeDelay: Duration = .milliseconds(300)
    private static let clockCheckInterval: Duration = .seconds(60)

    init(store: AppStateStore, board: OpenSessionBoard?, defaults: UserDefaults = .standard) {
        self.store = store
        self.board = board
        self.loader = board?.loader ?? SessionOverviewLoader()
        listScrollView.setUp(document: list)
        splitView = OverviewSplitView(list: listScrollView, reader: reader, defaults: defaults)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - View

    override func loadView() {
        let container = NSView()
        view = container
        splitView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(splitView)
        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: container.topAnchor),
            splitView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        setupPlaceholder(in: container)
        connect()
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

    private func connect() {
        list.onChoose = { [weak self] in self?.choose($0) }
        list.onOpenInTurns = { [weak self] in self?.openInTurns($0) }
        list.onCopyAnswer = { [weak self] in self?.copyAnswer(of: $0) }
        list.onPage = { [weak self] in self?.reader.scrollPage(up: $0) }
        reader.header.onOpenInTurns = { [weak self] in
            if let exchange = self?.shownAnswer?.exchange { self?.openInTurns(exchange) }
        }
        reader.onScroll = { [weak self] in self?.pinnedId = self?.shownAnswer?.exchange.id }
        splitView.onColumnsChanged = { [weak self] in self?.columnsChanged() }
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
        splitView.isHidden = true
        rendered = nil
        shownAnswer = nil
    }

    // MARK: - Session

    func showSession(sessionId: String) {
        guard sessionId != self.sessionId else { return }
        self.sessionId = sessionId
        pinnedId = nil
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
        rendered = nil
        shownAnswer = nil
        splitView.isHidden = true
        placeholder.isHidden = true
        loadingNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.loadingNoticeDelay)
            guard !Task.isCancelled else { return }
            self?.showPlaceholder("Loading Session", "Reading the conversation…")
        }
    }

    private func show(_ overview: SessionOverview?, sessionId: String, activity: SessionActivity) {
        let today = Calendar.current.startOfDay(for: Date())
        guard let overview else {
            showPlaceholder("Nothing to Show Yet", "This session has no prompt from you in the index.")
            rendered = (sessionId, nil, today)
            return
        }
        if activity == .unknown, overview.state == .working {
            recheckTask = Task { [weak self] in
                try? await Task.sleep(for: Self.clockCheckInterval)
                if !Task.isCancelled { self?.reload() }
            }
        }
        let isSameSession = rendered?.overview != nil && rendered?.sessionId == sessionId
        if isSameSession, rendered?.overview == overview, rendered?.day == today { return }
        rendered = (sessionId, overview, today)
        placeholder.isHidden = true
        splitView.isHidden = false
        if !isSameSession { shownAnswer = nil }
        view.layoutSubtreeIfNeeded()
        list.hasReader = splitView.hasTwoColumns
        list.show(overview, agent: SessionOverviewWording.agentName(for: sessionId), isSameSession: isSameSession)
        updateAnswer()
    }

    // MARK: - Answer

    private func columnsChanged() {
        list.hasReader = splitView.hasTwoColumns
        shownAnswer = nil
        updateAnswer()
    }

    private func choose(_ exchange: SessionOverview.Exchange) {
        if splitView.hasTwoColumns {
            pinnedId = exchange == rendered?.overview?.lastAnswered ? nil : exchange.id
        } else {
            pinnedId = pinnedId == exchange.id ? nil : exchange.id
        }
        updateAnswer()
    }

    /// Beside the list some answer is always open; in it, only one that was
    /// asked for.
    private var chosen: SessionOverview.Exchange? {
        guard let overview = rendered?.overview else { return nil }
        let pinned = pinnedId.flatMap { id in overview.chapters.lazy.flatMap(\.exchanges).first { $0.id == id } }
        return pinned ?? (splitView.hasTwoColumns ? overview.lastAnswered ?? overview.lastAsk : nil)
    }

    private func updateAnswer() {
        answerTask?.cancel()
        let chosen = chosen
        list.choose(chosen?.id)
        guard let chosen, let rendered else { return }
        if let shownAnswer, shownAnswer.exchange.answer?.stepId == chosen.answer?.stepId {
            return present(chosen, text: shownAnswer.text)
        }
        answerTask = Task { [weak self] in
            let text = await self?.text(of: chosen, sessionId: rendered.sessionId)
            if !Task.isCancelled { self?.present(chosen, text: text) }
        }
    }

    private func text(of exchange: SessionOverview.Exchange, sessionId: String) async -> String? {
        guard let answer = exchange.answer, let source = store.sqliteConversationSource else { return nil }
        return await loader.text(of: answer, sessionId: sessionId, source: source)
    }

    private func present(_ exchange: SessionOverview.Exchange, text: String?) {
        guard let rendered, let overview = rendered.overview else { return }
        let content = AnswerContent(
            exchange: exchange, in: overview,
            agent: SessionOverviewWording.agentName(for: rendered.sessionId), text: text
        )
        shownAnswer = content
        if splitView.hasTwoColumns { reader.show(content) } else { list.setInlineAnswer(content) }
    }

    private func copyAnswer(of exchange: SessionOverview.Exchange) {
        guard let sessionId = rendered?.sessionId else { return }
        Task {
            guard let text = await text(of: exchange, sessionId: sessionId) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    private func openInTurns(_ exchange: SessionOverview.Exchange) {
        if let sessionId = rendered?.sessionId { onTurnSelected?(sessionId, exchange.turnId) }
    }
}

#if DEBUG
extension SessionOverviewViewController {
    var listForTesting: OverviewListView { list }
    var readerForTesting: AnswerReaderView { reader }
    var splitForTesting: OverviewSplitView { splitView }
    var shownAnswerForTesting: AnswerContent? { shownAnswer }
    var isShowingOverviewForTesting: Bool { !splitView.isHidden && rendered?.overview != nil }
    var noteForTesting: String? { placeholder.isHidden ? nil : placeholderTitle.stringValue }
}
#endif
