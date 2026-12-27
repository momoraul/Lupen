//
//  OverviewListView.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import AppKit

/// What the session is about, its last exchanges and the work before them.
///
/// The list takes the keyboard, not its rows: they are made again whenever
/// the session goes on, and the cursor has to stay.
final class OverviewListView: NSView, WidthFitting {

    enum RowID: Hashable {
        case exchange(SessionOverview.Exchange.ID)
        case chapter(ChapterList.Row.ID)
        /// nil for those of the current work.
        case moreExchanges(ChapterList.Row.ID?)
        case moreChapters
    }

    var onChoose: ((SessionOverview.Exchange) -> Void)?
    var onOpenInTurns: ((SessionOverview.Exchange) -> Void)?
    var onCopyAnswer: ((SessionOverview.Exchange) -> Void)?
    /// Space reads on in the answer next to the list.
    var onPage: ((_ up: Bool) -> Void)?

    /// Whether the answer is read beside the list, not in it.
    var hasReader = false {
        didSet { if oldValue != hasReader { rebuild(keepingPlace: true) } }
    }

    private(set) var chosenId: SessionOverview.Exchange.ID?
    private var cursor: RowID?
    /// A click shows what it chose. The outline is for moving on by key.
    private var isUsingKeyboard = false

    private var overview: SessionOverview?
    private var agent = ""
    private var rows: [(id: RowID?, view: OverviewRow)] = []
    private var inlineAnswer: OverviewInlineAnswerRow?

    /// What was opened or closed by hand. The rest follows `openFromStart`.
    private var openChapters: [ChapterList.Row.ID: Bool] = [:]
    private var showsAllExchanges: Set<ChapterList.Row.ID?> = []
    private var showsAllChapters = false

    private static let insets = NSEdgeInsets(top: 18, left: 18, bottom: 24, right: 14)
    /// Longer lines are hard to follow back to their start.
    private static let maximumWidth: CGFloat = 760
    private static let currentLimit = 4
    private static let earlierLimit = 5
    private static let chapterLimit = 12

    init() {
        super.init(frame: .zero)
        focusRingType = .none
        setAccessibilityRole(.group)
        setAccessibilityLabel("Conversation")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // MARK: - Content

    /// - Parameter isSameSession: keeps what was opened, and what is in view.
    func show(_ overview: SessionOverview, agent: String, isSameSession: Bool) {
        if !isSameSession {
            openChapters = [:]
            showsAllExchanges = []
            showsAllChapters = false
            cursor = nil
            inlineAnswer = nil
        }
        self.overview = overview
        self.agent = agent
        rebuild(keepingPlace: isSameSession)
    }

    func choose(_ id: SessionOverview.Exchange.ID?) {
        chosenId = id
        if inlineAnswer != nil, id == nil || hasReader { setInlineAnswer(nil) }
        updateMarks()
    }

    /// - Parameter content: nil to close it.
    func setInlineAnswer(_ content: AnswerContent?) {
        guard let content else {
            guard inlineAnswer != nil else { return }
            inlineAnswer = nil
            return rebuild(keepingPlace: true)
        }
        let isNew = inlineAnswer == nil
        let row = inlineAnswer ?? OverviewInlineAnswerRow()
        row.header.onOpenInTurns = { [weak self] in self?.onOpenInTurns?(content.exchange) }
        row.show(content)
        inlineAnswer = row
        rebuild(keepingPlace: true)
        if isNew { reveal(.exchange(content.exchange.id)) }
    }

    private func rebuild(keepingPlace: Bool) {
        guard let overview else { return }
        let place = keepingPlace ? firstVisibleRow : nil
        rows.forEach { $0.view.removeFromSuperview() }
        rows = []
        addHeading(of: overview)
        addCurrent(of: overview)
        addEarlier(of: overview)
        rows.forEach { addSubview($0.view) }
        updateMarks()
        (enclosingScrollView as? OverviewScrollView)?.refit()
        restore(place, resetting: !keepingPlace)
    }

    private func add(_ view: OverviewRow, id: RowID? = nil, spacing: CGFloat = 0) {
        view.spacingAbove = spacing
        rows.append((id, view))
    }

    private func addHeading(of overview: SessionOverview) {
        var texts = [OverviewRowStyle.text(overview.subject, font: OverviewRowStyle.headingFont, color: .labelColor)]
        let status = overview.status ?? overview.statusBefore.map { "Before this: \($0)" }
        if let status {
            texts.append(OverviewRowStyle.text(status, font: OverviewRowStyle.bodyFont, color: .secondaryLabelColor))
        }
        let heading = OverviewTextRow(texts, firstTextLines: 3)
        heading.toolTip = overview.subject
        add(heading)
    }

    private func addCurrent(of overview: SessionOverview) {
        guard let current = overview.chapters.last else { return }
        let last = overview.lastAsk
        let isWorking = overview.state == .working
        let row = OverviewExchangeRow(
            exchange: last, lines: lines(of: last, in: overview), isOpen: isOpenInList(last),
            hint: hasReader || last.answer?.hasMore != true
                ? nil : isOpenInList(last) ? "Hide full answer" : "Show full answer",
            header: .init(
                state: overview.state,
                name: SessionOverviewWording.stateName(overview.state, waiting: overview.waiting),
                detail: "\(isWorking ? "since " : "")\(SessionOverviewWording.time(overview.stateSince))"
            )
        )
        add(row, for: last, spacing: 12)
        addExchanges(
            current.exchanges.dropLast(), limit: Self.currentLimit - 1, under: last.askedAt, chapter: nil, spacing: 6
        )
    }

    private func addEarlier(of overview: SessionOverview) {
        let list = ChapterList(
            overview, limit: Self.chapterLimit, showsAll: showsAllChapters, openUntil: Self.currentLimit
        )
        guard !list.rows.isEmpty else { return }
        let title = NSMutableAttributedString(attributedString: OverviewRowStyle.text(
            "Earlier", font: OverviewRowStyle.strongFont, color: .labelColor
        ))
        let prompts = overview.exchangeCount - (overview.chapters.last?.exchanges.count ?? 0)
        title.append(OverviewRowStyle.text(
            "   \(SessionOverviewWording.count(prompts, "prompt"))",
            font: OverviewRowStyle.detailFont, color: .secondaryLabelColor
        ))
        add(OverviewTextRow([title]), spacing: 20)

        var isAfterOpen = false, isAfterBare = false
        for (index, row) in list.rows.enumerated() {
            if openChapters[row.id] == nil, list.isBare(row) {
                addExchanges(
                    row.chapter.exchanges[...], limit: Self.earlierLimit,
                    under: row.day == nil ? row.chapter.lastAskedAt : .distantPast, chapter: row.id,
                    spacing: isAfterBare ? 0 : 2, isAfterAnother: isAfterBare
                )
                (isAfterOpen, isAfterBare) = (true, true)
                continue
            }
            isAfterBare = false
            let isOpen = openChapters[row.id] ?? list.openFromStart.contains(row.id)
            let view = OverviewChapterRow(row: row, isExpanded: isOpen)
            view.onClick = { [weak self] _ in self?.click(.chapter(row.id)) }
            // Days stand apart, so the eye finds one without reading.
            add(view, id: .chapter(row.id), spacing: index == 0 ? 4 : row.day != nil || isAfterOpen ? 9 : 0)
            isAfterOpen = isOpen
            guard isOpen else { continue }
            if let status = row.chapter.status {
                add(OverviewTextRow(
                    [OverviewRowStyle.text(status, font: OverviewRowStyle.bodyFont, color: .secondaryLabelColor)],
                    leading: OverviewChapterRow.textLeading
                ))
            }
            addExchanges(
                row.chapter.exchanges[...], limit: Self.earlierLimit, under: row.chapter.lastAskedAt,
                chapter: row.id, spacing: 2
            )
        }
        if list.hiddenCount > 0 {
            let more = OverviewMoreRow(count: list.hiddenCount, leading: OverviewChapterRow.textLeading)
            more.onClick = { [weak self] _ in self?.click(.moreChapters) }
            add(more, id: .moreChapters)
        }
    }

    /// Newest first.
    /// - Parameter shown: a date of the day they stand under.
    private func addExchanges(
        _ exchanges: ArraySlice<SessionOverview.Exchange>, limit: Int, under shown: Date,
        chapter: ChapterList.Row.ID?, spacing: CGFloat, isAfterAnother: Bool = false
    ) {
        guard let overview else { return }
        // A line that says "1 more" is no shorter than the one it hides.
        let showsAll = showsAllExchanges.contains(chapter) || exchanges.count <= limit + 1
        let visible = Array(exchanges.suffix(showsAll ? exchanges.count : limit).reversed())
        let stamps = SessionOverviewWording.times(newestFirst: visible.map(\.askedAt), under: shown)
        for (index, (exchange, stamp)) in zip(visible, stamps).enumerated() {
            let row = OverviewExchangeRow(
                exchange: exchange, lines: lines(of: exchange, in: overview), isOpen: isOpenInList(exchange),
                stamp: stamp
            )
            row.hasSeparator = index > 0 || isAfterAnother
            add(row, for: exchange, spacing: index == 0 ? spacing : 0)
        }
        guard !showsAll else { return }
        let more = OverviewMoreRow(
            count: exchanges.count - limit, leading: OverviewExchangeRow.linesLeading + DialogueLinesView.inset
        )
        more.onClick = { [weak self] _ in self?.click(.moreExchanges(chapter)) }
        add(more, id: .moreExchanges(chapter))
    }

    private func add(_ row: OverviewExchangeRow, for exchange: SessionOverview.Exchange, spacing: CGFloat) {
        let id = RowID.exchange(exchange.id)
        row.onClick = { [weak self] clicks in
            guard let self else { return }
            window?.makeFirstResponder(self)
            isUsingKeyboard = false
            cursor = id
            if clicks == 2 { onOpenInTurns?(exchange) } else if clicks == 1 { onChoose?(exchange) }
            updateMarks()
        }
        row.makeMenu = { [weak self] in self?.menu(for: exchange) ?? NSMenu() }
        row.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Open in Turns") { [weak self] in
            self?.onOpenInTurns?(exchange)
            return true
        }])
        add(row, id: id, spacing: spacing)
        if isOpenInList(exchange), let inlineAnswer { add(inlineAnswer) }
    }

    private func isOpenInList(_ exchange: SessionOverview.Exchange) -> Bool {
        !hasReader && inlineAnswer != nil && chosenId == exchange.id
    }

    /// Without what the open answer below them says in full.
    private func lines(of exchange: SessionOverview.Exchange, in overview: SessionOverview) -> [DialogueLine] {
        let isOpen = isOpenInList(exchange)
        return DialogueLine.lines(of: exchange, in: overview, agent: agent)
            .filter { !isOpen || ($0.kind != .answer && $0.kind != .commits) }
    }

    // MARK: - Layout

    func fit(width: CGFloat) -> CGFloat {
        let insets = Self.insets
        let rowWidth = min(Self.maximumWidth, max(100, width - insets.left - insets.right))
        var y = insets.top
        for (index, row) in rows.enumerated() {
            if index > 0 { y += row.view.spacingAbove }
            row.view.frame = NSRect(x: insets.left, y: y, width: rowWidth, height: row.view.fit(width: rowWidth))
            row.view.needsDisplay = true
            y = row.view.frame.maxY
        }
        return y + insets.bottom
    }

    /// The row at the top of what is in view, and how much of it is above.
    private var firstVisibleRow: (id: RowID, offset: CGFloat)? {
        guard let top = enclosingScrollView?.contentView.bounds.minY, top > 0 else { return nil }
        for case (let id?, let view) in rows where view.frame.maxY > top { return (id, top - view.frame.minY) }
        return nil
    }

    private func restore(_ place: (id: RowID, offset: CGFloat)?, resetting: Bool) {
        guard let scrollView = enclosingScrollView else { return }
        if let place, let view = rows.first(where: { $0.id == place.id })?.view {
            // A clip view scrolls past the end of what it shows when told to.
            let clip = scrollView.contentView
            clip.scroll(to: clip.constrainBoundsRect(
                NSRect(origin: NSPoint(x: 0, y: view.frame.minY + place.offset), size: clip.bounds.size)
            ).origin)
        } else if resetting {
            scrollView.contentView.scroll(to: .zero)
        }
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func reveal(_ id: RowID) {
        guard let view = rows.first(where: { $0.id == id })?.view else { return }
        // The first row brings the heading back with it.
        let isFirst = rows.first { $0.id != nil }?.id == id
        view.scrollToVisible(NSRect(
            x: 0, y: isFirst ? -view.frame.minY : -8, width: 1, height: view.bounds.height + (isFirst ? view.frame.minY : 16)
        ))
    }

    // MARK: - Actions

    private func menu(for exchange: SessionOverview.Exchange) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("Open in Turns") { [weak self] in self?.onOpenInTurns?(exchange) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Copy Prompt") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(exchange.ask, forType: .string)
        })
        if exchange.answer != nil {
            menu.addItem(ClosureMenuItem("Copy Answer") { [weak self] in self?.onCopyAnswer?(exchange) })
        }
        return menu
    }

    private func click(_ id: RowID) {
        window?.makeFirstResponder(self)
        isUsingKeyboard = false
        activate(id)
    }

    /// Opens or closes a line that stands for others.
    private func activate(_ id: RowID, opening: Bool? = nil) {
        cursor = id
        switch id {
        case .exchange:
            return
        case .chapter(let chapter):
            let isOpen = isChapterOpen(chapter)
            guard opening != isOpen else { return }
            openChapters[chapter] = !isOpen
        case .moreExchanges(let chapter):
            cursor = previousCursor
            showsAllExchanges.insert(chapter)
        case .moreChapters:
            cursor = previousCursor
            showsAllChapters = true
        }
        rebuild(keepingPlace: true)
        if let cursor { reveal(cursor) }
    }

    private func isChapterOpen(_ id: ChapterList.Row.ID) -> Bool {
        guard let overview else { return false }
        return openChapters[id] ?? ChapterList(
            overview, limit: Self.chapterLimit, showsAll: showsAllChapters, openUntil: Self.currentLimit
        ).openFromStart.contains(id)
    }

    // MARK: - Keyboard

    private var cursorRows: [RowID] { rows.compactMap(\.id) }

    private var previousCursor: RowID? {
        let ids = cursorRows
        guard let index = cursor.flatMap(ids.firstIndex(of:)), index > 0 else { return ids.first }
        return ids[index - 1]
    }

    private var cursorExchange: SessionOverview.Exchange? {
        guard let cursor else { return nil }
        return (rows.first { $0.id == cursor }?.view as? OverviewExchangeRow)?.exchange
    }

    override var acceptsFirstResponder: Bool { overview != nil }

    override func becomeFirstResponder() -> Bool {
        if cursor == nil || !cursorRows.contains(where: { $0 == cursor }) {
            cursor = chosenId.map(RowID.exchange).flatMap { cursorRows.contains($0) ? $0 : nil } ?? cursorRows.first
        }
        // Tab, or full keyboard access.
        isUsingKeyboard = window?.currentEvent?.type == .keyDown
        DispatchQueue.main.async { [weak self] in self?.updateMarks() }
        return true
    }

    override func resignFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.updateMarks() }
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        let names = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification]
        if let window { names.forEach { center.removeObserver(self, name: $0, object: window) } }
        if let newWindow {
            names.forEach { center.addObserver(self, selector: #selector(windowKeyChanged), name: $0, object: newWindow) }
        }
    }

    @objc private func windowKeyChanged() { updateMarks() }

    private func updateMarks() {
        let hasKeyboard = isUsingKeyboard && window?.isKeyWindow == true && window?.firstResponder === self
        for case (let id?, let view as OverviewClickableRow) in rows {
            view.hasCursor = hasKeyboard && id == cursor
            if case .exchange(let exchange) = id { view.isChosen = exchange == chosenId }
        }
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            return super.keyDown(with: event)
        }
        isUsingKeyboard = true
        switch event.specialKey {
        case .upArrow: moveCursor(by: -1)
        case .downArrow: moveCursor(by: 1)
        case .rightArrow: setCursorRow(open: true)
        case .leftArrow: setCursorRow(open: false)
        case .carriageReturn, .enter: activateCursorRow(opensTurns: true)
        default:
            if event.charactersIgnoringModifiers == " " {
                if hasReader, cursorExchange != nil {
                    onPage?(event.modifierFlags.contains(.shift))
                } else {
                    activateCursorRow(opensTurns: false)
                }
            } else {
                super.keyDown(with: event)
            }
        }
    }

    private func moveCursor(by distance: Int) {
        let ids = cursorRows
        guard !ids.isEmpty else { return }
        let index = cursor.flatMap(ids.firstIndex(of:)).map { min(max($0 + distance, 0), ids.count - 1) } ?? 0
        cursor = ids[index]
        if hasReader, let exchange = cursorExchange, exchange.id != chosenId { onChoose?(exchange) }
        updateMarks()
        reveal(ids[index])
        NSAccessibility.post(
            element: rows.first { $0.id == cursor }?.view ?? self, notification: .focusedUIElementChanged
        )
    }

    private func setCursorRow(open: Bool) {
        if let exchange = cursorExchange {
            // Beside the list the answer is open already.
            if !hasReader, (chosenId == exchange.id) != open { onChoose?(exchange) }
        } else if let cursor {
            if case .chapter = cursor { activate(cursor, opening: open) } else if open { activate(cursor) }
        }
    }

    private func activateCursorRow(opensTurns: Bool) {
        guard let exchange = cursorExchange else {
            if let cursor { activate(cursor) }
            return
        }
        if opensTurns { onOpenInTurns?(exchange) } else { onChoose?(exchange) }
    }

    #if DEBUG
    var rowsForTesting: [OverviewRow] { rows.map(\.view) }
    var cursorForTesting: RowID? { cursor }
    var inlineAnswerForTesting: OverviewInlineAnswerRow? { inlineAnswer }
    #endif
}

private final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func runAction() { run() }
}
