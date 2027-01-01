//
//  FloatingSessionContext.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import SwiftUI

/// What the session is about and what it needs, in two or three lines, for a
/// session that is not open.
struct FloatingSessionFacts: View {
    let entry: OpenSessionBoard.Entry

    var body: some View {
        if let overview = entry.overview {
            VStack(alignment: .leading, spacing: 2) {
                Text(overview.subject).lineLimit(1)
                if let line = DialogueLine.summary(of: overview, agent: entry.agentName) {
                    let label = Text(line.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FloatingDialogueLine.labelColor(of: line.kind))
                    let text = Text(([line.text].filter { !$0.isEmpty } + line.items).joined(separator: " · "))
                        .foregroundStyle(line.kind == .decision ? .primary : .secondary)
                    Text("\(label)  \(text)").lineLimit(2)
                }
            }
            .font(.system(size: 12))
            .accessibilityElement(children: .combine)
        } else {
            Text(SessionOverviewWording.contextLine(for: entry))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }
}

/// Everything about one session, inside its row.
struct FloatingSessionDetail: View {
    let model: FloatingSessionsModel
    let entry: OpenSessionBoard.Entry
    let onOpenInLupen: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            FloatingSessionContext(
                model: model, entry: entry, earlierMaxHeight: 240, onOpenInLupen: onOpenInLupen
            )
            FloatingReplyArea(model: model, entry: entry)
        }
        .padding(.horizontal, 9)
        .padding(.top, 2)
        .padding(.bottom, 7)
    }
}

/// Where one session stands: its last exchanges and the work before them.
struct FloatingSessionContext: View {
    let model: FloatingSessionsModel
    let entry: OpenSessionBoard.Entry
    /// Where the earlier work starts to scroll on its own. nil in a window of
    /// its own, which scrolls as a whole.
    var earlierMaxHeight: CGFloat?
    let onOpenInLupen: (String) -> Void

    private static let currentLimit = 3
    private static let earlierLimit = 5
    private static let chapterLimit = 8

    /// What was opened or closed by hand. The rest follows `openFromStart`.
    @State private var openChapters: [ChapterList.Row.ID: Bool] = [:]
    /// nil stands for the current work.
    @State private var showsAllExchanges: Set<ChapterList.Row.ID?> = []
    @State private var showsAllChapters = false
    @State private var earlierHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let overview = entry.overview {
                heading(overview)
                current(overview)
                Divider().padding(.top, 2)
                let list = ChapterList(
                    overview, limit: Self.chapterLimit, showsAll: showsAllChapters,
                    openUntil: earlierMaxHeight == nil ? Self.currentLimit : 0
                )
                header(list.rows.isEmpty ? "No earlier work" : "Earlier")
                if let earlierMaxHeight, !list.rows.isEmpty {
                    ScrollView { chapters(list, in: overview).measured { earlierHeight = $0 } }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: min(earlierHeight, earlierMaxHeight))
                } else {
                    chapters(list, in: overview)
                }
            } else {
                HStack {
                    FloatingSessionFacts(entry: entry)
                    if entry.state == .waiting {
                        Spacer(minLength: 0)
                        FloatingSeenButton(model: model, entry: entry)
                    }
                }
                Divider()
                header("No earlier work")
            }
        }
        .font(.system(size: 12.5))
    }

    private func heading(_ overview: SessionOverview) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(overview.subject)
                .font(.system(size: 14.5, weight: .semibold))
                .lineLimit(3)
                .help(overview.subject)
                .accessibilityAddTraits(.isHeader)
            if let status = overview.status ?? overview.statusBefore.map({ "Before this: \($0)" }) {
                Text(status).foregroundStyle(.secondary).lineLimit(4)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Exchanges

    @ViewBuilder
    private func current(_ overview: SessionOverview) -> some View {
        exchange(overview.lastAsk, in: overview, stamp: nil).id(overview.lastAsk.id)
        exchanges(
            overview.chapters.last?.exchanges.dropLast() ?? [], limit: Self.currentLimit - 1,
            under: overview.lastAsk.askedAt, chapter: nil, in: overview
        )
    }

    /// Newest first.
    /// - Parameter shown: a date of the day they stand under.
    @ViewBuilder
    private func exchanges(
        _ exchanges: ArraySlice<SessionOverview.Exchange>, limit: Int, under shown: Date,
        chapter: ChapterList.Row.ID?, in overview: SessionOverview
    ) -> some View {
        // A line that says "1 more" is no shorter than the one it hides.
        let showsAll = showsAllExchanges.contains(chapter) || exchanges.count <= limit + 1
        let visible = Array(exchanges.suffix(showsAll ? exchanges.count : limit).reversed())
        let stamps = SessionOverviewWording.times(newestFirst: visible.map(\.askedAt), under: shown)
        ForEach(Array(zip(visible, stamps)), id: \.0.id) { item, stamp in
            if item != visible.first { Divider() }
            exchange(item, in: overview, stamp: stamp)
        }
        if !showsAll {
            FloatingContextButton { showsAllExchanges.insert(chapter) } label: {
                Text("\(exchanges.count - limit) more").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private func exchange(
        _ exchange: SessionOverview.Exchange, in overview: SessionOverview, stamp: SessionOverviewWording.TimeStamp?
    ) -> some View {
        FloatingExchange(
            exchange: exchange, overview: overview, agent: entry.agentName, stamp: stamp,
            seenButton: stamp == nil && entry.state == .waiting ? FloatingSeenButton(model: model, entry: entry) : nil
        ) { [model, entry] in await model.text(of: $0, in: entry) }
    }

    // MARK: - Earlier work

    private func header(_ title: String) -> some View {
        HStack {
            Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            Spacer()
            if model.canOpenInLupen(entry) {
                Button("Open in Lupen") { onOpenInLupen(entry.scopedSessionId) }
                    .buttonStyle(.link)
            }
        }
        .font(.system(size: 11.5))
    }

    private func chapters(_ list: ChapterList, in overview: SessionOverview) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            let bareIds = Set(list.rows.filter { openChapters[$0.id] == nil && list.isBare($0) }.map(\.id))
            ForEach(Array(list.rows.enumerated()), id: \.element.id) { index, row in
                let isOpen = openChapters[row.id] ?? list.openFromStart.contains(row.id)
                let isBare = bareIds.contains(row.id)
                if !isBare {
                    FloatingChapterLine(row: row, isOpen: isOpen) { openChapters[row.id] = !isOpen }
                        // Days stand apart, so the eye finds one without reading.
                        .padding(.top, row.day != nil && index > 0 ? 5 : 0)
                } else if index > 0, bareIds.contains(list.rows[index - 1].id) {
                    Divider()
                }
                if isOpen {
                    if let status = row.chapter.status {
                        FloatingDayLine(day: nil) { Text(status).foregroundStyle(.secondary) }
                    }
                    exchanges(
                        row.chapter.exchanges[...], limit: Self.earlierLimit,
                        under: isBare && row.day != nil ? .distantPast : row.chapter.lastAskedAt,
                        chapter: row.id, in: overview
                    )
                }
            }
            if list.hiddenCount > 0 {
                FloatingContextButton { showsAllChapters = true } label: {
                    FloatingDayLine(day: nil) {
                        Text("\(list.hiddenCount) more").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A local reading marker, independent of terminal permissions and replies.
private struct FloatingSeenButton: View {
    let model: FloatingSessionsModel
    let entry: OpenSessionBoard.Entry

    var body: some View {
        let seen = model.isSeen(entry)
        let action = seen ? "Mark as Unseen" : "Mark as Seen"
        Button { model.toggleSeen(entry) } label: {
            HStack(spacing: 4) {
                Image(systemName: seen ? "eye.fill" : "eye")
                ViewThatFits(in: .horizontal) {
                    Text(seen ? "Seen" : action).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(seen ? Color.secondary : Color.primary)
            .padding(.horizontal, 6)
            .frame(minHeight: 19)
            .background(.primary.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(seen ? "Mark as Unseen" : "Mark as Seen in Lupen without replying or granting permission")
        .accessibilityLabel(action)
        .accessibilityHint("Changes the badge only. No reply or approval is sent.")
    }
}

// MARK: - One exchange

/// What was asked and answered, and all of the answer once it is opened. The
/// last exchange is a tinted block headed by the state of the session.
private struct FloatingExchange: View {
    let exchange: SessionOverview.Exchange
    let overview: SessionOverview
    let agent: String
    /// nil for the last one.
    let stamp: SessionOverviewWording.TimeStamp?
    let seenButton: FloatingSeenButton?
    let load: (SessionOverview.Answer) async -> String?

    @State private var isOpen = false

    private var canOpen: Bool {
        // The last ask has room for more lines.
        exchange.answer?.hasMore == true || exchange.commits.count > 1
            || stamp != nil && DialogueLine.isLong(ask: exchange.ask)
    }

    var body: some View {
        let lines = DialogueLine.lines(of: exchange, in: overview, agent: agent)
        let isShown = isOpen && canOpen
        let showsAnswer = isShown && (exchange.answer != nil || !exchange.commits.isEmpty)
        let head = lines.prefix { $0.kind == .question || $0.kind == .ask }
        let answer = showsAnswer ? [] : lines.filter { $0.kind == .answer }
        let rest = lines.dropFirst(head.count).filter { $0.kind != .answer && !(showsAnswer && $0.kind == .commits) }
        let askLimit = isShown ? nil : stamp == nil ? 5 : 2
        if let stamp {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    if let day = stamp.day { Text(day) }
                    Text(stamp.clock)
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.top, 4)
                .frame(width: 34, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    let shown = self.lines(Array(head) + answer + (showsAnswer ? [] : rest), askLimit: askLimit)
                    if canOpen {
                        FloatingContextButton(isOpen: isShown, hint: "Shows all of it") { isOpen.toggle() } label: {
                            shown
                        }
                    } else {
                        shown.accessibilityElement(children: .combine)
                    }
                    if showsAnswer {
                        fullAnswer
                        self.lines(rest, askLimit: askLimit)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(SessionOverviewWording.stateName(overview.state, waiting: overview.waiting))
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.session(overview.state))
                    Text((overview.state == .working ? "since " : "") + SessionOverviewWording.time(overview.stateSince))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if let seenButton {
                        Spacer(minLength: 0)
                        seenButton
                    }
                }
                .font(.system(size: 11.5))
                .padding(.leading, FloatingDialogueLine.inset)
                .padding(.bottom, 2)
                self.lines(Array(head) + answer, askLimit: askLimit)
                if canOpen {
                    FloatingDialogueLayout(hasLabel: isShown) {
                        Text(isShown ? agent : "")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Button(isShown ? "Hide full answer" : "Show full answer") { isOpen.toggle() }
                            .buttonStyle(.link)
                            .focusEffectDisabled()
                            .font(.system(size: 12))
                    }
                    .padding(.horizontal, FloatingDialogueLine.inset)
                }
                if showsAnswer { fullAnswer }
                self.lines(rest, askLimit: askLimit)
            }
            .padding(.vertical, 7)
            .padding(.leading, 6)
            .padding(.trailing, 5)
            .background(Color.session(overview.state).opacity(0.1))
            .overlay(alignment: .leading) { Color.session(overview.state).frame(width: 3) }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func lines(_ lines: [DialogueLine], askLimit: Int?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) {
                FloatingDialogueLine(line: $0.element, askLimit: askLimit)
            }
        }
    }

    private var fullAnswer: some View {
        FloatingAnswer(exchange: exchange, load: load)
            .padding(.leading, 11)
            .overlay(alignment: .leading) { Color(nsColor: .separatorColor).frame(width: 2) }
            .padding(.leading, FloatingDialogueLine.inset)
            .padding(.trailing, 4)
            .padding(.vertical, 5)
    }
}

/// `You | what was asked`. What the user said has a band.
private struct FloatingDialogueLine: View {
    let line: DialogueLine
    /// nil shows all of it.
    let askLimit: Int?

    static let inset: CGFloat = 7

    static func labelColor(of kind: DialogueLine.Kind) -> Color {
        switch kind {
        case .ask: Color(nsColor: SessionOverviewWording.askColor)
        case .decision: .session(.waiting)
        case .stopped: .session(.stopped)
        case .question, .answer, .next, .commits: .secondary
        }
    }

    private var limit: Int? {
        switch line.kind {
        case .question: 2
        case .ask: askLimit
        case .answer: 3
        case .decision, .next, .stopped: 4 + line.items.count
        case .commits: 1
        }
    }

    private var isStrong: Bool {
        switch line.kind {
        case .question, .answer, .commits: false
        // Bold is hard to read at length.
        case .ask: askLimit != nil || !DialogueLine.isLong(ask: line.text)
        case .decision, .next, .stopped: true
        }
    }

    var body: some View {
        FloatingDialogueLayout {
            Text(line.label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Self.labelColor(of: line.kind))
                .lineLimit(1)
            Text(line.allText)
                .fontWeight(isStrong ? .semibold : .regular)
                .foregroundStyle(line.kind == .question || line.kind == .commits ? .secondary : .primary)
                .lineSpacing(2)
                .lineLimit(limit)
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, line.kind == .ask ? 4 : 1)
        .background {
            if line.kind == .ask {
                RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: SessionOverviewWording.askBandColor))
            }
        }
        .help(line.allText)
    }
}

/// A label beside its text or, where that leaves too little room, above it.
private struct FloatingDialogueLayout: Layout {
    var hasLabel = true

    private static let labelWidth: CGFloat = 84
    private static let widthForColumns: CGFloat = 300

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.map { $0.isFinite ? $0 : 400 } ?? 400
        return CGSize(width: width, height: places(in: width, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let places = places(in: bounds.width, subviews)
        for (subview, place) in zip(subviews, [places.label, places.text]) {
            subview.place(
                at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY),
                proposal: ProposedViewSize(width: place.width, height: nil)
            )
        }
    }

    private func places(in width: CGFloat, _ subviews: Subviews) -> (label: CGRect, text: CGRect, height: CGFloat) {
        guard subviews.count == 2 else { return (.zero, .zero, 0) }
        let label = subviews[0], text = subviews[1]
        if width < Self.widthForColumns {
            let proposal = ProposedViewSize(width: width, height: nil)
            let labelHeight = hasLabel ? label.sizeThatFits(proposal).height : 0
            let textHeight = text.sizeThatFits(proposal).height
            return (
                CGRect(x: 0, y: 0, width: width, height: labelHeight),
                CGRect(x: 0, y: labelHeight, width: width, height: textHeight), labelHeight + textHeight
            )
        }
        let labelProposal = ProposedViewSize(width: Self.labelWidth, height: nil)
        let textProposal = ProposedViewSize(width: width - Self.labelWidth, height: nil)
        let labelBaseline = label.dimensions(in: labelProposal)[.firstTextBaseline]
        let textBaseline = text.dimensions(in: textProposal)[.firstTextBaseline]
        let baseline = max(labelBaseline, textBaseline)
        let labelFrame = CGRect(
            x: 0, y: baseline - labelBaseline, width: Self.labelWidth, height: label.sizeThatFits(labelProposal).height
        )
        let textFrame = CGRect(
            x: Self.labelWidth, y: baseline - textBaseline, width: width - Self.labelWidth,
            height: text.sizeThatFits(textProposal).height
        )
        return (labelFrame, textFrame, max(labelFrame.maxY, textFrame.maxY))
    }
}

/// All of an answer. Its beginning stands in until the rest is read.
private struct FloatingAnswer: View {
    let exchange: SessionOverview.Exchange
    let load: (SessionOverview.Answer) async -> String?

    @State private var text: String?

    var body: some View {
        Group {
            if text == nil, let answer = exchange.answer, !answer.opening.isEmpty {
                Text(answer.opening)
            } else {
                AnswerBody(text: text, commits: exchange.commits)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: exchange.answer?.stepId) {
            if let answer = exchange.answer { text = await load(answer) }
        }
    }

    private struct AnswerBody: NSViewRepresentable {
        let text: String?
        let commits: [Commit]

        func makeNSView(context: Context) -> AnswerBodyView { AnswerBodyView() }

        func updateNSView(_ view: AnswerBodyView, context: Context) { view.show(text: text, commits: commits) }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: AnswerBodyView, context: Context) -> CGSize? {
            guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
            return CGSize(width: width, height: nsView.fit(width: width))
        }
    }
}

// MARK: - Lines of earlier work

/// The day on the left, so that every subject starts at the same edge.
private struct FloatingDayLine<Content: View>: View {
    let day: Date?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(day.map { SessionOverviewWording.dayName($0) } ?? "")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 56, alignment: .leading)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// `Yesterday | what the work was about | 3 commits`
private struct FloatingChapterLine: View {
    let row: ChapterList.Row
    let isOpen: Bool
    let onToggle: () -> Void

    var body: some View {
        let isNamedBelow = isOpen && row.chapter.isNamedByOnlyAsk
        FloatingContextButton(isOpen: isOpen, action: onToggle) {
            FloatingDayLine(day: row.day) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(isNamedBelow ? SessionOverviewWording.count(1, "prompt") : row.chapter.subject)
                        .fontWeight(isOpen && !isNamedBelow ? .semibold : .regular)
                        .foregroundStyle(isNamedBelow ? .secondary : .primary)
                        .lineLimit(isOpen ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !row.chapter.commits.isEmpty, !isNamedBelow {
                        Text(SessionOverviewWording.count(row.chapter.commits.count, "commit"))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
            }
        }
    }
}

/// A line that opens something when it is clicked.
private struct FloatingContextButton<Label: View>: View {
    /// nil when it does not open and close.
    var isOpen: Bool?
    var hint = ""
    let action: () -> Void
    @ViewBuilder let label: Label

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            label
                .contentShape(Rectangle())
                .background {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(isHovered ? 0.07 : 0))
                        .padding(.horizontal, -4)
                        .padding(.vertical, -2)
                }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovered = $0 }
        .accessibilityValue(isOpen.map { $0 ? "Expanded" : "Collapsed" } ?? "")
        // Without one, the tooltips of its lines are read after the lines.
        .accessibilityHint(hint)
    }
}
