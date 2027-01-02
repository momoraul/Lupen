//
//  RebuildLoss.swift
//  Lupen
//
//  Created by jaden on 2026/12/26.
//

import Foundation

/// What a rebuild cannot bring back, for the question that comes before it.
enum RebuildLoss {
    static func note(for stores: [ProviderStore]) -> String {
        let count = stores.reduce(0) { $0 + ((try? $1.compressedRolloutSessionIds().count) ?? 0) }
        guard count > 0 else { return "" }
        let sessions = count == 1 ? "1 Codex session" : "\(count) Codex sessions"
        return "\n\n\(sessions) will be lost or incomplete: Codex has compressed the logs, and Lupen cannot read them again."
    }
}
