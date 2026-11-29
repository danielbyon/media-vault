//
//  MediaCollectionsClient.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Synchronization

/// Issued when the vault authenticates. Commands retain the token of the presentation that created them.
public struct CollectionSession: Hashable, Sendable {
    /// An opaque identifier valid for one authenticated session.
    public let id: UUID

    /// Creates a token with the supplied session identity.
    public init(id: UUID) {
        self.id = id
    }
}

/// Library assets and organization metadata read at one point in the store's execution order.
public struct CollectionProjection: Equatable, Sendable {
    /// The canonical assets shown in the Library projection.
    public let library: MediaLibrarySnapshot
    /// Album and Favorite metadata filtered to those assets.
    public let contents: AlbumContents
    /// The last durable operation covered by this read.
    public let revision: UInt64
    /// Whether journal recovery filtered the Library assets for this read.
    public let recoveryFiltered: Bool

    /// Combines the Library and organization reads made under the same store gate.
    public init(
        library: MediaLibrarySnapshot,
        contents: AlbumContents,
        revision: UInt64,
        recoveryFiltered: Bool = true,
    ) {
        self.library = library
        self.contents = contents
        self.revision = revision
        self.recoveryFiltered = recoveryFiltered
    }
}

/// Collection controls are unavailable, but the Library snapshot can still be displayed.
public enum CollectionProjectionFailure: Error, Equatable, Sendable {
    /// Whether journal recovery filtered the Library assets returned with this failure.
    case organizationUnavailable(
        library: MediaLibrarySnapshot,
        revision: UInt64,
        recoveryFiltered: Bool,
    )
}

/// A user edit to committed media. Creation and batch membership changes are atomic.
public enum CollectionCommand: Equatable, Sendable {
    /// Creates an album and all selected memberships together.
    case create(id: UUID, name: String, assetIDs: Set<UUID>, date: Date)
    /// Adds each missing member, preserving the original date of existing members.
    case add(albumID: UUID, assetIDs: Set<UUID>, date: Date)
    /// Removes the specified relationships from this album.
    case remove(albumID: UUID, assetIDs: Set<UUID>)
    /// Sets the desired global Favorite value for a committed asset.
    case setFavorite(assetID: UUID, value: Bool)
    /// Deletes the album and its membership rows.
    case delete(albumID: UUID)

    var assetIDs: Set<UUID> {
        switch self {
        case let .create(_, _, ids, _),
             let .add(_, ids, _),
             let .remove(_, ids):
            ids
        case let .setFavorite(id, _):
            [id]
        case .delete:
            []
        }
    }
}

/// A selection or album changed since the command was prepared, or its name is empty.
public enum CollectionEditError: Error, Equatable, Sendable {
    /// The requested album, selection, or read revision is no longer current.
    case staleSelection
    /// The proposed name is empty after trimming whitespace.
    case invalidName
}

/// Authenticated organization operations on the canonical Library writer.
public struct MediaCollectionsClient: Sendable {
    /// Starts collection access after successful vault authentication.
    public var beginSession: @Sendable () -> CollectionSession
    /// Revokes user access synchronously at global Lock.
    public var endSession: @Sendable () -> Void
    /// The token issued by the most recent unlock, if still valid.
    public var currentSession: @Sendable () -> CollectionSession?
    /// Reads a recovery-filtered projection for the supplied session.
    public var load: @Sendable (CollectionSession) async throws -> CollectionProjection
    /// Applies an edit using the session and revision that presented it.
    public var apply: @Sendable (CollectionCommand, CollectionSession, UInt64) async throws -> Void
    /// Streams revision numbers until the session ends. Subscribers receive the current revision first.
    public var changes: @Sendable (CollectionSession) -> AsyncStream<UInt64>
    /// The latest completed operation that could affect collection visibility.
    public var revision: @Sendable () -> UInt64

    /// Creates a client with explicit authentication, storage, and revision dependencies.
    public init(
        beginSession: @escaping @Sendable () -> CollectionSession,
        endSession: @escaping @Sendable () -> Void,
        currentSession: @escaping @Sendable () -> CollectionSession?,
        load: @escaping @Sendable (CollectionSession) async throws -> CollectionProjection,
        apply: @escaping @Sendable (CollectionCommand, CollectionSession, UInt64) async throws -> Void,
        changes: @escaping @Sendable (CollectionSession) -> AsyncStream<UInt64>,
        revision: @escaping @Sendable () -> UInt64,
    ) {
        self.beginSession = beginSession
        self.endSession = endSession
        self.currentSession = currentSession
        self.load = load
        self.apply = apply
        self.changes = changes
        self.revision = revision
    }

    static func unavailable(grantSession: Bool = false) -> Self {
        let access = CollectionAccess()
        return Self(
            beginSession: { grantSession ? access.begin() : CollectionSession(id: UUID()) },
            endSession: access.end,
            currentSession: { access.session },
            load: { _ in throw MediaLibraryStoreError.unavailable },
            apply: { _, _, _ in throw MediaLibraryStoreError.unavailable },
            changes: access.changes,
            revision: { access.revision },
        )
    }
}

/// Orders commit authorization against Lock. Revisions carry no asset or album information.
final class CollectionAccess: Sendable {
    private struct State {
        var session: CollectionSession?
        var revision: UInt64 = 0
        var observers: [UUID: AsyncStream<UInt64>.Continuation] = [:]
    }

    private let state = Mutex(State())
    var session: CollectionSession? {
        state.withLock { $0.session }
    }

    var revision: UInt64 {
        state.withLock { $0.session == nil ? 0 : $0.revision }
    }

    func begin() -> CollectionSession {
        let token = CollectionSession(id: UUID())
        replaceSession(with: token)
        return token
    }

    func end() {
        replaceSession(with: nil)
    }

    private func replaceSession(with session: CollectionSession?) {
        let observers = state.withLock { state in
            state.session = session
            let observers = state.observers
            state.observers.removeAll()
            return observers
        }
        for observer in observers.values {
            observer.finish()
        }
    }

    func require(_ session: CollectionSession) throws {
        guard state.withLock({ $0.session == session }) else {
            throw CancellationError()
        }
    }

    /// Called while the durable-operation gate is held, including when recovery precedes a failed import.
    func didChange() {
        state.withLock {
            $0.revision &+= 1
            for observer in $0.observers.values {
                observer.yield($0.revision)
            }
        }
    }

    func changes(_ session: CollectionSession) -> AsyncStream<UInt64> {
        let (stream, observer) = AsyncStream<UInt64>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        observer.onTermination = { [weak self] _ in
            self?.state.withLock { state in _ = state.observers.removeValue(forKey: id) }
        }
        let accepted = state.withLock { state in
            guard state.session == session else {
                return false
            }

            state.observers[id] = observer
            observer.yield(state.revision)
            return true
        }
        if !accepted {
            observer.finish()
        }
        return stream
    }
}
