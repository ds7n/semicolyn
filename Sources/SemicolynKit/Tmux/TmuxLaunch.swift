// Sources/SemicolynKit/Tmux/TmuxLaunch.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A parsed `major.minor` tmux version (patch letters like `3.3a` are ignored).
public struct TmuxVersion: Equatable, Comparable, Sendable {
    public let major: Int
    public let minor: Int
    public init(major: Int, minor: Int) { self.major = major; self.minor = minor }
    public static func < (l: TmuxVersion, r: TmuxVersion) -> Bool {
        (l.major, l.minor) < (r.major, r.minor)
    }
}

/// Parses `tmux -V` output (e.g. "tmux 3.3a", "tmux next-3.5") to `major.minor`,
/// or nil when no `<int>.<int>` version token is present.
public func parseTmuxVersion(_ probeOutput: String) -> TmuxVersion? {
    // Find the first token matching <digits>.<digits>, ignoring any trailing letters.
    for token in probeOutput.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "-" }) {
        let digits = token.prefix { $0.isNumber || $0 == "." }
        let parts = digits.split(separator: ".")
        if parts.count >= 2, let maj = Int(parts[0]), let min = Int(parts[1]) {
            return TmuxVersion(major: maj, minor: min)
        }
    }
    return nil
}

/// The most `tmux -V` output the connect-time probe keeps (`BoundedByteCapture`). The
/// answer is one short line ("tmux 3.4", about 10 bytes) and the version is read from
/// the first one found, so 1 KiB leaves ample room while a server that keeps printing
/// cannot grow memory (or the probe's log line) without limit.
public let tmuxVersionProbeCaptureBytes = 1024

/// The oldest tmux Semicolyn launches: 3.2. Every gesture runs over the control
/// channel's `tmux -C attach -f no-output,ignore-size`, and `attach -f` with those flags
/// arrived in tmux 3.2: on 3.0 or 3.1 the attach fails with a usage error, so tmux there
/// would draw windows the app can never drive. Below it the user gets a plain terminal
/// (`DegradeReason.tooOld`).
public let minimumTmuxVersion = TmuxVersion(major: 3, minor: 2)

/// Whether `v` is at least `minimumTmuxVersion`.
public func tmuxMeetsMinimumVersion(_ v: TmuxVersion) -> Bool {
    v >= minimumTmuxVersion
}

/// Why Semicolyn fell back to a raw shell instead of launching tmux.
public enum DegradeReason: Equatable, Sendable {
    case optedOut                 // host's semicolyn.tmux.useTmux == false
    case tmuxNotFound             // probe empty / unparseable
    case tooOld(TmuxVersion)      // tmux below minimumTmuxVersion (3.2)
    case couldNotStart            // the tmux launch command couldn't be built (e.g. an
                                  // invalid resolved session name), so tmux never launched
}

/// The connect-time launch decision.
public enum TmuxLaunchDecision: Equatable, Sendable {
    case attach
    case degrade(DegradeReason)
}

/// Decide whether to launch tmux given the host's opt-in flag and the
/// captured `tmux -V` output (nil when the probe produced nothing).
public func tmuxLaunchDecision(useTmux: Bool, versionProbe: String?) -> TmuxLaunchDecision {
    guard useTmux else { return .degrade(.optedOut) }
    guard let probe = versionProbe, let v = parseTmuxVersion(probe) else { return .degrade(.tmuxNotFound) }
    return tmuxMeetsMinimumVersion(v) ? .attach : .degrade(.tooOld(v))
}

/// The same decision for a Mosh connection, which launches tmux without probing first
/// (the direct launch handles a missing tmux itself: `plainTmuxNoTmuxMarker`). So no
/// probe, or output with no version in it (tmux not on the bootstrap's `PATH`), leaves
/// the launch as it is (`.attach`); only a version that was read and is below
/// `minimumTmuxVersion` gives a plain terminal (`.tooOld`).
/// - Parameter versionProbe: the `tmux -V` output alone (not the rest of the bootstrap's
///   output, where another `<int>.<int>` could be mistaken for it), or nil when none was
///   captured.
public func moshTmuxLaunchDecision(useTmux: Bool, versionProbe: String?) -> TmuxLaunchDecision {
    guard useTmux else { return .degrade(.optedOut) }
    guard let probe = versionProbe, let v = parseTmuxVersion(probe) else { return .attach }
    return tmuxMeetsMinimumVersion(v) ? .attach : .degrade(.tooOld(v))
}
