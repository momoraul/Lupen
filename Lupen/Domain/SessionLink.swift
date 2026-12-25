//
//  SessionLink.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import Foundation

/// `lupen://session/<session id>` opens a session's overview from another
/// app. The id is the bare one the CLIs print, so whoever builds the link
/// does not need to know which source the session belongs to.
struct SessionLink: Equatable, Sendable {

    let rawSessionId: String

    /// Nil unless the link names a session: any app can open one, so nothing
    /// but a UUID gets through.
    init?(url: URL) {
        guard url.scheme?.lowercased() == "lupen", url.host()?.lowercased() == "session" else { return nil }
        let path = url.pathComponents.filter { $0 != "/" }
        guard path.count == 1, let id = UUID(uuidString: path[0]) else { return nil }
        rawSessionId = id.uuidString.lowercased()
    }
}
