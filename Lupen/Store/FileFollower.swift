//
//  FileFollower.swift
//  Lupen
//
//  Created by jaden on 2026/12/26.
//

import Foundation

/// Calls back whenever one of a set of files or folders changes.
///
/// Watches the files themselves, not their folder through FSEvents: those
/// events were measured arriving 5–9 seconds late on a busy Mac, and a state
/// that old is wrong.
///
/// Use on the queue it was made with, which is also where it calls back.
final class FileFollower: @unchecked Sendable {

    private let queue: DispatchQueue
    private let onChange: @Sendable () -> Void
    private var sources: [String: any DispatchSourceFileSystemObject] = [:]

    init(queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    /// Paths where nothing exists yet are tried again the next time.
    func follow(_ paths: Set<String>) {
        for path in sources.keys where !paths.contains(path) { unfollow(path) }
        for path in paths where sources[path] == nil { follow(path) }
    }

    func stop() {
        follow([])
    }

    private func follow(_ path: String) {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            // The path now names another file, which the next call follows.
            if let source, !source.data.isDisjoint(with: [.delete, .rename]) { self?.unfollow(path) }
            self?.onChange()
        }
        source.setCancelHandler { close(descriptor) }
        source.activate()
        sources[path] = source
    }

    private func unfollow(_ path: String) {
        sources.removeValue(forKey: path)?.cancel()
    }
}
