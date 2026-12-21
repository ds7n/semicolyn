// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// How many file descriptors this process has open now, counting slots below the
/// process limit (capped at `scanLimit`). Diagnostic only: logged at each Mosh suspend
/// so a device log shows whether repeated suspends leak sockets.
/// - Parameter scanLimit: the most descriptor numbers to probe.
public func openFileDescriptorCount(scanLimit: Int32 = 4096) -> Int {
    let processLimit = sysconf(Int32(_SC_OPEN_MAX))
    let top = processLimit > 0 ? min(Int32(clamping: processLimit), scanLimit) : scanLimit
    var count = 0
    for fd in 0..<max(0, top) where fcntl(fd, F_GETFD) != -1 {
        count += 1
    }
    return count
}
