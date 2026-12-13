// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// A connect or sign-in failure in plain words: a title, what to do next, an "Open
/// Settings" button when iOS's Local Network permission is the likely cause, and the
/// raw error text behind a "Details" disclosure. All wording comes from
/// `ConnectFailure` (SemicolynKit); this view only lays it out.
struct ConnectFailureView: View {
    let failure: ConnectFailure
    /// Centered for the full-screen failure state, leading-aligned inside a form.
    var centered = true
    /// Runs "Connect with SSH this time" (offered when Mosh could not start on the host).
    var onConnectWithSSH: (() -> Void)?
    /// Turns on this host's older algorithms (Tier 2) and retries.
    var onAllowOlderAlgorithms: (() -> Void)?
    /// Opens the host's editor at its older-algorithms section (where Tier 3 is).
    var onOpenAlgorithmSettings: (() -> Void)?

    /// Opens this host's editor (a wrong address, port or user is the usual fix); closing
    /// it with a change tries again.
    var onEditHost: (() -> Void)?

    @Environment(\.theme) private var theme
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: 10) {
            Text(failure.title)
                .font(.headline)
                .foregroundStyle(Color(theme.text.primary))
            Text(failure.message)
                .font(.subheadline)
                .multilineTextAlignment(centered ? .center : .leading)
                .foregroundStyle(Color(theme.text.primary))
            if failure.nextAction == .openLocalNetworkSettings {
                Button {
                    InputClickFeedback.play()
                    openAppSettings()
                } label: {
                    Label("Open Settings", systemImage: "gearshape")
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(theme.accent.primary))
            }
            if failure.nextAction == .connectWithSSHThisTime, let onConnectWithSSH {
                Button {
                    InputClickFeedback.play()
                    onConnectWithSSH()
                } label: {
                    Text("Connect with SSH this time")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(theme.accent.primary))
            }
            if failure.nextAction == .allowOlderAlgorithms, let onAllowOlderAlgorithms {
                Button {
                    InputClickFeedback.play()
                    onAllowOlderAlgorithms()
                } label: {
                    Text("Allow older algorithms for this host")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(theme.accent.primary))
            }
            if failure.nextAction == .openAlgorithmSettings, let onOpenAlgorithmSettings {
                Button {
                    InputClickFeedback.play()
                    onOpenAlgorithmSettings()
                } label: {
                    Text("Open host settings")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(theme.accent.primary))
            }
            if let onEditHost, failure.nextAction != .openAlgorithmSettings {
                Button {
                    InputClickFeedback.play()
                    onEditHost()
                } label: {
                    Text("Edit Host")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
            if let raw = failure.rawDetail {
                DisclosureGroup("Details", isExpanded: $showDetails) {
                    Text(raw)
                        .font(.caption.monospaced())
                        .foregroundStyle(Color(theme.text.secondary))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.footnote)
                .foregroundStyle(Color(theme.text.secondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }

    /// Opens this app's page in the Settings app (where Local Network is switched on).
    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
