//
//  FloatingSessionsView.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import SwiftUI

/// The list: every open session at the chosen level.
struct FloatingSessionsView: View {
    let model: FloatingSessionsModel
    let resizeHint: ResizeHint
    let onContentHeight: (CGFloat) -> Void
    let onCountsWidth: (CGFloat) -> Void
    let onCountsClick: () -> Void
    let onOpenInLupen: (String) -> Void
    let onHide: () -> Void

    @State private var drag: RowDrag?
    @State private var layout = ListLayout()
    @State private var scrollPosition = ScrollPosition()

    private nonisolated static let viewport = "viewport"
    /// One curve for everything that moves, so a dropped row and the rows
    /// that made room for it arrive together.
    private static let moveAnimation = Animation.easeInOut(duration: 0.18)

    var body: some View {
        Group {
            if model.isCollapsed {
                FloatingSessionsCounts(model: model, onClick: onCountsClick, onHide: onHide)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { onCountsWidth($0) }
            } else {
                expanded
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .floatingChrome(resizeHint: resizeHint)
        .onChange(of: model.entries, initial: true) { model.entriesChanged() }
        .task(id: drag?.id) { await scrollWhileDragging() }
    }

    private var expanded: some View {
        VStack(spacing: 0) {
            FloatingSessionsHeader(model: model, onHide: onHide)
                .focusEffectDisabled()
            Divider()
            ScrollViewReader { scroller in
                ScrollView {
                    list
                        .padding(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { onContentHeight($0) }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollPosition($scrollPosition)
                .onScrollGeometryChange(for: ScrollGeometry.self, of: \.self) { layout.scroll = $1 }
                .coordinateSpace(.named(Self.viewport))
                .onChange(of: model.expandedId) { _, id in
                    guard let id, model.level != .status else { return }
                    withAnimation(.easeOut(duration: 0.15)) { scroller.scrollTo(id) }
                }
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        if let entries = model.entries {
            if entries.isEmpty {
                message("No open Claude Code sessions")
            } else {
                let labels = model.labels
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    VStack(spacing: 0) {
                        ForEach(entries) { entry in
                            VStack(spacing: 0) {
                                if model.level == .detail, entry.id != entries.first?.id { Divider() }
                                FloatingSessionRow(
                                    model: model, entry: entry, label: labels[entry.id], now: timeline.date,
                                    onOpenInLupen: onOpenInLupen
                                )
                            }
                            .background {
                                if drag?.id == entry.id {
                                    RoundedRectangle(cornerRadius: 7).fill(Color.floatingCard)
                                        .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                                }
                            }
                            .offset(y: drag?.id == entry.id ? drag?.offset ?? 0 : 0)
                            .offset(y: displacement(of: entry.id))
                            .animation(Self.moveAnimation, value: displacement(of: entry.id))
                            // After the offsets, so a moved row is measured where it belongs.
                            .onGeometryChange(for: CGRect.self) {
                                $0.frame(in: .named(Self.viewport))
                            } action: {
                                layout.rows[entry.id] = $0
                            }
                            .zIndex(drag?.id == entry.id ? 1 : 0)
                            .highPriorityGesture(dragGesture(for: entry.id), including: gestureMask(for: entry.id))
                            .accessibilityAction(named: "Move Up") { model.move(entry.id, by: -1) }
                            .accessibilityAction(named: "Move Down") { model.move(entry.id, by: 1) }
                            .id(entry.id)
                        }
                    }
                    .animation(Self.moveAnimation, value: entries.map(\.id))
                }
            }
        } else {
            message(model.isUnreadable ? "Can’t read the open sessions" : "Reading the open sessions…")
        }
    }

    // MARK: - Dragging a row

    private struct RowDrag {
        let id: String
        /// From the top of the row to the pointer.
        let grip: CGFloat
        var pointerY: CGFloat
        var offset: CGFloat = 0
        var landing: SessionArrangement.Landing?
    }

    /// Kept out of the view state: it changes with every scrolled point and
    /// only matters while a row is dragged.
    private final class ListLayout {
        var rows: [String: CGRect] = [:]
        var scroll: ScrollGeometry?
    }

    /// In a row with a text box, dragging selects text.
    private func gestureMask(for id: String) -> GestureMask {
        model.titleEdit?.id == id || model.expandedId == id && model.level != .status ? .subviews : .all
    }

    private func dragGesture(for id: String) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.viewport))
            .onChanged { value in
                if drag == nil, let row = layout.rows[id] {
                    drag = RowDrag(id: id, grip: value.startLocation.y - row.minY, pointerY: value.location.y)
                }
                drag?.pointerY = value.location.y
                updateDrag()
            }
            .onEnded { _ in
                withAnimation(Self.moveAnimation) {
                    if let drag, let landing = drag.landing { model.move(drag.id, before: landing.nextId) }
                    drag = nil
                }
            }
    }

    private func updateDrag() {
        guard var drag, let row = layout.rows[drag.id] else { return }
        drag.offset = drag.pointerY - drag.grip - row.minY
        drag.landing = SessionArrangement.landing(of: drag.id, atY: drag.pointerY, rows: rows)
        self.drag = drag
    }

    private var rows: [(id: String, frame: CGRect)] {
        (model.entries ?? []).compactMap { entry in layout.rows[entry.id].map { (entry.id, $0) } }
    }

    /// Rows between the dragged one and its landing make room for it.
    private func displacement(of id: String) -> CGFloat {
        guard let drag, let landing = drag.landing, let height = layout.rows[drag.id]?.height,
              let ids = model.entries?.map(\.id),
              let index = ids.firstIndex(of: id), let from = ids.firstIndex(of: drag.id) else { return 0 }
        let to = landing.nextId.flatMap { ids.firstIndex(of: $0) } ?? ids.count
        if from < index, index < to { return -height }
        if to <= index, index < from { return height }
        return 0
    }

    /// The list scrolls while a row is held near its top or bottom.
    private func scrollWhileDragging() async {
        let edge: CGFloat = 24
        while drag != nil, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            guard let pointerY = drag?.pointerY, let scroll = layout.scroll else { continue }
            let height = scroll.containerSize.height
            let speed = pointerY < edge ? pointerY - edge : max(pointerY - (height - edge), 0)
            let end = max(scroll.contentSize.height - height, 0)
            let y = min(max(scroll.contentOffset.y + speed / 3, 0), end)
            guard abs(y - scroll.contentOffset.y) > 0.5 else { continue }
            scrollPosition.scrollTo(y: y)
            updateDrag()
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
    }
}

/// One session beside the list, so the status-only list never moves.
struct FloatingSessionCard: View {
    let model: FloatingSessionsModel
    let resizeHint: ResizeHint
    let onContentHeight: (CGFloat) -> Void
    let onOpenInLupen: (String) -> Void

    private enum Part { case title, context, reply }

    @State private var heights: [Part: CGFloat] = [:]

    var body: some View {
        VStack(spacing: 0) {
            if let entry = model.expandedEntry {
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    VStack(spacing: 0) {
                        Button { model.toggle(entry.id) } label: {
                            FloatingSessionTitle(
                                model: model, entry: entry, label: model.labels[entry.id], now: timeline.date
                            )
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .help("Close")
                        .padding([.horizontal, .top], 3)
                        .measured { heights[.title] = $0 }
                        ScrollView {
                            FloatingSessionContext(entry: entry, onOpenInLupen: onOpenInLupen)
                                .padding(.horizontal, 12)
                                .padding(.top, 2)
                                .padding(.bottom, 8)
                                .measured { heights[.context] = $0 }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        // Another session starts at its top.
                        .id(entry.id)
                    }
                }
                FloatingReplyArea(model: model, entry: entry)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .top) { Divider() }
                    .measured { heights[.reply] = $0 }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .floatingChrome(resizeHint: resizeHint)
        .onChange(of: heights) { onContentHeight(heights.values.reduce(0, +)) }
    }
}

private extension View {
    /// Reports the height the view wants, whatever it is given.
    func measured(_ report: @escaping (CGFloat) -> Void) -> some View {
        fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { report($0) }
    }
}

private extension View {
    func floatingChrome(resizeHint: ResizeHint) -> some View {
        let shape = RoundedRectangle(cornerRadius: FloatingSessionsMetrics.cornerRadius, style: .continuous)
        return background(Color.floatingBackground.opacity(0.97))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
            .overlay(ResizeHintOutline(hint: resizeHint))
    }
}

// MARK: - Header

private struct FloatingSessionsHeader: View {
    let model: FloatingSessionsModel
    let onHide: () -> Void

    var body: some View {
        // A narrow window has room for the counts only; the menu has the rest.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) {
                handle
                HStack(spacing: 1) {
                    button("Counts Only", symbol: "minus", isSelected: false) { model.isCollapsed = true }
                    ForEach(FloatingSessionsPrefs.Level.allCases, id: \.self) { level in
                        button(level.title, symbol: level.symbolName, isSelected: model.level == level) {
                            model.level = level
                        }
                    }
                }
            }
            handle
        }
        .padding(.trailing, 5)
        .frame(height: FloatingSessionsMetrics.headerHeight - 1)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
        .allowsWindowActivationEvents(true)
        .contextMenu { FloatingSessionsMenu(model: model, onHide: onHide) }
    }

    /// Apart from the buttons, where a second click is a second choice.
    private var handle: some View {
        HStack(spacing: 9) {
            FloatingSessionCount(model: model, state: .waiting)
            FloatingSessionCount(model: model, state: .working)
        }
        .fixedSize()
        .padding(.leading, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.isCollapsed = true })
    }

    private func button(
        _ title: String, symbol: String, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .medium))
                .frame(width: 22, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(isSelected ? 0.14 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? .primary : .secondary)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The whole window while it is collapsed. A click opens it again.
private struct FloatingSessionsCounts: View {
    let model: FloatingSessionsModel
    let onClick: () -> Void
    let onHide: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            FloatingSessionCount(model: model, state: .waiting)
            FloatingSessionCount(model: model, state: .working)
            FloatingSessionCount(model: model, state: .done)
            if model.count(of: .stopped) > 0 {
                FloatingSessionCount(model: model, state: .stopped)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: FloatingSessionsMetrics.headerHeight)
        .background(model.justStartedWaiting.isEmpty ? .clear : Color.sessionWaitingFill)
        .animation(.easeOut(duration: 0.6), value: model.justStartedWaiting.isEmpty)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
        .simultaneousGesture(TapGesture().onEnded(onClick))
        .allowsWindowActivationEvents(true)
        .contextMenu { FloatingSessionsMenu(model: model, onHide: onHide) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Show Sessions") { model.isCollapsed = false }
    }
}

private struct FloatingSessionCount: View {
    let model: FloatingSessionsModel
    let state: SessionOverview.State

    var body: some View {
        let titles = model.titles(of: state)
        let name = SessionOverviewWording.stateName(state)
        HStack(spacing: 4) {
            SessionStateGlyph(state: state)
            Text("\(titles.count)")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.session(state))
        }
        .opacity(titles.isEmpty ? 0.35 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(titles.count) \(name.lowercased())")
        .help(titles.isEmpty ? "\(name): 0" : "\(name): \(titles.joined(separator: ", "))")
    }
}

private struct FloatingSessionsMenu: View {
    let model: FloatingSessionsModel
    let onHide: () -> Void

    var body: some View {
        Toggle("Counts Only", isOn: Binding(
            get: { model.isCollapsed },
            set: { _ in model.isCollapsed = true }
        ))
        ForEach(FloatingSessionsPrefs.Level.allCases, id: \.self) { level in
            Toggle(level.title, isOn: Binding(
                get: { !model.isCollapsed && model.level == level },
                set: { _ in
                    model.level = level
                    model.isCollapsed = false
                }
            ))
        }
        Section("Show") {
            ForEach(FloatingSessionsPrefs.Field.allCases, id: \.self) { field in
                Toggle(field.title, isOn: Binding(
                    get: { model.settings.floatingSessions[field] },
                    set: { model.settings.floatingSessions[field] = $0 }
                ))
                .disabled(model.settings.floatingSessions.fields == [field])
            }
        }
        Section("Order") {
            ForEach(FloatingSessionsPrefs.Order.allCases, id: \.self) { order in
                Toggle(order.title, isOn: Binding(
                    get: { model.order == order },
                    set: { _ in model.order = order }
                ))
            }
        }
        if model.settings.floatingSessions.hasCustomSizes {
            Button("Reset Size") { model.settings.floatingSessions.resetSizes() }
        }
        Button("Hide Floating Sessions", action: onHide)
    }
}

extension FloatingSessionsPrefs.Level {
    var title: String {
        switch self {
        case .status: "Status Only"
        case .line: "One Line"
        case .detail: "Details"
        }
    }

    var symbolName: String {
        switch self {
        case .status: "circle.grid.2x2"
        case .line: "list.bullet"
        case .detail: "rectangle.grid.1x2"
        }
    }
}

extension FloatingSessionsPrefs.Field {
    var title: String {
        switch self {
        case .folder: "Folder"
        case .name: "Session Name"
        case .branch: "Branch"
        }
    }
}

extension FloatingSessionsPrefs.Order {
    var title: String {
        switch self {
        case .opened: "Opened"
        case .manual: "Manual"
        case .waitingFirst: "Waiting First"
        case .recentPrompt: "Recent Prompt First"
        }
    }
}

// MARK: - Rows

private struct FloatingSessionTitle: View {
    let model: FloatingSessionsModel
    let entry: OpenSessionBoard.Entry
    let label: SessionLabel?
    let now: Date
    /// The narrow list has no room for the details beside the title.
    var stacksDetails = false
    var isEditing = false

    private var details: [SessionLabel.Detail] { label?.details ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                SessionStateGlyph(state: entry.state)
                Group {
                    if isEditing, let edit = model.titleEdit {
                        TitleField(initialText: edit.initialText) { model.finishTitleEdit($0) }
                            .frame(height: 16)
                            .background {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color(nsColor: .textBackgroundColor))
                                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                                    .padding(-2)
                            }
                    } else {
                        names
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(FloatingSessionText.badge(for: entry, now: now))
                    .font(.system(size: 11, weight: entry.state == .waiting ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(Color.session(entry.state))
                    // Shortened in a narrow window, where the title needs half.
                    .lineLimit(1)
            }
            if stacksDetails, !details.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(details, id: \.field) { FloatingSessionDetailText(detail: $0) }
                }
                .padding(.leading, 21)
                .padding(.bottom, 2)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .help(FloatingSessionText.names(
            of: entry, label: label, showsBranch: model.settings.floatingSessions[.branch]
        ))
        .accessibilityElement(children: isEditing ? .contain : .combine)
    }

    private var names: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            title.layoutPriority(2)
            if !stacksDetails {
                ForEach(details, id: \.field) { detail in
                    // A branch is the longest and says the least, so it gives way first.
                    if detail.field == .branch {
                        FloatingSessionDetailText(detail: detail).frame(minWidth: 62, alignment: .leading)
                    } else {
                        FloatingSessionDetailText(detail: detail).layoutPriority(1)
                    }
                }
            }
        }
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            // Stands in for a field that has no value, e.g. no branch.
            if label?.titleField == .folder, !model.settings.floatingSessions[.folder] {
                Image(systemName: "folder").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Text(label?.title ?? entry.title)
                .font(.system(size: 12.5, weight: entry.state == .waiting ? .bold : .medium))
                .lineLimit(1)
                .truncationMode(label?.titleField == .branch ? .middle : .tail)
        }
    }
}

private struct FloatingSessionDetailText: View {
    let detail: SessionLabel.Detail

    var body: some View {
        HStack(spacing: 3) {
            if detail.field == .branch {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 9)).accessibilityLabel("Branch")
            }
            // The end of a branch is often the ticket it is for.
            Text(detail.text).lineLimit(1).truncationMode(detail.field == .branch ? .middle : .tail)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }
}

private struct FloatingSessionRow: View {
    let model: FloatingSessionsModel
    let entry: OpenSessionBoard.Entry
    let label: SessionLabel?
    let now: Date
    let onOpenInLupen: (String) -> Void

    @State private var isHovered = false

    private var isEditingTitle: Bool { model.titleEdit?.id == entry.id }

    private var isExpanded: Bool { model.expandedId == entry.id }
    private var expandsInPlace: Bool { isExpanded && model.level != .status }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // A button would keep clicks from the text field.
            if isEditingTitle {
                summary
            } else {
                Button { model.toggle(entry.id) } label: { summary }
                    .buttonStyle(.plain)
                    // The window has a focused view even while it takes no keys.
                    .focusEffectDisabled()
                    .accessibilityHint(isExpanded ? "Collapses the session" : "Shows its context")
                    .contextMenu {
                        Button("Set Title") { model.editTitle(of: entry.id) }
                        if let label, label.titleField == nil {
                            Button("Remove Title") { model.removeTitle(of: entry.id) }
                        }
                    }
            }
            if expandsInPlace {
                FloatingSessionDetail(model: model, entry: entry, onOpenInLupen: onOpenInLupen)
            }
        }
        .padding(.vertical, model.level == .status ? 0 : 2)
        .background(RoundedRectangle(cornerRadius: 7).fill(fill))
        .animation(.easeOut(duration: 0.6), value: isHighlighted)
        .onHover { isHovered = $0 }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 0) {
            FloatingSessionTitle(
                model: model, entry: entry, label: label, now: now,
                stacksDetails: model.level == .status, isEditing: isEditingTitle
            )
            if model.level == .line, !isExpanded {
                Text(SessionOverviewWording.contextLine(for: entry))
                    .font(.system(size: 12))
                    .foregroundStyle(entry.state == .waiting ? .primary : .secondary)
                    .lineLimit(1)
                    .padding(.leading, 28)
                    .padding(.trailing, 7)
                    .padding(.bottom, 4)
            } else if model.level == .detail, !isExpanded {
                FloatingSessionFacts(entry: entry, isCompact: true)
                    .padding(.leading, 28)
                    .padding(.trailing, 9)
                    .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var isHighlighted: Bool { model.justStartedWaiting.contains(entry.id) }

    private var fill: Color {
        if isHighlighted { return .sessionWaitingFill }
        if isExpanded { return .floatingCard }
        return Color.primary.opacity(isHovered ? 0.07 : 0)
    }
}

// MARK: - Context

/// What was asked, where it stands and what it waits for.
private struct FloatingSessionFacts: View {
    let entry: OpenSessionBoard.Entry
    let isCompact: Bool

    private var lineLimit: Int { isCompact ? 2 : 12 }

    var body: some View {
        if let overview = entry.overview {
            VStack(alignment: .leading, spacing: 3) {
                fact("You asked") { ask(overview.lastAsk) }
                switch overview.now {
                case .working where overview.waiting != nil:
                    EmptyView()
                case .working:
                    fact("Working", color: .session(.working)) {
                        Text("The answer isn’t finished yet.").foregroundStyle(.secondary)
                    }
                case .stopped(let reason):
                    fact("Stopped", color: .session(.stopped)) {
                        Text(isCompact ? stopSummary(reason) : stopText(reason))
                    }
                case .recap(let text, _), .reply(let text):
                    fact("Now") { Text(text) }
                }
                if let waiting = overview.waiting {
                    fact(waiting == .permission ? "Permission" : "Waiting", color: .session(.waiting)) {
                        waitingText(waiting)
                    }
                }
                if !isCompact, let recap = overview.earlierRecap {
                    fact(recap.exchangesBefore == 0 ? "Recap" : "Before") {
                        Text(recap.text).foregroundStyle(.secondary)
                    }
                }
            }
            .font(.system(size: 12))
        } else {
            Text(SessionOverviewWording.contextLine(for: entry))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private func ask(_ exchange: SessionOverview.Exchange) -> Text {
        let ask = Text(exchange.ask).foregroundStyle(.secondary)
        guard let question = exchange.repliesTo else { return ask }
        return Text("\(ask) \(Text("↪ \(question)").foregroundStyle(.tertiary))")
    }

    private func stopSummary(_ reason: SessionOverview.StopReason) -> String {
        SessionOverviewWording.summary(of: reason)
    }

    private func stopText(_ reason: SessionOverview.StopReason) -> String {
        [stopSummary(reason), SessionOverviewWording.detail(of: reason)].compactMap(\.self).joined(separator: " ")
    }

    @ViewBuilder
    private func waitingText(_ waiting: SessionOverview.Waiting) -> some View {
        if !isCompact, case .question(let question) = waiting, question.items.count > 1 {
            VStack(alignment: .leading, spacing: 2) {
                if let sentence = question.sentence { Text(sentence) }
                ForEach(Array(question.items.enumerated()), id: \.offset) { _, item in
                    Text("• \(item)")
                }
            }
            .fontWeight(.semibold)
        } else {
            Text(SessionOverviewWording.text(for: waiting)).fontWeight(isCompact ? .regular : .semibold)
        }
    }

    private func fact(
        _ label: String, color: Color = .secondary, @ViewBuilder content: () -> some View
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: color == .secondary ? .medium : .semibold))
                .foregroundStyle(color)
                .frame(width: 62, alignment: .leading)
            content()
                .lineLimit(lineLimit)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Everything about one session, inside its row.
private struct FloatingSessionDetail: View {
    let model: FloatingSessionsModel
    let entry: OpenSessionBoard.Entry
    let onOpenInLupen: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            FloatingSessionContext(entry: entry, earlierMaxHeight: 176, onOpenInLupen: onOpenInLupen)
            FloatingReplyArea(model: model, entry: entry)
        }
        .padding(.horizontal, 9)
        .padding(.top, 2)
        .padding(.bottom, 7)
    }
}

/// The facts of one session and how it got here.
private struct FloatingSessionContext: View {
    let entry: OpenSessionBoard.Entry
    /// Where the earlier prompts start to scroll on their own.
    var earlierMaxHeight: CGFloat?
    let onOpenInLupen: (String) -> Void

    private static let earlierLimit = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            FloatingSessionFacts(entry: entry, isCompact: false)
            Divider()
            earlier
        }
    }

    @ViewBuilder
    private var earlier: some View {
        let total = max((entry.overview?.exchangeCount ?? 1) - 1, 0)
        HStack {
            Text(total == 0 ? "No earlier prompts" : "Earlier · \(total) \(total == 1 ? "prompt" : "prompts")")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Open in Lupen") { onOpenInLupen(entry.id) }
                .buttonStyle(.link)
        }
        .font(.system(size: 11))
        if total > 0 {
            if let earlierMaxHeight {
                ScrollView { earlierRows }.frame(height: min(earlierHeight, earlierMaxHeight))
            } else {
                earlierRows
            }
        }
    }

    private var earlierRows: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(earlierDays, id: \.date) { day in
                Text(SessionOverviewWording.day.string(from: day.date))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                ForEach(day.exchanges, id: \.turnId) { exchange in
                    row(exchange)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A scroll view has no height of its own, so it is counted from its rows.
    private var earlierHeight: CGFloat {
        let days = earlierDays
        let rows = days.reduce(0) { $0 + $1.exchanges.count }
        return CGFloat(rows) * 34 + CGFloat(days.count) * 20
    }

    /// Newest first, without the exchange shown above.
    private var earlierDays: [SessionOverview.Day] {
        guard let overview = entry.overview else { return [] }
        var remaining = Self.earlierLimit
        return overview.days.reversed().compactMap { day in
            let exchanges = day.exchanges.reversed()
                .filter { $0.turnId != overview.lastAsk.turnId }
                .prefix(remaining)
            remaining -= exchanges.count
            guard !exchanges.isEmpty else { return nil }
            return .init(date: day.date, headline: day.headline, exchanges: Array(exchanges))
        }
    }

    private func row(_ exchange: SessionOverview.Exchange) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(SessionOverviewWording.clock.string(from: exchange.askedAt))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(exchange.ask).lineLimit(1)
                Text(exchange.outcome ?? "No answer").foregroundStyle(.secondary).lineLimit(1)
            }
            .font(.system(size: 12))
            .help(exchange.outcome.map { "\(exchange.ask)\n\n\($0)" } ?? exchange.ask)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Reply

private struct FloatingReplyArea: View {
    let model: FloatingSessionsModel
    let entry: OpenSessionBoard.Entry

    private var delivery: FloatingSessionsModel.Delivery? { model.deliveries[entry.id] }

    var body: some View {
        switch model.replyAvailability(for: entry.session) {
        case .ready:
            VStack(alignment: .leading, spacing: 4) {
                field
                if let status { status }
            }
        case .off:
            settingsNotice("Replies from here are off.", action: "Set Up…")
        case .needsUpdate:
            settingsNotice("The reply plugin needs an update.", action: "Update…")
        case .needsReload:
            notice("To reply from here, type /reload-plugins in this session once.")
        case .needsNewerClaude:
            notice("To reply from here, close this session and resume it. It runs an older Claude Code.")
        case .dialogOpen:
            notice("Claude is asking in a dialog. Answer it in the terminal.")
        case .unavailable:
            notice("This session takes replies only in the terminal.")
        }
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ReplyTextView(
                text: Binding(
                    get: { model.drafts[entry.id] ?? "" },
                    set: { model.draftChanged($0, for: entry.id) }
                ),
                placeholder: entry.state == .working ? "Send as the next turn" : "Reply",
                onSubmit: send
            )
            Button("Send", action: send)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(delivery == .sending || (model.drafts[entry.id] ?? "").isEmpty)
        }
        .padding(.leading, 7)
        .padding([.vertical, .trailing], 3)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private var status: Text? {
        switch delivery {
        case .sending: Text("Sending…").font(.system(size: 11)).foregroundStyle(.secondary)
        case .sent: Text("Sent").font(.system(size: 11)).foregroundStyle(Color.session(.working))
        case .queued:
            Text("Handed over. Claude takes it up when it’s free.").font(.system(size: 11)).foregroundStyle(.secondary)
        case .failed(let reason): Text(reason).font(.system(size: 11)).foregroundStyle(Color.session(.stopped))
        case nil: nil
        }
    }

    private func settingsNotice(_ text: String, action: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            notice(text)
            Button(action, action: model.openReplySettings)
                .buttonStyle(.link)
                .font(.system(size: 12))
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color(nsColor: .separatorColor), style: StrokeStyle(lineWidth: 1, dash: [3]))
            )
    }

    private func send() {
        Task { await model.send(to: entry.id) }
    }
}
