import Foundation

/// Drives compact/resume lineage resolution against a store: pulls the
/// whole-corpus billable membership, resolves each requestId's canonical
/// owner, and applies the re-home + supersede. Runs after a detail import
/// cycle. Reads only the lightweight `request_membership` table — no JSONL
/// re-reads — so it is cheap enough to run on every idle.
enum ClaudeContinuationResolver {

    @discardableResult
    static func run(
        store: ProviderStore
    ) throws -> (resolution: ClaudeContinuationLineage.Resolution, didChange: Bool) {
        let sessions = try store.sessionRequestMemberships()
        // Nothing can be shared with fewer than two sessions.
        guard sessions.count >= 2 else {
            return (ClaudeContinuationLineage.Resolution(
                hidden: [], canonicalByRawId: [:], ownerByRequestId: [:], affectedRawIds: []
            ), false)
        }

        let resolution = ClaudeContinuationLineage.resolve(sessions)
        return (resolution, try store.applyContinuationLineage(resolution))
    }
}
