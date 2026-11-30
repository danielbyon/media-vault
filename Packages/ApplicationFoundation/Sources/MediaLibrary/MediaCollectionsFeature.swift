//
//  MediaCollectionsFeature.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import Dependencies
import Foundation

/// Publishes recovery-filtered assets and album metadata together for one authenticated session.
@Reducer
public struct MediaCollectionsFeature {
    /// Only a completed read can supply data to a collection view or an edit.
    public enum ReadState: Equatable, Sendable {
        /// The shell is waiting for the first revision from the change stream.
        case waiting
        /// A joint read is in progress.
        case loading
        /// Both reads succeeded for the current session and revision.
        case ready(CollectionProjection)
        /// Library assets remain visible while album controls are unavailable.
        case libraryOnly(MediaLibrarySnapshot, revision: UInt64, recoveryFiltered: Bool)
        /// Recovery could not establish which assets are visible.
        case failed
    }

    /// Read and edit progress shared by the Library and Collections tabs.
    @ObservableState
    public struct State: Equatable, Sendable {
        /// The credential session that owns the shell’s change listener.
        public private(set) var session: CollectionSession?
        /// The latest result accepted by both tabs.
        public fileprivate(set) var readState: ReadState
        /// Distinguishes replacement reads even when the durable revision stays the same.
        public fileprivate(set) var readID: UInt64 = 0
        fileprivate var requestedRevision: UInt64?
        /// Advances only when the reducer accepts a command for execution.
        public fileprivate(set) var editID: UInt64 = 0
        /// Whether the accepted edit still awaits a storage response.
        public fileprivate(set) var isSaving = false
        /// Whether the last accepted edit failed. A rejected submission leaves this result intact.
        public fileprivate(set) var editFailed = false

        /// The complete projection available to collection controls.
        public var projection: CollectionProjection? {
            guard case let .ready(value) = readState else {
                return nil
            }

            return value
        }

        /// Whether the authenticated shell is waiting for its first result or a refresh.
        public var isLoading: Bool {
            session != nil && (readState == .waiting || readState == .loading)
        }

        /// Whether Collections needs a successful retry before it can display album data.
        public var failed: Bool {
            switch readState {
            case .libraryOnly,
                 .failed:
                true
            case .waiting,
                 .loading,
                 .ready:
                false
            }
        }

        /// Creates empty state, or a ready presentation for a supplied session.
        public init(session: CollectionSession? = nil, projection: CollectionProjection? = nil) {
            self.session = session
            if session != nil, let projection {
                readState = .ready(projection)
                requestedRevision = projection.revision
            } else {
                readState = .waiting
            }
        }

        /// Subscribes at unlock so edits and imports refresh both tabs even after their views disappear.
        public mutating func observe(
            _ session: CollectionSession,
            client: MediaCollectionsClient,
        ) -> Effect<Action> {
            self = .init(session: session)
            let changes = client.changes(session)
            return .run { send in
                for await revision in changes {
                    await send(.changed(session, revision))
                }
                await send(.observationEnded(session))
            }
            .cancellable(id: CancelID.observation(session))
        }

        /// Drops private state synchronously with the global lock.
        public mutating func clearSession() -> Effect<Action> {
            guard let session else {
                return .none
            }

            let read = CancelID.read(session, readID)
            self = .init()
            return .merge(
                .cancel(id: CancelID.observation(session)),
                .cancel(id: read),
                .cancel(id: CancelID.edit(session)),
            )
        }
    }

    /// Collection commands and session-bound changes delivered to the shell.
    public enum Action: Equatable, Sendable {
        /// Carries the initial revision or a subsequent change from the durable-operation gate.
        case changed(CollectionSession, UInt64)
        /// Reports the end of this session’s change stream.
        case observationEnded(CollectionSession)
        /// Requests another joint read in the session that displayed the retry control.
        case retry(session: CollectionSession)
        /// Delivers a recovered projection or a Library read failure.
        case loaded(CollectionSession, readID: UInt64, Result<CollectionProjection, MediaLibraryStoreError>)
        /// Delivers the Library snapshot and whether journal processing filtered its assets.
        case organizationUnavailable(
            CollectionSession,
            readID: UInt64,
            library: MediaLibrarySnapshot,
            revision: UInt64,
            recoveryFiltered: Bool,
        )
        /// The view captures all three values when presenting the control or picker.
        case submit(CollectionCommand, session: CollectionSession, revision: UInt64, readID: UInt64)
        /// Reports the outcome of one accepted edit.
        case editCompleted(CollectionSession, editID: UInt64, succeeded: Bool)

        fileprivate var session: CollectionSession {
            switch self {
            case let .changed(session, _),
                 let .observationEnded(session),
                 let .retry(session),
                 let .loaded(session, _, _),
                 let .organizationUnavailable(session, _, _, _, _),
                 let .submit(_, session, _, _),
                 let .editCompleted(session, _, _):
                session
            }
        }
    }

    private enum CancelID: Hashable {
        case observation(CollectionSession)
        case read(CollectionSession, UInt64)
        case edit(CollectionSession)
    }

    @Dependency(\.mediaLibrary)
    private var mediaLibrary

    /// Creates the reducer for an authenticated shell.
    public init() {}

    /// Checks session authority before accepting storage results or starting work.
    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            let session = action.session
            guard state.session == session else {
                return .none
            }

            let client = mediaLibrary.collections
            guard client.currentSession() == session else {
                return state.clearSession()
            }

            switch action {
            case let .changed(_, revision):
                guard state.requestedRevision.map({ revision > $0 }) ?? true else {
                    return .none
                }

                return load(session, into: &state)
            case .observationEnded:
                return state.clearSession()
            case .retry:
                return load(session, into: &state)
            case let .loaded(_, readID, result):
                switch result {
                case let .success(projection):
                    return finish(
                        .ready(projection),
                        revision: projection.revision,
                        readID: readID,
                        session: session,
                        state: &state,
                    )
                case .failure:
                    return finish(
                        .failed,
                        revision: state.requestedRevision,
                        readID: readID,
                        session: session,
                        state: &state,
                    )
                }
            case let .organizationUnavailable(_, readID, library, revision, recoveryFiltered):
                return finish(
                    .libraryOnly(library, revision: revision, recoveryFiltered: recoveryFiltered),
                    revision: revision,
                    readID: readID,
                    session: session,
                    state: &state,
                )
            case let .submit(command, _, revision, readID):
                guard !state.isSaving, state.readID == readID,
                      let projection = state.projection, projection.revision == revision
                else {
                    return .none
                }
                guard client.revision() == revision else {
                    return load(session, into: &state)
                }
                guard command.isEligible(in: projection) else {
                    return .none
                }

                state.editID &+= 1
                let editID = state.editID
                state.isSaving = true
                state.editFailed = false
                return .run { send in
                    do {
                        try await client.apply(command, session, revision)
                        await send(.editCompleted(session, editID: editID, succeeded: true))
                    } catch {
                        await send(.editCompleted(session, editID: editID, succeeded: false))
                    }
                }
                .cancellable(id: CancelID.edit(session))
            case let .editCompleted(_, editID, succeeded):
                guard state.isSaving, state.editID == editID else {
                    return .none
                }

                state.isSaving = false
                state.editFailed = !succeeded
            }
            return .none
        }
    }

    private func finish(
        _ read: ReadState,
        revision: UInt64?,
        readID: UInt64,
        session: CollectionSession,
        state: inout State,
    ) -> Effect<Action> {
        guard state.readID == readID, state.readState == .loading else {
            return .none
        }

        let current = mediaLibrary.collections.revision()
        guard current == revision else {
            if state.requestedRevision != current {
                return load(session, into: &state)
            }
            state.readState = .failed
            return .none
        }

        state.requestedRevision = current
        state.readState = read
        return .none
    }

    private func load(_ session: CollectionSession, into state: inout State) -> Effect<Action> {
        let client = mediaLibrary.collections
        let previous = CancelID.read(session, state.readID)
        state.readID &+= 1
        state.requestedRevision = client.revision()
        state.readState = .loading
        let readID = state.readID
        let next = Effect<Action>.run { send in
            do {
                let projection = try await client.load(session)
                await send(.loaded(session, readID: readID, .success(projection)))
            } catch let CollectionProjectionFailure.organizationUnavailable(library, revision, recoveryFiltered) {
                await send(.organizationUnavailable(
                    session,
                    readID: readID,
                    library: library,
                    revision: revision,
                    recoveryFiltered: recoveryFiltered,
                ))
            } catch {
                await send(.loaded(session, readID: readID, .failure(.unavailable)))
            }
        }
        .cancellable(id: CancelID.read(session, readID))
        return .merge(.cancel(id: previous), next)
    }
}

extension CollectionCommand {
    fileprivate func isEligible(in projection: CollectionProjection) -> Bool {
        guard assetIDs.isSubset(of: Set(projection.library.assets.map(\.id))) else {
            return false
        }

        switch self {
        case let .create(_, name, _, _):
            return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let .add(albumID, _, _),
             let .remove(albumID, _),
             let .delete(albumID):
            return projection.contents.albums.contains { $0.id == albumID }
        case .setFavorite:
            return true
        }
    }
}
