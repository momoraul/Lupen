//
//  SessionLabel.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// What the floating window calls a session: a title and, dimmed, what else
/// the user wants to see of it.
struct SessionLabel: Equatable {

    typealias Field = FloatingSessionsPrefs.Field

    struct Detail: Equatable {
        let field: Field
        let text: String
    }

    let title: String
    /// Where the title comes from. nil for one the user gave.
    let titleField: Field?
    var details: [Detail]

    /// By session id.
    static func labels(
        for entries: [OpenSessionBoard.Entry], titles: [SessionTitle], fields: [Field]
    ) -> [String: SessionLabel] {
        var labels = Dictionary(uniqueKeysWithValues: entries.map {
            ($0.id, label(for: $0, given: titles.text(for: $0.id), fields: fields))
        })
        let rowsByTitle = Dictionary(grouping: labels.values, by: \.title).mapValues(\.count)
        for entry in entries {
            // Two sessions in one folder would look the same.
            guard let label = labels[entry.id], rowsByTitle[label.title, default: 0] > 1,
                  let source = label.titleField, source != .name,
                  !label.details.contains(where: { $0.field == .name }),
                  let name = text(of: .name, in: entry.session), name != label.title else { continue }
            labels[entry.id]?.details.insert(.init(field: .name, text: name), at: 0)
        }
        return labels
    }

    private static func label(
        for entry: OpenSessionBoard.Entry, given: String?, fields: [Field]
    ) -> SessionLabel {
        let session = entry.session
        let title: (text: String, field: Field?) = if let given {
            (given, nil)
        } else if let field = (fields + [.folder]).first(where: { text(of: $0, in: session) != nil }) {
            (text(of: field, in: session) ?? "", field)
        } else {
            (entry.title, .name)
        }
        let details = fields.filter { $0 != .folder && $0 != title.field }.compactMap { field in
            text(of: field, in: session).map { Detail(field: field, text: $0) }
        }
        return SessionLabel(title: title.text, titleField: title.field, details: details.filter {
            // A name made from the folder says nothing new.
            $0.text != title.text && !($0.field == .name && session.isNameDerived)
        })
    }

    private static func text(of field: Field, in session: OpenSession) -> String? {
        let text = switch field {
        case .folder: session.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
        case .name: session.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        // `feature/2.0/login` → `login`: the rest is often shared by every branch.
        case .branch: session.branch?.split(separator: "/").last.map(String.init)
        }
        return text.flatMap { $0.isEmpty ? nil : $0 }
    }
}
