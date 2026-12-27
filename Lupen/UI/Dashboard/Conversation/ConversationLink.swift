//
//  ConversationLink.swift
//  Lupen
//
//  Created by jaden on 2026/12/26.
//

import AppKit

/// What a click on a link in a conversation opens.
enum ConversationLink: Equatable {
    case web(URL)
    /// Revealed in Finder.
    case file(String)
    /// Where a file was that is not there any more.
    case folder(String)

    /// nil when there is nothing to open. A path in Markdown often comes
    /// without a scheme, and a relative one does not say what it is relative to.
    init?(_ url: URL) {
        if let scheme = url.scheme?.lowercased(), scheme != "file" {
            guard ["http", "https"].contains(scheme) else { return nil }
            self = .web(url)
            return
        }
        let path = url.path(percentEncoded: false)
        guard path.hasPrefix("/") else { return nil }
        let folder = (path as NSString).deletingLastPathComponent
        if FileManager.default.fileExists(atPath: path) {
            self = .file(path)
        } else if FileManager.default.fileExists(atPath: folder) {
            self = .folder(folder)
        } else {
            return nil
        }
    }

    func open() {
        switch self {
        case .web(let url): NSWorkspace.shared.open(url)
        // Shown in Finder, never opened: what stands above a missing file can be
        // an app or a script.
        case .file(let path), .folder(let path):
            Process.launchedProcess(launchPath: "/usr/bin/open", arguments: ["-R", path])
        }
    }
}
