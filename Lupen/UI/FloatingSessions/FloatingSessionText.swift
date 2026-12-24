//
//  FloatingSessionText.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// The short text at the end of a session's row. Everything else the floating
/// window says comes from `SessionOverviewWording`.
enum FloatingSessionText {

    static func badge(for entry: OpenSessionBoard.Entry, now: Date) -> String {
        if entry.session.activity == .waitingForPermission { return "Permission" }
        if entry.state == .stopped { return "Stopped" }
        // The transcript says nothing about when a dialog opened.
        let since = entry.session.activity == .waitingForInput
            ? entry.session.statusUpdatedAt
            : entry.overview?.stateSince ?? entry.session.statusUpdatedAt
        return since.map { elapsed(since: $0, now: now) } ?? ""
    }

    /// The parts of a session's name in full.
    static func names(of entry: OpenSessionBoard.Entry, label: SessionLabel?, showsBranch: Bool) -> String {
        var lines = label.flatMap { $0.titleField == nil ? [$0.title] : nil } ?? []
        if let cwd = entry.session.cwd { lines.append("Folder: \((cwd as NSString).abbreviatingWithTildeInPath)") }
        lines.append("Session: \(entry.title)")
        if showsBranch { lines.append("Branch: \(entry.session.branch ?? "none")") }
        return lines.joined(separator: "\n")
    }

    static func elapsed(since date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return "now"
        case ..<60: return "\(minutes)m"
        case ..<1_440: return "\(minutes / 60)h"
        default: return "\(minutes / 1_440)d"
        }
    }
}
