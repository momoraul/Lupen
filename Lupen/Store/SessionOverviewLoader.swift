//
//  SessionOverviewLoader.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// Builds a session's overview from the index, its transcript's recaps and the
/// commits made in its folders.
///
/// An actor, so the index read and the first pass over a large transcript stay
/// off the main thread. Share one instance: it remembers how far each
/// transcript was read and skips sessions that have not changed.
actor SessionOverviewLoader {

    private struct Key: Equatable {
        let revision: String
        let recapCount: Int
        let commits: [Commit]
        let activity: SessionActivity
    }

    private struct ReadLog {
        let modifiedAt: Date
        let commits: [Commit]
    }

    private let recapReader = RecapReader()
    private var commitLogs: [URL: ReadLog] = [:]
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
        var folders: Set<String> = []
        if let transcript = source.recapTranscript(sessionId: sessionId) {
            recaps = await recapReader.recaps(in: transcript)
            folders = await recapReader.folders(in: transcript)
        }
        let commits = commits(in: folders)
        do {
            let key = Key(
                revision: try source.store.stepRevision(sessionId: sessionId),
                recapCount: recaps.count,
                commits: commits,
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
                commits: commits,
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

    /// All of an answer, as it was written.
    func text(
        of answer: SessionOverview.Answer, sessionId: String, source: SQLiteConversationSource
    ) -> String? {
        do {
            return try source.store.stepText(sessionId: sessionId, stepId: answer.stepId)
                .map(OverviewText.answer)
        } catch {
            LoggerService.shared.logFromAnyThread(.warning, "answer read failed: \(error)", context: "Store")
            return nil
        }
    }

    private func commits(in folders: Set<String>) -> [Commit] {
        // Two folders of one repository share its log.
        Set(folders.compactMap(CommitLog.file)).flatMap { file -> [Commit] in
            guard let modifiedAt = try? FileManager.default
                .attributesOfItem(atPath: file.path)[.modificationDate] as? Date else { return [] }
            if let read = commitLogs[file], read.modifiedAt == modifiedAt { return read.commits }
            guard let log = try? Data(contentsOf: file) else { return [] }
            let commits = CommitLog.commits(in: String(decoding: log, as: UTF8.self))
            commitLogs[file] = ReadLog(modifiedAt: modifiedAt, commits: commits)
            return commits
        }.sorted { $0.date < $1.date }
    }
}
