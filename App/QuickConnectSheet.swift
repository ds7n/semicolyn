// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// Confirm-before-connect sheet shown when the user taps an `ssh://` link in
/// terminal output. A tap never connects silently, the user sees the parsed
/// `user@host:port` and must hit **Connect** (Phase-3c ssh:// link seam).
struct QuickConnectSheet: View {
    let target: SSHConnectTarget
    let onConnect: () -> Void
    let onCancel: () -> Void

    /// `user@host:port`, omitting the parts the link didn't specify.
    private var address: String {
        let user = target.user.map { "\($0)@" } ?? ""
        let port = target.port.map { ":\($0)" } ?? ""
        return "\(user)\(target.host)\(port)"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "terminal")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("Open SSH connection?")
                    .font(.headline)
                Text(address)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .multilineTextAlignment(.center)
                Spacer(minLength: 0)
            }
            .padding(.top, 28)
            .padding(.horizontal)
            .frame(maxWidth: .infinity)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { InputClickFeedback.play(); onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") { InputClickFeedback.play(); onConnect() }.bold()
                }
            }
        }
        .presentationDetents([.height(240)])
    }
}

/// Hosts → "Connect to user@host…": type `[user@]host[:port]` (or an `ssh://` link)
/// and connect. The host is saved to the list on connect (the same find-or-create
/// as a tapped ssh:// link), so an existing match is reused instead of duplicated.
/// With no user typed and no default user, the sheet asks for one (a host with no user
/// can never connect), and text it can't use gets a message under the field.
struct QuickConnectEntrySheet: View {
    let onConnect: (SSHConnectTarget) -> Void
    let onCancel: () -> Void
    @State private var address = ""
    @State private var user = ""
    @FocusState private var focused: Bool

    /// The Connection Defaults user, read once when the sheet opens.
    @State private var defaultUser: String?

    private var input: QuickConnectInput { quickConnectInput(address, defaultUser: defaultUser) }

    /// The target to connect to, once the address (and a user, when needed) is usable.
    private var target: SSHConnectTarget? {
        switch input {
        case .ready(let target): return target
        case .needsUser(let target):
            let filled = quickConnectTarget(target, user: user)
            return filled.user == nil ? nil : filled
        case .empty, .invalid: return nil
        }
    }

    private var needsUser: Bool {
        if case .needsUser = input { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("user@host", text: $address)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .focused($focused)
                        .onSubmit { connect() }
                    if needsUser {
                        TextField("User", text: $user)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit { connect() }
                    }
                } footer: {
                    footer
                }
            }
            .navigationTitle("Connect to user@host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { InputClickFeedback.play(); onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") { connect() }
                        .bold()
                        .disabled(target == nil)
                }
            }
            .onAppear {
                defaultUser = (try? AppStores.shared.hosts.defaults())?.user.value
                focused = true
            }
        }
        .presentationDetents([.medium])
    }

    private func connect() {
        guard let target else { return }
        InputClickFeedback.play()
        onConnect(target)
    }

    @ViewBuilder
    private var footer: some View {
        switch input {
        case .invalid(let message):
            Text(message).foregroundStyle(.red)
        case .needsUser:
            Text("No default user is set, so enter the user to sign in as. You can set one in Settings > Connection Defaults.")
        case .empty, .ready:
            Text("For example alice@example.com or example.com:2222. It's saved to your hosts so you can connect again.")
        }
    }
}
