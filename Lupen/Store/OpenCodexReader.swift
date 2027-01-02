//
//  OpenCodexReader.swift
//  Lupen
//
//  Created by jaden on 2026/12/26.
//

import Foundation

/// Reads the sessions that Codex has open.
///
/// Codex holds a lock on `thread-writer-locks/<session id>.lock` for as long
/// as it may write to a session, and removes the file when it closes it. The
/// format is undocumented, like that of the transcripts.
///
/// Remembers how far it has read, so use one instance on one queue.
final class OpenCodexReader {

    typealias Entry = OpenSessionBoard.Entry

    private struct Lock {
        let sessionId: String
        /// When the session was opened.
        let createdAt: Date?
    }

    private struct Conversation {
        /// Where the session began.
        let folder: String?
        let link: URL?
        /// What the index knew when the session was opened.
        let history: [DialogueStep]
        var tail: CodexRolloutTail
        var entry: Entry?

        var steps: [DialogueStep] {
            guard let start = tail.steps.first?.timestamp else { return history }
            return history.filter { $0.timestamp < start } + tail.steps
        }
    }

    private let home: URL
    private let indexURL: URL
    private let isHeld: (URL) -> Bool

    private var conversations: [String: Conversation] = [:]
    /// Open, but not by the user.
    private var ignoredIds: Set<String> = []

    /// What to follow to learn that the next reading will be different.
    private(set) var paths: Set<String> = []
    /// Neither a crash nor taking a lock that a crash left behind changes a
    /// file, so as long as there are locks they have to be tried again.
    private(set) var hasLocks = false

    init(
        home: URL = CodexSessionDiscovery().codexHome,
        indexURL: URL = LupenPaths.indexDatabaseURL(for: .codex),
        isHeld: @escaping (URL) -> Bool = OpenCodexReader.isHeld
    ) {
        self.home = home
        self.indexURL = indexURL
        self.isHeld = isHeld
    }

    /// In the order the sessions were opened. nil when Codex's folder cannot
    /// be read.
    func read(withBranches readsBranches: Bool) -> [Entry]? {
        let locksFolder = home.appendingPathComponent("thread-writer-locks")
        let titlesFile = home.appendingPathComponent("session_index.jsonl")
        paths = [Self.nearestExisting(locksFolder).path, titlesFile.path]
        guard let locks = heldLocks(in: locksFolder) else {
            forget()
            return nil
        }
        let openIds = Set(locks.map(\.sessionId))
        conversations = conversations.filter { openIds.contains($0.key) }
        ignoredIds.formIntersection(openIds)
        guard !locks.isEmpty else { return [] }
        let titles = CodexSessionTitleIndexReader.read(from: titlesFile)
        return locks.compactMap {
            entry(for: $0, name: titles.title(for: $0.sessionId), readsBranch: readsBranches)
        }
    }

    /// All of a prompt or an answer, as it was written.
    func text(ofStep stepId: String, in sessionId: String) -> String? {
        guard let conversation = conversations[sessionId] else { return nil }
        return (conversation.tail.steps.last { $0.id == stepId } ?? conversation.history.first { $0.id == stepId })?.text
    }

    func forget() {
        conversations = [:]
        ignoredIds = []
    }

    // MARK: - Locks

    private func heldLocks(in folder: URL) -> [Lock]? {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch CocoaError.fileReadNoSuchFile {
            names = []
        } catch {
            LoggerService.shared.logFromAnyThread(.warning, "Codex locks not readable: \(error)", context: "Store")
            hasLocks = false
            return nil
        }
        // `.coordination.lock` belongs to no session.
        let files = names.filter { $0.hasSuffix(".lock") && !$0.hasPrefix(".") }.map(folder.appendingPathComponent)
        hasLocks = !files.isEmpty
        return files.filter(isHeld).map { file in
            Lock(
                sessionId: file.deletingPathExtension().lastPathComponent,
                createdAt: try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
            )
        }.sorted {
            ($0.createdAt ?? .distantPast, $0.sessionId) < ($1.createdAt ?? .distantPast, $1.sessionId)
        }
    }

    /// Asks who holds the lock without ever taking it: Codex could not open
    /// the session at that moment.
    static func isHeld(_ file: URL) -> Bool {
        let descriptor = open(file.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var lock = flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        return fcntl(descriptor, F_GETLK, &lock) == 0 && lock.l_type != Int16(F_UNLCK)
    }

    // MARK: - Sessions

    private func entry(for lock: Lock, name: String?, readsBranch: Bool) -> Entry? {
        let id = lock.sessionId
        guard !ignoredIds.contains(id),
              var conversation = conversations[id] ?? openConversation(id) else { return nil }
        paths.insert(conversation.tail.url.path)
        let hasNews = conversation.tail.read(knownUntil: conversation.history.last?.timestamp)

        var session = OpenSession(
            pid: nil,
            sessionId: id,
            kind: .interactive,
            name: name,
            isNameDerived: false,
            cwd: conversation.tail.folder ?? conversation.folder,
            startedAt: lock.createdAt,
            status: Self.status(after: conversation.tail.lastTurnEvent, openedAt: lock.createdAt),
            statusUpdatedAt: conversation.tail.lastTurnEvent?.date
        )
        session.provider = .codex
        session.link = conversation.link
        if readsBranch, let head = session.cwd.flatMap(GitHead.file) {
            paths.insert(head.path)
            session.branch = GitHead.branch(in: head)
        }

        var entry = conversation.entry
        // An unknown activity is judged by the clock.
        if hasNews || entry?.session != session || session.activity == .unknown {
            let hasSameOverview = !hasNews && entry?.session.activity == session.activity && session.activity != .unknown
            entry = Entry(
                session: session,
                title: name ?? String(id.prefix(8)),
                overview: hasSameOverview
                    ? entry?.overview
                    : SessionOverview.make(steps: conversation.steps, recaps: [], activity: session.activity)
            )
            conversation.entry = entry
        }
        conversations[id] = conversation
        return entry
    }

    /// nil until Codex has written the session's first line.
    private func openConversation(_ id: String) -> Conversation? {
        guard let rollout = rollout(of: id), let metadata = try? CodexSessionMetadataReader.readMetadata(from: rollout)
        else { return nil }
        guard !metadata.isStartedByCodex, !metadata.isSubagentThread else {
            ignoredIds.insert(id)
            return nil
        }
        var history: [DialogueStep] = []
        do {
            history = try ProviderStore.dialogueSteps(sessionId: metadata.scopedId, indexURL: indexURL)
                .filter { $0.kind != .thought || !$0.text.isEmpty }
        } catch {
            LoggerService.shared.logFromAnyThread(
                .warning, "Codex index not readable for an open session: \(error)", context: "Store"
            )
        }
        return Conversation(
            folder: metadata.cwd,
            // One from the command line is open in a terminal.
            link: metadata.originator == "Codex Desktop" ? URL(string: "codex://threads/\(id)") : nil,
            history: history,
            tail: CodexRolloutTail(url: rollout)
        )
    }

    /// A turn that began before the session was opened ended with the process
    /// that had it open then.
    private static func status(
        after last: (event: CodexRolloutTail.TurnEvent, date: Date)?, openedAt: Date?
    ) -> OpenSession.Status {
        guard let last else { return .unknown(nil) }
        return last.event == .started && last.date >= openedAt ?? .distantPast ? .busy : .idle
    }

    // MARK: - Transcripts

    private func rollout(of id: String) -> URL? {
        let suffix = "-\(id).jsonl"
        guard let folders = dayFolders(of: id) else {
            // From before ids told the time, so it was written long ago.
            let file = CodexSessionDiscovery(codexHome: home).discoverRolloutFiles()
                .first { $0.lastPathComponent.hasSuffix(suffix) }
            if file == nil { ignoredIds.insert(id) }
            return file
        }
        for folder in folders {
            if let name = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
                .first(where: { $0.hasSuffix(suffix) }) {
                return folder.appendingPathComponent(name)
            }
        }
        paths.insert(Self.nearestExisting(folders[0]).path)
        return nil
    }

    /// Codex files a transcript under the local day on which the session
    /// began, and a version 7 id begins with that time. The days around it are
    /// for a clock that has changed its zone since.
    private func dayFolders(of id: String) -> [URL]? {
        guard let uuid = UUID(uuidString: id)?.uuid, uuid.6 >> 4 == 7 else { return nil }
        let milliseconds = [uuid.0, uuid.1, uuid.2, uuid.3, uuid.4, uuid.5].reduce(0) { $0 << 8 | UInt64($1) }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        return [0, -1, 1].map { day in
            let parts = Calendar(identifier: .gregorian)
                .dateComponents([.year, .month, .day], from: date.addingTimeInterval(day * 86_400))
            return home.appendingPathComponent(
                String(format: "sessions/%04d/%02d/%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            )
        }
    }

    private static func nearestExisting(_ folder: URL) -> URL {
        var folder = folder
        while folder.path != "/", !FileManager.default.fileExists(atPath: folder.path) {
            folder.deleteLastPathComponent()
        }
        return folder
    }
}

/// Calls back with the open Codex sessions whenever something about them
/// changes.
final class OpenCodexWatcher: @unchecked Sendable {
    /// A turn at work writes many lines a second.
    private static let settleTime: DispatchTimeInterval = .milliseconds(200)
    private static let lockCheckInterval: DispatchTimeInterval = .seconds(10)

    private let queue = DispatchQueue(label: "com.momoraul.lupen.opencodex", qos: .utility)

    // Touched on `queue` only.
    private let reader: OpenCodexReader
    private lazy var files = FileFollower(queue: queue) { [weak self] in self?.schedulePublish() }
    private var followedPaths: Set<String> = []
    private var lockTimer: (any DispatchSourceTimer)?
    private var readsBranches = false
    private var onChange: (@Sendable ([OpenCodexReader.Entry]?) -> Void)?
    private var published: [OpenCodexReader.Entry]??
    private var isPublishScheduled = false

    init(reader: OpenCodexReader = OpenCodexReader()) {
        self.reader = reader
    }

    deinit {
        lockTimer?.cancel()
    }

    /// Delivers the sessions right away, then every change, on a background
    /// queue. nil when they cannot be read.
    func start(withBranches readsBranches: Bool, onChange: @escaping @Sendable ([OpenCodexReader.Entry]?) -> Void) {
        queue.async { [self] in
            self.readsBranches = readsBranches
            self.onChange = onChange
            published = nil
            publish()
        }
    }

    func stop() {
        queue.async { [self] in
            onChange = nil
            files.stop()
            followedPaths = []
            lockTimer?.cancel()
            lockTimer = nil
            reader.forget()
        }
    }

    func text(ofStep stepId: String, in sessionId: String) async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.reader.text(ofStep: stepId, in: sessionId)) }
        }
    }

    private func schedulePublish() {
        guard !isPublishScheduled else { return }
        isPublishScheduled = true
        queue.asyncAfter(deadline: .now() + Self.settleTime) { [weak self] in
            self?.isPublishScheduled = false
            self?.publish()
        }
    }

    private func publish() {
        guard let onChange else { return }
        let entries = reader.read(withBranches: readsBranches)
        files.follow(reader.paths)
        if reader.paths != followedPaths {
            followedPaths = reader.paths
            // They were read before they were followed.
            schedulePublish()
        }
        updateLockTimer()
        guard published != .some(entries) else { return }
        published = .some(entries)
        onChange(entries)
    }

    private func updateLockTimer() {
        guard reader.hasLocks else {
            lockTimer?.cancel()
            lockTimer = nil
            return
        }
        guard lockTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.lockCheckInterval, repeating: Self.lockCheckInterval, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in self?.publish() }
        timer.activate()
        lockTimer = timer
    }
}
