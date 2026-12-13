// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import UIKit

/// A small pill centred over the terminal while pinching the font size, reading e.g.
/// `14 pt · 80×24`. Non-interactive; fades out shortly after the pinch ends.
final class FontSizeHUDView: UIView {
    private let label = UILabel()
    private var hideWork: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor.black.withAlphaComponent(0.75)
        layer.cornerRadius = 12
        layer.masksToBounds = true
        alpha = 0
        label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Show `text` centred over `terminal` (added to its superview on first use), keeping it
    /// visible until `hide(after:)`.
    func show(_ text: String, over terminal: UIView) {
        guard let host = terminal.superview else { return }
        if superview !== host { host.addSubview(self) }
        hideWork?.cancel()
        label.text = text
        label.sizeToFit()
        let size = CGSize(width: label.bounds.width + 28, height: label.bounds.height + 14)
        bounds = CGRect(origin: .zero, size: size)
        label.frame = bounds
        center = CGPoint(x: terminal.frame.midX, y: terminal.frame.midY)
        host.bringSubviewToFront(self)
        alpha = 1
    }

    /// Fade out after `delay` seconds (a new `show` cancels it).
    func hide(after delay: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25) { self?.alpha = 0 }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
