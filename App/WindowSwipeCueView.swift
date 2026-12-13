// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import UIKit

/// A thin tinted bar on the left or right edge of the terminal, shown while a window swipe
/// is past the commit distance: it says "let go and the window changes", so a swipe that is
/// too short (no bar) reads differently from a broken gesture. Non-interactive; added to
/// the terminal's superview on first show.
final class WindowSwipeCueView: UIView {
    private let barWidth: CGFloat = 4

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        alpha = 0
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `delta` -1 = previous window (left edge), +1 = next (right edge), 0 = hide.
    func show(delta: Int, over terminal: UIView) {
        guard delta != 0, let host = terminal.superview else {
            UIView.animate(withDuration: 0.12) { self.alpha = 0 }
            return
        }
        if superview !== host { host.addSubview(self) }
        backgroundColor = terminal.tintColor
        let f = terminal.frame
        frame = CGRect(x: delta < 0 ? f.minX : f.maxX - barWidth, y: f.minY, width: barWidth, height: f.height)
        host.bringSubviewToFront(self)
        UIView.animate(withDuration: 0.12) { self.alpha = 0.85 }
    }
}
