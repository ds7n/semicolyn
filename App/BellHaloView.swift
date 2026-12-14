// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import UIKit
import SemicolynKit

/// Renders the visual bell: a thin line flush with the terminal's edges. Place as a
/// full-frame subview over the terminal/pane view; it is transparent when idle.
///
/// Terminal text runs to the edges, so the line stays in the outermost `lineWidth`
/// points (a glyph almost never reaches into its cell's outer edge) and has no glow
/// spreading inward: the bell never covers the text on the edge rows and columns
/// (device 2026-12-14: an inset 3 pt band with a 6 pt glow washed over the top line).
///
/// Drive pattern:
/// 1. Call `configure(color:)` once at setup (or when the theme changes).
/// 2. On each `bell()` delegate call: update your `BellStateMachine`, then call
///    `start(machine:)`, this arms/restarts the `CADisplayLink`.
/// 3. The display link self-terminates when `intensity` reaches 0.
///
/// The line is a `CALayer` border on a sublayer that fills the view. `alpha` is
/// applied on the outer view, scaled to `peakOpacity`, so the line fades each frame
/// without re-layout.
///
/// UIKit/CALayer assumptions:
/// - `CADisplayLink(target:selector:)` + `.add(to: .main, forMode: .common)`,
///   standard UIKit (iOS 3.1+).
/// - `CALayer` sublayer with `borderColor` and `borderWidth`, standard `CALayer`
///   properties available since iOS 2.0.
/// - This file cannot be compiled on Linux; macOS CI validates it.
final class BellHaloView: UIView {
    // MARK: - Configuration

    /// Width of the edge line (points), drawn inside the view's bounds.
    private static let lineWidth: CGFloat = 2
    /// The line's opacity at full intensity: below 1 so a burst of bells reads as a
    /// flash, not a strobe.
    private static let peakOpacity: CGFloat = 0.7

    private var machine: BellStateMachine = BellStateMachine()
    private var displayLink: CADisplayLink?

    /// Sublayer that carries the edge line, filling the view.
    private let glowLayer = CALayer()

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isUserInteractionEnabled = false   // pass-through; never intercepts touches
        backgroundColor = .clear
        alpha = 0

        glowLayer.borderWidth = Self.lineWidth
        glowLayer.borderColor = UIColor.clear.cgColor
        glowLayer.backgroundColor = UIColor.clear.cgColor

        layer.addSublayer(glowLayer)
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        glowLayer.frame = bounds
    }

    // MARK: - API

    /// Set the edge line's color from the active theme.
    ///
    /// - Parameter color: Resolved `UIColor` from `theme.bell.edge`.
    func configure(color: UIColor) {
        glowLayer.borderColor = color.cgColor
    }

    /// Register a new bell ring and arm (or re-arm) the display link.
    ///
    /// - Parameter machine: The updated `BellStateMachine` after calling `ring(at:)`.
    func start(machine: BellStateMachine) {
        self.machine = machine
        if displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        // Snap to peak immediately so the first frame is visible.
        alpha = Self.peakOpacity
    }

    // MARK: - Display link

    @objc private func tick() {
        let i = machine.intensity(at: Date())
        alpha = CGFloat(i) * Self.peakOpacity
        if i == 0 {
            displayLink?.invalidate()
            displayLink = nil
        }
    }
}
