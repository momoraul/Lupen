//
//  FloatingSessionContext.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import SwiftUI

/// A label, and the text it names. One column for every label and time, so
/// that all text in a session starts at the same edge.
private struct FloatingContextLine<Content: View>: View {
    let label: String
    var color = Color.secondary
    var isHeading = false
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: isHeading ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .frame(width: 50, alignment: .leading)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Facts

/// Where a session stands: what was done, and what it needs next.
struct FloatingSessionFacts: View {
    let entry: OpenSessionBoard.Entry
    let isCompact: Bool

    /// Id of the step whose asks are shown.
    @State private var openedStep: String?

    private var textSize: CGFloat { isCompact ? 12 : 13 }

    var body: some View {
        if let overview = entry.overview {
            VStack(alignment: .leading, spacing: isCompact ? 2 : 7) {
                facts(of: overview)
            }
            .font(.system(size: textSize))
            .lineLimit(isCompact ? 2 : 12)
        } else {
            Text(SessionOverviewWording.contextLine(for: entry))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func facts(of overview: SessionOverview) -> some View {
        switch overview.now {
        case .recap(let recap, _):
            if isCompact {
                line("So far") { Text(recap.progress) }
            } else if let step = overview.days.last?.steps.last {
                soFar(recap.progress, of: step)
            }
            if let reason = overview.stopReason { stopped(reason) }
            action(after: recap, waiting: overview.waiting)
        case .working where overview.waiting == nil:
            line("Working", color: .session(.working)) { ask(overview.lastAsk) }
            sinceAsked(overview)
        case .working:
            if let waiting = overview.waiting { question(waiting) }
            line("Asked") { ask(overview.lastAsk).foregroundStyle(.secondary) }
            sinceAsked(overview)
        case .stopped(let reason):
            stopped(reason)
            line("Asked") { ask(overview.lastAsk).foregroundStyle(.secondary) }
            sinceAsked(overview)
        case .reply(let text):
            line("Asked") { ask(overview.lastAsk).foregroundStyle(.secondary) }
            sinceAsked(overview)
            if text != overview.waiting?.sentence { line("Answer") { Text(text) } }
            if let waiting = overview.waiting { question(waiting) }
        }
    }

    /// A next step that asks for something takes in the question the answer
    /// ended with, and makes sense without it. A list of decisions says more
    /// than either.
    @ViewBuilder
    private func action(after recap: RecapParts, waiting: SessionOverview.Waiting?) -> some View {
        if let waiting, !recap.asksUser {
            question(waiting)
            if let next = recap.next { line("Next") { Text(next) } }
        } else if let waiting, waiting.items.count > 1 {
            question(waiting)
        } else if let next = recap.next {
            line(waiting == nil ? "Next" : "Waiting", color: waiting == nil ? .primary : .session(.waiting)) {
                Text(next).fontWeight(emphasis)
            }
        }
    }

    private var emphasis: Font.Weight { isCompact ? .medium : .semibold }

    private func question(_ waiting: SessionOverview.Waiting) -> some View {
        line("Waiting", color: .session(.waiting)) {
            VStack(alignment: .leading, spacing: 2) {
                if !isCompact, waiting.items.count > 1 {
                    if let sentence = waiting.sentence { Text(sentence) }
                    ForEach(Array(waiting.items.enumerated()), id: \.offset) { Text("• \($0.element)") }
                } else {
                    Text(SessionOverviewWording.text(for: waiting))
                }
            }
            .fontWeight(emphasis)
        }
    }

    private func stopped(_ reason: SessionOverview.StopReason) -> some View {
        line("Stopped", color: .session(.stopped)) {
            let detail = isCompact ? nil : SessionOverviewWording.detail(of: reason)
            Text([SessionOverviewWording.summary(of: reason), detail].compactMap(\.self).joined(separator: " "))
        }
    }

    /// A recap from before the last ask is one of the steps below. One written
    /// since then covers that ask and those just before it.
    @ViewBuilder
    private func sinceAsked(_ overview: SessionOverview) -> some View {
        if !isCompact, let recap = overview.earlierRecap, recap.exchangesBefore == 0,
           let step = overview.days.last?.steps.last {
            let before = step.exchanges.dropLast()
            if before.isEmpty {
                line("So far") { Text(recap.parts.title) }
            } else {
                soFar(recap.parts.title, of: .init(exchanges: Array(before), recap: step.recap))
            }
        }
    }

    private func soFar(_ text: String, of step: SessionOverview.Step) -> some View {
        let isOpen = openedStep == step.id
        return FloatingContextButton(help: nil, isOpen: isOpen) { openedStep = isOpen ? nil : step.id } label: {
            line("So far") { FloatingStepText(title: text, step: step, isOpen: isOpen) }
        }
    }

    private func ask(_ exchange: SessionOverview.Exchange) -> Text {
        guard let question = exchange.repliesTo else { return Text(exchange.ask) }
        return Text("\(exchange.ask) \(Text("↪ \(question)").foregroundStyle(.secondary))")
    }

    private func line(
        _ label: String, color: Color = .secondary, @ViewBuilder content: () -> some View
    ) -> some View {
        FloatingContextLine(label: label, color: color, isHeading: true, content: content)
            .accessibilityElement(children: .combine)
    }
}

private extension SessionOverview.Waiting {
    var items: [String] {
        if case .question(let question) = self { question.items } else { [] }
    }

    var sentence: String? {
        if case .question(let question) = self { question.sentence } else { nil }
    }
}

// MARK: - Steps

/// What came of a step, and what the user asked for in it.
private struct FloatingStepText: View {
    let title: String?
    let step: SessionOverview.Step
    /// Shows every ask, with the answer it got.
    let isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                Text(title)
            } else {
                Text("No answer").foregroundStyle(.secondary)
            }
            Group {
                if isOpen { asks } else { leadAsk }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var leadAsk: some View {
        let count = step.exchanges.count
        if let ask = step.leadAsk?.ask {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("“\(ask)”").lineLimit(1).truncationMode(.middle)
                if count > 1 {
                    Text("+\(count - 1)").monospacedDigit().accessibilityLabel("and \(count - 1) more")
                }
            }
        }
    }

    private var asks: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(step.exchanges.enumerated()), id: \.offset) { _, exchange in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(SessionOverviewWording.clock.string(from: exchange.askedAt)).monospacedDigit()
                    VStack(alignment: .leading, spacing: 1) {
                        Text("“\(exchange.ask)”").foregroundStyle(.primary)
                        if step.recap != nil, let outcome = exchange.outcome { Text(outcome) }
                    }
                    // The stacks around it would give it one line and leave a gap.
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .lineLimit(nil)
        .padding(.vertical, 2)
    }
}

/// Everything about one session, inside its row.
struct FloatingSessionDetail: View {
    let model: FloatingSessionsModel
    let entry: OpenSessionBoard.Entry
    let onOpenInLupen: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            FloatingSessionContext(entry: entry, stepsMaxHeight: 176, onOpenInLupen: onOpenInLupen)
            FloatingReplyArea(model: model, entry: entry)
        }
        .padding(.horizontal, 9)
        .padding(.top, 2)
        .padding(.bottom, 7)
    }
}

/// The facts of one session and how it got here.
struct FloatingSessionContext: View {
    let entry: OpenSessionBoard.Entry
    /// Where the earlier steps start to scroll on their own.
    var stepsMaxHeight: CGFloat?
    let onOpenInLupen: (String) -> Void

    @State private var openedSteps: Set<String> = []
    @State private var openedDays: Set<Date> = []
    @State private var showsAllDays = false
    @State private var stepsHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FloatingSessionFacts(entry: entry, isCompact: false)
            Divider()
            header
            if let overview = entry.overview {
                let timeline = SessionTimeline(overview, openedDays: openedDays, showsAllDays: showsAllDays)
                if !timeline.sections.isEmpty {
                    if let stepsMaxHeight {
                        ScrollView { steps(of: timeline).measured { stepsHeight = $0 } }
                            .scrollBounceBehavior(.basedOnSize)
                            .frame(height: min(stepsHeight, stepsMaxHeight))
                    } else {
                        steps(of: timeline)
                    }
                }
            }
        }
    }

    private var header: some View {
        let total = entry.overview?.earlierExchangeCount ?? 0
        return HStack {
            Text(total == 0 ? "No earlier prompts" : "Earlier · \(prompts(total))")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Open in Lupen") { onOpenInLupen(entry.id) }
                .buttonStyle(.link)
        }
        .font(.system(size: 11))
    }

    private func steps(of timeline: SessionTimeline) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(timeline.sections, id: \.date) { section in
                if section.isClosed { closedDay(section) } else { openDay(section) }
            }
            if timeline.hiddenDayCount > 0 {
                more("\(timeline.hiddenDayCount) earlier days") { showsAllDays = true }
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func openDay(_ section: SessionTimeline.Section) -> some View {
        if openedDays.contains(section.date) {
            FloatingContextButton(help: nil, isOpen: true) { openedDays.remove(section.date) } label: {
                dayName(section.date)
            }
        } else {
            dayName(section.date)
        }
        ForEach(section.steps, id: \.id) { step in
            let isOpen = openedSteps.contains(step.id)
            FloatingContextButton(help: isOpen ? nil : step.title, isOpen: isOpen) {
                openedSteps.formSymmetricDifference([step.id])
            } label: {
                FloatingContextLine(label: SessionOverviewWording.clock.string(from: step.date)) {
                    FloatingStepText(title: step.title, step: step, isOpen: isOpen)
                        .lineLimit(isOpen ? 12 : 2)
                        // A Korean sentence ends with what became of it.
                        .truncationMode(.middle)
                }
            }
        }
        if section.hiddenPromptCount > 0 {
            more(prompts(section.hiddenPromptCount, "earlier ")) { openedDays.insert(section.date) }
        }
    }

    private func dayName(_ date: Date) -> some View {
        Text(SessionOverviewWording.dayName(date))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func closedDay(_ section: SessionTimeline.Section) -> some View {
        FloatingContextButton(help: section.headline, isOpen: false) {
            openedDays.insert(section.date)
        } label: {
            FloatingContextLine(label: SessionOverviewWording.shortDay.string(from: section.date)) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(section.headline).lineLimit(1).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text("\(section.hiddenPromptCount)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel(prompts(section.hiddenPromptCount))
                }
            }
        }
    }

    private func prompts(_ count: Int, _ adjective: String = "") -> String {
        "\(count) \(adjective)\(count == 1 ? "prompt" : "prompts")"
    }

    private func more(_ title: String, action: @escaping () -> Void) -> some View {
        FloatingContextButton(help: nil, isOpen: false, action: action) {
            FloatingContextLine(label: "") { Text(title).font(.system(size: 11)).foregroundStyle(.secondary) }
        }
    }
}

/// A line that opens when it is clicked.
private struct FloatingContextButton<Label: View>: View {
    let help: String?
    let isOpen: Bool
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
        .help(help ?? "")
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    }
}
