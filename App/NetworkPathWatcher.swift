// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Network
import SemicolynKit

/// Reports the device's network path: whether it can reach a network, for the
/// connection-status banner (`LinkStatusTracker`), and which interface traffic leaves
/// on, for the tmux control channel (`tmuxControlShouldRestart`). A thin wrapper: the
/// decisions live in SemicolynKit. The first report arrives right after `start`, with
/// the current state.
final class NetworkPathWatcher {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "semicolyn.network-path")

    /// Begins watching. `onChange` runs on the main actor with each path update.
    func start(onChange: @escaping @MainActor (NetworkPathSnapshot) -> Void) {
        monitor.pathUpdateHandler = { path in
            let snapshot = NetworkPathSnapshot(satisfied: path.status == .satisfied,
                                               primaryInterface: path.availableInterfaces.first?.name)
            Task { @MainActor in onChange(snapshot) }
        }
        monitor.start(queue: queue)
    }

    deinit { monitor.cancel() }

    /// Stops watching. A watcher cannot be restarted; make a new one.
    func stop() {
        monitor.pathUpdateHandler = nil
        monitor.cancel()
    }
}
