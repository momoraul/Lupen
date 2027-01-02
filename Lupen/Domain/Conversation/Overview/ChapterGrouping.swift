//
//  ChapterGrouping.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import Foundation

/// Finds the neighbours in a session's list of subjects that are about the
/// same work. Recaps repeat themselves: "Making the edge easier to grab",
/// "Made the edge easier to grab", …
enum ChapterGrouping {

    struct Group: Equatable {
        var members: Range<Int>
        /// The subject that speaks for all of them: the last one that names
        /// something.
        var lead: Int
    }

    /// - Parameter subjects: oldest first. nil never joins its neighbours.
    static func groups(of subjects: [String?]) -> [Group] {
        let terms = subjects.map { $0.map(Terms.init) }
        let rarity = Rarity(terms.compactMap(\.self))
        var groups: [Group] = []

        func isSameWork(_ index: Int, as group: Group) -> Bool {
            guard let candidate = terms[index] else { return false }
            return group.members.suffix(comparedMembers).contains { member in
                terms[member].map { rarity.isSameWork(candidate, $0) } ?? false
            }
        }

        for (index, term) in terms.enumerated() {
            let isVague = term.map { $0.wordCount < 2 } ?? false
            if let last = groups.last, let term, terms[last.lead] != nil,
               term.all.isEmpty || isSameWork(index, as: last) {
                groups[groups.count - 1].members = last.members.lowerBound..<(index + 1)
            } else if groups.count > 1, groups[groups.count - 1].members.count <= interludeLength,
                      terms[groups[groups.count - 1].lead] != nil,
                      isSameWork(index, as: groups[groups.count - 2]) {
                groups.removeLast()
                groups[groups.count - 1].members = groups[groups.count - 1].members.lowerBound..<(index + 1)
            } else {
                groups.append(Group(members: index..<(index + 1), lead: index))
                continue
            }
            if !isVague { groups[groups.count - 1].lead = index }
        }
        return groups
    }

    private static let comparedMembers = 5
    /// Something looked at in between does not end the work around it.
    private static let interludeLength = 2

    // MARK: - Comparing

    private struct Terms {
        let all: Set<String>
        let wordCount: Int
        /// "#12": pull requests and issues.
        var numbers: Set<String> { all.filter { $0.hasPrefix("#") } }

        init(_ subject: String) {
            var all: Set<String> = []
            var wordCount = 0
            let text = subject.lowercased()
            for range in OverviewText.matches(of: ChapterGrouping.word, in: text) {
                let word = String(text[range])
                guard !ChapterGrouping.isFiller(word) else { continue }
                wordCount += 1
                // Spacing and particles vary in Korean, so pairs of syllables
                // are compared, not words.
                if ChapterGrouping.isKorean(word), word.count > 1 {
                    all.formUnion(zip(word, word.dropFirst()).map { "\($0)\($1)" })
                } else {
                    all.insert(word)
                }
            }
            self.all = all
            self.wordCount = wordCount
        }
    }

    /// Weighs a term by how few of the session's subjects have it.
    private struct Rarity {
        private let counts: [String: Int]
        private let total: Double

        init(_ terms: [Terms]) {
            counts = terms.reduce(into: [:]) { counts, term in
                for word in term.all { counts[word, default: 0] += 1 }
            }
            total = Double(terms.count)
        }

        private func weight(_ terms: Set<String>) -> Double {
            terms.reduce(0) { sum, term in
                let weight = log((total + 1) / (Double(counts[term] ?? 0) + 0.5)) + 0.1
                return sum + weight * weight
            }
        }

        func isSameWork(_ a: Terms, _ b: Terms) -> Bool {
            guard !a.all.isEmpty, !b.all.isEmpty else { return false }
            // "Reviewed #12", "Reviewed #15"
            if !a.numbers.isEmpty, !b.numbers.isEmpty, a.numbers.isDisjoint(with: b.numbers) { return false }
            let shared = a.all.intersection(b.all)
            if Double(2 * shared.count) >= 0.45 * Double(a.all.count + b.all.count) { return true }
            return weight(shared) >= 0.2 * (weight(a.all) * weight(b.all)).squareRoot()
        }
    }

    // MARK: - Words

    private static let word = OverviewText.pattern(#"[a-z][a-z0-9_.+-]*|#?\d[\d.]*|[가-힣]+"#)

    private static func isKorean(_ word: String) -> Bool {
        word.unicodeScalars.first.map { (0xAC00...0xD7A3).contains($0.value) } ?? false
    }

    /// Words for how the work goes. They say nothing about what it is.
    private static func isFiller(_ word: String) -> Bool {
        guard isKorean(word) else { return englishFillers.contains(word) }
        return koreanFillers.contains { filler in
            word == filler || (filler.count > 1 && word.hasPrefix(filler) && word.count - filler.count <= 2)
        }
    }

    private static let koreanFillers = [
        "작업", "중", "개선", "리뷰", "검토", "재검토", "마치", "마침", "마쳤", "끝냈", "끝났", "끝남", "했음", "하는",
        "만드는", "고치는", "넣는", "확인", "진행", "전체", "이어", "반영", "수정", "정리", "준비", "브랜치", "코드",
        "목표", "완료", "및", "과",
    ]
    private static let englishFillers: Set<String> = [
        "the", "a", "an", "to", "for", "and", "of", "in", "on", "is", "with", "work", "pr",
    ]
}
