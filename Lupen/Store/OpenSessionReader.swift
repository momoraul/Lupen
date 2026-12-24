//
//  OpenSessionReader.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// A Claude Code session that is running right now.
struct OpenSession: Equatable, Sendable, Identifiable {

    enum Kind: Equatable, Sendable {
        case interactive
        /// Moved to the background with `/bg`.
        case background
        case other(String)
    }

    enum Status: Equatable, Sendable {
        case busy
        case idle
        /// The answer is finished; a command it started is still running.
        case shell
        case waiting(for: String?)
        case unknown(String?)
    }

    let pid: Int32
    /// Without the provider prefix, i.e. `Session.rawSessionId`.
    let sessionId: String
    let kind: Kind
    let name: String?
    /// The name was made from the folder, not chosen by anyone.
    let isNameDerived: Bool
    let cwd: String?
    let startedAt: Date?
    let status: Status
    let statusUpdatedAt: Date?
    /// What the folder has checked out. nil unless the watcher reads branches.
    var branch: String?
    /// The Claude Code release the process runs, e.g. `2.1.358`.
    var claudeVersion: String?

    var id: String { sessionId }

    var activity: SessionActivity {
        switch status {
        case .busy: .working
        case .idle, .shell: .finished
        case .waiting(let reason):
            reason == "permission prompt" ? .waitingForPermission : .waitingForInput
        case .unknown: .unknown
        }
    }
}

/// Reading failed ≠ nothing is open: callers hide the surface for the first
/// and may say "no open sessions" for the second.
enum OpenSessionListing: Equatable, Sendable {
    /// In the order the sessions were opened.
    case sessions([OpenSession])
    case unreadable
}

/// Reads `~/.claude/sessions/<pid>.json`, one file per running session.
///
/// The format is undocumented, so every field but the session id is optional.
/// The `.key` files beside them hold credentials and are never opened.
struct OpenSessionReader: Sendable {

    static var defaultDirectory: URL {
        FileDiscovery().baseDirectory.appendingPathComponent("sessions")
    }

    let directory: URL
    /// (pid, start time recorded in the file) → still the same process.
    let isRunning: @Sendable (Int32, Date?) -> Bool

    init(
        directory: URL = OpenSessionReader.defaultDirectory,
        isRunning: @escaping @Sendable (Int32, Date?) -> Bool = OpenSessionReader.isProcessRunning
    ) {
        self.directory = directory
        self.isRunning = isRunning
    }

    /// The `<pid>.json` files, and nothing else in the folder.
    func statusFiles() throws -> [(pid: Int32, url: URL)] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).compactMap { name in
            guard name.hasSuffix(".json"), let pid = Int32(name.dropLast(".json".count)) else { return nil }
            return (pid, directory.appendingPathComponent(name))
        }
    }

    func read() -> OpenSessionListing {
        guard let files = try? statusFiles() else { return .unreadable }

        var newestById: [String: OpenSession] = [:]
        var unreadableCount = 0
        for (pid, url) in files {
            let file = (try? Data(contentsOf: url))
                .flatMap { try? JSONDecoder().decode(File.self, from: $0) }
            guard isRunning(pid, file?.processStart) else { continue }
            guard let session = file?.session(pid: pid) else {
                unreadableCount += 1
                continue
            }
            // The same conversation resumed in two terminals is one session.
            if let other = newestById[session.sessionId],
               (other.statusUpdatedAt ?? .distantPast) > (session.statusUpdatedAt ?? .distantPast) {
                continue
            }
            newestById[session.sessionId] = session
        }

        if unreadableCount > 0 {
            LoggerService.shared.logFromAnyThread(
                .warning,
                "\(unreadableCount) open-session file(s) had an unexpected format",
                context: "Store"
            )
            if newestById.isEmpty { return .unreadable }
        }
        return .sessions(newestById.values.sorted {
            ($0.startedAt ?? .distantPast, $0.pid) < ($1.startedAt ?? .distantPast, $1.pid)
        })
    }

    // MARK: - File format

    private struct File: Decodable {
        var sessionId: String?
        var kind: String?
        var name: String?
        var nameSource: String?
        var cwd: String?
        var status: String?
        var waitingFor: String?
        var startedAt: Double?
        var statusUpdatedAt: Double?
        var procStart: String?
        var version: String?

        private enum Key: String, CodingKey {
            case sessionId, kind, name, nameSource, cwd, status, waitingFor, startedAt, statusUpdatedAt, procStart, version
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Key.self)
            func value<T: Decodable>(_ key: Key) -> T? { try? values.decode(T.self, forKey: key) }
            sessionId = value(.sessionId)
            kind = value(.kind)
            name = value(.name)
            nameSource = value(.nameSource)
            cwd = value(.cwd)
            status = value(.status)
            waitingFor = value(.waitingFor)
            startedAt = value(.startedAt)
            statusUpdatedAt = value(.statusUpdatedAt)
            procStart = value(.procStart)
            version = value(.version)
        }

        var processStart: Date? {
            procStart.flatMap { try? Date($0, strategy: Self.processStartFormat) }
        }

        /// `Tue Dec 22 23:17:05 2026`
        private static let processStartFormat = Date.ParseStrategy(
            format: "\(weekday: .abbreviated) \(month: .abbreviated) \(day: .defaultDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits) \(year: .defaultDigits)",
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: .gmt
        )

        func session(pid: Int32) -> OpenSession? {
            guard let sessionId, !sessionId.isEmpty else { return nil }
            return OpenSession(
                pid: pid,
                sessionId: sessionId,
                kind: kindValue,
                name: name,
                isNameDerived: nameSource == "derived",
                cwd: cwd,
                startedAt: Self.date(startedAt),
                status: statusValue,
                statusUpdatedAt: Self.date(statusUpdatedAt),
                claudeVersion: version
            )
        }

        private var kindValue: OpenSession.Kind {
            switch kind {
            case "interactive", nil: .interactive
            case "bg": .background
            case let other?: .other(other)
            }
        }

        private var statusValue: OpenSession.Status {
            switch status {
            case "busy": .busy
            case "idle": .idle
            case "shell": .shell
            case "waiting": .waiting(for: waitingFor)
            default: .unknown(status)
            }
        }

        private static func date(_ milliseconds: Double?) -> Date? {
            milliseconds.map { Date(timeIntervalSince1970: $0 / 1000) }
        }
    }

    // MARK: - Liveness

    /// A crashed session leaves its file behind and its pid may be reused, so
    /// the recorded start time has to match the running process as well.
    static func isProcessRunning(_ pid: Int32, recordedStart: Date?) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
        guard let recordedStart else { return true }

        let started = info.kp_proc.p_un.__p_starttime
        let difference = abs(TimeInterval(started.tv_sec) - recordedStart.timeIntervalSince1970)
        // The file names no time zone (UTC as of 2026/12), so a whole
        // quarter-hour offset still counts as the same process.
        let remainder = difference.truncatingRemainder(dividingBy: 900)
        return min(remainder, 900 - remainder) <= 2
    }
}

// MARK: - Watching

/// Calls back with a fresh listing whenever a status file changes, a listed
/// process exits, or a session's folder switches branches.
///
/// Watches the files themselves, not the folder through FSEvents: those events
/// were measured arriving 5–9 seconds late on a busy Mac, and a state that old
/// is wrong.
final class OpenSessionWatcher: @unchecked Sendable {
    /// Long enough for a truncate-then-write to finish.
    private static let settleTime: DispatchTimeInterval = .milliseconds(50)

    private let reader: OpenSessionReader
    private let queue = DispatchQueue(label: "com.momoraul.lupen.opensessions", qos: .utility)

    // Touched on `queue` only.
    private var fileSources: [String: any DispatchSourceFileSystemObject] = [:]
    private var exitSources: [Int32: any DispatchSourceProcess] = [:]
    private var readsBranches = false
    /// The `HEAD` files of the listed sessions, while branches are read.
    private var headPaths: Set<String> = []
    private var isPublishScheduled = false
    private var lastListing: OpenSessionListing?
    private var onChange: (@Sendable (OpenSessionListing) -> Void)?

    init(reader: OpenSessionReader = OpenSessionReader()) {
        self.reader = reader
    }

    deinit {
        tearDown()
    }

    /// Delivers the current listing first. Called on a background queue.
    func start(onChange: @escaping @Sendable (OpenSessionListing) -> Void) {
        queue.async { [self] in
            tearDown()
            self.onChange = onChange
            publish()
        }
    }

    func stop() {
        queue.async { [self] in tearDown() }
    }

    /// Off by default: it opens files in the folders the sessions run in.
    func setReadsBranches(_ readsBranches: Bool) {
        queue.async { [self] in
            guard self.readsBranches != readsBranches else { return }
            self.readsBranches = readsBranches
            publish()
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
        // Before reading, so that a change during the read is reported too.
        followFiles()
        let listing = addBranches(to: reader.read())
        followExits(of: listing)
        guard listing != lastListing else { return }
        lastListing = listing
        onChange(listing)
    }

    // MARK: Files

    private func followFiles() {
        var paths: Set<String>
        if let files = try? reader.statusFiles() {
            paths = Set(files.map(\.url.path))
            paths.insert(reader.directory.path)
        } else {
            // Until the folder exists, its creation is what to wait for.
            paths = [reader.directory.deletingLastPathComponent().path]
        }
        paths.formUnion(headPaths)
        for path in fileSources.keys where !paths.contains(path) { unfollow(path) }
        for path in paths where fileSources[path] == nil { follow(path) }
    }

    private func addBranches(to listing: OpenSessionListing) -> OpenSessionListing {
        guard readsBranches, case .sessions(var sessions) = listing else {
            headPaths = []
            return listing
        }
        let heads = sessions.map { $0.cwd.flatMap(GitHead.file) }
        headPaths = Set(heads.compactMap(\.?.path))
        followFiles()
        for index in sessions.indices { sessions[index].branch = heads[index].flatMap(GitHead.branch) }
        return .sessions(sessions)
    }

    private func follow(_ path: String) {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            // The path now names another file; the next publish follows that one.
            if let source, !source.data.isDisjoint(with: [.delete, .rename]) { self?.unfollow(path) }
            self?.schedulePublish()
        }
        source.setCancelHandler { close(descriptor) }
        source.activate()
        fileSources[path] = source
    }

    private func unfollow(_ path: String) {
        fileSources.removeValue(forKey: path)?.cancel()
    }

    // MARK: Processes

    /// A killed process leaves its file untouched, so no file event arrives.
    private func followExits(of listing: OpenSessionListing) {
        var pids: Set<Int32> = []
        if case .sessions(let sessions) = listing { pids = Set(sessions.map(\.pid)) }
        for (pid, source) in exitSources where !pids.contains(pid) {
            source.cancel()
            exitSources[pid] = nil
        }
        for pid in pids where exitSources[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            source.setEventHandler { [weak self] in self?.schedulePublish() }
            source.activate()
            exitSources[pid] = source
        }
    }

    private func tearDown() {
        fileSources.values.forEach { $0.cancel() }
        fileSources = [:]
        exitSources.values.forEach { $0.cancel() }
        exitSources = [:]
        headPaths = []
        lastListing = nil
        onChange = nil
    }
}
