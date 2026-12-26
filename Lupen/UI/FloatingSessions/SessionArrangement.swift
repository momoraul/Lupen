//
//  SessionArrangement.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import CoreGraphics
import Foundation

/// The order of the rows in the floating sessions window.
enum SessionArrangement {

    typealias Entry = OpenSessionBoard.Entry
    typealias Place = FloatingSessionsPrefs.Place

    /// A session not reopened for this long loses its place.
    static let closedPlaceLifetime: TimeInterval = 30 * 24 * 60 * 60

    /// - Parameter entries: in the order the sessions were opened, which also
    ///   decides between sessions that are otherwise equal.
    static func arranged(
        _ entries: [Entry], by order: FloatingSessionsPrefs.Order, places: [Place], now: Date = Date()
    ) -> [Entry] {
        switch order {
        case .opened:
            entries
        case .manual:
            sorted(entries, like: updated(places, for: entries.map(\.session), now: now).map(\.sessionId))
        case .waitingFirst:
            entries.sorted { rank($0.state) < rank($1.state) }
        case .recentPrompt:
            entries.sorted { $0.lastAskedAt > $1.lastAskedAt }
        }
    }

    /// Entries whose id is not listed go last.
    static func sorted(_ entries: [Entry], like ids: [String]) -> [Entry] {
        let positions = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return entries.sorted { positions[$0.id, default: .max] < positions[$1.id, default: .max] }
    }

    private static func rank(_ state: SessionOverview.State) -> Int {
        switch state {
        case .waiting, .stopped: 0
        case .done: 1
        case .working: 2
        }
    }

    // MARK: - Places

    /// The places after matching them with the sessions that are open now.
    /// A session that got a new id keeps its place; a new one goes last.
    static func updated(_ places: [Place], for sessions: [OpenSession], now: Date) -> [Place] {
        let match = matched(places, with: sessions, by: [isSameId, isSameProcess, isSameWork], now: now)
        var result = match.places
        for session in match.others {
            // Moving to the background can list the session twice for a
            // moment, before the terminal's own process is gone.
            let twin = result.lastIndex { isSameWork($0, session) }
            result.insert(Place(session), at: twin.map { $0 + 1 } ?? result.endIndex)
        }
        return result
    }

    /// The first rule that finds a session decides. Places of sessions that are
    /// not open any more are kept for a while.
    private static func matched(
        _ places: [Place], with sessions: [OpenSession], by rules: [(Place, OpenSession) -> Bool], now: Date
    ) -> (places: [Place], others: [OpenSession]) {
        var result = places
        var taken: Set<Int> = []
        var others = sessions
        for isMatch in rules {
            others.removeAll { session in
                guard let index = result.indices.first(where: {
                    !taken.contains($0) && isMatch(result[$0], session)
                }) else { return false }
                result[index] = Place(session)
                taken.insert(index)
                return true
            }
        }
        for index in result.indices where !taken.contains(index) && result[index].closedAt == nil {
            result[index].closedAt = now
        }
        result.removeAll { $0.closedAt.map { now.timeIntervalSince($0) > closedPlaceLifetime } ?? false }
        return (result, others)
    }

    private static func isSameId(_ place: Place, _ session: OpenSession) -> Bool {
        place.sessionId == session.sessionId
    }

    private static func isSameProcess(_ place: Place, _ session: OpenSession) -> Bool {
        place.pid != nil && place.pid == session.pid && place.cwd == session.cwd
    }

    private static func isSameWork(_ place: Place, _ session: OpenSession) -> Bool {
        !session.keepsItsId && place.name != nil && place.name == session.name && place.cwd == session.cwd
    }

    private static func isMovedToBackground(_ place: Place, _ session: OpenSession) -> Bool {
        session.kind == .background && isSameWork(place, session)
    }

    /// Places for a new order of the open sessions. A closed session stays
    /// behind the one it followed.
    static func places(for sessions: [OpenSession], keepingClosedOf old: [Place]) -> [Place] {
        var result = sessions.map { Place($0) }
        var previousId: String?
        for place in old {
            if place.closedAt != nil {
                let previous = result.firstIndex { $0.sessionId == previousId }
                result.insert(place, at: previous.map { $0 + 1 } ?? 0)
            }
            previousId = place.sessionId
        }
        return result
    }

    // MARK: - Hiding

    /// The hidden sessions after matching them with the ones that are open now.
    /// A name in the same folder counts only for a session that `/bg` moved: a
    /// wrong match would take away a session the user wants to see.
    static func updatedHidden(_ hidden: [Place], for sessions: [OpenSession], now: Date) -> [Place] {
        guard !hidden.isEmpty else { return [] }
        let match = matched(hidden, with: sessions, by: [isSameId, isSameProcess, isMovedToBackground], now: now)
        // Listed twice for a moment, before the terminal's own process is gone.
        let twins = match.others.filter { session in match.places.contains { isMovedToBackground($0, session) } }
        return match.places + twins.map { Place($0) }
    }

    static func hiding(_ session: OpenSession, in hidden: [Place]) -> [Place] {
        hidden.filter { !isSameId($0, session) } + [Place(session)]
    }

    /// Removes everything that could hide the session again.
    static func showing(_ session: OpenSession, in hidden: [Place]) -> [Place] {
        hidden.filter {
            !isSameId($0, session) && !isSameProcess($0, session) && !isMovedToBackground($0, session)
        }
    }

    // MARK: - Dragging

    struct Landing: Equatable {
        /// The row that will follow the dragged one. nil at the end.
        let nextId: String?
    }

    /// Where a dragged row lands. nil when it would not move.
    static func landing(of id: String, atY y: CGFloat, rows: [(id: String, frame: CGRect)]) -> Landing? {
        guard let from = rows.firstIndex(where: { $0.id == id }) else { return nil }
        let others = rows.filter { $0.id != id }
        let index = others.count { $0.frame.midY < y }
        guard index != from else { return nil }
        return Landing(nextId: index < others.count ? others[index].id : nil)
    }
}

private extension FloatingSessionsPrefs.Place {
    init(_ session: OpenSession) {
        self.init(
            sessionId: session.sessionId, pid: session.pid, name: session.keepsItsId ? nil : session.name,
            cwd: session.cwd, closedAt: nil
        )
    }
}
