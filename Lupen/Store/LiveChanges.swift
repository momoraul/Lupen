//
//  LiveChanges.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import Foundation

/// Files that changed while the app runs, and when to look at them.
///
/// A session that is being written to would keep the importer busy without
/// end. So after an import it rests for a multiple of the time the import
/// took: a small session stays live, a large one is imported less often.
struct LiveChanges {

    struct Pace: Sendable {
        /// Rest, as a multiple of the import that came before it.
        var restFactor: Double = 4
        /// The same after an import that read the end of the session only.
        /// Those are so short that the usual multiple would let one follow
        /// the other, each with a redraw of the UI.
        var tailRestFactor: Double = 20
        var longestRest: TimeInterval = 120
        /// Every pass that finds something reads the whole session list
        /// again, about 0.2s on a large index.
        var passInterval: TimeInterval = 2
        /// Catches a change that no event told us about.
        var fullScanInterval: TimeInterval = 300
        /// The same, sooner, for files written to within `recentWindow`.
        var recentCheckInterval: TimeInterval = 5
        var recentWindow: TimeInterval = 600
        /// How long to wait for space on a full disk.
        var fullDiskInterval: TimeInterval = 60
    }

    private let pace: Pace

    /// Changed since they were last looked at.
    private(set) var paths: Set<String> = []
    /// Being looked at. The index does not know yet that they changed.
    private var inHand: Set<String> = []
    /// A file came or went, or events were lost: look at the whole folder.
    private(set) var needsFullScan = false

    /// When each resting session is done, by raw session id.
    private var rests: [String: Date] = [:]
    /// The owner of a file that is not named after it.
    private var owners: [String: String] = [:]
    /// When somebody last asked for a session, or for all of them.
    private var calls: [String: Date] = [:]
    private var callForAll: Date = .distantPast
    private var lastPass: Date = .distantPast
    private var lastFullScan: Date = .distantPast

    init(pace: Pace = Pace()) {
        self.pace = pace
    }

    // MARK: - Recording

    mutating func add(_ changed: Set<String>) {
        paths.formUnion(changed)
    }

    mutating func requireFullScan() {
        needsFullScan = true
    }

    /// The session was just imported from `paths` as they were at `started`.
    mutating func rest(
        _ sessionRawId: String, paths: [String], importedSince started: Date, tailOnly: Bool = false, now: Date
    ) {
        rests = rests.filter { $0.value > now }
        for path in paths where !Self.names(in: path).contains(sessionRawId) { owners[path] = sessionRawId }

        let factor = tailOnly ? pace.tailRestFactor : pace.restFactor
        let length = min(now.timeIntervalSince(started) * factor, pace.longestRest)
        // Called for during the import, which may have read too early for it.
        let isCalledFor = max(calls.removeValue(forKey: sessionRawId) ?? .distantPast, callForAll) >= started
        rests[sessionRawId] = length > pace.passInterval && !isCalledFor ? now.addingTimeInterval(length) : nil
    }

    mutating func endRest(_ sessionRawId: String, now: Date) {
        rests[sessionRawId] = nil
        calls[sessionRawId] = now
    }

    mutating func endAllRests(now: Date) {
        rests = [:]
        callForAll = now
    }

    /// A full scan sees every change, so nothing is left to look at but what
    /// it reports back.
    mutating func didStartFullScan(now: Date) {
        inHand.formUnion(paths)
        paths = []
        needsFullScan = false
        lastFullScan = now
        lastPass = now
    }

    /// The index now says of all that was looked at whether it changed.
    mutating func didLook() {
        inHand = []
    }

    // MARK: - Asking

    /// Every change that the index does not know of.
    var unregistered: Set<String> { paths.union(inHand) }

    func isResting(_ path: String, now: Date) -> Bool {
        restEnd(of: path).map { $0 > now } ?? false
    }

    /// A session's file, and the folder its subagents write to, are named
    /// after it. So a file that no import has seen yet rests as well.
    private func restEnd(of path: String) -> Date? {
        guard !rests.isEmpty else { return nil }
        return (Self.names(in: path) + [owners[path]].compactMap(\.self)).compactMap { rests[$0] }.max()
    }

    private static func names(in path: String) -> [String] {
        path.split(separator: "/").map { $0.hasSuffix(".jsonl") ? String($0.dropLast(6)) : String($0) }
    }

    func isFullScanDue(now: Date) -> Bool {
        needsFullScan || now.timeIntervalSince(lastFullScan) >= pace.fullScanInterval
    }

    /// nil when there is nothing to look at.
    func nextPass(now: Date) -> Date? {
        guard needsFullScan || !paths.isEmpty else { return nil }
        let earliest = max(now, lastPass.addingTimeInterval(pace.passInterval))
        if needsFullScan { return earliest }
        return paths.map { max(earliest, restEnd(of: $0) ?? earliest) }.min()
    }

    /// The changed files whose session is not resting. The others stay.
    mutating func takeDue(now: Date) -> Set<String> {
        let due = paths.filter { !isResting($0, now: now) }
        paths.subtract(due)
        inHand.formUnion(due)
        if !due.isEmpty { lastPass = now }
        return due
    }
}
