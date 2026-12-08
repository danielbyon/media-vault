//
//  MediaCollectionsFeature.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import Dependencies
import Foundation

/// Identifies the destination revision whose save failure is shown to the user.
struct GridPreferencesSaveAlert: Equatable, Hashable, Identifiable, Sendable {
    let destination: MediaGridDestination
    let version: UInt64

    var id: Self {
        self
    }
}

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

    /// Returns only the Library content accepted for this read.
    public static func viewerLibrary(in read: ReadState) -> MediaLibrarySnapshot? {
        switch read {
        case let .ready(projection):
            projection.library
        case let .libraryOnly(library, _, _):
            library
        case .waiting,
             .loading,
             .failed:
            nil
        }
    }

    /// A complete canonical read can establish removal even when organization is unavailable.
    public static func viewerCommittedIDs(in read: ReadState) -> Set<UUID>? {
        viewerLibrary(in: read)?.committedAssetIDs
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
        /// Explicit settings override the defaults for each Library destination.
        var gridPreferences: [MediaGridDestination: MediaGridPreferences] = [:]
        /// Tracks destinations changed before their persisted values finish loading.
        fileprivate var changedGridDestinations: Set<MediaGridDestination> = []
        /// Identifies the current preference read within the authenticated session.
        fileprivate var gridPreferencesLoadID: UInt64 = 0
        /// Actor session that accepts writes from the current authenticated session.
        fileprivate var gridPreferencesEpoch: UInt64?
        /// Orders saves and album cleanup across destinations.
        fileprivate var gridPreferencesVersion: UInt64 = 0
        fileprivate var gridPreferenceVersions: [MediaGridDestination: UInt64] = [:]
        fileprivate var gridPreferencesArchiveLoaded = false
        /// Queues save alerts so a later failure cannot replace one awaiting dismissal.
        var pendingGridPreferencesSaveAlerts: [GridPreferencesSaveAlert] = []
        /// Album preferences are pruned when a fresh snapshot confirms the album is gone.
        fileprivate var albumPreferencesToPrune: Set<UUID> = []
        fileprivate var albumDeletionByEditID: [UInt64: UUID] = [:]
        /// Records why the saved preferences could not be loaded.
        var gridPreferencesLoadError: MediaGridPreferencesError?
        /// Returns the next save failure that needs an alert.
        var presentedGridPreferencesSaveAlert: GridPreferencesSaveAlert? {
            pendingGridPreferencesSaveAlerts.first
        }

        func allowsGridRendition(
            assetID: UUID,
            resource: MediaResource,
            in destination: MediaGridDestination,
        ) -> Bool {
            guard let projection else {
                return false
            }

            let destinationContainsAsset: Bool =
                switch destination {
                case .library:
                    true
                case .favorites:
                    projection.contents.favoriteIDs.contains(assetID)
                case let .album(albumID):
                    projection.contents.memberships.contains {
                        $0.albumID == albumID && $0.assetID == assetID
                    }
                }
            guard destinationContainsAsset,
                  let asset = projection.library.assets.first(where: { $0.id == assetID })
            else {
                return false
            }

            return asset.resources.contains {
                $0.id == resource.id && $0.byteCount == resource.byteCount && $0.sha256 == resource.sha256
            }
        }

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
            preferencesClient: MediaGridPreferencesClient,
        ) -> Effect<Action> {
            let loadID = gridPreferencesLoadID &+ 1
            self = .init(session: session)
            gridPreferencesLoadID = loadID
            let changes = client.changes(session)
            let observation = Effect<Action>.run { send in
                for await revision in changes {
                    await send(.changed(session, revision))
                }
                await send(.observationEnded(session))
            }
            .cancellable(id: CancelID.observation(session))
            guard preferencesClient.isEnabled else {
                return observation
            }

            return .merge(
                observation,
                .run { send in
                    guard let epoch = await preferencesClient.beginSession() else {
                        return
                    }

                    await withTaskCancellationHandler {
                        do {
                            guard let values = try await preferencesClient.load(epoch) else {
                                return
                            }

                            await send(.gridPreferencesLoaded(
                                session,
                                loadID: loadID,
                                epoch: epoch,
                                result: .success(values),
                            ))
                        } catch let error as MediaGridPreferencesError {
                            await send(.gridPreferencesLoaded(
                                session,
                                loadID: loadID,
                                epoch: epoch,
                                result: .failure(error),
                            ))
                        } catch {
                            await send(.gridPreferencesLoaded(
                                session,
                                loadID: loadID,
                                epoch: epoch,
                                result: .failure(.unavailable),
                            ))
                        }
                    } onCancel: {
                        Task {
                            await preferencesClient.endSession(epoch)
                        }
                    }
                }
                .cancellable(id: CancelID.preferences(session, loadID)),
            )
        }

        /// Drops private state synchronously with the global lock.
        public mutating func clearSession(preferencesClient: MediaGridPreferencesClient) -> Effect<Action> {
            guard let session else {
                return .none
            }

            let read = CancelID.read(session, readID)
            let preferences = CancelID.preferences(session, gridPreferencesLoadID)
            let preferenceEpoch = gridPreferencesEpoch
            self = .init()
            return .merge(
                .cancel(id: CancelID.observation(session)),
                .cancel(id: read),
                .cancel(id: CancelID.edit(session)),
                .cancel(id: preferences),
                .run { _ in
                    guard let preferenceEpoch else {
                        return
                    }

                    await preferencesClient.endSession(preferenceEpoch)
                },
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
        /// Delivers the protected preference archive for the current session.
        case gridPreferencesLoaded(
            CollectionSession,
            loadID: UInt64,
            epoch: UInt64,
            result: Result<[MediaGridDestination: MediaGridPreferences], MediaGridPreferencesError>,
        )
        /// Applies a density or sort choice captured from the current destination.
        case gridPreferenceChanged(
            CollectionSession,
            destination: MediaGridDestination,
            preferences: MediaGridPreferences,
        )
        /// Reports whether a destination preference save reached protected storage.
        case gridPreferencesSaved(
            CollectionSession,
            loadID: UInt64,
            destination: MediaGridDestination,
            version: UInt64,
            result: Result<Bool, MediaGridPreferencesError>,
        )
        /// Dismisses a save warning for its matching destination revision.
        case gridPreferencesSaveAlertDismissed(
            CollectionSession,
            destination: MediaGridDestination,
            version: UInt64,
        )
        /// Confirms removal of settings after an album deletion and fresh read.
        case albumPreferencePruned(
            CollectionSession,
            epoch: UInt64,
            albumID: UUID,
            version: UInt64,
            result: Result<Bool, MediaGridPreferencesError>,
        )

        fileprivate var session: CollectionSession {
            switch self {
            case let .changed(session, _),
                 let .observationEnded(session),
                 let .retry(session),
                 let .loaded(session, _, _),
                 let .organizationUnavailable(session, _, _, _, _),
                 let .submit(_, session, _, _),
                 let .editCompleted(session, _, _),
                 let .gridPreferencesLoaded(session, _, _, _),
                 let .gridPreferenceChanged(session, _, _),
                 let .gridPreferencesSaved(session, _, _, _, _),
                 let .gridPreferencesSaveAlertDismissed(session, _, _),
                 let .albumPreferencePruned(session, _, _, _, _):
                session
            }
        }
    }

    private enum CancelID: Hashable {
        case observation(CollectionSession)
        case preferences(CollectionSession, UInt64)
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
            let preferencesClient = mediaLibrary.gridPreferences
            guard client.currentSession() == session else {
                return state.clearSession(preferencesClient: preferencesClient)
            }

            switch action {
            case let .changed(_, revision):
                guard state.requestedRevision.map({ revision > $0 }) ?? true else {
                    return .none
                }

                return load(session, into: &state)
            case .observationEnded:
                return state.clearSession(preferencesClient: preferencesClient)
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
            case let .gridPreferencesLoaded(_, loadID, epoch, result):
                guard state.gridPreferencesLoadID == loadID else {
                    return .none
                }

                state.gridPreferencesEpoch = epoch
                switch result {
                case let .success(values):
                    state.gridPreferencesLoadError = nil
                    state.gridPreferencesArchiveLoaded = true
                    for (destination, preferences) in values
                        where !state.changedGridDestinations.contains(destination) {
                        state.gridPreferences[destination] = preferences
                    }
                case let .failure(error):
                    state.gridPreferencesLoadError = error
                    state.gridPreferencesArchiveLoaded = false
                }

                let canWrite =
                    switch result {
                    case .success:
                        true
                    case .failure(.malformed):
                        true
                    case .failure:
                        false
                    }

                if !canWrite {
                    let destinations = state.changedGridDestinations.filter { destination in
                        guard case let .album(albumID) = destination else {
                            return true
                        }

                        return !state.albumPreferencesToPrune.contains(albumID)
                    }
                    for destination in destinations {
                        state.gridPreferencesVersion &+= 1
                        let version = state.gridPreferencesVersion
                        state.gridPreferenceVersions[destination] = version
                        state.pendingGridPreferencesSaveAlerts.removeAll {
                            $0.destination == destination
                        }
                        state.pendingGridPreferencesSaveAlerts.append(
                            GridPreferencesSaveAlert(destination: destination, version: version),
                        )
                    }
                }

                guard canWrite, !state.changedGridDestinations.isEmpty else {
                    return pruneStaleAlbumPreferences(
                        session: session,
                        preferencesClient: preferencesClient,
                        state: &state,
                    )
                }

                let changes = pendingGridPreferenceWrites(state: &state)
                return .merge(
                    saveGridPreferences(
                        changes,
                        session: session,
                        loadID: loadID,
                        epoch: epoch,
                        client: preferencesClient,
                    ),
                    pruneStaleAlbumPreferences(
                        session: session,
                        preferencesClient: preferencesClient,
                        state: &state,
                    ),
                )
            case let .gridPreferenceChanged(_, destination, preferences):
                state.gridPreferences[destination] = preferences
                state.changedGridDestinations.insert(destination)
                guard let epoch = state.gridPreferencesEpoch else {
                    return .none
                }

                if state.gridPreferencesLoadError == .unavailable {
                    state.gridPreferencesLoadID &+= 1
                    let loadID = state.gridPreferencesLoadID
                    return loadGridPreferences(
                        session: session,
                        loadID: loadID,
                        epoch: epoch,
                        client: preferencesClient,
                    )
                }
                let changes = pendingGridPreferenceWrites(state: &state)
                return saveGridPreferences(
                    changes,
                    session: session,
                    loadID: state.gridPreferencesLoadID,
                    epoch: epoch,
                    client: preferencesClient,
                )
            case let .gridPreferencesSaved(_, loadID, destination, version, result):
                guard state.gridPreferencesLoadID == loadID else {
                    return .none
                }
                guard state.gridPreferenceVersions[destination] == version else {
                    return .none
                }

                switch result {
                case let .success(didSave):
                    if didSave {
                        state.changedGridDestinations.remove(destination)
                        state.pendingGridPreferencesSaveAlerts.removeAll {
                            $0.destination == destination
                        }
                        state.gridPreferencesLoadError = nil
                        state.gridPreferencesArchiveLoaded = true
                    } else {
                        state.changedGridDestinations.insert(destination)
                    }
                case .failure:
                    state.changedGridDestinations.insert(destination)
                    state.pendingGridPreferencesSaveAlerts.removeAll {
                        $0.destination == destination
                    }
                    state.pendingGridPreferencesSaveAlerts.append(
                        GridPreferencesSaveAlert(destination: destination, version: version),
                    )
                }
            case let .gridPreferencesSaveAlertDismissed(_, destination, version):
                guard state.presentedGridPreferencesSaveAlert == GridPreferencesSaveAlert(
                    destination: destination,
                    version: version,
                ) else {
                    return .none
                }

                state.pendingGridPreferencesSaveAlerts.removeFirst()
            case let .albumPreferencePruned(_, epoch, albumID, version, result):
                guard state.gridPreferencesEpoch == epoch else {
                    return .none
                }

                let destination = MediaGridDestination.album(albumID)
                guard state.gridPreferenceVersions[destination] == version else {
                    return .none
                }

                switch result {
                case let .success(didPrune):
                    guard didPrune else {
                        return .none
                    }

                    state.albumPreferencesToPrune.remove(albumID)
                    state.changedGridDestinations.remove(destination)
                    state.gridPreferences[destination] = nil
                    state.gridPreferenceVersions[destination] = nil
                    state.pendingGridPreferencesSaveAlerts.removeAll {
                        $0.destination == destination
                    }
                    state.gridPreferencesLoadError = nil
                    state.gridPreferencesArchiveLoaded = true
                case .failure:
                    state.pendingGridPreferencesSaveAlerts.removeAll {
                        $0.destination == destination
                    }
                    state.pendingGridPreferencesSaveAlerts.append(
                        GridPreferencesSaveAlert(destination: destination, version: version),
                    )
                }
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
                if case let .delete(albumID) = command {
                    state.albumDeletionByEditID[editID] = albumID
                }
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
                guard let albumID = state.albumDeletionByEditID.removeValue(forKey: editID) else {
                    return .none
                }
                guard succeeded else {
                    return .none
                }

                state.albumPreferencesToPrune.insert(albumID)
                return pruneStaleAlbumPreferences(
                    session: session,
                    preferencesClient: preferencesClient,
                    state: &state,
                )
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
        if case .ready = read {
            return pruneStaleAlbumPreferences(
                session: session,
                preferencesClient: mediaLibrary.gridPreferences,
                state: &state,
            )
        }
        return .none
    }

    private func pendingGridPreferenceWrites(
        state: inout State,
    ) -> [(MediaGridDestination, MediaGridPreferences, UInt64)] {
        let destinations = state.changedGridDestinations.sorted {
            gridPreferenceStorageKey($0) < gridPreferenceStorageKey($1)
        }
        var writes: [(MediaGridDestination, MediaGridPreferences, UInt64)] = []
        for destination in destinations {
            guard let preferences = state.gridPreferences[destination] else {
                continue
            }

            state.gridPreferencesVersion &+= 1
            let version = state.gridPreferencesVersion
            state.gridPreferenceVersions[destination] = version
            writes.append((destination, preferences, version))
        }
        return writes
    }

    private func gridPreferenceStorageKey(_ destination: MediaGridDestination) -> String {
        switch destination {
        case .library:
            "library"
        case .favorites:
            "favorites"
        case let .album(albumID):
            "album:\(albumID.uuidString.lowercased())"
        }
    }

    private func loadGridPreferences(
        session: CollectionSession,
        loadID: UInt64,
        epoch: UInt64,
        client: MediaGridPreferencesClient,
    ) -> Effect<Action> {
        .run { send in
            do {
                guard let values = try await client.load(epoch) else {
                    return
                }

                await send(.gridPreferencesLoaded(
                    session,
                    loadID: loadID,
                    epoch: epoch,
                    result: .success(values),
                ))
            } catch let error as MediaGridPreferencesError {
                await send(.gridPreferencesLoaded(
                    session,
                    loadID: loadID,
                    epoch: epoch,
                    result: .failure(error),
                ))
            } catch {
                await send(.gridPreferencesLoaded(
                    session,
                    loadID: loadID,
                    epoch: epoch,
                    result: .failure(.unavailable),
                ))
            }
        }
        .cancellable(id: CancelID.preferences(session, loadID))
    }

    private func saveGridPreferences(
        _ changes: [(MediaGridDestination, MediaGridPreferences, UInt64)],
        session: CollectionSession,
        loadID: UInt64,
        epoch: UInt64,
        client: MediaGridPreferencesClient,
    ) -> Effect<Action> {
        guard !changes.isEmpty else {
            return .none
        }

        return .run { send in
            for (destination, preferences, version) in changes {
                do {
                    let didSave = try await client.save(preferences, destination, epoch, version)
                    await send(.gridPreferencesSaved(
                        session,
                        loadID: loadID,
                        destination: destination,
                        version: version,
                        result: .success(didSave),
                    ))
                } catch let error as MediaGridPreferencesError {
                    await send(.gridPreferencesSaved(
                        session,
                        loadID: loadID,
                        destination: destination,
                        version: version,
                        result: .failure(error),
                    ))
                } catch {
                    await send(.gridPreferencesSaved(
                        session,
                        loadID: loadID,
                        destination: destination,
                        version: version,
                        result: .failure(.writeFailed),
                    ))
                }
            }
        }
    }

    private func pruneStaleAlbumPreferences(
        session: CollectionSession,
        preferencesClient: MediaGridPreferencesClient,
        state: inout State,
    ) -> Effect<Action> {
        guard let epoch = state.gridPreferencesEpoch,
              state.gridPreferencesArchiveLoaded,
              state.gridPreferencesLoadError != .unavailable,
              case let .ready(projection) = state.readState
        else {
            return .none
        }

        let currentAlbumIDs = Set(projection.contents.albums.map(\.id))
        let savedAlbumIDs = state.gridPreferences.keys.compactMap { destination -> UUID? in
            guard case let .album(albumID) = destination else {
                return nil
            }

            return albumID
        }
        state.albumPreferencesToPrune.formUnion(savedAlbumIDs.filter { !currentAlbumIDs.contains($0) })

        var requests: [(UUID, UInt64)] = []
        for albumID in state.albumPreferencesToPrune where !currentAlbumIDs.contains(albumID) {
            state.gridPreferencesVersion &+= 1
            let version = state.gridPreferencesVersion
            let destination = MediaGridDestination.album(albumID)
            state.gridPreferenceVersions[destination] = version
            state.pendingGridPreferencesSaveAlerts.removeAll {
                $0.destination == destination
            }
            requests.append((albumID, version))
        }
        guard !requests.isEmpty else {
            return .none
        }

        let pruneRequests = requests
        return .run { send in
            for (albumID, version) in pruneRequests {
                do {
                    let didPrune = try await preferencesClient.prune(albumID, epoch, version)
                    await send(.albumPreferencePruned(
                        session,
                        epoch: epoch,
                        albumID: albumID,
                        version: version,
                        result: .success(didPrune),
                    ))
                } catch let error as MediaGridPreferencesError {
                    await send(.albumPreferencePruned(
                        session,
                        epoch: epoch,
                        albumID: albumID,
                        version: version,
                        result: .failure(error),
                    ))
                } catch {
                    await send(.albumPreferencePruned(
                        session,
                        epoch: epoch,
                        albumID: albumID,
                        version: version,
                        result: .failure(.writeFailed),
                    ))
                }
            }
        }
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
