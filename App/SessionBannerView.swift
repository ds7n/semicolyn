// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// The banners over a session, top to bottom in one column so none draws over another.
/// The stack, its arbitration and every word come from SemicolynKit (`BannerStack`); this
/// only lays them out. Swiping a banner up dismisses it when it can be dismissed.
struct SessionBannerStackView: View {
    @ObservedObject var vm: ConnectionViewModel

    var body: some View {
        let banners = vm.bannerStack.visible
        VStack(spacing: 6) {
            ForEach(banners) { banner in
                SessionBannerView(
                    banner: banner,
                    onAction: { vm.handleBannerAction($0) },
                    onDismiss: { vm.dismissBanner(id: banner.id) })
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut, value: banners)
        // Clear of the corner session-menu button and the failure screen's Close button.
        .padding(.top, 44)
    }
}

/// One banner: icon, message (with the live "last seen" counter when it has one), action
/// buttons and a labelled dismiss button, all at least 44pt tall. Colors come from the
/// theme and are chosen to read on their fill (`bannerColors`).
struct SessionBannerView: View {
    let banner: SessionBanner
    let onAction: (String) -> Void
    let onDismiss: () -> Void
    @Environment(\.theme) private var theme

    private var icon: String {
        switch banner.severity {
        case .neutral: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error:   return "xmark.octagon.fill"
        }
    }

    var body: some View {
        let colors = bannerColors(severity: banner.severity, theme: theme)
        let fg = Color(colors.foreground), bg = Color(colors.background)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                message
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if banner.isDismissible {
                    Button {
                        InputClickFeedback.play()
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                }
            }
            .padding(.leading, 12).padding(.top, 4)
            .padding(.trailing, banner.isDismissible ? 0 : 12)
            .padding(.bottom, banner.actions.isEmpty ? 4 : 0)
            if !banner.actions.isEmpty {
                HStack(spacing: 12) {
                    ForEach(banner.actions) { action in
                        actionButton(action, fg: fg, bg: bg)
                    }
                    Spacer()
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12).padding(.bottom, 4)
            }
        }
        .foregroundStyle(fg)
        .background(bg)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
        // Swipe up to dismiss (the locked "up = away" rule), where dismissing is allowed.
        .gesture(
            DragGesture(minimumDistance: 20).onEnded { g in
                guard banner.isDismissible, g.translation.height < -20,
                      abs(g.translation.height) > abs(g.translation.width) else { return }
                onDismiss()
            })
        .accessibilityElement(children: .contain)
    }

    /// The message line. A banner with a "last seen" counter re-reads the clock every
    /// second; one without needs no timeline.
    @ViewBuilder private var message: some View {
        if banner.lastSeenAt != nil {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(banner.displayText(now: ProcessInfo.processInfo.systemUptime))
                    .accessibilityLabel(banner.text)
            }
        } else {
            Text(banner.text)
        }
    }

    /// A primary action is a filled pill (foreground color fill, fill color label, the same
    /// pair swapped, so it keeps the contrast); the others are plain text.
    @ViewBuilder private func actionButton(_ action: BannerAction, fg: Color, bg: Color) -> some View {
        Button {
            InputClickFeedback.play()
            onAction(action.id)
        } label: {
            Text(action.label)
                .padding(.horizontal, 10)
                .frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(action.isPrimary ? bg : fg)
                .background(action.isPrimary ? fg : Color.clear, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
