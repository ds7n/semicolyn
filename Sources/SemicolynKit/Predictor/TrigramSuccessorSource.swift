// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// A shipped table of likely next words after a pair of words (an English trigram
/// table). The ranker consults it beside the English bigram successors, so a
/// two-word context can outrank a one-word one.
///
/// Keys are folded like ``WordDictionary/successors(of:limit:)``: the ranker passes
/// both words lowercased, and an implementation looks them up case-folded.
public protocol TrigramSuccessorSource: Sendable {
    /// Likely words after `first` then `second`, best first, at most `limit`
    /// (`1...255` scores, as ``ScoredWord``). `[]` for an unknown pair or `limit <= 0`.
    func successors(of first: String, _ second: String, limit: Int) -> [ScoredWord]
}
