import Foundation

enum EntryFilter {
    /// Non-conversational types that make up many of the lines. Longer ones
    /// that `RichEntryDecoder.knownSilentTypes` lists as well push the type
    /// past the window that is looked at here.
    ///
    /// `attachment` is the single highest-volume one observed across user
    /// JSONLs (~27k lines per project on 2026-04 audit).
    private static let rejectedTypes = [
        "progress", "file-history-snapshot", "queue-operation", "last-prompt", "attachment"
    ].map { Array("\($0)\"".utf8) }
    private static let typeKey = Array("\"type\":\"".utf8)
    private static let window = 200

    /// Fast pre-decode rejection for JSONL lines that are guaranteed to be
    /// non-conversational noise. Uses the first N bytes only — we want this
    /// path cheaper than a full JSON parse. It compares bytes, so a window
    /// that is cut in the middle of a character does not matter.
    ///
    /// Routing is identical to a type in `knownSilentTypes`: both paths
    /// resolve to `.filteredPreCheck`, and
    /// `decodeDetailedWithHeaderAndRejections` still calls `scanHeader` on
    /// prefix-rejected lines so parentLinks / customTitleState collection is
    /// unaffected.
    static func shouldReject(_ lineData: Data) -> Bool {
        lineData.withUnsafeBytes { line in
            var rest = UnsafeRawBufferPointer(rebasing: line.prefix(window))
            while let base = rest.baseAddress, let key = memmem(base, rest.count, typeKey, typeKey.count) {
                let value = base.distance(to: UnsafeRawPointer(key)) + typeKey.count
                rest = UnsafeRawBufferPointer(rebasing: rest[value...])
                if rejectedTypes.contains(where: { rest.starts(with: $0) }) { return true }
            }
            return false
        }
    }

    private static let requestLogStarts = [
        "api-request", "api-request-blob", "api-request-shape", "api-request-route"
    ].map { Data("{\"type\":\"\($0)\"".utf8) }

    /// What Claude Code sent to the API. It repeats the conversation, takes
    /// up a quarter of a transcript, and has no uuid, title or usage. So
    /// there is no reason to parse it at all.
    static func isRequestLog(_ lineData: Data) -> Bool {
        requestLogStarts.contains { lineData.starts(with: $0) }
    }
}
