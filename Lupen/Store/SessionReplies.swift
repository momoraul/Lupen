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

    @ObservationIgnored let plugin: ReplyPlugin
    @ObservationIgnored private let courier: ReplyCourier
    @ObservationIgnored private let keys: ReplyKeyStore
    @ObservationIgnored private var key: P256.Signing.PrivateKey?
    @ObservationIgnored private var folderSource: (any DispatchSourceFileSystemObject)?

    init(plugin: ReplyPlugin = .standard, courier: ReplyCourier? = nil, keys: ReplyKeyStore = .keychain) {
        self.plugin = plugin
        self.courier = courier ?? ReplyCourier(directory: plugin.repliesDirectory)
        self.keys = keys
        refresh()
    }

    isolated deinit {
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
        let current = plugin.publicKey.map {
            courier.listeners(installation: ReplyPlugin.installation(for: $0))
        } ?? [:]
        if listeners != current { listeners = current }
    }
}
