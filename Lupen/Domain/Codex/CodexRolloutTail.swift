//
//  CodexRolloutTail.swift
//  Lupen
//
//  Created by jaden on 2026/12/26.
//

import Foundation

/// What was said last in a Codex transcript, and what has been added since.
///
/// A transcript can have many gigabytes, nearly all of it tool output and
/// copies of the conversation made to compact it. So this starts at the end
/// and goes back only as far as needed, and decodes only the lines whose
/// beginning says that they are of use.
struct CodexRolloutTail {

    enum TurnEvent: Equatable, Sendable {
        case started, completed, aborted
    }

    let url: URL
    /// Oldest first. A step's id is good for as long as this value is.
    private(set) var steps: [DialogueStep] = []
    private(set) var lastTurnEvent: (event: TurnEvent, date: Date)?
    /// Where the session works now, if it said so in what was read.
    private(set) var folder: String?

    private var turnId = ""
    /// The first line that has not been read. It may be half written.
    private var end: UInt64 = 0
    private var fileNumber: UInt64?

    /// Enough to see where a session stands when the index knows nothing.
    private static let wantedAsks = 10

    init(url: URL) {
        self.url = url
    }

    /// Reads what has been added or, the first time, back from the end.
    ///
    /// - Parameters:
    ///   - date: up to when the conversation is known from elsewhere.
    ///   - limit: goes back no further than this many bytes, even if it has
    ///     not reached that date.
    /// - Returns: whether anything changed.
    @discardableResult
    mutating func read(knownUntil date: Date? = nil, limit: UInt64 = 256 << 20, window: UInt64 = 4 << 20) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0 else { return false }
        let size = UInt64(max(info.st_size, 0))
        let isSameFile = fileNumber == info.st_ino && size >= end
        if isSameFile, size == end { return false }

        let lines: [Line]
        if isSameFile {
            let found = Self.scan(file.fileDescriptor, from: end, to: size)
            end = found.end ?? end
            lines = found.lines
        } else {
            self = CodexRolloutTail(url: url)
            fileNumber = info.st_ino
            (lines, end) = Self.lastLines(
                of: file.fileDescriptor, size: size, knownUntil: date, limit: limit, window: window
            )
        }
        lines.forEach { apply($0) }
        return !isSameFile || !lines.isEmpty
    }

    // MARK: - What a line says

    private struct Line {
        let offset: UInt64
        let date: Date
        let type: String
        let payload: CodexEntry.Payload

        var isTurnEvent: Bool { type == "event_msg" }
        var isAsk: Bool {
            payload.role == "user" && payload.messageText.flatMap(OverviewText.humanAsk) != nil
        }
    }

    private mutating func apply(_ line: Line) {
        turnId = line.payload.turnId ?? turnId
        switch (line.type, line.payload.type) {
        case ("turn_context", _):
            folder = line.payload.cwd ?? folder
        case (_, "message"):
            guard let text = line.payload.messageText else { return }
            switch line.payload.role {
            case "user": add(.prompt, text, from: line)
            case "assistant": add(.reply, text, from: line)
            default: break
            }
        case (_, "task_started"):
            lastTurnEvent = (.started, line.date)
        case (_, "task_complete"):
            lastTurnEvent = (.completed, line.date)
            if steps.last?.kind != .reply { add(.stop, "", from: line) }
        case (_, "turn_aborted"):
            lastTurnEvent = (.aborted, line.date)
            add(.interruption, "", from: line)
        default:
            break
        }
    }

    private mutating func add(_ kind: StepKind, _ text: String, from line: Line) {
        steps.append(DialogueStep(
            id: "\(line.offset)", turnId: turnId, kind: kind, timestamp: line.date, text: text
        ))
    }

    // MARK: - Finding the lines

    /// The end of the file in windows that grow, last one first.
    private static func lastLines(
        of file: Int32, size: UInt64, knownUntil date: Date?, limit: UInt64, window: UInt64
    ) -> (lines: [Line], end: UInt64) {
        var lines: [Line] = []
        var end: UInt64?
        var upper = size
        var span = window
        let floor = size > limit ? size - limit : 0
        while upper > floor {
            let lower = upper - floor > span ? upper - span : floor
            let found = scan(file, from: lower, to: upper)
            end = end ?? found.end
            // Nothing begins in there when a single line fills all of it.
            if let first = found.first {
                lines = found.lines + lines
                upper = first
            }
            if lower == floor || isEnough(lines, knownUntil: date) { break }
            span *= 2
        }
        return (lines, end ?? size)
    }

    private static func isEnough(_ lines: [Line], knownUntil date: Date?) -> Bool {
        guard let first = lines.first, lines.contains(where: \.isTurnEvent) else { return false }
        if let date { return first.date <= date }
        return lines.count(where: \.isAsk) >= wantedAsks
    }

    /// Room for the envelope of a line and the type of its payload.
    private static let headLength = 256
    private static let chunkSize = 1 << 20

    /// - Parameter lower: anywhere in a line, which is then left out.
    /// - Returns: the lines of use, where the first line begins, and where the
    ///   one begins that has no line break yet. nil where no line begins.
    private static func scan(
        _ file: Int32, from lower: UInt64, to upper: UInt64
    ) -> (lines: [Line], first: UInt64?, end: UInt64?) {
        var lines: [Line] = []
        var first: UInt64?
        var lineStart: UInt64? = lower == 0 ? 0 : nil
        var head: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        // The byte before tells whether a line begins at `lower`.
        var position = lower == 0 ? 0 : lower - 1
        while position < upper {
            let count = pread(file, &chunk, Int(min(UInt64(chunkSize), upper - position)), off_t(position))
            guard count > 0 else { break }
            chunk.withUnsafeBytes { bytes in
                var start = 0
                while start < count, let base = bytes.baseAddress {
                    let lineBreak = memchr(base + start, 0x0A, count - start).map { base.distance(to: UnsafeRawPointer($0)) }
                    let stop = lineBreak ?? count
                    if lineStart != nil, head.count < headLength {
                        head.append(contentsOf: bytes[start..<min(stop, start + headLength - head.count)])
                    }
                    guard lineBreak != nil else { break }
                    let next = position + UInt64(stop) + 1
                    if let lineStart {
                        first = first ?? lineStart
                        if isOfUse(head), let line = line(in: file, at: lineStart, length: next - 1 - lineStart) {
                            lines.append(line)
                        }
                    }
                    lineStart = next
                    head.removeAll(keepingCapacity: true)
                    start = stop + 1
                }
            }
            position += UInt64(count)
        }
        if let lineStart, lineStart < upper { first = first ?? lineStart }
        return (lines, first, lineStart)
    }

    private static func line(in file: Int32, at offset: UInt64, length: UInt64) -> Line? {
        var data = Data(count: Int(length))
        let count = data.withUnsafeMutableBytes { pread(file, $0.baseAddress, $0.count, off_t(offset)) }
        guard count == data.count, let entry = CodexLineReader.decodeEntries(from: [data]).entries.first,
              let type = entry.type, let payload = entry.payload,
              let date = CodexTimestampParser.parse(entry.timestamp) else { return nil }
        return Line(offset: offset, date: date, type: type, payload: payload)
    }

    /// Whole lines can have 50 MB. A compacted conversation holds messages as
    /// well, so the type of the line has to match first.
    private static func isOfUse(_ head: [UInt8]) -> Bool {
        guard let (type, rest) = nextType(in: head[...]) else { return false }
        switch type {
        case "turn_context":
            return true
        case "response_item":
            return nextType(in: rest)?.type == "message"
        case "event_msg":
            return nextType(in: rest).map { ["task_started", "task_complete", "turn_aborted"].contains($0.type) } ?? false
        default:
            return false
        }
    }

    private static let typeKey = Array(#""type":""#.utf8)

    private static func nextType(in head: ArraySlice<UInt8>) -> (type: String, rest: ArraySlice<UInt8>)? {
        guard let key = head.firstRange(of: typeKey),
              let quote = head[key.upperBound...].firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        return (String(decoding: head[key.upperBound..<quote], as: UTF8.self), head[quote...])
    }
}
