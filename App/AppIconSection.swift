// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// Settings → Appearance → App Icon: a grid of the visible icons (`visibleIcons`: only
/// the free ones on App Store builds). Supporter icons carry a badge while locked and
/// explain themselves in an alert when chosen; unlocked ones switch the home-screen icon.
struct AppIconSection: View {
    @ObservedObject private var pro = AppStores.shared.pro
    @ObservedObject private var switcher = AppIconSwitcher.shared

    /// A locked Supporter icon was tapped: say why nothing changed.
    @State private var lockedIconName: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        let icons = visibleIcons(channel: pro.channel)
        Section {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(icons) { icon in
                    tile(icon)
                }
            }
            .padding(.vertical, 8)
            .alert("Supporter icon", isPresented: Binding(get: { lockedIconName != nil },
                                                          set: { if !$0 { lockedIconName = nil } })) {
                Button("OK", role: .cancel) { InputClickFeedback.play() }
            } message: {
                Text("\(lockedIconName ?? "This icon") is a Supporter icon. Turn on Supporter preview at the bottom of this screen to use it.")
            }
        } header: {
            Text("App Icon")
        } footer: {
            if icons.contains(where: { $0.isSupporter }) && !pro.isPro {
                Text("Supporter icons unlock with Supporter preview.")
            }
        }
    }

    private func tile(_ icon: AppIconVariant) -> some View {
        let locked = icon.isSupporter && !pro.isPro
        let selected = icon.id == switcher.currentID
        return Button {
            if locked {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                lockedIconName = icon.displayName
                return
            }
            InputClickFeedback.play()
            Task { @MainActor in await switcher.select(icon) }
        } label: {
            VStack(spacing: 6) {
                Image(icon.previewAssetName)
                    .resizable()
                    .frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 13.5, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if locked {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.semibold))
                                .padding(4)
                                .background(.thinMaterial, in: Circle())
                                .offset(x: 6, y: -6)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .font(.body)
                                .offset(x: 6, y: 6)
                        }
                    }
                    .opacity(locked ? 0.6 : 1)
                Text(icon.displayName)
                    .font(.caption2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(icon.displayName + (locked ? ", Supporter" : "") + (selected ? ", selected" : ""))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
