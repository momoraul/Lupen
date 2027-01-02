//
//  OverviewText.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import Foundation

/// Text rules behind `SessionOverview`: which prompts a person typed, and how
/// a long answer is reduced to plain sentences.
///
/// Korean endings appear as functional logic (the overview quotes the
/// conversation in its own language); nothing here is shown as UI wording.
enum OverviewText {

    // MARK: - Asks

    static let askCharacterLimit = 1_200

    /// The instruction a person typed, or nil when Claude Code / Codex wrote
    /// the prompt itself (notifications, skill bodies, compact summaries…).
    static func humanAsk(from raw: String) -> String? {
        var text = remove(injectedBlock, from: raw)
        if let request = lastMatch(of: codexRequestHeading, in: text) {
            text = String(text[request.upperBound...])
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              firstMatch(of: machinePrompt, in: text) == nil,
              !isCompactSummary(text)
        else { return nil }

        text = replace(pastedContent, in: text, with: " (pasted text) ")
        text = TurnPreview.clean(stripInlineMarkup(text))
        guard !text.isEmpty else { return nil }
        return TurnPreview.truncate(text, to: askCharacterLimit)
    }

    /// What Claude Code hands itself when it compacts a conversation.
    static func isCompactSummary(_ prompt: String) -> Bool {
        prompt.prefix(600).contains("This session is being continued from a previous conversation")
    }

    /// "ok", "go ahead", "2" — readable only next to the question it answers.
    static func isShortReply(_ ask: String) -> Bool {
        ShortPromptContextResolver.isShort(ask) || firstMatch(of: shortReply, in: ask) != nil
    }

    /// Whether an ask needs the question it answers next to it: an approval,
    /// whatever follows, or a few words.
    static func leansOnQuestion(_ ask: String) -> Bool {
        if isShortReply(ask) { return true }
        let text = withoutImageMarks(ask)
        guard !text.hasPrefix("/"), !text.hasPrefix("(pasted text)"), !text.hasSuffix("?") else { return false }
        return text.count <= fewWordsLimit || firstMatch(of: approval, in: text) != nil
    }

    private static let fewWordsLimit = 25

    /// What an ask is about.
    static func subject(of ask: String) -> String { lead(of: ask).text }

    /// An ask as a first sentence that says something and what follows it.
    static func lead(of ask: String) -> (text: String, rest: String?) {
        let text = withoutImageMarks(ask), sentences = splitSentences(text)
        guard let end = sentences.firstIndex(where: { $0.count > 12 }), end + 1 < sentences.count
        else { return (text, nil) }
        return (sentences[...end].joined(separator: " "), sentences[(end + 1)...].joined(separator: " "))
    }

    static func withoutImageMarks(_ ask: String) -> String {
        let text = replace(imageMark, in: ask, with: "").trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? ask : text
    }

    /// Not for "iOS".
    static func sentenceCased(_ text: String) -> String {
        guard text.prefix(while: \.isLetter).allSatisfy(\.isLowercase) else { return text }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    // MARK: - Answers

    /// What an answer says, without the form Codex wraps it in when it runs on
    /// a schedule.
    static func answer(from raw: String) -> String {
        guard raw.hasPrefix("<heartbeat>"), let match = firstMatch(of: heartbeatMessage, in: raw) else { return raw }
        return replace(heartbeatTags, in: String(raw[match]), with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let heartbeatMessage = pattern(#"<message>[\s\S]*?</message>"#)
    private static let heartbeatTags = pattern(#"</?message>"#)

    /// Plain sentences of an answer, in order. Tables, code and headings are
    /// dropped: they do not read as a sentence on one line.
    static func sentences(in answer: String) -> [String] {
        proseLines(of: answer).flatMap(splitSentences)
    }

    static func firstSentence(of answer: String) -> String? {
        firstSentence(of: answer, among: sentences(in: answer))
    }

    private static func firstSentence(of answer: String, among all: [String]) -> String? {
        all.first { $0.count > 12 }
            ?? all.first
            ?? strippedLines(of: answer).map { cleanLine($0) }.first { !$0.isEmpty }
    }

    /// The first sentences of an answer, as many as can be taken in at once.
    static func opening(of answer: String) -> String? {
        let all = sentences(in: answer)
        guard let first = firstSentence(of: answer, among: all) else { return nil }
        var text = first
        for sentence in all.drop(while: { $0 != first }).dropFirst().prefix(2) {
            // A line without a period is an item of a list.
            guard let last = text.last, ".!?)”\"".contains(last), sentence.last.map(".!)”\"".contains) == true,
                  text.count + sentence.count < openingCharacterLimit, !ClosingQuestion.isQuestion(sentence)
            else { break }
            text += " \(sentence)"
        }
        return text
    }

    private static let openingCharacterLimit = 180

    /// Without the marks that only format it.
    static func visibleLength(of answer: String) -> Int {
        answer.trimmingCharacters(in: .whitespacesAndNewlines).count { !"*`_#".contains($0) }
    }

    static func splitSentences(_ line: String) -> [String] {
        var parts: [String] = []
        var start = line.startIndex
        for match in matches(of: sentenceBreak, in: line) {
            parts.append(String(line[start..<match.lowerBound]))
            start = match.upperBound
        }
        parts.append(String(line[start...]))
        return parts
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Lines outside code fences, untouched otherwise.
    static func strippedLines(of answer: String) -> [String] {
        var inFence = false
        var lines: [String] = []
        for line in answer.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if !inFence { lines.append(String(line)) }
        }
        return lines
    }

    static func proseLines(of answer: String) -> [String] {
        strippedLines(of: answer)
            .filter { !isTableRow($0) && !isHeading($0) }
            .map { cleanLine($0) }
            .filter { !$0.isEmpty }
    }

    static func isTableRow(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("|")
    }

    /// `## Title`, or a line that is bold from end to end and not a sentence.
    static func isHeading(_ line: String) -> Bool {
        firstMatch(of: headingLine, in: line) != nil
    }

    static func cleanLine(_ line: String) -> String {
        let text = stripInlineMarkup(replace(linePrefix, in: line, with: ""))
        return replace(whitespaceRun, in: text, with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Links and paths are cut down to the part that names something.
    static func stripInlineMarkup(_ text: String) -> String {
        var text = replace(markdownLink, in: text, with: "$1")
        text = replace(numberedURL, in: text, with: "#$1")
        text = replace(longURL, in: text, with: "$1/…")
        text = replace(filePath, in: text, with: "$1").replacingOccurrences(of: "\\ ", with: " ")
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "`", with: "")
        return replace(ruleCharacters, in: text, with: "")
    }

    // MARK: - Patterns

    static func pattern(_ source: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: source, options: options)
    }

    private static let injectedBlock = pattern(
        #"<(system-reminder|in-app-browser-context|artifact-view-context)\b[^>]*>[\s\S]*?</\1>|<artifact-content-authored-by-others\s*/>"#
    )
    private static let codexRequestHeading = pattern(#"(?m)^## My request(?: for Codex)?:[ \t]*$"#)
    private static let machinePrompt = pattern(
        #"^(?:<(?:task-notification|agent-message|teammate-message|system-reminder|artifact-content|command-|local-command|bash-|user-prompt|environment_context|user_instructions|recommended_plugins|skill|subagent|turn_aborted|external_codex_apps|INSTRUCTIONS|scheduled-task|create-pr-command)|\[(?:SYSTEM|Request interrupted|Image: original|Earlier usage|Usage limit reached|Your previous response had no visible output)|\(Re-invocation of /|Skill /\S+ (?:was loaded earlier|is already loaded)|Continue from where you left off\.|Your claude\.ai usage limit has reset|작업 중에 사용량 한도에 도달했지만 지금은|The coordinator sent a message while you were working|Stop hook feedback:|A session-scoped Stop hook|Caveat:|Another Claude session|Base directory for this skill:|The following is the Codex agent history|# AGENTS\.md instructions)"#
    )
    private static let pastedContent = pattern(#"<pasted_content[^>]*>[\s\S]*?(?:</pasted_content[^>]*>|$)"#)
    private static let imageMark = pattern(#"(?:\[Image[^\]]*\]|🖼\x{FE0F}?)\s*"#)
    private static let shortReply = pattern(
        #"^(?:ok|okay|ㅇㅋ|응.{0,12}|네.{0,8}|승인.{0,6}|진행.{0,8}|계속.{0,8}|실행.{0,8}|커밋.{0,8}|commit(?: it| this)?|(?:이렇게|그대로|둘다) 진행.{0,6}|(?:모두 )?권장.{0,14}|\d|[a-d]|y|yes|yes please|go ahead|do it|sounds good|continue|proceed)[.!]?$"#,
        .caseInsensitive
    )
    private static let approval = pattern(
        #"^(?:(?:ok|okay|yes|yep|sure|go ahead|sounds good|응|네|넵|그래|좋아|좋습니다|ㅇㅋ)(?![\p{L}\d])|(?:승인|진행|계속|고쳐)(?:[\s,.!]|[해할하함줘]))"#,
        .caseInsensitive
    )
    /// After a digit too ("in 0.4.2. Next"), unless it numbers a list: "1. Build 2. Test".
    static let sentenceBreak = pattern(
        #"(?<=[\p{L}\d)\]”"’%][.!?])(?<!\b(?:e\.g|i\.e|vs|cf|Mr|Dr)\.)(?<!(?:^|[\s(])\d{1,2}\.)\s+"#
    )
    private static let headingLine = pattern(#"^\s{0,3}(?:#{1,6}\s+\S|\*\*[^*]*[^*.?!]\*\*:?\s*$)"#)
    private static let linePrefix = pattern(#"^\s*(?:#{1,6}\s+|>\s*|[-*•]\s+|\d{1,2}[.)]\s+)+"#)
    private static let markdownLink = pattern(#"\[([^\]]+)\]\(\s*(?:<[^>\n]+>|[^)\s]+|[/~][^)\n]*)\)"#)
    private static let numberedURL = pattern(#"https?://\S+/(?:pull|runs|issues)/(\d+)(?:[^\s)가-힣]*[^\s)가-힣.,;:])?"#)
    private static let longURL = pattern(#"https?://([\w.-]+)/[^\s)\]"'”’가-힣]{15,}[^\s)\]"'”’가-힣.,;:]"#)
    /// Two folders or more. A path without a file extension may be a branch.
    private static let filePath = pattern(
        #"(?<![\w./~:@…+-])(?:~|\.{1,2})?/?(?:[\w.@+-]+/){2,}((?:[\w@+-]|\\ )(?:[\w.@+-]|\\ )*\.[A-Za-z][A-Za-z0-9]{0,11})(?![A-Za-z0-9_/])"#
    )
    private static let ruleCharacters = pattern(#"[━─]{2,}"#)
    private static let whitespaceRun = pattern(#"\s+"#)

    // MARK: - Regex helpers

    static func matches(of regex: NSRegularExpression?, in text: String) -> [Range<String.Index>] {
        guard let regex else { return [] }
        return regex
            .matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    static func firstMatch(of regex: NSRegularExpression?, in text: String) -> Range<String.Index>? {
        guard let regex,
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return Range(match.range, in: text)
    }

    private static func lastMatch(of regex: NSRegularExpression?, in text: String) -> Range<String.Index>? {
        matches(of: regex, in: text).last
    }

    static func replace(_ regex: NSRegularExpression?, in text: String, with template: String) -> String {
        guard let regex else { return text }
        return regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template
        )
    }

    private static func remove(_ regex: NSRegularExpression?, from text: String) -> String {
        replace(regex, in: text, with: "")
    }
}
