//
//  OpenCodexBoard.swift
//  Lupen
//
//  Created by jaden on 2026/12/26.
//

import Foundation
import Observation

/// The Codex sessions open right now. Apart from `OpenSessionBoard`, which is
/// at work whatever the floating window lists.
@MainActor
@Observable
final class OpenCodexBoard {

    typealias Entry = OpenSessionBoard.Entry

    /// In the order the sessions were opened. nil until they are read, and
    /// while they cannot be.
    private(set) var entries: [Entry]?
    private(set) var isUnreadable = false

    @ObservationIgnored private let watcher: OpenCodexWatcher
    /// Whether branches are read. nil while nothing is.
    @ObservationIgnored private var readsBranches: Bool?

    init(watcher: OpenCodexWatcher = OpenCodexWatcher()) {
        self.watcher = watcher
    }

    /// Reads Codex's files only while the window that lists them is shown.
    func follow(_ prefs: FloatingSessionsPrefs) {
        let wanted = prefs.isShown && prefs[.codex] ? prefs[.branch] : nil
        guard wanted != readsBranches else { return }
        readsBranches = wanted
        guard let wanted else {
            watcher.stop()
            entries = nil
            isUnreadable = false
            return
        }
        watcher.start(withBranches: wanted) { [weak self] entries in
            Task { @MainActor in self?.apply(entries) }
        }
    }

    /// All of an answer, as it was written.
    func text(of answer: SessionOverview.Answer, in entry: Entry) async -> String? {
        await watcher.text(ofStep: answer.stepId, in: entry.id).map(OverviewText.answer)
    }

    private func apply(_ entries: [Entry]?) {
        // The last reading may arrive after it was turned off.
        guard readsBranches != nil else { return }
        isUnreadable = entries == nil
        if self.entries != entries { self.entries = entries }
    }
}
