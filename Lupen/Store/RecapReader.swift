//
//  RecapReader.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// Reads the recap lines (`away_summary`) of a Claude Code transcript.
///
/// The index does not carry them, and adding them would re-import every
/// transcript. An actor, so a first read of a large file stays off the main
/// thread; later reads continue from the last complete line.
actor RecapReader {

    private struct Progress {
        var fileNumber: Int?
        var offset: UInt64 = 0
        var recaps: [Recap] = []
        /// Where the session was opened.
        var startFolder: String?
    }

    private var progressByPath: [String: Progress] = [:]

    func recaps(in url: URL) -> [Recap] {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            progressByPath[url.path] = nil
            return []
        }
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.intValue

        var progress = progressByPath[url.path] ?? Progress()
        if progress.fileNumber != fileNumber || size < progress.offset {
            progress = Progress(fileNumber: fileNumber)
        }
        if size > progress.offset {
            read(url, into: &progress)
        }
        progressByPath[url.path] = progress
        return progress.recaps
    }

    /// The folders the session has worked in, as of the last `recaps(in:)`.
    func folders(in url: URL) -> Set<String> {
        guard let progress = progressByPath[url.path] else { return [] }
        return Set((progress.recaps.map(\.folder) + [progress.startFolder]).compactMap(\.self))
    }

    // MARK: - Scanning

    private static let chunkSize = 1 << 22
    private static let newline: UInt8 = 0x0A
    private static let marker = Data(#""away_summary""#.utf8)

    /// Not `JSONLLineReader`: it hands out a half-written last line and moves
    /// past it, which would lose a recap caught mid-write.
    private func read(_ url: URL, into progress: inout Progress) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: progress.offset)
            var pending = Data()
            // Without the pool every chunk stays until the whole file is read.
            while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: Self.chunkSize) }),
                  !chunk.isEmpty {
                guard let lastNewline = chunk.lastIndex(of: Self.newline) else {
                    pending.append(chunk)
                    continue
                }
                pending.append(chunk[chunk.startIndex...lastNewline])
                progress.recaps.append(contentsOf: Self.recaps(in: pending))
                if progress.startFolder == nil { progress.startFolder = Self.folder(in: pending) }
                progress.offset += UInt64(pending.count)
                pending = Data(chunk[(lastNewline + 1)...])
            }
        } catch {
            LoggerService.shared.logFromAnyThread(
                .warning,
                "recap read stopped at \(progress.offset) in \(url.lastPathComponent): \(error)",
                context: "Store"
            )
        }
    }

    static func recaps(in lines: Data) -> [Recap] {
        var found: [Recap] = []
        var searchStart = lines.startIndex
        while let hit = lines.range(of: marker, in: searchStart..<lines.endIndex) {
            let lineStart = lines[..<hit.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? lines.startIndex
            let lineEnd = lines[hit.upperBound...].firstIndex(of: newline) ?? lines.endIndex
            if let recap = recap(from: lines[lineStart..<lineEnd]) { found.append(recap) }
            searchStart = lineEnd
        }
        return found
    }

    private static let folderMarker = Data(#""cwd":""#.utf8)

    private static func folder(in lines: Data) -> String? {
        guard let hit = lines.range(of: folderMarker) else { return nil }
        let start = lines[..<hit.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? lines.startIndex
        let end = lines[hit.upperBound...].firstIndex(of: newline) ?? lines.endIndex
        return try? JSONDecoder().decode(Place.self, from: lines[start..<end]).cwd
    }

    // MARK: - Decoding

    private struct Place: Decodable {
        let cwd: String?
    }

    private struct Line: Decodable {
        let type: String?
        let subtype: String?
        let content: String?
        let timestamp: String?
        let isSidechain: Bool?
        let cwd: String?
    }

    private static func recap(from line: Data) -> Recap? {
        guard let decoded = try? JSONDecoder().decode(Line.self, from: line),
              decoded.type == "system", decoded.subtype == "away_summary",
              decoded.isSidechain != true,
              let timestamp = decoded.timestamp,
              let createdAt = try? Date(timestamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
              let content = decoded.content
        else { return nil }
        let text = content.replacingOccurrences(
            of: #"\s*\((?:turn off recaps|disable recaps)[^)]*\)\s*$"#, with: "", options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : Recap(text: text, createdAt: createdAt, folder: decoded.cwd)
    }
}
