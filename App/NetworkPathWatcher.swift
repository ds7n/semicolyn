// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Network

/// Reports whether the device has a usable network path, for the connection-status
/// banner (`LinkStatusTracker`). A thin wrapper: the decisions live in SemicolynKit.
/// The first report arrives right after `start`, with the current state.
final class NetworkPathWatcher {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "semicolyn.network-path")

    /// Begins watching. `onChange` runs on the main actor with `true` while the device can
    /// reach a network and `false` while it cannot.
    func start(onChange: @escaping @MainActor (Bool) -> Void) {
        monitor.pathUpdateHandler = { path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in onChange(satisfied) }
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
