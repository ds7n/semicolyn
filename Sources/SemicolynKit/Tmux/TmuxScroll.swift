// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// Whether a scroll gesture drives tmux copy mode over the control connection
/// (`tmuxScrollCommands`) instead of sending wheel or arrow bytes.
///
/// Only with tmux on screen, the terminal NOT reporting the mouse (tmux's `mouse` option
/// is off, so tmux ignores wheel bytes) and the wheel scroll setting. tmux `mouse on`
/// keeps the wheel bytes it already handles, and the arrow-key fallback setting keeps
/// arrows. The user's tmux options are never changed.
public func usesTmuxScrollBinding(tmuxOnScreen: Bool, mouseReporting: Bool, keys: AltScrollKeys) -> Bool {
    tmuxOnScreen && !mouseReporting && keys == .wheel
}
