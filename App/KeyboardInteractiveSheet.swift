// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// The sheet for a server's keyboard-interactive sign-in (one-time codes, PAM
/// prompts). It stays up across the server's rounds and shows a spinner between them.
/// Typed answers are secrets: they go straight to `vm.resolveKeyboardInteractive` and
/// are never logged or stored.
struct KeyboardInteractiveSheet: View {
    @ObservedObject var vm: ConnectionViewModel

    var body: some View {
        NavigationStack {
            Group {
                if let round = vm.keyboardInteractiveRound {
                    KeyboardInteractiveForm(round: round) { vm.resolveKeyboardInteractive($0) }
                        .id(vm.keyboardInteractiveRoundID)
                } else {
                    VStack(spacing: 16) {
                        ProgressView()
                        Text("Signing in…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(vm.keyboardInteractiveRound?.title ?? "Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { InputClickFeedback.play(); vm.endKeyboardInteractive() }
                }
            }
        }
    }
}

/// One round: the server's instructions and one field per prompt.
private struct KeyboardInteractiveForm: View {
    let round: KeyboardInteractiveRound
    /// Called with the answers, one per prompt.
    let onSubmit: ([String]) -> Void

    @State private var answers: [String]
    @FocusState private var focused: Int?

    init(round: KeyboardInteractiveRound, onSubmit: @escaping ([String]) -> Void) {
        self.round = round
        self.onSubmit = onSubmit
        _answers = State(initialValue: Array(repeating: "", count: round.fields.count))
    }

    var body: some View {
        Form {
            if let instructions = round.instructionText {
                Section { Text(instructions).font(.subheadline) }
            }
            Section {
                ForEach(round.fields.indices, id: \.self) { index in
                    answerRow(index)
                }
            }
            Section {
                Button("Sign in") { submit() }
                    .disabled(!round.canSubmit(answers: answers))
            }
        }
        // A moment after the sheet settles: focus requested during presentation is ignored.
        .task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            focused = 0
        }
    }

    @ViewBuilder private func answerRow(_ index: Int) -> some View {
        let prompt = round.fields[index]
        VStack(alignment: .leading, spacing: 4) {
            Text(prompt.label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Group {
                if prompt.echo {
                    TextField(prompt.label, text: $answers[index])
                } else {
                    SecureField(prompt.label, text: $answers[index])
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focused, equals: index)
            .submitLabel(index == round.fields.count - 1 ? .go : .next)
            .onSubmit {
                if index < round.fields.count - 1 {
                    focused = index + 1
                } else if round.canSubmit(answers: answers) {
                    submit()
                }
            }
        }
    }

    private func submit() {
        InputClickFeedback.play()
        let typed = answers
        answers = Array(repeating: "", count: round.fields.count)
        onSubmit(typed)
    }
}
