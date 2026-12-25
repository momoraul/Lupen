//
//  ChapterList.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import Foundation

/// The work before the current one, newest first, as rows under their day.
struct ChapterList: Equatable {

    struct Row: Equatable, Identifiable {
        let chapter: SessionOverview.Chapter
        /// Only on the first row of a day.
        let day: Date?

        var id: SessionOverview.Exchange.ID { chapter.exchanges.last?.id ?? "" }
    }

    let rows: [Row]
    let hiddenCount: Int
    /// Open unless they were closed: the current work alone, when it has just
    /// begun, does not tell what the session was doing.
    let openFromStart: Set<Row.ID>

    /// One ask, open without anyone having opened it. A line of its own above
    /// would say nothing that the ask does not.
    func isBare(_ row: Row) -> Bool { row.chapter.isNamedByOnlyAsk && openFromStart.contains(row.id) }

    /// - Parameter openUntil: exchanges to have on screen, those of the current
    ///   work included.
    init(
        _ overview: SessionOverview, limit: Int, showsAll: Bool = false, openUntil: Int = 0,
        calendar: Calendar = .current
    ) {
        let earlier = Array(overview.chapters.dropLast().reversed())
        // A line that says "1 more" is no shorter than the one it hides.
        let count = showsAll || earlier.count <= limit + 1 ? earlier.count : limit
        var previous: Date?
        rows = earlier.prefix(count).map { chapter in
            let day = calendar.startOfDay(for: chapter.lastAskedAt)
            defer { previous = day }
            return Row(chapter: chapter, day: day == previous ? nil : day)
        }
        hiddenCount = earlier.count - count
        var shown = overview.chapters.last?.exchanges.count ?? 0
        openFromStart = Set(rows.prefix { row in
            defer { shown += row.chapter.exchanges.count }
            return shown < openUntil
        }.map(\.id))
    }
}
