// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// Decides, per input line, whether the predictor may LEARN that line, the
/// write-time gate that keeps typed **passwords** out of the learned vocabulary.
///
/// ## Why this is needed
///
/// The predictor observes the *outgoing* keystroke stream, so a password typed at
/// an in-session prompt (`sudo`, nested `ssh`, a TUI password field) would be
/// learned like any other token. The token filter (`TokenFilter`) cannot catch a
/// short low-entropy human password (`hunter2`, 7 chars, no matching pattern,
/// below the entropy floor), so a second, orthogonal defense is required.
///
/// ## Why it is heuristic
///
/// Over raw SSH the terminal runs in raw mode and **echo happens on the remote**:
/// a password prompt disables `ECHO` in the *remote* PTY's termios, which is never
/// signaled back over the wire (SwiftTerm exposes no deterministic echo/SRM flag;
/// russh surfaces no termios-change event). L1 therefore infers echo from the
/// *rendered grid* via an injected `EchoOracle` (buffer-anchored, three-way
/// echoed/masked/hidden, line-majority aggregated, gated on alt-screen + output
/// liveness); when no oracle is injected it falls back to the byte-count inference
/// below. The observable signals are:
///
///  1. **Echo inference**, printable characters the user types are, in a normal
///     (echoing) shell, streamed back in the output within a few milliseconds. At
///     a non-echoing password prompt they are not (or a constant mask like `*` is
///     echoed instead). If a line's typed characters are **not positively observed
///     echoed back**, the line is treated as a password and not learned.
///  2. **Prompt text**, the output immediately before the line matches a known
///     password-prompt pattern (`password:`, `passphrase`, `[sudo] password for`,
///     `password for <word>:`).
///
/// The two are OR-combined: a line is suppressed if EITHER fires. Neither alone is
/// safe, and a missed password is an irreversible plaintext leak, so the gate is
/// **biased hard toward suppression**, `shouldLearnCommittedLine` returns `true`
/// only when echo was positively confirmed AND no password prompt preceded it.
/// The cost of a false positive is a harmless, silent learning miss (a legitimate
/// fast-typed command over high latency may not be learned); the cost of a false
/// negative is a leaked secret, so we fail toward the former.
///
/// ## Usage (orchestration)
///
/// The view model feeds both streams and consults the verdict at the `record`
/// boundary (the pure `InputTokenTracker` is unchanged):
/// ```
/// detector.noteOutput(bytes)                    // from the output/harvest tap
/// let committed = tracker.observe(inputBytes)   // existing
/// detector.noteInput(inputBytes)                // classify echo for this line
/// if detector.shouldLearnCommittedLine() {      // consult once per commit
///     for c in committed { engine.record(c.token, after: c.previous) }
/// }
/// ```
public struct PasswordEntryDetector: Sendable {
    /// Printable characters typed on the current (uncommitted) line.
    private var typedThisLine = 0
    /// Printable characters of the current line observed echoed back in output.
    private var echoedThisLine = 0
    /// Set when the output just before this line, or while it was typed, looked like
    /// a password prompt. Sticky until `resetLine`.
    private var promptSuppressedThisLine = false
    /// Within one `noteOutput` chunk: a password prompt ended at a colon and no
    /// newline has followed it yet.
    private var promptInChunk = false
    /// Rolling tail of recent output (lowercased), for prompt-pattern matching.
    /// Bounded so a large or hostile output stream can't grow this unboundedly.
    private var outputTail = ""
    /// Max characters of output tail retained for prompt matching.
    private let tailCap = 256
    /// Strips escape sequences from output before it is counted or tailed, so
    /// colour codes neither fake an echo nor hide a prompt. Carried across chunks.
    private var outputFilter = ANSIByteFilter()

    /// The three-way per-keystroke echo verdict (spec L1).
    public enum EchoClass: Equatable, Sendable { case echoed, masked, hidden }

    /// The injected read-only grid view. Nil ⇒ fall back to byte-count inference.
    private var oracle: EchoOracle?
    /// Classification of the most recently settled keystroke (test-observable).
    public private(set) var lastClass: EchoClass?
    /// Count of positively-`echoed` printables on the current line (oracle path).
    private var oracleEchoedThisLine = 0
    /// Count of printables classified via the oracle on the current line.
    private var oracleClassifiedThisLine = 0
    /// Set once the oracle path has classified at least one keystroke this line,
    /// so `shouldLearnCommittedLine` knows to trust the buffer tally over bytes.
    private var oracleActiveThisLine = false
    /// True once any output byte arrived while the current line was being typed.
    /// Gates the oracle verdict: a "clean echo" reading during a total stall is
    /// ambiguous, so an oracle line with no output is suppressed.
    private var outputSeenThisLine = false
    /// The commit-time echo verdict for the current line (`rowConfirmsEcho` on
    /// the rendered text before the cursor at Enter), or nil when none was read.
    /// When present it outranks the per-keystroke oracle tally and byte count.
    private var commitRowVerdict: Bool?

    /// Substrings (lowercased) that, appearing at the tail end of output, mark the
    /// following typed line as a password entry. Matched as a suffix (ignoring
    /// trailing whitespace) so mid-stream occurrences of the word don't misfire.
    private static let promptPatterns = [
        "password:",
        "password for",       // "[sudo] password for alice:" (the ':' may lag)
        "passphrase:",
        "passphrase for",
        "enter passphrase",
        "'s password:",       // "alice@host's password:"
        "verification code:", // 2FA / OTP, also secret-shaped
    ]

    public init() {}

    /// Fold a chunk of REMOTE output. Updates the prompt-tail and consumes echoes
    /// of characters typed on the current line (echo inference).
    public mutating func noteOutput(_ rawBytes: [UInt8]) {
        if !rawBytes.isEmpty { outputSeenThisLine = true }
        let bytes = outputFilter.filter(rawBytes)
        for b in bytes {
            // Count a printable output byte as an echo of a pending typed char,
            // up to the number typed. Masked prompts echo a constant char, which
            // still increments here, but a TRUE non-echoing prompt emits none of
            // the line's characters as fresh output, so the ratio test below
            // separates the two: an echoing line matches ~1:1, a masked/silent
            // line does not reach the confirmation threshold relative to length.
            if (0x21...0x7e).contains(b) || b == 0x20 {
                if echoedThisLine < typedThisLine { echoedThisLine += 1 }
            }
            appendTail(b)
            // A prompt that lands while the line is being typed (`read -p "Password: "`
            // starts after the command's Enter, and its echoed answer then pushes the
            // prompt off the tail's end) suppresses the line too. Inside a chunk the
            // answer may follow the prompt, so a colon ending one is remembered unless
            // a newline later in the chunk shows that output line ended.
            if b == UInt8(ascii: ":") {
                promptInChunk = promptInChunk || tailLooksLikePasswordPrompt()
            } else if b == 0x0d || b == 0x0a {
                promptInChunk = false
            }
        }
        if promptInChunk || tailLooksLikePasswordPrompt() { promptSuppressedThisLine = true }
        promptInChunk = false
    }

    /// Fold the OUTGOING keystroke chunk for the current line. Counts printable
    /// characters typed; control bytes (Enter, Ctrl-*, ESC) are handled by
    /// `commitLine`/`resetLine`, which the caller drives off the same stream.
    /// Input that changes the typed line (printable, space, non-ASCII text bytes,
    /// backspace) clears a commit-row verdict, since the reading is then stale.
    /// An Enter- or control-only chunk keeps it, so the Enter that commits the
    /// line cannot erase a correct `false` verdict.
    public mutating func noteInput(_ bytes: [UInt8]) {
        if bytes.contains(where: Self.changesTypedLine) { commitRowVerdict = nil }
        for b in bytes {
            switch b {
            case 0x21...0x7e:            // printable → a character that SHOULD echo
                typedThisLine += 1
            case 0x7f, 0x08:            // backspace → un-type one (best effort)
                if typedThisLine > 0 { typedThisLine -= 1 }
                if echoedThisLine > typedThisLine { echoedThisLine = typedThisLine }
            case 0x0d, 0x0a:            // Enter → the line commits elsewhere
                break
            default:
                break
            }
        }
    }

    /// True for an input byte that edits the typed line: printable ASCII and
    /// space, any UTF-8 text byte (>= 0x80), or a backspace (DEL / BS).
    private static func changesTypedLine(_ b: UInt8) -> Bool {
        (0x20...0x7e).contains(b) || b >= 0x80 || b == 0x7f || b == 0x08
    }

    /// Inject (or clear with nil) the buffer oracle. Clearing reverts to the
    /// byte-count echo inference for subsequent keystrokes.
    public mutating func setOracle(_ oracle: EchoOracle?) {
        self.oracle = oracle
    }

    /// The current cursor cell from the injected oracle, or nil if no oracle is
    /// set / the cursor is unreadable. The caller snapshots this BEFORE delivering
    /// a keystroke to use as that keystroke's echo anchor at settle time.
    public func currentCursor() -> EchoCursor? {
        oracle?.cursor()
    }

    /// Call AFTER the settle window with the batch's printable `scalars` (in order)
    /// and `from` = the cursor cell snapshotted BEFORE those keystrokes were
    /// delivered (this call's own anchor, NOT shared struct state, so concurrent
    /// per-keystroke settles don't clobber each other). Reads the now-rendered
    /// cumulative grid once and classifies EACH keystroke against its expected echo
    /// cell (`from.col + i`), folding all into the line tally. Fail-safe: no oracle
    /// / nil `from` / cursor did not advance / any unreadable cell ⇒ `.hidden`
    /// (suppress). Empty `scalars` is a no-op.
    public mutating func settleLine(scalars: [Unicode.Scalar], from start: EchoCursor?) {
        guard let oracle, let start, !scalars.isEmpty else { return }
        // Non-echoing prompt: if the cursor never advanced past the anchor, the
        // keystrokes were swallowed, classify every one hidden.
        let post = oracle.cursor()
        let advanced = (post?.col ?? start.col) > start.col
            || (post?.row ?? start.row) > start.row
        for (i, scalar) in scalars.enumerated() {
            let cls: EchoClass
            if post == nil || !advanced {
                cls = .hidden
            } else {
                // Keystroke i's echo cell is `start.col + i` on the anchor row.
                // (Line-wrap within one call is a rare Phase-1 edge; a wrapped cell
                // reads blank → hidden, biasing to suppress.)
                cls = Self.classifyCell(oracle: oracle, row: start.row, col: start.col + i, scalar: scalar)
            }
            lastClass = cls
            oracleActiveThisLine = true
            oracleClassifiedThisLine += 1
            if cls == .echoed { oracleEchoedThisLine += 1 }
        }
    }

    /// Pure per-cell classifier: echoed (expected scalar rendered at the cell),
    /// masked (a different non-nil glyph rendered, a mask like `*`), hidden (blank
    /// cell or unreadable). No cursor-advance check here, the caller (`settleLine`)
    /// gates the whole batch on cursor advance; per-cell we only compare glyphs.
    private static func classifyCell(
        oracle: EchoOracle, row: Int, col: Int, scalar: Unicode.Scalar
    ) -> EchoClass {
        guard let cell = oracle.cell(row: row, col: col), let shown = cell.scalar else {
            return .hidden
        }
        return shown == scalar ? .echoed : .masked
    }

    /// Record the commit-time echo check for the line about to commit: the App
    /// reads `renderedBeforeCursor` (see `renderedTextBeforeCursor`) at Enter,
    /// before sending it, and after the line's last `noteInput` (which clears the
    /// verdict). A nil reading (grid unreadable) clears an earlier `true` verdict
    /// (it is no longer backed by a fresh reading) but keeps an earlier `false`.
    public mutating func noteCommitRow(typedLine: String, renderedBeforeCursor: String?) {
        noteCommitRow(verdict: renderedBeforeCursor.map {
            rowConfirmsEcho(typedLine: typedLine, renderedBeforeCursor: $0)
        })
    }

    /// Record a commit-row verdict computed by the caller (a line split by Tab
    /// completions: see `SegmentedRowVerdict`). nil behaves like an unreadable row.
    public mutating func noteCommitRow(verdict: Bool?) {
        guard let verdict else {
            if commitRowVerdict == true { commitRowVerdict = nil }
            return
        }
        commitRowVerdict = verdict
    }

    /// The verdict for the line that just committed (Enter). `true` only when the
    /// line's typed characters were positively confirmed echoed AND no password
    /// prompt preceded it. Fail-safe: an empty line, an unconfirmed line, or a
    /// prompt-preceded line all return `false` (do not learn).
    ///
    /// Precedence (security contract): a password prompt suppresses; then a
    /// commit-row verdict decides; then the alternate buffer suppresses; else the
    /// per-keystroke oracle tally or the byte count. A commit-row `true` can never
    /// override a prompt. It does outrank the alt-screen check, because plain tmux
    /// and Mosh keep the outer terminal on the alternate buffer all session, and
    /// the row check only confirms text visibly echoed at the cursor (masked or
    /// hidden fields still fail the match). Without a verdict the alt-screen check
    /// covers every path, including the byte count (which would count a `*` mask).
    ///
    /// Call once, at the moment a line commits, BEFORE `resetLine`.
    public func shouldLearnCommittedLine() -> Bool {
        committedLineVerdict().learn
    }

    /// Which rule decided a ``CommitVerdict``, in precedence order.
    public enum VerdictReason: String, Equatable, Sendable {
        /// A password prompt preceded the line.
        case prompt
        /// The commit-time row check (``noteCommitRow(typedLine:renderedBeforeCursor:)``).
        case row
        /// No row verdict and the terminal is on the alternate buffer.
        case alt
        /// The per-keystroke oracle tally.
        case oracle
        /// The byte-count fallback.
        case bytes
    }

    /// The learn decision for the committed line and the rule that made it.
    public struct CommitVerdict: Equatable, Sendable {
        public let learn: Bool
        public let reason: VerdictReason

        public init(learn: Bool, reason: VerdictReason) {
            self.learn = learn
            self.reason = reason
        }
    }

    /// ``shouldLearnCommittedLine()`` with the deciding rule, for the decision log.
    /// Same precedence and fail-safe contract.
    /// The prompt check also runs on the tail as it stands now: a prompt that arrived
    /// after the previous `resetLine` and was followed by no visible echo (the tail
    /// still ends with it) suppresses this line too.
    public func committedLineVerdict() -> CommitVerdict {
        if promptSuppressedThisLine || tailLooksLikePasswordPrompt() {
            return CommitVerdict(learn: false, reason: .prompt)
        }
        if let commitRowVerdict { return CommitVerdict(learn: commitRowVerdict, reason: .row) }
        if oracle?.isAlternateBuffer == true {                       // alt-screen ⇒ suppress
            return CommitVerdict(learn: false, reason: .alt)
        }
        // Oracle path: when the buffer check classified this line, trust the
        // majority-echoed statistic (the far stronger signal per spec L1).
        if oracleActiveThisLine {
            // Stall ⇒ ambiguous ⇒ suppress. Strong majority required (> 50%); a tie
            // or worse suppresses (exclusion wins ties).
            let learn = outputSeenThisLine && oracleClassifiedThisLine > 0
                && oracleEchoedThisLine * 2 > oracleClassifiedThisLine
            return CommitVerdict(learn: learn, reason: .oracle)
        }
        // Byte-count fallback (no oracle set): positive-echo-required, the line's
        // characters must have come back in output. A short slack (1 char) tolerates
        // a trailing byte still in flight at commit without opening the door to a
        // fully-silent password.
        let learn = typedThisLine > 0 && echoedThisLine + 1 >= typedThisLine
        return CommitVerdict(learn: learn, reason: .bytes)
    }

    /// Why keystroke logging must redact the line being typed now (the
    /// `reason=password-line` marker), or nil when nothing suggests a secret.
    public enum RedactionReason: String, Equatable, Sendable {
        /// A password, passphrase, PIN or code prompt preceded the line or arrived
        /// while it was typed (the same prompt rule the learn gate uses).
        case prompt
        /// The keystrokes already checked against the screen were mostly not echoed
        /// (hidden, or replaced by a mask such as `*`).
        case hiddenEcho
    }

    /// Whether the line being typed looks like a secret entry, for keystroke-content
    /// logging only. Separate from the learn gate on purpose: learning fails closed
    /// (an unconfirmed line is not learned, which includes every line on the alternate
    /// screen, so every line under tmux or Mosh), and "not confirmed" says nothing about
    /// whether a line is a password. Redaction needs positive evidence instead:
    /// - `.prompt`: the prompt rule (`committedLineVerdict` `.prompt`), and
    /// - `.hiddenEcho`: with the screen oracle, at least one keystroke of this line was
    ///   checked and no strict majority of them showed up as typed; without an oracle,
    ///   at least two typed characters have not come back in output (one may still be
    ///   in flight).
    /// A line with no evidence yet (its first keystroke, nothing checked so far) is not
    /// redacted. Reading this before a keystroke's own `noteInput` is fine: neither
    /// signal depends on the keystroke being logged (it can't have echoed yet), and an
    /// Enter is judged with the line it ends.
    public func currentLineRedaction() -> RedactionReason? {
        if promptSuppressedThisLine || tailLooksLikePasswordPrompt() { return .prompt }
        if oracle != nil {
            guard oracleClassifiedThisLine > 0 else { return nil }
            return oracleEchoedThisLine * 2 > oracleClassifiedThisLine ? nil : .hiddenEcho
        }
        return echoedThisLine + 1 < typedThisLine ? .hiddenEcho : nil
    }

    /// Reset per-line state after a commit (Enter) or a context break (ESC /
    /// control that clears the line). Re-evaluates whether the CURRENT output tail
    /// looks like a password prompt, so the next line inherits that suppression.
    public mutating func resetLine() {
        oracleEchoedThisLine = 0
        oracleClassifiedThisLine = 0
        oracleActiveThisLine = false
        outputSeenThisLine = false
        lastClass = nil
        commitRowVerdict = nil
        typedThisLine = 0
        echoedThisLine = 0
        promptSuppressedThisLine = tailLooksLikePasswordPrompt()
    }

    /// Full reset (host/session switch): clears the tail too.
    public mutating func reset() {
        oracleEchoedThisLine = 0
        oracleClassifiedThisLine = 0
        oracleActiveThisLine = false
        outputSeenThisLine = false
        lastClass = nil
        commitRowVerdict = nil
        typedThisLine = 0
        echoedThisLine = 0
        promptSuppressedThisLine = false
        outputTail = ""
        outputFilter = ANSIByteFilter()
    }

    // MARK: - Internals

    private mutating func appendTail(_ b: UInt8) {
        // Keep newlines out of the tail so a prompt on the current line stays a
        // clean suffix; collapse them to a boundary marker instead.
        let scalar: Character
        if b == 0x0d || b == 0x0a {
            scalar = "\n"
        } else if (0x20...0x7e).contains(b) {
            scalar = Character(UnicodeScalar(b))
        } else {
            return  // drop non-printable, non-newline control bytes
        }
        outputTail.append(Character(scalar.lowercased()))
        if outputTail.count > tailCap {
            outputTail.removeFirst(outputTail.count - tailCap)
        }
    }

    /// True if the output tail ends with a password-prompt pattern (ignoring
    /// trailing spaces and any content after the last newline).
    private func tailLooksLikePasswordPrompt() -> Bool {
        // Only the last output line matters for "what am I being prompted for".
        let lastLine = outputTail.split(separator: "\n", omittingEmptySubsequences: false)
            .last.map(String.init) ?? outputTail
        let trimmed = lastLine.trimmingTrailingSpaces()
        return Self.promptPatterns.contains { trimmed.hasSuffix($0) }
            || Self.endsWithAccountPrompt(trimmed)
            || Self.isSecretQuestion(trimmed)
    }

    /// True if `line` ends with a colon and names a passphrase or PIN anywhere
    /// before it: `enter passphrase for key '/path': `, `enter passphrase (empty
    /// for no passphrase):`, `bad passphrase, try again for /path:`, `enter pin
    /// for 'piv card':`. These carry text between the keyword and the colon, so a
    /// suffix pattern misses them. `password` is left to the narrower rules above,
    /// since it shows up in ordinary output lines that end in a colon.
    private static func isSecretQuestion(_ line: String) -> Bool {
        guard line.hasSuffix(":") else { return false }
        if line.contains("passphrase") { return true }
        let words = line.split { !$0.isLetter }
        return words.contains("pin")
    }

    /// True if `line` ends with `password for <word>:`, one non-space word then the
    /// colon (`[sudo] password for alice:`, `password for alice@example.com:`). A
    /// sentence that only contains the phrase (`the password for alice is in the
    /// vault`) has more words after it and does not match.
    private static func endsWithAccountPrompt(_ line: String) -> Bool {
        guard line.hasSuffix(":") else { return false }
        let body = line.dropLast()
        guard let space = body.lastIndex(of: " ") else { return false }
        let word = body[body.index(after: space)...]
        return !word.isEmpty && body[...space].hasSuffix("password for ")
    }
}

private extension String {
    /// Drop trailing ASCII spaces (a prompt's cursor often sits after `Password: `).
    func trimmingTrailingSpaces() -> String {
        var s = self
        while s.last == " " { s.removeLast() }
        return s
    }
}
