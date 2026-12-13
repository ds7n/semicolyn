// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

private struct KeybarTypographyKey: EnvironmentKey {
    static var defaultValue: KeybarTypography { KeybarTypography(largerKeys: false) }
}

private struct KeybarMetricsKey: EnvironmentKey {
    static var defaultValue: KeybarMetrics { KeybarMetrics(largerKeys: false) }
}

extension EnvironmentValues {
    /// The one font definition shared by the keybar's keys and the suggestion strip.
    var keybarTypography: KeybarTypography {
        get { self[KeybarTypographyKey.self] }
        set { self[KeybarTypographyKey.self] = newValue }
    }

    /// The keybar's key height and touch-area geometry.
    var keybarMetrics: KeybarMetrics {
        get { self[KeybarMetricsKey.self] }
        set { self[KeybarMetricsKey.self] = newValue }
    }
}

/// Injects the keybar's typography and metrics for the "Larger keys" option and the
/// system text size (capped by Kit `KeybarTypography`). Apply it at every root that hosts
/// keybar or strip views, including the off-screen measuring hosts, so what is measured
/// is what renders.
private struct KeybarStyleModifier: ViewModifier {
    let largerKeys: Bool
    /// The system text size as a ratio of the default, read from the environment.
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .environment(\.keybarTypography,
                         KeybarTypography(largerKeys: largerKeys, contentScale: Double(textScale)))
            .environment(\.keybarMetrics, KeybarMetrics(largerKeys: largerKeys))
    }
}

extension View {
    /// See `KeybarStyleModifier`.
    func keybarStyle(largerKeys: Bool) -> some View {
        modifier(KeybarStyleModifier(largerKeys: largerKeys))
    }
}
