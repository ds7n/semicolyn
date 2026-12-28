// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// Removes the two-space continuation indent that Claude Code (and similar CLIs) draw
/// in front of each wrapped or follow-on line, so a copied multi-line reply pastes
/// cleanly into a shell.
///
/// The rule is deliberately narrow: wherever a newline is followed by exactly two
/// spaces and then a character that is not a space, those two spaces are dropped.
/// Lines indented by one space, or by three or more, are left exactly as they are,
/// as is the first line (nothing precedes it) and a trailing "\n  " with nothing after.
public func trimContinuationIndent(_ text: String) -> String {
    let scalars = Array(text.unicodeScalars)
    var out = String.UnicodeScalarView()
    out.reserveCapacity(scalars.count)
    var i = 0
    while i < scalars.count {
        let c = scalars[i]
        out.append(c)
        i += 1
        guard c == "\n",
              i + 2 < scalars.count,
              scalars[i] == " ", scalars[i + 1] == " ",
              scalars[i + 2] != " " else { continue }
        i += 2
    }
    return String(out)
}
