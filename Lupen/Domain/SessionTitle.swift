//
//  SessionTitle.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// A title the user gave a session in Lupen. The agent does not know about it.
struct SessionTitle: Codable, Equatable, Sendable {

    /// Where the session last ran. `/clear` changes the session id and `/bg`
    /// the process as well, so the id alone does not find it again.
    struct Trace: Codable, Equatable, Sendable {
        var pid: Int32
        var name: String?
        var cwd: String?
    }

    /// Without the provider prefix, i.e. `Session.rawSessionId`.
    let sessionId: String
    var text: String
    /// nil once a newer session carries the title on, and where the id stays.
    var trace: Trace?
}

extension [SessionTitle] {

    func text(for sessionId: String) -> String? {
        first { $0.sessionId == sessionId }?.text
    }

    func text(for session: Session) -> String? {
        text(for: session.rawSessionId)
    }

    /// nil removes the title.
    mutating func set(_ text: String?, for session: OpenSession) {
        remove(for: session.sessionId)
        guard let text else { return }
        append(SessionTitle(sessionId: session.sessionId, text: text, trace: .init(session)))
    }

    mutating func remove(for sessionId: String) {
        removeAll { $0.sessionId == sessionId }
    }

    /// Hands titles on to sessions that got a new id.
    ///
    /// - Parameter isNewer: (old id, new id) → the new conversation began after
    ///   the old one. `/resume` also changes the id within a process, but to a
    ///   conversation that was there before.
    mutating func follow(_ sessions: [OpenSession], isNewer: (String, String) -> Bool) {
        for session in sessions {
            guard let index = firstIndex(where: { $0.sessionId == session.sessionId }) else { continue }
            self[index].trace = .init(session)
        }

        let openIds = Set(sessions.map(\.sessionId))
        func handOn(where matches: (SessionTitle, SessionTitle.Trace, OpenSession) -> Bool) {
            for session in sessions where text(for: session.sessionId) == nil {
                guard let index = lastIndex(where: { title in
                    !openIds.contains(title.sessionId) && title.trace.map { matches(title, $0, session) } ?? false
                }) else { continue }
                self[index].trace = nil
                set(self[index].text, for: session)
            }
        }
        handOn { $1.pid == $2.pid && $1.cwd == $2.cwd && isNewer($0.sessionId, $2.sessionId) }
        handOn { $1.name != nil && $1.name == $2.name && $1.cwd == $2.cwd }
    }
}

private extension SessionTitle.Trace {
    init?(_ session: OpenSession) {
        guard let pid = session.pid, !session.keepsItsId else { return nil }
        self.init(pid: pid, name: session.name, cwd: session.cwd)
    }
}
