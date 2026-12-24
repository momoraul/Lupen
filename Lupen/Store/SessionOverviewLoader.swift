//
//  SessionOverviewLoader.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// Builds a session's overview from the index and its transcript's recaps.
///
/// An actor, so the index read and the first pass over a large transcript stay
/// off the main thread. Share one instance: it remembers how far each
/// transcript was read and skips sessions that have not changed.
actor SessionOverviewLoader {

    private struct Key: Equatable {
        let revision: String
        let recapCount: Int
        let activity: SessionActivity
    }

    private let recapReader = RecapReader()
    private var cache: [String: (key: Key, overview: SessionOverview?)] = [:]

    /// - Parameter sessionId: provider-scoped id (`Session.id`).
    /// - Returns: nil when nobody has asked anything in this session, or the
    ///   index has not imported it yet.
    func load(
        sessionId: String,
        source: SQLiteConversationSource,
        activity: SessionActivity
    ) async -> SessionOverview? {
        var recaps: [Recap] = []
        if let transcript = source.recapTranscript(sessionId: sessionId) {
            recaps = await recapReader.recaps(in: transcript)
        }
        do {
            let key = Key(
                revision: try source.store.stepRevision(sessionId: sessionId),
                recapCount: recaps.count,
                activity: activity
            )
            // An unknown activity is judged by the clock, so "working" expires.
            if let cached = cache[sessionId], cached.key == key,
               !(activity == .unknown && cached.overview?.state == .working) {
                return cached.overview
            }
            let overview = SessionOverview.make(
                steps: try source.dialogueSteps(sessionId: sessionId),
                recaps: recaps,
                activity: activity
            )
            cache[sessionId] = (key, overview)
            return overview
        } catch {
            LoggerService.shared.logFromAnyThread(
                .warning, "session overview read failed: \(error)", context: "Store"
            )
            return nil
        }
    }
}
