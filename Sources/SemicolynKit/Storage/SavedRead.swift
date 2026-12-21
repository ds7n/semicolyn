// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// What reading one saved item found. Unlike a bare optional (or `try?`), it tells
/// "nothing saved" apart from "saved, but it can't be read", so a caller never deletes,
/// replaces or gives up on state it merely failed to read.
public enum SavedRead<Value> {
    /// The item, read and opened.
    case found(Value)
    /// Nothing is saved under this key.
    case absent
    /// Something is saved but can never be opened: sealed with another key, tampered
    /// with, or not decodable. Safe to discard.
    case corrupt
    /// Something is (or may be) saved, but reading it failed this time (a file or
    /// Keychain error, a locked device). Keep it and try again later. `reason` is for the
    /// log only (an error description, never the item's content).
    case unreadable(reason: String)

    /// The value when `found`, else nil.
    public var value: Value? {
        if case .found(let value) = self { return value }
        return nil
    }

    /// True when the item is there or may be (`found`, `unreadable`): what a decision
    /// that must not treat a failed read as "nothing saved" checks.
    public var mayExist: Bool {
        switch self {
        case .found, .unreadable: return true
        case .absent, .corrupt: return false
        }
    }

    /// A short label for the log: `found`, `absent`, `corrupt` or `unreadable`.
    public var label: String {
        switch self {
        case .found: return "found"
        case .absent: return "absent"
        case .corrupt: return "corrupt"
        case .unreadable: return "unreadable"
        }
    }
}

extension SavedRead: Equatable where Value: Equatable {}
extension SavedRead: Sendable where Value: Sendable {}

extension EncryptedRecordStore {
    /// The record at `(type, id)`, classified: `absent` when no blob exists, `corrupt`
    /// when one exists but won't open with this key or won't decode as `T`, and
    /// `unreadable` when the backend could not read it.
    public func read<T: Decodable>(_ type: RecordType, id: UUID, as: T.Type) -> SavedRead<T> {
        do {
            guard let value = try get(type, id: id, as: T.self) else { return .absent }
            return .found(value)
        } catch is RecordEnvelopeError {
            return .corrupt
        } catch is DecodingError {
            return .corrupt
        } catch {
            return .unreadable(reason: String(describing: error))
        }
    }
}
