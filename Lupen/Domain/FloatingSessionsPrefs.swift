//
//  FloatingSessionsPrefs.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import CoreGraphics
import Foundation

/// Settings of the floating sessions window. Stored as one object in
/// `app_settings.json`; missing or unknown values fall back to the defaults.
struct FloatingSessionsPrefs: Codable, Equatable, Sendable {

    /// How much each session shows.
    enum Level: String, Codable, CaseIterable, Sendable {
        case status, line, detail
    }

    enum Order: String, Codable, CaseIterable, Sendable {
        case opened, manual, waitingFirst, recentPrompt

        /// Rows change places without the user moving them.
        var movesOnItsOwn: Bool { self == .waitingFirst || self == .recentPrompt }
    }

    /// What names a session, in the order it is shown.
    enum Field: String, Codable, CaseIterable, Sendable {
        case folder, name, branch
    }

    /// A session the user moved or hid. `/clear` changes the session id and
    /// `/bg` the process as well, so more than the id is kept — except for a
    /// session that keeps its id.
    struct Place: Codable, Equatable, Sendable {
        var sessionId: String
        var pid: Int32?
        var name: String?
        var cwd: String?
        /// When the session was first seen gone. nil while it is open.
        var closedAt: Date?
    }

    /// What has a size of its own: the list at each level, and the card
    /// beside the narrow one.
    enum Pane: Hashable, Sendable {
        case list(Level), card

        fileprivate var key: String {
            switch self {
            case .list(let level): level.rawValue
            case .card: "card"
            }
        }
    }

    /// nil where the user changed nothing.
    struct Size: Codable, Equatable, Sendable {
        var width: CGFloat?
        /// Taller content scrolls. Shorter content makes the window shorter.
        var maxHeight: CGFloat?
    }

    var isShown = false
    var level = Level.status
    /// Only the counts are shown. `level` is what to return to.
    var isCollapsed = false
    var fadesWhenPointerIsAway = false
    var order = Order.opened
    /// Top to bottom, for `Order.manual`.
    var places: [Place] = []
    /// Sessions the user does not want in the list, whatever the order.
    var hidden: [Place] = []
    /// Whether the list ends with a line that counts the hidden sessions.
    var showsHiddenLine = true
    /// The first one is the title of a session the user gave none. Never empty.
    private(set) var fields: [Field] = [.folder]

    /// Whether a field is shown. The last one stays on.
    subscript(field: Field) -> Bool {
        get { fields.contains(field) }
        set {
            let shown = Field.allCases.filter { $0 == field ? newValue : fields.contains($0) }
            if !shown.isEmpty { fields = shown }
        }
    }

    /// Whose sessions are listed. Never empty.
    private(set) var providers: [ProviderKind] = [.claudeCode]

    /// Whether an agent's sessions are listed. The last one stays on.
    subscript(provider: ProviderKind) -> Bool {
        get { providers.contains(provider) }
        set {
            let shown = ProviderKind.allCases.filter { $0 == provider ? newValue : providers.contains($0) }
            if !shown.isEmpty { providers = shown }
        }
    }

    private var sizes: [String: Size] = [:]

    subscript(pane: Pane) -> Size {
        get { sizes[pane.key] ?? Size() }
        set { sizes[pane.key] = newValue == Size() ? nil : newValue }
    }

    var hasCustomSizes: Bool { !sizes.isEmpty }

    mutating func resetSizes() { sizes = [:] }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = FloatingSessionsPrefs()
        isShown = (try? values.decode(Bool.self, forKey: .isShown)) ?? defaults.isShown
        level = (try? values.decode(Level.self, forKey: .level)) ?? defaults.level
        fadesWhenPointerIsAway = (try? values.decode(Bool.self, forKey: .fadesWhenPointerIsAway))
            ?? defaults.fadesWhenPointerIsAway
        isCollapsed = (try? values.decode(Bool.self, forKey: .isCollapsed)) ?? defaults.isCollapsed
        sizes = (try? values.decode([String: Size].self, forKey: .sizes)) ?? defaults.sizes
        order = (try? values.decode(Order.self, forKey: .order)) ?? defaults.order
        places = (try? values.decode([Place].self, forKey: .places)) ?? defaults.places
        hidden = (try? values.decode([Place].self, forKey: .hidden)) ?? defaults.hidden
        showsHiddenLine = (try? values.decode(Bool.self, forKey: .showsHiddenLine)) ?? defaults.showsHiddenLine
        let saved = (try? values.decode([Field].self, forKey: .fields)) ?? []
        fields = saved.isEmpty ? defaults.fields : Field.allCases.filter(saved.contains)
        let savedProviders = (try? values.decode([String].self, forKey: .providers)) ?? []
        let known = ProviderKind.allCases.filter { savedProviders.contains($0.rawValue) }
        providers = known.isEmpty ? defaults.providers : known
    }
}
