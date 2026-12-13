// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One question of a keyboard-interactive round.
public struct KeyboardInteractiveField: Equatable, Sendable {
    /// The server's text, for example "Password:" or "Verification code:".
    public var prompt: String
    /// Whether the answer may be shown as typed (false for passwords and codes).
    public var echo: Bool

    public init(prompt: String, echo: Bool) {
        self.prompt = prompt; self.echo = echo
    }

    /// The prompt as a field label: trimmed, without the trailing colon servers add.
    public var label: String {
        var text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix(":") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "Response" : text
    }
}

/// One server round of keyboard-interactive sign-in, as the form shows it. The
/// answers typed into it are secrets: they live only in the form and go straight
/// back to the server (never logged, saved or shown to the predictor).
public struct KeyboardInteractiveRound: Equatable, Sendable {
    public var name: String
    public var instructions: String
    public var fields: [KeyboardInteractiveField]

    public init(name: String, instructions: String, fields: [KeyboardInteractiveField]) {
        self.name = name; self.instructions = instructions; self.fields = fields
    }

    /// The form title: the server's name for the round, or "Sign in" when it sent none.
    public var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Sign in" : trimmed
    }

    /// The server's instructions, trimmed; nil when there are none.
    public var instructionText: String? {
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether the form can be submitted: one answer per field. An empty answer is
    /// allowed (RFC 4256 permits it, and some prompts accept a blank).
    public func canSubmit(answers: [String]) -> Bool {
        answers.count == fields.count
    }
}
