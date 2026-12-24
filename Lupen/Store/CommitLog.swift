//
//  CommitLog.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import Foundation

/// The commits made in a folder, read from the file where git notes every
/// move of `HEAD`. Runs no git command.
enum CommitLog {

    /// nil also for a folder that macOS would ask the user about.
    static func file(for folder: String) -> URL? {
        guard !isGuarded(folder), let head = GitHead.file(for: folder) else { return nil }
        let file = head.deletingLastPathComponent().appendingPathComponent("logs/HEAD")
        return isGuarded(file.path) ? nil : file
    }

    /// Reading there makes macOS ask for access, which nobody would connect
    /// with opening an overview.
    static func isGuarded(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let guarded = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"]
        return (guarded.map { "\(home)/\($0)" } + ["/Volumes"]).contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Oldest first. `<old> <new> <name> <email> <seconds> <zone>\t<what>: <title>`
    static func commits(in log: String) -> [Commit] {
        var commits: [(hash: Substring, commit: Commit)] = []
        for line in log.split(separator: "\n") {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let fields = line[..<tab].split(separator: " ")
            let message = line[line.index(after: tab)...]
            guard fields.count >= 4, let seconds = TimeInterval(fields[fields.count - 2]),
                  let colon = message.firstRange(of: ": ") else { continue }
            let title = String(message[colon.upperBound...])
            switch message[..<colon.lowerBound] {
            case "commit", "commit (initial)":
                commits.append((fields[1], Commit(title: title, date: Date(timeIntervalSince1970: seconds))))
            case "commit (amend)":
                // It stands for the commit it replaced, made when that was.
                guard let index = commits.lastIndex(where: { $0.hash == fields[0] }) else { continue }
                commits[index] = (fields[1], Commit(title: title, date: commits[index].commit.date))
            default:
                continue
            }
        }
        return commits.map(\.commit).filter { !$0.isFixup }
    }
}
