// SPDX-FileCopyrightText: 2027 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit
import SemicolynSSHCoreFFI

/// The hidden tmux client that receives inline pictures while the screen runs over Mosh,
/// which drops picture data. It rides the control channel's SSH connection, one cell in
/// size, and never constrains the window or types into it (`ignore-size,read-only`).
/// Only pictures `InlineImageFilter` accepts come out; the rest of its output is dropped.
///
/// Lives and dies with the control channel. Losing it only leaves picture boxes empty, so
/// it is not retried on its own: the next control channel starts a new one.
@MainActor
final class InlineImageClient {
    private var session: ShellSession?
    private var filter = InlineImageFilter()
    /// Advanced by every `start` and `stop`, so a late open or late output is ignored.
    private var generation: UInt64 = 0
    private var attached = false
    /// A picture arrived since the client attached.
    private(set) var receivedPicture = false

    /// One accepted picture, as a command for the terminal.
    var onPicture: (([UInt8]) -> Void)?
    /// The client is attached, so pictures sent from now on arrive.
    var onAttached: (() -> Void)?

    /// `baseSession` passed `isValidTmuxSessionName`, so it is safe unquoted.
    func start(conn: Connection, baseSession: String) {
        stop()
        let instance = generation
        let sink = InlineImageSink()
        sink.onBytes = { [weak self] bytes in self?.handle(bytes, instance: instance) }
        sink.onExit = { [weak self] exit in self?.handleClosed(exit, instance: instance) }
        Task { [weak self] in
            do {
                let opened = try await conn.openExec(
                    command: "tmux attach -f ignore-size,read-only -t =\(baseSession)",
                    term: "xterm-256color", cols: 1, rows: 1, output: sink)
                guard let self, self.generation == instance else {
                    try? await opened.close()
                    return
                }
                self.session = opened
                DebugLog.shared.log(.tmux, "img:open")
            } catch {
                DebugLog.shared.log(.tmux, "img:open FAILED error=\(logServerText(String(describing: error)))")
            }
        }
    }

    func stop() {
        generation &+= 1
        attached = false
        receivedPicture = false
        filter = InlineImageFilter()
        if let session { Task { try? await session.close() } }
        session = nil
    }

    private func handle(_ bytes: [UInt8], instance: UInt64) {
        guard instance == generation else { return }
        if !attached {
            // tmux draws its one cell as soon as it has attached.
            attached = true
            onAttached?()
        }
        for picture in filter.feed(bytes) {
            DebugLog.shared.log(.tmux, "img:picture bytes=\(picture.count)")
            receivedPicture = true
            onPicture?(picture)
        }
    }

    private func handleClosed(_ exit: ShellExit, instance: UInt64) {
        guard instance == generation else { return }
        DebugLog.shared.log(.tmux, "img:closed status=\(exit.exitStatus.map { "\($0)" } ?? "none") error=\(exit.error.map(logServerText) ?? "none")")
        stop()
    }
}

/// Hops the Rust pump's callbacks to the main actor in order (as `ControlSink`).
@MainActor
private final class InlineImageSink: ShellOutput {
    var onBytes: (([UInt8]) -> Void)?
    var onExit: ((ShellExit) -> Void)?

    nonisolated func onOutput(data: Data) {
        let bytes = [UInt8](data)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onBytes?(bytes) }
        }
    }

    nonisolated func onClosed(exit: ShellExit) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onExit?(exit) }
        }
    }
}
