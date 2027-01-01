//
//  ReplyCourier.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import CryptoKit
import Darwin
import Foundation

/// Hands a signed message to the `ReplyPlugin` inside a running session and
/// waits to hear what became of it.
///
/// A message is a file named after the session's process. Whoever moves it away
/// first has it, so it is never delivered after Lupen gave up on it.
struct ReplyCourier: Sendable {

    enum Receipt: Equatable, Sendable {
        case entered
        /// The session has it and will take it up later. Something may still
        /// turn it away then.
        case queued
    }

    enum Failure: Error, Equatable, Sendable {
        case emptyPrompt
        case unsupportedPrefix
        case commandUnavailable
        case noKey(String)
        case notWritten(String)
        /// Nobody took the message. It was withdrawn.
        case notTaken
        /// The plugin did not accept the signature.
        case rejected
        /// The process went on under another session, after `/clear` for example.
        case moved
        case late
        /// A hook or Claude Code itself turned the message away.
        case refused
        /// The message was taken and nothing was heard since. It may have
        /// arrived, so callers must not resend on their own.
        case unconfirmed

        var message: String {
            switch self {
            case .emptyPrompt: "Type a message first."
            case .unsupportedPrefix: "Messages starting with ! can only be typed in the terminal."
            case .commandUnavailable: "Not sent. Use a skill or plugin command available in this session, or type it in the terminal."
            case .noKey(let reason): "Not sent: \(reason)"
            case .notWritten(let reason): "Not sent: \(reason)"
            case .notTaken: "Not sent: the session didn’t pick it up. Check the terminal and try again."
            case .rejected: "Not sent: the session didn’t accept Lupen’s key. Reinstall the reply plugin in Settings."
            case .moved: "Not sent: the session changed. Check the terminal."
            case .late: "Not sent: the session picked it up too late. Try again."
            case .refused: "Not sent: Claude Code turned the message away. Check the terminal."
            case .unconfirmed: "Couldn’t confirm delivery. Check the terminal before sending again."
            }
        }
    }

    let directory: URL
    var takingTime: Duration = .seconds(5)
    var answeringTime: Duration = .seconds(5)

    static func validate(_ prompt: String) -> Result<String, Failure> {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return .failure(.emptyPrompt) }
        guard first != "!" else { return .failure(.unsupportedPrefix) }
        return .success(trimmed)
    }

    func prepareDirectory() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    // MARK: - Sessions that take messages

    /// Which session each process that loaded this installation is in.
    ///
    /// Also clears what processes that are gone left behind.
    func listeners(installation: String) -> [Int32: String] {
        struct Marker: Decodable {
            let installation: String
            let session: String
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var result: [Int32: String] = [:]
        for name in names {
            guard let pid = Int32(name.prefix { $0 != "." }) else { continue }
            let file = directory.appendingPathComponent(name)
            guard kill(pid, 0) == 0 || errno == EPERM else {
                unlink(file.path)
                continue
            }
            if name.hasSuffix(".ready"),
               let marker = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(Marker.self, from: $0) }),
               marker.installation == installation {
                result[pid] = marker.session
            }
        }
        return result
    }

    // MARK: - Sending

    func send(
        _ prompt: String,
        to session: OpenSession,
        signedWith key: P256.Signing.PrivateKey
    ) async -> Result<Receipt, Failure> {
        guard let pid = session.pid else { return .failure(.rejected) }
        let id = UUID().uuidString
        let inbox = file(pid, "msg")
        let answer = file(pid, "result")
        unlink(answer.path)
        do {
            let body = try Self.envelope(id: id, session: session, text: prompt, at: Date(), key: key)
            try place(body, at: inbox)
        } catch {
            return .failure(.notWritten(error.localizedDescription))
        }

        if let outcome = await outcome(of: id, in: answer, within: takingTime) { return outcome }
        if unlink(inbox.path) == 0 { return .failure(.notTaken) }
        return await outcome(of: id, in: answer, within: answeringTime) ?? .failure(.unconfirmed)
    }

    /// `<message>.<signature>`, both Base64. The signature covers the encoded
    /// message, which the plugin passes on as it is.
    static func envelope(
        id: String, session: OpenSession, text: String, at date: Date, key: P256.Signing.PrivateKey
    ) throws -> String {
        struct Message: Encodable {
            let id: String
            let pid: Int32?
            let session: String
            let issuedAt: Int64
            let text: String
        }
        let message = Message(
            id: id, pid: session.pid, session: session.sessionId,
            issuedAt: Int64(date.timeIntervalSince1970 * 1000), text: text
        )
        let payload = try JSONEncoder().encode(message).base64EncodedString()
        let signature = try key.signature(for: Data(payload.utf8)).derRepresentation.base64EncodedString()
        return "\(payload).\(signature)"
    }

    private func file(_ pid: Int32, _ kind: String) -> URL {
        directory.appendingPathComponent("\(pid).\(kind)")
    }

    /// Appears whole: the plugin may look at any moment.
    private func place(_ body: String, at url: URL) throws {
        let draft = directory.appendingPathComponent("\(UUID().uuidString).draft")
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        guard FileManager.default.createFile(atPath: draft.path, contents: Data(body.utf8), attributes: attributes),
              rename(draft.path, url.path) == 0
        else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            unlink(draft.path)
            throw error
        }
    }

    private func outcome(
        of id: String, in answer: URL, within limit: Duration
    ) async -> Result<Receipt, Failure>? {
        struct Answer: Decodable {
            let id: String
            let outcome: String
        }
        let deadline = ContinuousClock.now + limit
        repeat {
            if let data = try? Data(contentsOf: answer),
               let found = try? JSONDecoder().decode(Answer.self, from: data), found.id == id {
                unlink(answer.path)
                return switch found.outcome {
                case "sent": .success(.entered)
                case "queued": .success(.queued)
                case "moved": .failure(.moved)
                case "late": .failure(.late)
                case "refused": .failure(.refused)
                case "commandUnavailable": .failure(.commandUnavailable)
                default: .failure(.rejected)
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        return nil
    }
}
