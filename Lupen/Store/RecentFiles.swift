//
//  RecentFiles.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import Foundation

/// The transcripts that were written to in the last minutes, for looking at
/// them directly.
///
/// File events tell us about most changes, but macOS can be minutes late with
/// them, or drop them, when its event daemon is busy. The sessions at work are
/// few, so a look at their files costs next to nothing.
struct RecentFiles {

    struct Findings: Equatable {
        var changed: Set<String> = []
        /// A subagent began to write.
        var hasNewFile = false
    }

    private let window: TimeInterval
    /// What was last seen of each file, by path.
    private(set) var fingerprints: [String: String] = [:]
    /// New files that were reported. The next full scan has them, or leaves
    /// them out for good.
    private var reported: Set<String> = []
    /// The folders for subagents of each file, and when they last changed.
    private var folders: [String: [String: Date]] = [:]

    init(window: TimeInterval) {
        self.window = window
    }

    /// `sources`: every file in the index.
    mutating func follow(_ sources: [StoreSourceFile], now: Date) {
        fingerprints = [:]
        add(sources.filter { isRecent($0.modifiedAt, now: now) })
    }

    /// However long ago they were written to. They stay if that has changed.
    mutating func add(_ sources: [StoreSourceFile]) {
        for source in sources { fingerprints[source.path] = source.fingerprint }
    }

    /// What has changed since the last look, or since the index read it.
    mutating func look(isKnown: (String) -> Bool, now: Date) -> Findings {
        var findings = Findings()
        for (path, seen) in fingerprints {
            guard let file = Self.stat(path) else {
                findings.changed.insert(path)   // Gone.
                fingerprints[path] = nil
                continue
            }
            let fingerprint = StoreSourceFingerprint.make(byteSize: file.byteSize, modifiedAt: file.modifiedAt)
            if fingerprint != seen { findings.changed.insert(path) }
            fingerprints[path] = isRecent(file.modifiedAt, now: now) ? fingerprint : nil

            for new in newlyListedFiles(of: path) where !isKnown(new) && reported.insert(new).inserted {
                findings.hasNewFile = true
            }
        }
        folders = folders.filter { fingerprints[$0.key] != nil }
        return findings
    }

    private func isRecent(_ date: Date?, now: Date) -> Bool {
        date.map { now.timeIntervalSince($0) < window } ?? false
    }

    private static func stat(_ path: String) -> (byteSize: Int64, modifiedAt: Date?)? {
        let values = try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return values?.fileSize.map { (Int64($0), values?.contentModificationDate) }
    }

    /// `<session>.jsonl` → the transcripts in `<session>/subagents/` and in
    /// `workflows/<run>/` below it. Empty while no folder has changed: there
    /// can be hundreds of files.
    private mutating func newlyListedFiles(of path: String) -> [String] {
        guard path.hasSuffix(".jsonl") else { return [] }
        if let seen = folders[path], seen.allSatisfy({ Self.modificationDate($0.key) == $0.value }) { return [] }

        let subagents = String(path.dropLast(6)) + "/subagents", workflows = subagents + "/workflows"
        var dates: [String: Date] = [:], files: [String] = []
        func list(_ folder: String) -> [String] {
            // The date first, so that a file that comes in between is found next time.
            dates[folder] = Self.modificationDate(folder)
            return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { "\(folder)/\($0)" }
        }
        files += list(subagents)
        for run in files.contains(workflows) ? list(workflows) : [] { files += list(run) }
        folders[path] = dates
        return files.filter {
            $0.hasSuffix(".jsonl") && !FileDiscovery.isNonTranscriptWorkflowJSONL(URL(fileURLWithPath: $0))
        }
    }

    private static func modificationDate(_ folder: String) -> Date {
        let values = try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate ?? .distantPast
    }
}
