//
//  ReplyPlugin.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import CryptoKit
import Foundation

/// The Claude Code plugin through which an open session takes messages from
/// Lupen. Installation is opt-in. Older copies are updated at launch.
struct ReplyPlugin: Equatable, Sendable {

    enum State: Equatable, Sendable {
        case notInstalled
        /// Written by another version of Lupen, or edited since.
        case needsUpdate
        case installed
    }

    enum Failure: LocalizedError {
        case folderTaken(String)

        var errorDescription: String? {
            switch self {
            case .folderTaken(let path): "\(path) exists and isn’t Lupen’s plugin."
            }
        }
    }

    static let name = "lupen-bridge"
    static let version = "1.1.1"

    /// The oldest release the plugin was confirmed to work with. 2.1.329 lacks
    /// the file calls it needs.
    static let oldestClaudeVersion = "2.1.355"

    let skillsDirectory: URL
    /// Where messages are handed over.
    let repliesDirectory: URL

    static var standard: ReplyPlugin {
        ReplyPlugin(
            skillsDirectory: FileDiscovery().baseDirectory.appendingPathComponent("skills"),
            repliesDirectory: LupenPaths.applicationSupportRoot().appendingPathComponent("replies")
        )
    }

    static func supports(claudeVersion: String) -> Bool {
        claudeVersion.compare(oldestClaudeVersion, options: .numeric) != .orderedAscending
    }

    var directory: URL { skillsDirectory.appendingPathComponent(Self.name) }

    /// The key that messages have to be signed for.
    var publicKey: P256.Signing.PublicKey? {
        (try? String(contentsOf: directory.appendingPathComponent(Self.publicKeyFile), encoding: .utf8))
            .flatMap { try? P256.Signing.PublicKey(pemRepresentation: $0) }
    }

    /// A running session may still have the old code even when the key is unchanged.
    static func installation(for publicKey: P256.Signing.PublicKey) -> String {
        "\(version)-\(keyID(publicKey))"
    }

    private static func keyID(_ publicKey: P256.Signing.PublicKey) -> String {
        SHA256.hash(data: publicKey.rawRepresentation).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    func state() -> State {
        guard isOurs else { return .notInstalled }
        guard let publicKey else { return .needsUpdate }
        let isCurrent = files(for: publicKey).allSatisfy { path, text in
            (try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)) == text
        }
        return isCurrent ? .installed : .needsUpdate
    }

    /// Never install from scratch, downgrade, or repair an edited copy at launch.
    func updateIfNeeded() throws {
        guard let manifest, manifest.name == Self.name, let version = manifest.version,
              Self.isOlderVersion(version), let publicKey,
              try isUnmodified(version: version, publicKey: publicKey) else { return }
        try write(publicKey: publicKey, replacing: true)
    }

    static func isOlderVersion(_ candidate: String) -> Bool {
        let parts = candidate.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ part in
            UInt(part).map { String($0) == part } ?? false
        }) else { return false }
        return candidate.compare(version, options: .numeric) == .orderedAscending
    }

    private func isUnmodified(version: String, publicKey: P256.Signing.PublicKey) throws -> Bool {
        let manager = FileManager.default
        // Claude Code generates type declarations alongside the manifest.
        for (path, allowed) in [
            "": [".claude-plugin", ".gitignore", "hooks", "public.pem"],
            "hooks": ["hooks.json", "register.js"],
            ".claude-plugin": ["plugin.json", "types"],
        ] {
            let folder = directory.appendingPathComponent(path)
            guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                  try manager.contentsOfDirectory(atPath: folder.path).allSatisfy(allowed.contains)
            else { return false }
        }

        let expected = files(for: publicKey, version: version)
        for (path, contents) in expected {
            let file = directory.appendingPathComponent(path)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return false }
            let actual = try String(contentsOf: file, encoding: .utf8)
            if actual == contents { continue }
            guard path == Self.moduleFile, isOriginalModule(actual, version: version, publicKey: publicKey)
            else { return false }
        }
        return true
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The checksum detects local edits. It is not an authentication mechanism.
    private func isOriginalModule(_ text: String, version: String, publicKey: P256.Signing.PublicKey) -> Bool {
        if let digest = Self.previousModules[version] {
            // The first releases had no checksum. Normalize their two machine-specific constants.
            let folder = Self.literal(repliesDirectory.path)
            let id = Self.literal(Self.keyID(publicKey))
            let template = text
                .replacing("const FOLDER = " + folder, with: "const FOLDER = __FOLDER__")
                .replacing("const INSTALLATION = " + id, with: "const INSTALLATION = __INSTALLATION__")
            return Self.digest(template) == digest
        }
        guard let newline = text.firstIndex(of: "\n") else { return false }
        let body = String(text[text.index(after: newline)...])
        return text[..<newline] == "// Generated by Lupen. SHA-256 \(Self.digest(body))"
    }

    private static let previousModules = [
        "1.0.0": "68e794205972ddf7fbe214cd8da060c1f9be1709054b1a6680d93a3d9b4b3b36",
        "1.1.0": "66a1370ee39b216cd70ec9b659d431f5228d2a8ae2fb16d0ccfb6e48be729cf2",
    ]

    func install(publicKey: P256.Signing.PublicKey) throws {
        let manager = FileManager.default
        let isReplacing = manager.fileExists(atPath: directory.path)
        if isReplacing, !isOurs { throw Failure.folderTaken(directory.path) }

        try write(publicKey: publicKey, replacing: isReplacing)
    }

    private func write(publicKey: P256.Signing.PublicKey, replacing: Bool) throws {
        let manager = FileManager.default
        let draft = hiddenFolder()
        defer { try? manager.removeItem(at: draft) }
        for (path, text) in files(for: publicKey) {
            let file = draft.appendingPathComponent(path)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }

        if replacing {
            // Swap both directories in one operation. A concurrent removal must stay removed.
            guard renamex_np(draft.path, directory.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try manager.moveItem(at: draft, to: directory)
        }
    }

    func remove() throws {
        guard isOurs else { return }
        let previous = hiddenFolder()
        try FileManager.default.moveItem(at: directory, to: previous)
        try? FileManager.default.removeItem(at: previous)
    }

    /// Claude Code skips dot-prefixed folders. The plugin comes and goes by a
    /// rename, so there is never half of it, even if a file cannot be deleted.
    private func hiddenFolder() -> URL {
        skillsDirectory.appendingPathComponent(".\(Self.name)-\(UUID().uuidString)")
    }

    /// Nothing is replaced or deleted without this.
    private var isOurs: Bool { manifest?.name == Self.name }

    private struct Manifest: Decodable {
        let name: String
        let version: String?
    }

    private var manifest: Manifest? {
        (try? Data(contentsOf: directory.appendingPathComponent(Self.manifestFile)))
            .flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }
    }

    // MARK: - Contents

    private static let manifestFile = ".claude-plugin/plugin.json"
    private static let publicKeyFile = "public.pem"
    static let moduleFile = "hooks/register.js"

    private func files(for publicKey: P256.Signing.PublicKey, version: String = Self.version) -> [String: String] {
        let module = Self.module
            .replacing("__FOLDER__", with: Self.literal(repliesDirectory.path))
            .replacing("__INSTALLATION__", with: Self.literal(Self.installation(for: publicKey)))
        return [
            Self.manifestFile: """
            {
              "name": "\(Self.name)",
              "version": "\(version)",
              "description": "Takes messages written in Lupen into this session"
            }

            """,
            "hooks/hooks.json": #"{ "modules": ["./register.js"] }"# + "\n",
            Self.moduleFile: "// Generated by Lupen. SHA-256 \(Self.digest(module))\n" + module,
            Self.publicKeyFile: publicKey.pemRepresentation,
            // The key belongs to this Mac, so it stays out of a shared ~/.claude.
            ".gitignore": "*\n",
        ]
    }

    private static func literal(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    private static let module = #"""
    // Installed by Lupen (Settings > Floating Sessions), which also removes it.

    const FOLDER = __FOLDER__
    const INSTALLATION = __INSTALLATION__
    const CHECK_EVERY_MS = 500
    const MAX_AGE_MS = 15_000
    const ANSWER_WITHIN_MS = 1_500

    const decode = payload =>
      JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(payload), c => c.charCodeAt(0))))

    export const register = on => {
      let stop = async () => {}

      on('session.start', async ($, e, next) => {
        const started = await next(e)
        if (!e.isInteractive) return started

        const startedAt = await $.clock.now()
        const received = new Set()
        const shell = await $.process.run(['/bin/sh', '-c', 'echo $PPID'])
        // One conversation can be open in two terminals, so files go by process.
        const pid = Number(shell.stdout.trim())
        const path = kind => `${FOLDER}/${pid}.${kind}`
        let announced = ''
        let isChecking = false

        const announce = async session => {
          await $.fs.write(path('new'), JSON.stringify({ installation: INSTALLATION, session }))
          await $.fs.rename(path('new'), path('ready'))
          announced = session
        }

        // Claude Code takes the text for the person's own words, permission to
        // run something included, so only what Lupen signed gets through.
        const isSigned = async (payload, signature) => {
          await $.fs.write(path('sig'), { base64: signature })
          const checked = await $.process.run(
            ['/usr/bin/openssl', 'dgst', '-sha256', '-verify', `${$.plugin.root}/public.pem`, '-signature', path('sig')],
            { stdin: payload },
          )
          await $.fs.remove(path('sig'))
          return checked.exitCode === 0
        }

        // Race only after dispatch. Looking up a command does not queue it.
        const receipt = entered =>
          Promise.race([entered, $.clock.sleep(ANSWER_WITHIN_MS).then(() => 'queued')])

        const submit = async (text, session) => {
          const input = text.trim()
          if (!input || input.startsWith('!')) return 'refused'

          if (input.startsWith('/')) {
            const token = input.split(/\s/, 1)[0]
            const name = token.slice(1)
            // Claude Code reserves a leading slash even for absolute paths.
            if (!name || name.includes('/') || name.includes('.') || await $.fs.exists(token)) {
              text = 'Path: ' + input
            } else {
              const command = (await $.command.list()).find(c => c.name === name)
              if (!['user', 'plugin'].includes(command?.source)) return 'commandUnavailable'
              if (await $.session.id() !== session) return 'moved'
              const args = input.slice(token.length).trimStart()
              return receipt($.command.run({ command: name, args }).then(() => 'sent'))
            }
          }
          if (await $.session.id() !== session) return 'moved'
          return receipt($.prompt.submit({ text, asUser: true }).then(
            result => (result.drop === undefined ? 'sent' : 'refused'),
          ))
        }

        const consider = async (message, session, payload, signature) => {
          if (message.pid !== pid || received.has(message.id)) return 'rejected'
          if (!(await isSigned(payload, signature))) return 'rejected'
          received.add(message.id)
          if (message.session !== session) return 'moved'
          // A reloaded plugin no longer knows what it received before.
          const age = (await $.clock.now()) - message.issuedAt
          if (message.issuedAt < startedAt || Math.abs(age) > MAX_AGE_MS) return 'late'
          return submit(message.text, session).catch(() => 'refused')
        }

        const receive = async session => {
          if (!(await $.fs.exists(path('msg')))) return
          await $.fs.rename(path('msg'), path('taken'))
          const [payload = '', signature = ''] = (await $.fs.read(path('taken'))).split('.')
          await $.fs.remove(path('taken'))
          const message = decode(payload)
          const outcome = await consider(message, session, payload, signature)
          await $.fs.write(path('result'), JSON.stringify({ id: message.id, outcome }))
        }

        const timer = $.clock.every(CHECK_EVERY_MS, async () => {
          if (isChecking) return
          isChecking = true
          try {
            const session = await $.session.id()
            if (announced !== session) await announce(session)
            await receive(session)
          } finally {
            isChecking = false
          }
        })
        stop = async () => {
          timer.cancel()
          await $.fs.remove(path('ready')).catch(() => {})
        }
        return started
      })

      on('session.end', async ($, e, next) => {
        // The process goes on under another session.
        if (e.reason !== 'clear' && e.reason !== 'resume') await stop()
        return next(e)
      })
    }

    """#
}
