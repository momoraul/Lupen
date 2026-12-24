//
//  FloatingSessionContext.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import SwiftUI

// MARK: - Where it stands

/// What a session is about, as a heading, then what it needs.
private struct FloatingSessionHeadline: View {
    let overview: SessionOverview

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                Text(overview.subject)
                    .font(.system(size: 14.5, weight: .semibold))
                    .lineLimit(3)
                    .help(overview.subject)
                    .accessibilityAddTraits(.isHeader)
                if let status = overview.status { Text(status).lineLimit(6) }
            }
            ForEach(Array(OverviewHighlight.highlights(of: overview).enumerated()), id: \.offset) {
                FloatingHighlight(highlight: $0.element)
                    .help($0.element.state == .working ? overview.lastAsk.ask : "")
            }
            if OverviewHighlight.showsLastAsk(of: overview) {
                note("Asked \(SessionOverviewWording.time(overview.lastAsk.askedAt))") {
                    if let question = SessionOverviewWording.repliesTo(overview.lastAsk) {
                        Text("\(overview.lastAsk.ask) \(Text(question).foregroundStyle(.secondary))")
                    } else {
                        Text(overview.lastAsk.ask)
                    }
                }
            }
            if let status = overview.statusBefore {
                note("Before this") { Text(status).foregroundStyle(.secondary) }
            }
        }
        .font(.system(size: 12.5))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ caption: String, @ViewBuilder text: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(caption).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            text().font(.system(size: 12)).lineLimit(4)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The one block with a color, so the eye goes there after the heading.
private struct FloatingHighlight: View {
    let highlight: OverviewHighlight

    private var color: Color { highlight.state.map(Color.session) ?? .secondary }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(highlight.caption).fontWeight(.semibold).foregroundStyle(color)
                if let detail = highlight.captionDetail { Text(detail).monospacedDigit().foregroundStyle(.secondary) }
            }
            .font(.system(size: 11))
            VStack(alignment: .leading, spacing: 2) {
                if !highlight.text.isEmpty { Text(highlight.text).lineLimit(5) }
                ForEach(Array(highlight.items.enumerated()), id: \.offset) { Text("• \($0.element)") }
            }
            .fontWeight(.medium)
            .lineLimit(8)
            // What has come of it says more than the rest of one's own words.
            if let aside = highlight.latest ?? highlight.aside {
                Text(aside).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(color.opacity(0.1))
        .overlay(alignment: .leading) { color.frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }
}

/// The same in two or three lines, for a session that is not open.
struct FloatingSessionFacts: View {
    let entry: OpenSessionBoard.Entry

    var body: some View {
        if let overview = entry.overview {
            VStack(alignment: .leading, spacing: 2) {
                Text(overview.subject).lineLimit(1)
                if let highlight = OverviewHighlight.highlights(of: overview).first {
                    let caption = Text(highlight.caption)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(highlight.state.map(Color.session) ?? .secondary)
                    let parts = ([highlight.text] + highlight.items).filter { !$0.isEmpty }
                    let text = Text(parts.isEmpty ? highlight.latest ?? "" : parts.joined(separator: " · "))
                        .foregroundStyle(highlight.state == .waiting ? .primary : .secondary)
                    Text("\(caption)  \(text)").lineLimit(2)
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

// MARK: - Details

/// Everything about one session, inside its row.
struct FloatingSessionDetail: View {
    let model: FloatingSessionsModel
    let entry: OpenSessionBoard.Entry
    let onOpenInLupen: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            FloatingSessionContext(entry: entry, chaptersMaxHeight: 176, onOpenInLupen: onOpenInLupen)
            FloatingReplyArea(model: model, entry: entry)
        }
        .padding(.horizontal, 9)
        .padding(.top, 2)
        .padding(.bottom, 7)
    }
}

/// Where one session stands and the work before that.
struct FloatingSessionContext: View {
    let entry: OpenSessionBoard.Entry
    /// Where the earlier work starts to scroll on its own.
    var chaptersMaxHeight: CGFloat?
    let onOpenInLupen: (String) -> Void

    static let chapterLimit = 8

    @State private var isCurrentOpen = false
    @State private var openedChapters: Set<ChapterList.Row.ID> = []
    @State private var showsAll = false
    @State private var chaptersHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let overview = entry.overview {
                FloatingSessionHeadline(overview: overview)
                if let current = overview.chapters.last, current.exchanges.count > 1 || !current.commits.isEmpty {
                    soFar(current)
                }
                Divider().padding(.top, 2)
                let list = ChapterList(overview, limit: Self.chapterLimit, showsAll: showsAll)
                header(list.rows.isEmpty ? "No earlier work" : "Earlier")
                if !list.rows.isEmpty {
                    if let chaptersMaxHeight {
                        ScrollView { chapters(list).measured { chaptersHeight = $0 } }
                            .scrollBounceBehavior(.basedOnSize)
                            .frame(height: min(chaptersHeight, chaptersMaxHeight))
                    } else {
                        chapters(list)
                    }
                }
            } else {
                FloatingSessionFacts(entry: entry)
                Divider()
                header("No earlier work")
            }
        }
    }

    /// The heading and the block above say the rest of the current work.
    private func soFar(_ current: SessionOverview.Chapter) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FloatingContextButton(isOpen: isCurrentOpen) { isCurrentOpen.toggle() } label: {
                HStack(spacing: 5) {
                    Text(SessionOverviewWording.amount(of: current)).monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(isCurrentOpen ? 90 : 0))
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            if isCurrentOpen { FloatingChapterDetails(chapter: current, shown: .now) }
        }
    }

    private func header(_ title: String) -> some View {
        HStack {
            Text(title).fontWeight(.semibold).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Open in Lupen") { onOpenInLupen(entry.id) }
                .buttonStyle(.link)
        }
        .font(.system(size: 11))
    }

    private func chapters(_ list: ChapterList) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(list.rows) { row in
                FloatingChapterRow(row: row, isOpen: openedChapters.contains(row.id)) {
                    openedChapters.formSymmetricDifference([row.id])
                }
                // Days stand apart, so the eye finds one without reading.
                .padding(.top, row.day != nil && row.id != list.rows.first?.id ? 5 : 0)
            }
            if list.hiddenCount > 0 {
                FloatingContextButton(isOpen: false) { showsAll = true } label: {
                    FloatingDayLine(day: nil) {
                        Text("\(list.hiddenCount) more").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .font(.system(size: 12.5))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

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

/// One piece of work: its subject, and the rest once it is opened.
private struct FloatingChapterRow: View {
    let row: ChapterList.Row
    let isOpen: Bool
    let onToggle: () -> Void

    private var chapter: SessionOverview.Chapter { row.chapter }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            FloatingContextButton(isOpen: isOpen, action: onToggle) {
                FloatingDayLine(day: row.day) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(chapter.subject)
                            .fontWeight(isOpen ? .semibold : .regular)
                            .lineLimit(isOpen ? nil : 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !chapter.commits.isEmpty {
                            Text(SessionOverviewWording.count(chapter.commits.count, "commit"))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
            }
            if isOpen {
                FloatingDayLine(day: nil) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let status = chapter.status {
                            Text(status).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        FloatingChapterDetails(chapter: chapter, shown: chapter.lastAskedAt)
                    }
                }
            }
        }
    }
}

/// The commits and prompts of one piece of work.
private struct FloatingChapterDetails: View {
    let chapter: SessionOverview.Chapter
    /// A date of the day the prompts stand under.
    let shown: Date

    /// The whole list is in Lupen.
    private static let shownAsks = 5
    private static let shownCommits = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !chapter.commits.isEmpty {
                section("Commits", hidden: chapter.commits.count - Self.shownCommits) {
                    ForEach(Array(chapter.commits.suffix(Self.shownCommits).reversed().enumerated()), id: \.offset) {
                        Text($0.element.title).lineLimit(2)
                    }
                }
            }
            section("Prompts", hidden: chapter.exchanges.count - Self.shownAsks) {
                let exchanges = Array(chapter.exchanges.suffix(Self.shownAsks).reversed())
                let times = SessionOverviewWording.times(newestFirst: exchanges.map(\.askedAt), under: shown)
                let hasDays = times.contains { $0.count > 5 }
                ForEach(Array(zip(exchanges, times).enumerated()), id: \.offset) {
                    ask($0.element.0, time: $0.element.1, timeWidth: hasDays ? 68 : 32)
                }
            }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 4)
    }

    private func section(
        _ title: String, hidden: Int, @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content()
            if hidden > 0 { Text("\(hidden) more").font(.system(size: 11)).foregroundStyle(.secondary) }
        }
    }

    private func ask(_ exchange: SessionOverview.Exchange, time: String, timeWidth: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(time)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: timeWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text("“\(OverviewText.withoutImageMarks(exchange.ask))”").lineLimit(3)
                if let outcome = exchange.outcome { Text("→ \(outcome)").foregroundStyle(.secondary).lineLimit(3) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A line that opens when it is clicked.
private struct FloatingContextButton<Label: View>: View {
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
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    }
}
