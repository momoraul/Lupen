//
//  SessionReplies.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import CryptoKit
import Foundation
import Observation

/// Whether open sessions can be answered from Lupen, and the answering itself.
@MainActor
@Observable
final class SessionReplies {

    private(set) var pluginState = ReplyPlugin.State.notInstalled
    private var listeners: [Int32: String] = [:]

    private struct Connection: Hashable {
        let pid: Int32
        let session: String

        init?(_ session: OpenSession) {
            guard session.provider == .claudeCode, let pid = session.pid else { return nil }
            self.pid = pid
            self.session = session.sessionId
        }
    }

    private var timedOut: Set<Connection> = []
    @ObservationIgnored private var watched: Set<Connection> = []
    @ObservationIgnored private var pending: [Connection: Task<Void, Never>] = [:]
    @ObservationIgnored private var installation: String?
    @ObservationIgnored private let reloadTimeout: Duration
    @ObservationIgnored let plugin: ReplyPlugin
    @ObservationIgnored private let courier: ReplyCourier
    @ObservationIgnored private let keys: ReplyKeyStore
    @ObservationIgnored private var key: P256.Signing.PrivateKey?
    @ObservationIgnored private var folderSource: (any DispatchSourceFileSystemObject)?

    // Idle Claude Code sessions poll for plugin changes every 30 seconds.
    init(
        plugin: ReplyPlugin = .standard, courier: ReplyCourier? = nil,
        keys: ReplyKeyStore = .keychain, reloadTimeout: Duration = .seconds(45)
    ) {
        self.reloadTimeout = reloadTimeout
        self.plugin = plugin
        self.courier = courier ?? ReplyCourier(directory: plugin.repliesDirectory)
        self.keys = keys
        // Only check once per launch. Refreshes also happen before each send.
        do {
            try plugin.updateIfNeeded()
        } catch {
            LoggerService.shared.warning("Reply plugin update failed: \(error.localizedDescription)", context: "Replies")
        }
        refresh()
    }

    isolated deinit {
        for task in pending.values { task.cancel() }
        folderSource?.cancel()
    }

    /// Re-reads what is on disk. The plugin folder can be changed from outside.
    func refresh() {
        let state = plugin.state()
        if pluginState != state { pluginState = state }
        followFolder()
        readListeners()
    }

    func isListening(_ session: OpenSession) -> Bool {
        session.pid.map { listeners[$0] == session.sessionId } ?? false
    }

    func watchForReloads(in sessions: [OpenSession]) {
        watched = Set(sessions.compactMap(Connection.init))
        reconcileReloads()
    }

    func reloadTimedOut(for session: OpenSession) -> Bool {
        guard let connection = Connection(session) else { return false }
        return timedOut.contains(connection)
    }

    // MARK: - Plugin

    /// Every installation gets a key of its own, so one that got lost or
    /// belongs to another build is no obstacle.
    func install() throws {
        defer { refresh() }
        let previous = plugin.publicKey
        let key = P256.Signing.PrivateKey()
        try courier.prepareDirectory()
        try keys.save(key)
        do {
            try plugin.install(publicKey: key.publicKey)
        } catch {
            keys.delete(key.publicKey)
            throw error
        }
        if let previous { keys.delete(previous) }
        self.key = key
    }

    func remove() throws {
        defer { refresh() }
        let previous = plugin.publicKey
        try plugin.remove()
        if let previous { keys.delete(previous) }
        key = nil
        try? FileManager.default.removeItem(at: plugin.repliesDirectory)
    }

    // MARK: - Sending

    func send(
        _ prompt: String, to session: OpenSession
    ) async -> Result<ReplyCourier.Receipt, ReplyCourier.Failure> {
        switch await signingKey() {
        case .success(let key): await courier.send(prompt, to: session, signedWith: key)
        case .failure(let failure): .failure(failure)
        }
    }

    private func signingKey() async -> Result<P256.Signing.PrivateKey, ReplyCourier.Failure> {
        guard let publicKey = plugin.publicKey else { return .failure(.rejected) }
        if let key, key.publicKey.rawRepresentation == publicKey.rawRepresentation { return .success(key) }
        let keys = keys
        do {
            // The Keychain may stop to ask the user.
            let loaded = try await Task.detached { try keys.load(publicKey) }.value
            key = loaded
            return .success(loaded)
        } catch {
            return .failure(.noKey(error.localizedDescription))
        }
    }

    // MARK: - Listening sessions

    private func followFolder() {
        guard pluginState != .notInstalled else {
            folderSource?.cancel()
            folderSource = nil
            return
        }
        guard folderSource == nil else { return }
        try? courier.prepareDirectory()
        let descriptor = open(plugin.repliesDirectory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.folderChanged() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        folderSource = source
    }

    private func folderChanged() {
        if let folderSource, !folderSource.data.isDisjoint(with: [.delete, .rename]) {
            folderSource.cancel()
            self.folderSource = nil
            refresh()
        } else {
            readListeners()
        }
    }

    private func readListeners() {
        let id = pluginState == .installed ? plugin.publicKey.map(ReplyPlugin.installation(for:)) : nil
        if installation != id {
            installation = id
            for task in pending.values { task.cancel() }
            pending.removeAll()
            timedOut.removeAll()
        }
        let current = id.map { courier.listeners(installation: $0) } ?? [:]
        if listeners != current { listeners = current }
        reconcileReloads()
    }

    private func reconcileReloads() {
        guard installation != nil else { return }
        let missing = watched.filter { listeners[$0.pid] != $0.session }
        for connection in pending.keys where !missing.contains(connection) {
            pending.removeValue(forKey: connection)?.cancel()
        }
        if !timedOut.isSubset(of: missing) { timedOut.formIntersection(missing) }

        for connection in missing where pending[connection] == nil && !timedOut.contains(connection) {
            pending[connection] = Task { [weak self, reloadTimeout] in
                do { try await Task.sleep(for: reloadTimeout) } catch { return }
                guard let self, !Task.isCancelled else { return }
                // A file event can arrive late. Check the marker before offering manual recovery.
                self.refresh()
                guard !Task.isCancelled else { return }
                self.pending[connection] = nil
                self.timedOut.insert(connection)
            }
        }
    }
}
