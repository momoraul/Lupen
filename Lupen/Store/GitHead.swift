//
//  GitHead.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// The branch a folder has checked out, read from its repository's `HEAD`
/// file. Runs no git command.
enum GitHead {

    /// The `HEAD` file that applies to a folder. A worktree and a submodule
    /// have a `.git` file that names the folder theirs is in.
    static func file(for folder: String) -> URL? {
        var directory = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        while true {
            let git = directory.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: git.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue { return git.appendingPathComponent("HEAD") }
                let prefix = "gitdir:"
                guard let link = try? String(contentsOf: git, encoding: .utf8), link.hasPrefix(prefix) else { return nil }
                let path = link.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                return URL(fileURLWithPath: path, isDirectory: true, relativeTo: directory)
                    .standardizedFileURL.appendingPathComponent("HEAD")
            }
            guard directory.path != "/" else { return nil }
            directory.deleteLastPathComponent()
        }
    }

    /// nil when a commit is checked out instead of a branch.
    static func branch(in file: URL) -> String? {
        let prefix = "ref: refs/heads/"
        guard let head = try? String(contentsOf: file, encoding: .utf8), head.hasPrefix(prefix) else { return nil }
        let branch = head.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        // What the reftable format leaves in the file; the branch is elsewhere.
        return branch.isEmpty || branch == ".invalid" ? nil : branch
    }
}
