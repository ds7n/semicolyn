// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

// MARK: - Prompt model

/// Identifies which host-key trust modal to present and carries the
/// data needed to render it. Used as `.sheet(item:)` source.
enum HostKeyPrompt: Identifiable, Equatable {
    case firstTrust(hostLabel: String, keyType: String, offered: String)
    /// A known host offering a key type it has not offered before (security audit H3).
    /// `knownTypes`: the key types already stored for the host.
    case newKeyType(hostLabel: String, keyType: String, offered: String, knownTypes: [String])
    case mismatch(hostLabel: String, keyType: String, stored: String, offered: String)
    /// The handshake negotiated outdated (Tier 3) algorithms the user has not accepted for
    /// this host yet. Asked before any password or key is sent.
    case outdatedAlgorithms(hostLabel: String, algorithms: [String])

    /// Stable identifier per case + content, safe for `.sheet(item:)`.
    var id: String {
        switch self {
        case .firstTrust(let h, let k, let o):
            return "firstTrust|\(h)|\(k)|\(o)"
        case .newKeyType(let h, let k, let o, let known):
            return "newKeyType|\(h)|\(k)|\(o)|\(known.joined(separator: ","))"
        case .mismatch(let h, let k, let s, let o):
            return "mismatch|\(h)|\(k)|\(s)|\(o)"
        case .outdatedAlgorithms(let h, let a):
            return "outdatedAlgorithms|\(h)|\(a.joined(separator: ","))"
        }
    }
}

// MARK: - Fingerprint

/// A host-key fingerprint shown in full as `SHA256:<base64>`: monospaced, wrapped onto
/// as many lines as it needs, and selectable. Never truncated, because the user is
/// asked to compare it character by character with the one on the server.
private struct FingerprintText: View {
    let fingerprint: String
    let color: Color

    var body: some View {
        Text(Fingerprint(fingerprint).sha256Display)
            .font(.system(.body, design: .monospaced))
            .foregroundStyle(color)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - First-trust modal

/// "Trust this host?", shown when no stored key exists for the offered
/// algorithm. Resolves via `onDecision`: `true` = trust & connect,
/// `false` = cancel (no entry written).
struct FirstTrustModal: View {
    let hostLabel: String
    let keyType: String
    let offered: String
    let onDecision: (Bool) -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            Text("Trust this host?")
                .font(.headline)
                .foregroundStyle(Color(theme.accent.primary))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Host info
                    Text(hostLabel)
                        .font(.title2)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(theme.text.primary))

                    Text(hostKeyTypeLabel(keyType))
                        .font(.subheadline)
                        .foregroundStyle(Color(theme.text.secondary))

                    // Fingerprint, in full: the user is asked to compare it.
                    FingerprintText(fingerprint: offered, color: Color(theme.text.primary))

                    // Body copy (menu review M-102)
                    Text(
                        "First connection to this server. If you set it up, check that this fingerprint matches the one on the server."
                    )
                    .font(.subheadline)
                    .foregroundStyle(Color(theme.text.secondary))
                }
                .padding()
            }

            Divider()

            // Buttons
            HStack(spacing: 12) {
                Button {
                    InputClickFeedback.play()
                    onDecision(true)
                } label: {
                    Text("Trust and Connect")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(theme.accent.primary))

                Button {
                    InputClickFeedback.play()
                    onDecision(false)
                } label: {
                    Text("Cancel")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .foregroundStyle(Color(theme.text.secondary))
            }
            .padding()
        }
    }
}

// MARK: - New key type modal

/// "⚠ New key type", shown when a host already trusted with one key type offers a key of
/// another type (security audit H3). Servers keep offering the same type, so this can mean
/// the connection is being intercepted. Resolves via `onDecision`: `true` = trust the new
/// key alongside the old ones and connect, `false` = cancel (no entry written).
struct NewKeyTypeModal: View {
    let hostLabel: String
    let keyType: String
    let offered: String
    let knownTypes: [String]
    let onDecision: (Bool) -> Void

    @Environment(\.theme) private var theme

    private var knownList: String {
        knownTypes.map(hostKeyTypeLabel).joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("⚠ New key type")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(theme.state.broken))

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(hostLabel)
                        .font(.title2)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(theme.text.primary))

                    Text(
                        "You've connected to this server before with a \(knownList) key. It now offers a "
                        + "\(hostKeyTypeLabel(keyType)) key. A server upgrade can do this, but so can someone "
                        + "intercepting the connection. Only continue if you expected this change."
                    )
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(Color(theme.text.primary))

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Now offering:")
                            .font(.caption)
                            .foregroundStyle(Color(theme.text.secondary))
                        FingerprintText(fingerprint: offered, color: Color(theme.text.primary))
                    }
                }
                .padding()
            }

            Divider()

            HStack(spacing: 12) {
                Button {
                    InputClickFeedback.play()
                    onDecision(false)
                } label: {
                    Text("Cancel")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .foregroundStyle(Color(theme.text.secondary))

                Button(role: .destructive) {
                    InputClickFeedback.play()
                    onDecision(true)
                } label: {
                    Text("Trust New Key")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding()
        }
    }
}

// MARK: - Mismatch modal

/// "⚠ Host key changed", shown when the offered key doesn't match the
/// stored entry. Resolves via `onDecision`: `true` = replace & connect
/// (only after a secondary destructive confirmation), `false` = cancel.
struct MismatchModal: View {
    let hostLabel: String
    let keyType: String
    let stored: String
    let offered: String
    let onDecision: (Bool) -> Void

    @Environment(\.theme) private var theme
    @State private var showReplaceConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Red header strip
            Text("⚠ Host key changed")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(theme.state.broken))

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Host info
                    Text(hostLabel)
                        .font(.title2)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(theme.text.primary))

                    Text(hostKeyTypeLabel(keyType))
                        .font(.subheadline)
                        .foregroundStyle(Color(theme.text.secondary))

                    // Body copy, verbatim from spec
                    Text(
                        "This may indicate a man-in-the-middle attack. Only continue if you know the host key legitimately changed (server reinstall, key rotation)."
                    )
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(Color(theme.text.primary))

                    // Stored fingerprint
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Last seen:")
                            .font(.caption)
                            .foregroundStyle(Color(theme.text.secondary))

                        FingerprintText(fingerprint: stored, color: Color(theme.text.secondary))
                    }

                    // Offered fingerprint
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Now offering:")
                            .font(.caption)
                            .foregroundStyle(Color(theme.text.secondary))

                        FingerprintText(fingerprint: offered, color: Color(theme.text.primary))
                    }
                }
                .padding()
            }

            Divider()

            // Buttons
            HStack(spacing: 12) {
                Button {
                    InputClickFeedback.play()
                    onDecision(false)
                } label: {
                    Text("Cancel")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .foregroundStyle(Color(theme.text.secondary))

                Button(role: .destructive) {
                    InputClickFeedback.play()
                    showReplaceConfirm = true
                } label: {
                    Text("Replace Key and Connect")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .confirmationDialog(
                    "Replace stored key?",
                    isPresented: $showReplaceConfirm,
                    titleVisibility: .visible
                ) {
                    Button("Replace Key and Connect", role: .destructive) {
                        InputClickFeedback.play()
                        onDecision(true)
                    }
                    Button("Cancel", role: .cancel) {
                        // Dismisses dialog only; no decision.
                    }
                } message: {
                    Text(
                        "The new key will replace the previous one for this host. If this change is unexpected, do not continue."
                    )
                }
            }
            .padding()
        }
    }
}

// MARK: - Outdated algorithms modal

/// "Outdated encryption", shown before signing in when the server negotiated Tier 3
/// algorithms (SHA-1 and the like) the user has not accepted for this host. Resolves via
/// `onDecision`: `true` = continue, `false` = cancel (the connection is dropped before any
/// credential is sent). All wording comes from `tier3Warning` (SemicolynKit).
struct OutdatedAlgorithmsModal: View {
    let hostLabel: String
    let algorithms: [String]
    let onDecision: (Bool) -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        let warning = tier3Warning(hostLabel: hostLabel, inUse: algorithms)
        let strip = bannerColors(severity: .warning, theme: theme)
        VStack(alignment: .leading, spacing: 0) {
            Text("\u{26A0} \(warning.title)")
                .font(.headline)
                .foregroundStyle(Color(strip.foreground))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(strip.background))

            ScrollView {
                Text(warning.message)
                    .font(.subheadline)
                    .foregroundStyle(Color(theme.text.primary))
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            HStack(spacing: 12) {
                Button {
                    InputClickFeedback.play()
                    onDecision(false)
                } label: {
                    Text(warning.cancelLabel).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(theme.accent.primary))

                Button {
                    InputClickFeedback.play()
                    onDecision(true)
                } label: {
                    Text(warning.continueLabel).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .foregroundStyle(Color(theme.text.secondary))
            }
            .padding()
        }
    }
}
