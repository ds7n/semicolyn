// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// One button on a resume card.
struct ResumeCardButton: Identifiable {
    let id = UUID()
    let label: String
    var isPrimary = false
    let action: () -> Void

    init(label: String, isPrimary: Bool = false, action: @escaping () -> Void) {
        self.label = label; self.isPrimary = isPrimary; self.action = action
    }
}

/// The screen shown on launch when a saved session needs a decision: a cold Mosh resume
/// that failed ("Couldn't resume <host>", with the reason), or a saved SSH session waiting
/// for "Reconnect to <host>?". Centered over the screen's own background rather than a
/// strip over a blank page, so it reads as the screen and not as something broken. All of
/// its words come from SemicolynKit (`resumeFailureCard`, `resumePromptCard`).
struct ResumeCardView: View {
    let icon: String
    let title: String
    let message: String
    let buttons: [ResumeCardButton]
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            Color(theme.surface.bg).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: icon)
                    .font(.largeTitle)
                    .foregroundStyle(Color(theme.accent.primary))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color(theme.text.primary))
                Text(message)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color(theme.text.secondary))
                VStack(spacing: 10) {
                    ForEach(buttons) { button in
                        if button.isPrimary {
                            Button(button.label) { InputClickFeedback.play(); button.action() }
                                .buttonStyle(.borderedProminent)
                                .tint(Color(theme.accent.primary))
                                .frame(minHeight: 44)
                        } else {
                            Button(button.label) { InputClickFeedback.play(); button.action() }
                                .buttonStyle(.bordered)
                                .tint(Color(theme.accent.primary))
                                .frame(minHeight: 44)
                        }
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: 420)
        }
        .accessibilityElement(children: .contain)
    }
}
