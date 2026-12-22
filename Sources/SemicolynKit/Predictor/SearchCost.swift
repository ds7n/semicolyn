// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// Deterministic operation counts of one ranking pass, the per-keystroke search budget
/// (wall-clock on shared runners cannot judge it). Counting never changes a ranking.
///
/// - `variantsProbed`: every lookup of a candidate string in a store: a whole-word lookup
///   (dictionary entry, tool name, learned literal), a prefix lookup (a dictionary prefix
///   probe, a completion run's binary search, a learned prefix query, a command-scope prefix
///   probe), a keyed list lookup (successors of a word, trigram successors of a pair) and each
///   word of a command segment resolved into a ``CommandScope`` (the head tool, each later word).
/// - `entriesScanned`: every entry visited in a run or list: completion runs, successor and
///   trigram lists, learned candidate lists, screen words, and the tools, pipe targets,
///   children or flags a command scope reads.
package struct SearchCost: Equatable, Sendable {
    package var variantsProbed: Int
    package var entriesScanned: Int

    package init(variantsProbed: Int = 0, entriesScanned: Int = 0) {
        self.variantsProbed = variantsProbed
        self.entriesScanned = entriesScanned
    }
}
