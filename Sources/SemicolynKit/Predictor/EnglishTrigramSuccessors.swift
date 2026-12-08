// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The shipped English trigram table as the ranker's ``TrigramSuccessorSource``.
///
/// ``EnglishTrigramTable`` stores successors folded ("i", "monday"); chips must show
/// the dictionary's display form ("I", "Monday"), as the English bigram successors
/// already do. Each successor is resolved through
/// ``WordDictionary/bestStoredForm(ofFolded:)``; a successor the dictionary does not
/// know keeps its folded text. Scores and order are the table's.
public struct EnglishTrigramSuccessors: TrigramSuccessorSource {
    private let table: EnglishTrigramTable
    private let english: WordDictionary?

    /// Successors from `table`, displayed in `english`'s stored forms when given.
    public init(table: EnglishTrigramTable, english: WordDictionary?) {
        self.table = table
        self.english = english
    }

    public func successors(of first: String, _ second: String, limit: Int) -> [ScoredWord] {
        table.successors(of: first, second, limit: limit).map { next in
            guard let stored = english?.bestStoredForm(ofFolded: next.text) else { return next }
            return ScoredWord(text: stored.text, score: next.score)
        }
    }
}
