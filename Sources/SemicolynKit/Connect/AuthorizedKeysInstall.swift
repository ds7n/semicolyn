// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// A shell command that installs `identity`'s public key on a server, to paste into
/// a session that already works (or another login) there:
///
///     mkdir -p ~/.ssh && chmod 700 ~/.ssh && printf '\n%s\n' '<key>' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys
///
/// The key line is single-quoted (`shellWord`), so a comment with quotes or shell
/// characters cannot break out of it. The leading newline keeps the key off the end
/// of a last line that has no trailing newline. Returns `nil` when the identity's
/// public key is not a clean single OpenSSH line (`publicKeyShareText`).
public func authorizedKeysInstallCommand(_ identity: Identity) -> String? {
    guard let line = publicKeyShareText(identity) else { return nil }
    return "mkdir -p ~/.ssh && chmod 700 ~/.ssh && printf '\\n%s\\n' \(shellWord(line)) "
        + ">> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
}
