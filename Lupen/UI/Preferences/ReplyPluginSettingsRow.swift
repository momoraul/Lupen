//
//  ReplyPluginSettingsRow.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import SwiftUI

/// Installs and removes the Claude Code plugin that takes messages from the
/// floating window.
struct ReplyPluginSettingsRow: View {
    let replies: SessionReplies

    @State private var failure: String?

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                switch replies.pluginState {
                case .notInstalled:
                    Button("Install Reply Plugin") { attempt(replies.install) }
                case .needsUpdate:
                    Button("Update") { attempt(replies.install) }
                    Button("Remove") { attempt(replies.remove) }
                case .installed:
                    Button("Remove") { attempt(replies.remove) }
                }
            }
        } label: {
            Text("Reply to Sessions")
            Text(explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var explanation: String {
        let folder = (replies.plugin.directory.path as NSString).abbreviatingWithTildeInPath
        return switch replies.pluginState {
        case .notInstalled:
            "Adds a Claude Code plugin in \(folder) that takes messages from this window and updates automatically when Lupen starts. It accepts only what Lupen signed with a key in your Keychain, because Claude treats such a message as your own words, approvals included."
        case .needsUpdate:
            "The plugin in \(folder) isn’t the one this version of Lupen comes with."
        case .installed:
            "Installed in \(folder). Lupen checks for plugin updates at launch. Open sessions pick up updates automatically."
        }
    }

    private func attempt(_ change: () throws -> Void) {
        do {
            try change()
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}
