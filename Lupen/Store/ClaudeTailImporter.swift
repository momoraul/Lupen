//
//  ClaudeTailImporter.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import Foundation

/// Why a session has to be read from its first byte after all.
enum NeedsFullImport: Error, Equatable {
    case neverImported
    /// Its files are as the index has them, so something else is wanted: a
    /// new price table, say, which changes every turn.
    case nothingNew
    /// It has no transcript of its own, or more than one.
    case severalTranscripts
    /// It shares files, or lines of a file, with another session.
    case sharedWithAnotherSession
    /// What the index has read is no longer in the file as it was.
    case rewritten
    /// The new lines belong to its first turn, or come before it.
    case reachesFirstTurn
    /// A subagent's lines and the transcript's make up one turn, or say the
    /// same thing twice.
    case subagentMixedIn
    /// A new line changes how lines before the last turns fit together.
    case earlierTurnsChange
}

/// Brings the index up to date with a session that only grew.
///
/// A transcript is appended to, so what comes before the new lines is what
/// it was at the last import. Reading starts at the earliest turn that one of
/// them belongs to, and what is read goes through the same steps as in a full
/// import.
///
/// The index has to end up as a full import would leave it. Where that is not
/// certain this throws `NeedsFullImport`, with nothing written.
struct ClaudeTailImporter {
    private typealias FileParse = ClaudeDetailImporter.FileParse
    private typealias OriginKey = ClaudeDetailImporter.OriginKey

    /// Each pass reads further back. A session that needs more of them than
    /// this is not one that only grew.
    private static let passLimit = 4
    private static let settledWorkflowStatuses: Set<String> = ["completed", "failed", "killed", "cancelled"]

    private let importer: ClaudeDetailImporter
    private let unit: ClaudeImportUnit
    private let session: StoreImportedSession
    private let transcript: ClaudeImportUnit.SourceFile
    private let source: StoreSourceFile
    private let sourceId: Int64
    private let sourceByPath: [String: StoreSourceFile]

    private let stepByUuid: [String: StoreImportedSession.Step]
    private let turnByRequest: [String: String]
    private let sourcesByTurn: [String: Set<Int64>]
    /// Lines of the transcript, and those of the subagents' files.
    private let lineByUuid: [String: StoreImportedSession.Line]
    private let subagentLineSource: [String: Int64]
    /// Where each turn of the transcript starts in it.
    private let turnStart: [String: Int64]
    /// The steps of the transcript: where they are, and when they happened.
    private let transcriptSteps: [(byteOffset: Int64, timestamp: Date, turnStart: Int64)]
    private let lastLine: StoreImportedSession.Line

    init(importer: ClaudeDetailImporter, unit: ClaudeImportUnit) throws {
        let transcripts = unit.files.filter { !$0.isSubagent }
        guard transcripts.count == 1, let transcript = transcripts.first else {
            throw NeedsFullImport.severalTranscripts
        }
        guard let session = try importer.writer.importedSession(rawId: unit.sessionRawId) else {
            throw NeedsFullImport.neverImported
        }
        let sourceByPath = Dictionary(session.sources.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        guard let source = sourceByPath[Self.path(of: transcript)], let sourceId = source.id,
              source.importedAt != nil, source.lineCount != nil,
              session.shell.firstPrompt != nil, session.shell.cachedTitle != nil, !session.turns.isEmpty
        else { throw NeedsFullImport.neverImported }
        guard unit.files.contains(where: { sourceByPath[Self.path(of: $0)]?.parseState != .imported }),
              !session.hasStaleCosts
        else { throw NeedsFullImport.nothingNew }
        let sourceIds = Set(session.sources.compactMap(\.id))
        guard !session.sharesFiles, session.lines.allSatisfy({ sourceIds.contains($0.sourceId) }),
              session.turns.allSatisfy({ sourceIds.contains($0.sourceId) })
        else { throw NeedsFullImport.sharedWithAnotherSession }

        self.importer = importer
        self.unit = unit
        self.session = session
        self.transcript = transcript
        self.source = source
        self.sourceId = sourceId
        self.sourceByPath = sourceByPath
        stepByUuid = Dictionary(session.steps.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })

        var turnByRequest: [String: String] = [:]
        var sourcesByTurn: [String: Set<Int64>] = [:]
        for step in session.steps {
            if let request = step.requestId { turnByRequest[request] = step.turnId }
            sourcesByTurn[step.turnId, default: []].insert(step.sourceId)
        }
        self.turnByRequest = turnByRequest
        self.sourcesByTurn = sourcesByTurn

        var lineByUuid: [String: StoreImportedSession.Line] = [:]
        var subagentLineSource: [String: Int64] = [:]
        var turnStart: [String: Int64] = [:]
        for line in session.lines {
            guard line.sourceId == sourceId else {
                subagentLineSource[line.uuid] = line.sourceId
                continue
            }
            lineByUuid[line.uuid] = line
            if let turn = stepByUuid[line.uuid]?.turnId {
                turnStart[turn] = min(turnStart[turn] ?? .max, line.byteOffset)
            }
        }
        self.lineByUuid = lineByUuid
        self.subagentLineSource = subagentLineSource
        self.turnStart = turnStart
        transcriptSteps = session.steps.compactMap { step in
            guard let line = lineByUuid[step.uuid], let start = turnStart[step.turnId] else { return nil }
            return (line.byteOffset, step.timestamp ?? .distantPast, start)
        }
        guard let lastLine = lineByUuid.values.max(by: { $0.byteOffset < $1.byteOffset }) else {
            throw NeedsFullImport.neverImported
        }
        self.lastLine = lastLine
    }

    // MARK: - Import

    func run(isCancelled: () -> Bool) throws -> ClaudeDetailImporter.Outcome {
        // Whatever is taken out of the file or put into it moves its last line.
        guard isInPlace(lastLine) else { throw NeedsFullImport.rewritten }

        let changed = try changedSubagents()
        let (offset, tail) = try readTail(changed: changed)
        let linked = try linkedSubagents(of: tail, except: changed)
        var parses = [tail] + changed + linked
        try dropRepeatedLines(in: &parses, from: offset)

        // The same steps as in a full import, on these lines only.
        let assembler = ConversationAssembler(resolvesAttachments: false)
        var originByKey: [OriginKey: Int] = [:]
        for (index, parse) in parses.enumerated() {
            assembler.registerParentLinks(parse.rawParentLinks)
            for entry in parse.entries {
                originByKey[OriginKey(sessionId: entry.sessionId, uuid: entry.uuid)] = index
            }
        }
        assembler.ingest(parses.flatMap(\.entries))
        let turnsBySession = assembler.turnsBySession()

        var outcome = ClaudeDetailImporter.Outcome()
        var payloads = parses.map { parse in
            var payload = StoreSourcePayload()
            payload.parentLinks = parse.parentLinks
            payload.diagnostics = parse.diagnostics
            payload.rawLocators = parse.rawLocators
            return payload
        }
        importer.appendRequestRows(
            parses: parses, originByKey: originByKey, payloads: &payloads, outcome: &outcome
        )
        let linksBySession = importer.appendSubagentLinkRows(
            parses: parses, unit: unit, turnsBySession: turnsBySession, payloads: &payloads, outcome: &outcome
        )
        importer.appendConversationRows(
            turnsBySession: turnsBySession, originByKey: originByKey, linksBySession: linksBySession,
            payloads: &payloads, outcome: &outcome
        )

        // The linked ones were read for the totals of the turns that started
        // them. Their own rows are in the index already.
        payloads.removeLast(linked.count)
        parses.removeLast(linked.count)
        let replaced = try replacedTurns(by: payloads, from: offset, changed: changed)

        if isCancelled() {
            outcome.cancelled = true
            return outcome
        }
        let parts = zip(parses, payloads).enumerated().map { index, part in
            StoreSessionTail.Part(
                source: storedSource(of: part.0, from: index == 0 ? offset : 0),
                byteOffset: index == 0 ? offset : 0,
                payload: part.1
            )
        }
        guard try importer.writer.replaceTail(StoreSessionTail(
            shell: shell(tail: tail, billable: parses.flatMap(\.entries).filter(Self.isBillable)),
            replacedTurnIds: replaced,
            parts: parts
        )) else { throw NeedsFullImport.subagentMixedIn }
        try SessionCostFinalizer(writer: importer.writer).finalize(sessionId: session.shell.id)

        outcome.importedSources = parts.count
        outcome.diagnosticRows = payloads.reduce(0) { $0 + $1.diagnostics.count }
        outcome.unitComplete = true
        outcome.tailOffset = offset
        return outcome
    }

    private static func isBillable(_ entry: RichEntry) -> Bool {
        entry.entryType == .assistant && entry.usage != nil
    }

    private static func path(of file: ClaudeImportUnit.SourceFile) -> String {
        file.url.standardizedFileURL.path
    }

    private func isInPlace(_ line: StoreImportedSession.Line) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: transcript.url) else { return false }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(line.byteOffset))) != nil,
              let data = try? handle.read(upToCount: Int(line.byteLength)) else { return false }
        return data.count == line.byteLength
            && data.first == UInt8(ascii: "{") && data.last == UInt8(ascii: "}")
            && data.range(of: Data("\"\(line.uuid)\"".utf8)) != nil
    }

    // MARK: - Where to start

    /// Reads the transcript from the earliest turn that a new line, or a
    /// changed subagent, belongs to. Reading further back can bring up lines
    /// that belong to a turn before that, so it repeats until none does.
    private func readTail(changed: [FileParse]) throws -> (offset: Int64, parse: FileParse) {
        var offset = turnStart.values.max() ?? 0
        let changedAgents = Set(changed.flatMap(\.entries).compactMap(\.agentId))
        for link in session.links {
            let isSettled = link.workflowStatus.map(Self.settledWorkflowStatuses.contains) ?? true
            guard changedAgents.contains(link.agentId) || !isSettled,
                  let turn = stepByUuid[link.stepUuid]?.turnId else { continue }
            offset = min(offset, try start(of: turn))
        }
        offset = wholeTurns(from: offset, earliest: .distantFuture)

        for _ in 0..<Self.passLimit {
            guard let first = lineByUuid.values.first(where: { $0.byteOffset == offset }) else {
                throw NeedsFullImport.rewritten
            }
            guard let parse = importer.parseFile(transcript, from: offset, firstLine: first.number),
                  parse.entries.first?.uuid == first.uuid else { throw NeedsFullImport.rewritten }
            let needed = try earliestTurn(neededBy: parse, from: offset)
            if needed >= offset {
                // The titles and the start of the session come from this one.
                guard let opening = session.turns.first(where: { $0.sourceId == sourceId }),
                      offset > (turnStart[opening.id] ?? 0) else { throw NeedsFullImport.reachesFirstTurn }
                return (offset, parse)
            }
            offset = needed
        }
        throw NeedsFullImport.earlierTurnsChange
    }

    private func start(of turn: String) throws -> Int64 {
        guard let start = turnStart[turn] else { throw NeedsFullImport.subagentMixedIn }
        return start
    }

    /// Moves `offset` back until no turn is cut in two and nothing before it
    /// happened later than what comes after it. Lines are put together in the
    /// order they happened, which for a prompt that waited in the queue is
    /// not the order they were written in.
    private func wholeTurns(from offset: Int64, earliest: Date) -> Int64 {
        var (offset, earliest) = (offset, earliest)
        while true {
            var start = offset
            for step in transcriptSteps where step.byteOffset >= offset {
                start = min(start, step.turnStart)
                earliest = min(earliest, step.timestamp)
            }
            for step in transcriptSteps where step.byteOffset < offset && step.timestamp > earliest {
                start = min(start, step.turnStart)
            }
            if start == offset { return offset }
            offset = start
        }
    }

    /// Follows every line of `parse` to the turn it belongs to, the way
    /// `ConversationAssembler` does, and returns the start of the earliest.
    private func earliestTurn(neededBy parse: FileParse, from offset: Int64) throws -> Int64 {
        let entries = parse.entries.filter { !isStored($0.uuid, before: offset) }
        var needed = wholeTurns(from: offset, earliest: entries.map(\.timestamp).min() ?? .distantFuture)
        let parentByUuid = Dictionary(
            parse.rawParentLinks.map { ($0.uuid, $0.parentUuid) }, uniquingKeysWith: { $1 }
        )

        var placed: Set<String> = []
        for entry in entries.sorted(by: { $0.timestamp < $1.timestamp }) {
            defer { placed.insert(entry.uuid) }
            guard entry.sessionId == unit.sessionRawId else { throw NeedsFullImport.sharedWithAnotherSession }
            guard subagentLineSource[entry.uuid] == nil else { throw NeedsFullImport.subagentMixedIn }
            if Self.isBillable(entry), let turn = turnByRequest[entry.requestId ?? entry.uuid] {
                needed = min(needed, try start(of: turn))
            }

            var parent = entry.parentUuid
            if !entry.isImageSourceMeta, !entry.isSystemInjected, StepBuilder.classify(entry) == .prompt {
                // A prompt opens a turn, unless it answers another prompt.
                guard let uuid = parent, let line = lineByUuid[uuid], line.byteOffset < offset,
                      let step = stepByUuid[uuid], step.kind == StepKind.prompt.rawValue else { continue }
                needed = min(needed, try start(of: step.turnId))
                continue
            }
            var visited: Set<String> = []
            while let uuid = parent, !placed.contains(uuid), let next = parentByUuid[uuid],
                  visited.insert(uuid).inserted {
                parent = next
            }
            if let uuid = parent, !placed.contains(uuid), !visited.contains(uuid),
               let turn = try turn(ofStoredLine: uuid) {
                needed = min(needed, try start(of: turn))
            }
        }

        // A line that was waiting for its parent finds it only now.
        let earlier = try importer.writer.children(of: Set(parentByUuid.keys), sessionId: session.shell.id)
        guard earlier.allSatisfy({ parentByUuid[$0] != nil }) else { throw NeedsFullImport.earlierTurnsChange }
        return needed
    }

    private func turn(ofStoredLine uuid: String) throws -> String? {
        var line = uuid
        var visited: Set<String> = []
        while visited.insert(line).inserted {
            if let step = stepByUuid[line] { return step.turnId }
            guard let parent = try importer.writer.parents(of: [line], sessionId: session.shell.id)[line] else {
                return nil
            }
            line = parent
        }
        return nil
    }

    private func isStored(_ uuid: String, before offset: Int64) -> Bool {
        lineByUuid[uuid].map { $0.byteOffset < offset } ?? false
    }

    // MARK: - Subagents

    private func changedSubagents() throws -> [FileParse] {
        try unit.files.filter { file in
            file.isSubagent && sourceByPath[Self.path(of: file)]?.parseState != .imported
        }.map(readSubagent)
    }

    /// The unchanged subagents that turns of `tail` started.
    private func linkedSubagents(of tail: FileParse, except changed: [FileParse]) throws -> [FileParse] {
        let known = Set(changed.flatMap(\.entries).compactMap(\.agentId))
        let agents = Set(SubAgentLinker.extractLinks(
            fromParentLines: tail.linkerCandidateLines, parentFileURL: transcript.url
        ).map(\.agentId)).subtracting(known)
        guard !agents.isEmpty else { return [] }
        let sources = Set(session.steps.filter { $0.agentId.map(agents.contains) ?? false }.map(\.sourceId))
        return try unit.files.filter { file in
            file.isSubagent && sourceByPath[Self.path(of: file)]?.id.map(sources.contains) ?? false
        }.map(readSubagent)
    }

    private func readSubagent(_ file: ClaudeImportUnit.SourceFile) throws -> FileParse {
        guard let source = sourceByPath[Self.path(of: file)], let id = source.id,
              !sourcesByTurn.values.contains(where: { $0.count > 1 && $0.contains(id) })
        else { throw NeedsFullImport.subagentMixedIn }
        guard let parse = importer.parseFile(file) else { throw NeedsFullImport.rewritten }
        guard parse.customTitle == nil, parse.entries.allSatisfy({ $0.sessionId == unit.sessionRawId }) else {
            throw NeedsFullImport.sharedWithAnotherSession
        }
        return parse
    }

    /// A line that is in the session twice counts where it is first: in the
    /// transcript, then in the subagents by path.
    private func dropRepeatedLines(in parses: inout [FileParse], from offset: Int64) throws {
        // A replay can correct usage in a file outside this tail. Only a
        // whole import can compare all copies and rewrite the owning turn.
        var billable = Set<String>()
        for index in parses.indices {
            for entry in parses[index].entries where entry.usage != nil {
                guard !isStored(entry.uuid, before: offset),
                      billable.insert(entry.uuid).inserted else { throw NeedsFullImport.subagentMixedIn }
            }
            parses[index].drop { isStored($0, before: offset) }
        }
        ClaudeDetailImporter.dropReplayedLines(in: &parses)

        let inTail = Set(parses[0].entries.map(\.uuid))
        let read = Set(parses.compactMap { sourceByPath[$0.path]?.id })
        let pathById = Dictionary(uniqueKeysWithValues: session.sources.compactMap { source in
            source.id.map { ($0, source.path) }
        })
        for index in parses.indices.dropFirst() {
            var isElsewhere: Set<String> = []
            for entry in parses[index].entries {
                guard let owner = subagentLineSource[entry.uuid], !read.contains(owner),
                      let path = pathById[owner] else { continue }
                guard entry.usage == nil, path < parses[index].path else { throw NeedsFullImport.subagentMixedIn }
                isElsewhere.insert(entry.uuid)
            }
            parses[index].drop(isElsewhere.contains)

            let own = Set(parses[index].rawParentLinks.map(\.uuid))
            let outside = Set(parses[index].rawParentLinks.compactMap(\.parentUuid)).subtracting(own)
            guard outside.allSatisfy({ stepByUuid[$0] == nil && !inTail.contains($0) }) else {
                throw NeedsFullImport.subagentMixedIn
            }
        }
    }

    // MARK: - What to write

    private func replacedTurns(
        by payloads: [StoreSourcePayload], from offset: Int64, changed: [FileParse]
    ) throws -> Set<String> {
        let changedIds = Set(changed.compactMap { sourceByPath[$0.path]?.id })
        let replaced = Set(session.turns.filter { turn in
            turn.sourceId == sourceId
                ? (turnStart[turn.id] ?? .max) >= offset
                : changedIds.contains(turn.sourceId)
        }.map(\.id))
        guard replaced.allSatisfy({ sourcesByTurn[$0]?.count == 1 }) else { throw NeedsFullImport.subagentMixedIn }

        let turns = payloads.flatMap(\.turns)
        let ids = Set(turns.map(\.id))
        guard replaced.isSubset(of: ids), ids.subtracting(replaced).isDisjoint(with: session.turns.map(\.id)) else {
            throw NeedsFullImport.earlierTurnsChange
        }
        // The search table keeps a turn's prompt, its first step, and finding
        // the old entry would take a walk through all of it.
        let openings = Dictionary(session.steps.compactMap { step in
            step.ordinal == 0 && step.kind == StepKind.prompt.rawValue ? (step.turnId, step.uuid) : nil
        }, uniquingKeysWith: { first, _ in first })
        for step in payloads.flatMap(\.steps) where step.ordinal == 0 && replaced.contains(step.turnId) {
            guard openings[step.turnId] == (step.kind == StepKind.prompt.rawValue ? step.uuid : nil) else {
                throw NeedsFullImport.earlierTurnsChange
            }
        }
        let opening = session.turns[0].startTime ?? .distantPast
        guard turns.allSatisfy({ ($0.startTime ?? .distantPast) > opening }) else {
            throw NeedsFullImport.reachesFirstTurn
        }
        return replaced
    }

    private func storedSource(of parse: FileParse, from offset: Int64) -> StoreSourceFile {
        var stored = parse.storeSourceFile(unit: unit)
        stored.parseState = .imported
        stored.importedAt = Date()
        if offset > 0, let first = lineByUuid.values.first(where: { $0.byteOffset == offset })?.number {
            let readBefore = first..<max(first, source.lineCount ?? 0)
            stored.rejectedLineCount = (source.rejectedLineCount ?? 0)
                - parse.rejectedLines.filter(readBefore.contains).count + parse.rejectedLines.count
        }
        return stored
    }

    /// Only what the new lines can change. The store keeps the rest.
    private func shell(tail: FileParse, billable: [RichEntry]) -> StoreSessionRow {
        var latest: RichEntry?
        for entry in billable where entry.gitBranch != nil && entry.timestamp >= latest?.timestamp ?? .distantPast {
            latest = entry
        }
        let isLatest = (latest?.timestamp ?? .distantPast) >= (session.shell.endTime ?? .distantPast)
        return StoreSessionRow(
            id: session.shell.id,
            rawId: session.shell.rawId,
            projectPath: unit.projectPath,
            slug: session.shell.slug == nil ? tail.slug : nil,
            startTime: billable.map(\.timestamp).min(),
            endTime: billable.map(\.timestamp).max(),
            customTitle: tail.customTitle,
            lastGitBranch: isLatest ? latest?.gitBranch : nil,
            detailState: .complete,
            logicalParentUuid: session.shell.logicalParentUuid == nil ? tail.logicalParentUuid : nil
        )
    }
}

extension ClaudeDetailImporter {
    /// nil when the session has to be read whole.
    func importTail(of unit: ClaudeImportUnit, isCancelled: () -> Bool) throws -> Outcome? {
        do {
            return try ClaudeTailImporter(importer: self, unit: unit).run(isCancelled: isCancelled)
        } catch is NeedsFullImport {
            return nil
        } catch where ProviderDatabase.isDiskFull(error) {
            // There is no room for the whole session either.
            throw error
        } catch {
            // A full import does not depend on what the index holds.
            LoggerService.shared.logFromAnyThread(
                .warning, "Reading \(unit.sessionRawId) whole: \(error)", context: "Store"
            )
            return nil
        }
    }
}
