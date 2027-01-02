//
//  ClosingQuestion.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// What an answer leaves for the user to decide: the question it ends with,
/// and the items listed under a "decisions needed" heading.
struct ClosingQuestion: Equatable, Sendable {
    let sentence: String?
    let items: [String]

    /// One-line form for the sidebar and for the hint next to a short reply.
    var summary: String {
        sentence ?? items.joined(separator: " · ")
    }

    static func find(in answer: String) -> ClosingQuestion? {
        let sentence = closingSentence(in: answer)
        let items = decisionItems(in: answer)
        guard sentence != nil || !items.isEmpty else { return nil }
        return ClosingQuestion(sentence: sentence, items: items)
    }

    /// The question an answer put to the user outright, close to its end. For
    /// replies that say more than "ok", where a guess is worse than nothing.
    static func plainQuestion(in answer: String) -> String? {
        OverviewText.sentences(in: answer).suffix(plainQuestionReach)
            .last { OverviewText.firstMatch(of: plainQuestion, in: $0) != nil }
    }

    private static let plainQuestionReach = 4
    private static let plainQuestion = OverviewText.pattern(
        #"(?:까요|나요|가요|래요|습니까|[A-Za-z\d)\]])\?["”)]?$"#
    )

    // MARK: - Closing sentence

    /// A question further up was usually answered by the text after it.
    private static let tailLength = 900

    private static func closingSentence(in answer: String) -> String? {
        var remaining = tailLength
        for sentence in OverviewText.sentences(in: answer).reversed() where remaining > 0 {
            if isQuestion(sentence) { return sentence }
            remaining -= sentence.count
        }
        return nil
    }

    static func isQuestion(_ sentence: String) -> Bool {
        if OverviewText.firstMatch(of: directQuestion, in: sentence) != nil { return true }
        return OverviewText.firstMatch(of: request, in: sentence) != nil
            && OverviewText.firstMatch(of: optionalOffer, in: sentence) == nil
    }

    private static let directQuestion = OverviewText.pattern(
        #"[\p{L}\d)\]"”'’%]\?["”'’)]?$|\(y/n\)"#, .caseInsensitive
    )
    private static let request = OverviewText.pattern(
        #"(?:알려|정해|골라|답해|말씀해|승인해|선택해) ?(?:주세요|주십시오)\.?$|(?:알려|정해|골라) ?주시면|\b(?:let me know|tell me) (?:which|what|whether|if|how|when)\b|\bplease (?:confirm|choose|pick|decide|approve|advise)\b"#,
        .caseInsensitive
    )
    /// "Let me know if anything needs fixing" closes an answer without waiting for one.
    private static let optionalOffer = OverviewText.pattern(
        #"[가-힣]면 .{0,30}(?:알려|정해|골라|말씀)|\bif you(?:'d| would)? (?:need|want|like|have|prefer|run into)\b|\bif (?:anything|there(?:'s| is))\b"#,
        .caseInsensitive
    )

    // MARK: - Decision list

    private static let itemLimit = 6

    private static func decisionItems(in answer: String) -> [String] {
        let lines = OverviewText.strippedLines(of: answer)
        guard let headingIndex = lines.lastIndex(where: isDecisionHeading) else { return [] }

        var items: [String] = []
        var sawTableHeader = false
        for line in lines[(headingIndex + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if OverviewText.isHeading(line) { break }
            if OverviewText.isTableRow(line) {
                if !sawTableHeader { sawTableHeader = true; continue }
                if let cell = decisionCell(of: trimmed) { items.append(cell) }
            } else if OverviewText.firstMatch(of: topLevelItem, in: line) != nil {
                items.append(itemLabel(of: line))
            } else if !items.isEmpty, !line.hasPrefix(" ") {
                break
            }
        }
        if items.isEmpty, let subject = headingSubject(of: lines[headingIndex]) {
            items = [subject]
        }
        return Array(items.filter { !$0.isEmpty }.prefix(itemLimit))
    }

    private static func isDecisionHeading(_ line: String) -> Bool {
        OverviewText.isHeading(line)
            && OverviewText.firstMatch(of: decisionHeading, in: OverviewText.cleanLine(line)) != nil
    }

    /// The lead-in is capped so that a report section such as "Decisions for
    /// the server and client together" is not taken for a question to the user.
    private static let decisionHeading = OverviewText.pattern(
        #"^.{0,8}(?:정할 것|정해 ?주실 것|정해야 할 것|결정할 것|결정해 ?주실 것|결정이 필요한 것|결정 필요)|^.{0,12}(?:decisions? (?:needed|required|for you)|needs? your (?:decision|input|call)|questions? for you|open questions?|to decide)\b"#,
        .caseInsensitive
    )
    private static let topLevelItem = OverviewText.pattern(#"^ {0,1}(?:[-*•]|\d{1,2}[.)])\s+\S"#)
    private static let tableRule = OverviewText.pattern(#"^\|?[\s:|-]+\|?$"#)
    private static let boldLead = OverviewText.pattern(#"(?<=^\*\*)[^*]+(?=\*\*)"#)
    private static let itemMarker = OverviewText.pattern(#"^\s*(?:[-*•]|\d{1,2}[.)])\s+"#)

    private static func decisionCell(of row: String) -> String? {
        guard OverviewText.firstMatch(of: tableRule, in: row) == nil else { return nil }
        let cells = row.split(separator: "|").map { OverviewText.cleanLine(String($0)) }
        return cells.first { $0.count > 3 } ?? cells.first
    }

    private static func itemLabel(of line: String) -> String {
        let body = OverviewText.replace(itemMarker, in: line, with: "")
        if let lead = OverviewText.firstMatch(of: boldLead, in: body) {
            return OverviewText.cleanLine(String(body[lead]))
                .trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        }
        let clean = OverviewText.cleanLine(line)
        return OverviewText.splitSentences(clean).first ?? clean
    }

    private static func headingSubject(of line: String) -> String? {
        let heading = OverviewText.cleanLine(line)
        guard let colon = heading.firstIndex(of: ":") else { return nil }
        let subject = heading[heading.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return subject.isEmpty ? nil : subject
    }
}
