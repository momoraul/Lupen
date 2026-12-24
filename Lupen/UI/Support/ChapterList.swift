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

        /// Asks sent one after another share a turn.
        var id: String {
            "\(chapter.exchanges.last?.turnId ?? "") \(chapter.lastAskedAt.timeIntervalSinceReferenceDate)"
        }
    }

    let rows: [Row]
    let hiddenCount: Int

    init(_ overview: SessionOverview, limit: Int, showsAll: Bool = false, calendar: Calendar = .current) {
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
    }
}
