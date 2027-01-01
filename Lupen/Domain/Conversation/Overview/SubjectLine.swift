//
//  SubjectLine.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import Foundation

/// The opening of a recap, cut where it stops saying what the work is about
/// and starts saying how far it got.
///
/// Recaps nearly all run "what, how far, what next". The words stay as
/// written; only the ending that joins the two halves is closed
/// (a Korean connective becomes a nominal ending) so that the first half reads as a heading.
struct SubjectLine: Equatable, Sendable {
    let subject: String
    /// nil when the recap is one clause.
    let rest: String?

    init(_ progress: String) {
        let sentences = OverviewText.splitSentences(progress)
        let first = sentences.first ?? progress
        let (subject, tail) = Self.isKorean(first)
            ? Self.cutKorean(OverviewText.replace(Self.koreanLeadIn, in: first, with: ""))
            : Self.cutEnglish(first)
        let rest = ([tail].compactMap(\.self) + sentences.dropFirst()).joined(separator: " ")
        self.subject = subject
        self.rest = rest.isEmpty ? nil : rest
    }

    // MARK: - Korean

    /// Names of tools and files leave little Hangul in some sentences.
    private static func isKorean(_ text: String) -> Bool {
        text.count(where: isHangul) * 7 > text.count
    }

    /// Too short to tell one piece of work from another.
    private static let minimumLength = 12
    private static let minimumNounLength = 8

    private static func cutKorean(_ sentence: String) -> (String, String?) {
        for match in clauseEnd?.matches(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)) ?? [] {
            guard let whole = Range(match.range, in: sentence) else { continue }
            let subject: String
            if let topic = Range(match.range(withName: "topic"), in: sentence) {
                subject = String(sentence[..<topic.upperBound])
            } else if let noun = Range(match.range(withName: "noun"), in: sentence) {
                subject = String(sentence[..<noun.upperBound])
                guard subject.count >= minimumNounLength else { continue }
            } else if let stem = Range(match.range(withName: "stem"), in: sentence),
                      let closed = closed(String(sentence[..<stem.upperBound])) {
                subject = closed
            } else {
                continue
            }
            let isNoun = Range(match.range(withName: "noun"), in: sentence) != nil
            guard isNoun || subject.count >= minimumLength, isBalanced(subject) else { continue }
            let tail = sentence[whole.upperBound...].trimmingCharacters(in: .whitespaces)
            return (subject, tail.isEmpty ? nil : tail)
        }
        return (heading(sentence), nil)
    }

    private static let koreanLeadIn = OverviewText.pattern(#"^(?:지금은|지금 하는 일은|목표는|우리는|저는)\s+"#)

    /// Where a clause ends: after a noun that names work, or after a verb.
    private static let clauseEnd = OverviewText.pattern(
        #"(?:(?<noun>(?:작업|중|것|목표|상태|단계|(?<![가-힣])일|과제|초안|차례|문제|계획|draft|PR)(?:\([^)]*\))?)(?:이며|이고|인데|이었고|이었으며|였고|으로)|(?<stem>[가-힣])(?:고|으며|며|지만|는데|으나))(?:,\s+|$)|(?<topic>작업|(?<![가-힣])일|과제)[은는]\s+"#
    )

    /// Nominalizes completed Korean verb stems. Returns nil for a stem that
    /// describes a concurrent action rather than completed work.
    private static func closed(_ stem: String) -> String? {
        guard let last = stem.last, let final = finalConsonant(of: last) else { return nil }
        if final == doubleSiot { return stem + "음" }
        guard final == 0, finishedStem.contains(where: stem.hasSuffix) else { return nil }
        return stem.dropLast() + String(adding: mieum, to: last)
    }

    private static let finishedStem = ["마치", "끝내", "완료하", "구현하", "정리하", "처리하"]

    /// Turns a complete Korean sentence into a concise nominal heading.
    private static func heading(_ sentence: String) -> String {
        var text = Substring(sentence)
        while let last = text.last, ".!…".contains(last) { text = text.dropLast() }
        let aside = OverviewText.firstMatch(of: closingParentheses, in: String(text)).map { text[$0] } ?? ""
        text = text.dropLast(aside.count)
        for (ending, replacement) in [("입니다", ""), ("합니다", "함"), ("됩니다", "됨"), ("습니다", "음")]
        where text.hasSuffix(ending) && !text.hasSuffix("겠습니다") {
            return text.dropLast(ending.count) + replacement + aside
        }
        return String(text + aside)
    }

    private static let closingParentheses = OverviewText.pattern(#"\([^()]*\)$"#)

    private static func isBalanced(_ text: String) -> Bool {
        text.count { $0 == "(" } == text.count { $0 == ")" }
            && text.count { $0 == "“" } == text.count { $0 == "”" }
            && text.count { $0 == "\"" }.isMultiple(of: 2)
    }

    // MARK: Syllables

    private static let mieum: UInt32 = 16
    private static let doubleSiot: UInt32 = 20

    private static func isHangul(_ character: Character) -> Bool { finalConsonant(of: character) != nil }

    /// Position of the closing consonant in a Hangul syllable, 0 for none.
    private static func finalConsonant(of character: Character) -> UInt32? {
        guard let scalar = character.unicodeScalars.first, (0xAC00...0xD7A3).contains(scalar.value) else { return nil }
        return (scalar.value - 0xAC00) % 28
    }

    // MARK: - English

    private static let minimumEnglishLength = 20

    private static func cutEnglish(_ sentence: String) -> (String, String?) {
        let cut = OverviewText.matches(of: englishClauseEnd, in: sentence).first {
            sentence.distance(from: sentence.startIndex, to: $0.lowerBound) >= minimumEnglishLength
                && isBalanced(String(sentence[..<$0.lowerBound]))
        }
        var subject = String(sentence[..<(cut?.lowerBound ?? sentence.endIndex)])
        subject = OverviewText.replace(englishLeadIn, in: subject, with: "")
        while let last = subject.last, ".!…".contains(last) { subject.removeLast() }
        return (
            OverviewText.sentenceCased(subject),
            cut.map { OverviewText.sentenceCased(String(sentence[$0.upperBound...])) }
        )
    }

    private static let englishClauseEnd = OverviewText.pattern(
        #";\s+|\s+[—–]\s+|,\s+(?:and|but|so)\s+(?=(?:I|we|you|the|it|its|it['’]s|nothing|all|now|every|this|that|there|\d+)\b)"#,
        .caseInsensitive
    )
    private static let englishLeadIn = OverviewText.pattern(
        #"^(?:(?:I|we|you)['’](?:m|re|ve)(?: been)?(?: now)?\s+|(?:the |your |our )?goal(?: is to|:)\s+|you wanted\s+|I\s+(?=\w+ed\b))"#,
        .caseInsensitive
    )
}

private extension String {
    /// The same syllable with a closing consonant.
    init(adding consonant: UInt32, to syllable: Character) {
        let value = syllable.unicodeScalars.first.map { $0.value + consonant }
        self = value.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(syllable)
    }
}
