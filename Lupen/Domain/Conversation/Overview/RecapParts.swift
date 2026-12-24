//
//  RecapParts.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// A recap cut in two: what was done, and what comes next. Claude Code writes
/// both into one paragraph; only the second half needs an action.
///
/// The words stay as written. Only the lead-in that a "Next" label repeats
/// ("다음은", "Next,") is left out.
struct RecapParts: Equatable, Sendable {
    /// The whole recap.
    let text: String
    let progress: String
    /// nil when the recap names no next step.
    let next: String?
    /// `progress` to the end of its last sentence, for where `next` is not
    /// shown: "Reviewing the pull requests…" alone would say too little.
    let title: String

    /// `next` asks the user for something, so it can stand in for the question
    /// the answer ended with.
    var asksUser: Bool { next.map { OverviewText.firstMatch(of: Self.question, in: $0) != nil } ?? false }

    init(_ recap: String) {
        let text = OverviewText.cleanLine(recap)
        self.text = text
        let cut = Self.cut(in: text)
        let done = text[..<(cut?.end ?? text.endIndex)].trimmingCharacters(in: Self.joints)
        guard let cut, !done.isEmpty, cut.nextStart < text.endIndex else {
            (progress, next, title) = (text, nil, text)
            return
        }
        next = Self.withoutLeadIn(String(text[cut.nextStart...]))
        progress = cut.sentenceEnd == nil ? done : "\(done)…"
        title = cut.sentenceEnd.map { text[..<$0].trimmingCharacters(in: .whitespaces) } ?? done
    }

    private static let joints = CharacterSet(charactersIn: " ,;")

    /// The words between `end` and `nextStart` only join the two: ", and".
    private struct Cut {
        let end: String.Index
        let nextStart: String.Index
        /// Set when the cut is inside a sentence.
        var sentenceEnd: String.Index?

        init(at start: String.Index) {
            end = start
            nextStart = start
        }

        init(joint: Range<String.Index>, sentenceEnd: String.Index?) {
            end = joint.lowerBound
            nextStart = joint.upperBound
            self.sentenceEnd = sentenceEnd
        }
    }

    /// The first sentence, or clause, that looks ahead. Everything after it
    /// belongs to it: which file to open, what else is waiting.
    private static func cut(in text: String) -> Cut? {
        var starts = [text.startIndex]
        starts += OverviewText.matches(of: OverviewText.sentenceBreak, in: text).map(\.upperBound)
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] : text.endIndex
            let sentence = String(text[start..<end])
            if index > 0, OverviewText.firstMatch(of: nextSentence, in: sentence) != nil { return Cut(at: start) }
            if let match = OverviewText.firstMatch(of: nextClause, in: sentence) {
                func position(_ index: String.Index) -> String.Index {
                    text.index(start, offsetBy: sentence.distance(from: sentence.startIndex, to: index))
                }
                let joint = position(match.lowerBound)..<position(match.upperBound)
                // "… is done: #12 Next, …" ends a sentence without a period.
                let endsSentence = text[..<joint.lowerBound].last.map { ")].!?".contains($0) || $0.isNumber } ?? false
                let isComma = text[joint].contains { ",;".contains($0) }
                return Cut(joint: joint, sentenceEnd: endsSentence && !isComma ? nil : end)
            }
            if index > 0, isRequest(sentence) { return Cut(at: start) }
        }
        return nil
    }

    /// A message the work is about may itself say "please try again".
    private static func isRequest(_ sentence: String) -> Bool {
        OverviewText.firstMatch(of: request, in: OverviewText.replace(quoted, in: sentence, with: "")) != nil
    }

    private static func withoutLeadIn(_ next: String) -> String {
        guard let match = OverviewText.firstMatch(of: leadIn, in: next) else { return next }
        let text = next[match.upperBound...]
        // Not after Korean, where a sentence may start with a name such as
        // "develop", and not for "iOS".
        guard next.first?.isASCII == true, text.prefix(while: \.isLetter).allSatisfy(\.isLowercase) else {
            return String(text)
        }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    // The patterns name only what looks ahead. A next step they miss is still
    // read as part of the progress; a result taken for a next step is wrong.

    private static let nextSentence = OverviewText.pattern(
        #"^(?:다음(?:은|(?:으로|에)는?,?| (?:할|하실) 일은| (?:행동|단계|순서|작업)[은는로])\s|남은 (?:할 )?(?:일|것|작업|건|결정|확인)[은는]\s|결정하실|정하실|대기 중인|답을 기다리는|끝나면|통과하면|(?:(?:the )?next(?: up| steps?| action)?(?: is\b|[,:])|remaining(?: work| steps?)?(?: is\b| are\b|:)|you (?:need to|decide)\b|to finish\b))"#,
        .caseInsensitive
    )
    /// `… 끝났고 다음은 …`, `… (#12) 다음은 …`, `… done, next is …`
    private static let nextClause = OverviewText.pattern(
        #"(?:,\s*|(?<=[고며나데만니서)\]\d.!?])\s+)(?=(?:다음(?:은|(?:으로|에)? 할 일은|으로는?| 행동은| 단계는| 순서는| 작업은)|남은 (?:일|것|작업)은)\s)|[,;]\s*(?:and\s+)?(?=(?:the )?next(?: up| steps?| action)? is\b)|(?:;|(?<=[)\]\d.!?]))\s+(?=(?:the )?next(?: up| steps?| action)?(?: is\b|[,:]))"#,
        .caseInsensitive
    )
    /// Something to do or to answer, wherever it stands in the sentence.
    private static let request = OverviewText.pattern(
        #"주세요|주십시오|주시면|하세요[.!]?$|(?:시|끝나|나오|되|통과하)면\s|면 됩니다|기다립니다|기다리고 있|기다리는 중|(?:승인|확인|결정|선택|답|답변|번호)[이가도는은]?(?: 아직)? 필요합니다|겠습니다|(?:정하는|정하시는) 것입니다|할 일입니다|(?<!\bwas )(?<!\bwere )\bwaiting (?:for|on)\b|\byour (?:call|decision|approval|review)\b|\blet me know\b|\bonce (?:you|they|it)\b|\bshould I\b|(?:^|[,;:] )please\b"#,
        .caseInsensitive
    )
    private static let quoted = OverviewText.pattern(#"["“][^"”]*["”]|['‘][^'’]*['’](?![a-z])"#)
    private static let leadIn = OverviewText.pattern(
        #"^(?:다음(?:은|(?:으로|에)? 할 일은|으로는?| 행동은| 단계는| 순서는| 작업은)|(?:the )?next(?: up| steps?)?(?: is|[,:]))\s+(?=\S)"#,
        .caseInsensitive
    )
    private static let question = OverviewText.pattern(
        #"지(?:도|를|는|만)?(?:[\s,.]|$)|여부|정해|정하|결정|골라|고르|선택|승인|알려|답|주세요|주시|\?|\b(?:whether|which|decide|decision|choose|pick|approv\w*|confirm|answer|reply|your|let me know)\b"#,
        .caseInsensitive
    )
}
