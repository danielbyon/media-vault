//
//  MediaGridPreferencesFeedbackTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import ConcurrencyExtras
import Dependencies
import Foundation
import Testing
@testable import MediaLibrary

@Suite("Media grid preference save feedback")
struct MediaGridPreferencesFeedbackTests {
    @Test("Dismissing one queued alert preserves the next and rejects repeated dismissal")
    @MainActor
    func dismissingQueuedAlertPreservesNextAlert() async {
        let session = CollectionSession(id: UUID())
        let first = GridPreferencesSaveAlert(destination: .library, version: 1)
        let next = GridPreferencesSaveAlert(destination: .favorites, version: 2)
        let store = withDependencies {
            $0.mediaLibrary.collections.currentSession = { session }
            $0.mediaLibrary.gridPreferences = makePreferencesClient { _, _, _, _ in true }
        } operation: {
            var state = MediaCollectionsFeature.State(session: session)
            state.pendingGridPreferencesSaveAlerts = [first, next]
            return Store(initialState: state) {
                MediaCollectionsFeature()
            }
        }

        await store.send(.gridPreferencesSaveAlertDismissed(
            session,
            destination: first.destination,
            version: first.version,
        ))
        .finish()
        #expect(store.withState { $0.pendingGridPreferencesSaveAlerts } == [next])

        await store.send(.gridPreferencesSaveAlertDismissed(
            session,
            destination: first.destination,
            version: first.version,
        ))
        .finish()
        #expect(store.withState { $0.pendingGridPreferencesSaveAlerts } == [next])
    }

    @Test
    @MainActor
    func `only the displayed OK acknowledges its keyed warning`() async throws {
        typealias Warning = GridPreferencesSaveAlertModifier.Warning
        let session = CollectionSession(id: UUID(1))
        let first = GridPreferencesSaveAlert(destination: .library, version: 1)
        let next = GridPreferencesSaveAlert(destination: .favorites, version: 2)
        let displayed = Warning(session: session, alert: first)
        let successor = Warning(session: session, alert: next)
        var state = MediaCollectionsFeature.State(session: session)
        state.pendingGridPreferencesSaveAlerts = [first, next]
        let store = TestStore(initialState: state) {
            MediaCollectionsFeature()
        } withDependencies: {
            $0.mediaLibrary.collections.currentSession = { session }
            $0.mediaLibrary.gridPreferences = makePreferencesClient { _, _, _, _ in true }
        }

        #expect(Warning.bindingDismissalAction(
            for: nil,
            current: displayed,
            allowsUnderlyingPresentation: true,
        ) == nil)
        #expect(Warning.bindingDismissalAction(
            for: nil,
            current: successor,
            allowsUnderlyingPresentation: true,
        ) == nil)
        #expect(Warning.okAcknowledgement(for: displayed, allowsUnderlyingPresentation: false) == nil)

        await store.send(successor.acknowledgement)
        await store.send(.gridPreferencesSaveAlertDismissed(session, destination: .favorites, version: 1))
        await store.send(.gridPreferencesSaveAlertDismissed(session, destination: .library, version: 2))

        let firstAcknowledgement = try #require(Warning.okAcknowledgement(
            for: displayed,
            allowsUnderlyingPresentation: true,
        ))
        await store.send(firstAcknowledgement) {
            $0.pendingGridPreferencesSaveAlerts = [next]
        }
        #expect(Warning.bindingDismissalAction(
            for: nil,
            current: successor,
            allowsUnderlyingPresentation: true,
        ) == nil)
        await store.send(firstAcknowledgement)

        let nextAcknowledgement = try #require(Warning.okAcknowledgement(
            for: successor,
            allowsUnderlyingPresentation: true,
        ))
        await store.send(nextAcknowledgement) {
            $0.pendingGridPreferencesSaveAlerts = []
        }
        await store.finish()
    }

    @Test
    @MainActor
    func `one displayed OK acknowledges the sole warning once`() async throws {
        typealias Warning = GridPreferencesSaveAlertModifier.Warning
        let session = CollectionSession(id: UUID(3))
        let warning = GridPreferencesSaveAlert(destination: .library, version: 1)
        let displayed = Warning(session: session, alert: warning)
        var state = MediaCollectionsFeature.State(session: session)
        state.pendingGridPreferencesSaveAlerts = [warning]
        let store = TestStore(initialState: state) {
            MediaCollectionsFeature()
        } withDependencies: {
            $0.mediaLibrary.collections.currentSession = { session }
            $0.mediaLibrary.gridPreferences = makePreferencesClient { _, _, _, _ in true }
        }

        let acknowledgement = try #require(Warning.okAcknowledgement(
            for: displayed,
            allowsUnderlyingPresentation: true,
        ))
        await store.send(acknowledgement) {
            $0.pendingGridPreferencesSaveAlerts = []
        }
        await store.send(acknowledgement)
        await store.finish()
    }

    @Test
    @MainActor
    func `an old OK callback cannot acknowledge a replacement session`() async throws {
        typealias Warning = GridPreferencesSaveAlertModifier.Warning
        let oldSession = CollectionSession(id: UUID(1))
        let currentSession = CollectionSession(id: UUID(2))
        let currentAlert = GridPreferencesSaveAlert(destination: .library, version: 1)
        let oldWarning = Warning(session: oldSession, alert: currentAlert)
        let currentWarning = Warning(session: currentSession, alert: currentAlert)
        var state = MediaCollectionsFeature.State(session: currentSession)
        state.pendingGridPreferencesSaveAlerts = [currentAlert]
        let store = TestStore(initialState: state) {
            MediaCollectionsFeature()
        } withDependencies: {
            $0.mediaLibrary.collections.currentSession = { currentSession }
            $0.mediaLibrary.gridPreferences = makePreferencesClient { _, _, _, _ in true }
        }

        let staleAcknowledgement = try #require(Warning.okAcknowledgement(
            for: oldWarning,
            allowsUnderlyingPresentation: true,
        ))
        await store.send(staleAcknowledgement)

        let currentAcknowledgement = try #require(Warning.okAcknowledgement(
            for: currentWarning,
            allowsUnderlyingPresentation: true,
        ))
        await store.send(currentAcknowledgement) {
            $0.pendingGridPreferencesSaveAlerts = []
        }
        await store.finish()
    }

    @Test("A failed destination retry with a false result preserves FIFO warnings")
    @MainActor
    func anotherDestinationSaveDoesNotClearFailure() async {
        let session = CollectionSession(id: UUID())
        let saveRequests = LockIsolated<[String]>([])
        let preferencesClient = makePreferencesClient { _, destination, _, version in
            saveRequests.withValue { $0.append("\(destination)/v\(version)") }
            if destination == .library, version == 1 {
                throw MediaGridPreferencesError.writeFailed
            }
            if destination == .favorites, version == 2 {
                throw MediaGridPreferencesError.writeFailed
            }
            if destination == .library, version == 3 {
                return false
            }
            Issue.record("Unexpected preference write \(destination)/v\(version)")
            return false
        }
        let store = makeStore(
            session: session,
            preferencesClient: preferencesClient,
            currentSession: { session },
        )

        await store.send(.gridPreferencesLoaded(
            session,
            loadID: 0,
            epoch: 1,
            result: .success([:]),
        ))
        .finish()

        let libraryPreferences = MediaGridPreferences.defaults(for: .library)
            .updatingDensity(to: .large)
        await store.send(.gridPreferenceChanged(
            session,
            destination: .library,
            preferences: libraryPreferences,
        ))
        .finish()

        let afterLibraryFailure = store.withState { $0 }
        #expect(afterLibraryFailure.gridPreferences[.library] == libraryPreferences)
        #expect(afterLibraryFailure.presentedGridPreferencesSaveAlert == GridPreferencesSaveAlert(
            destination: .library,
            version: 1,
        ))
        #expect(saveRequests.value == ["library/v1"])

        await store.send(.gridPreferenceChanged(
            session,
            destination: .favorites,
            preferences: .defaults(for: .favorites).updatingDensity(to: .compact),
        ))
        .finish()

        let afterFavoritesSave = store.withState { $0 }
        #expect(saveRequests.value == ["library/v1", "favorites/v2", "library/v3"])
        #expect(afterFavoritesSave.pendingGridPreferencesSaveAlerts == [
            GridPreferencesSaveAlert(destination: .library, version: 1),
            GridPreferencesSaveAlert(destination: .favorites, version: 2),
        ])
        #expect(afterFavoritesSave.gridPreferences[.favorites]?.density == .compact)
        #expect(afterFavoritesSave.gridPreferencesLoadError == nil)
    }

    @Test("A successful prune preserves another destination's save alert")
    @MainActor
    func successfulPruneDoesNotClearOtherDestinationFailure() async {
        let session = CollectionSession(id: UUID())
        let prunedAlbumID = UUID()
        let preferencesClient = makePreferencesClient(
            save: { _, destination, _, version in
                if destination == .library, version == 1 {
                    throw MediaGridPreferencesError.writeFailed
                }
                if destination == .library, version == 3 {
                    return false
                }
                if destination == .album(prunedAlbumID), version == 2 {
                    return true
                }
                Issue.record("Unexpected preference write \(destination)/v\(version)")
                return false
            },
            prune: { _, _, _ in true },
        )
        let store = makeStore(
            session: session,
            preferencesClient: preferencesClient,
            currentSession: { session },
        )
        await store.send(.gridPreferencesLoaded(
            session,
            loadID: 0,
            epoch: 1,
            result: .success([.album(prunedAlbumID): .defaults(for: .album(prunedAlbumID))]),
        ))
        .finish()
        await store.send(.gridPreferenceChanged(
            session,
            destination: .library,
            preferences: .defaults(for: .library).updatingDensity(to: .large),
        ))
        .finish()
        await store.send(.gridPreferenceChanged(
            session,
            destination: .album(prunedAlbumID),
            preferences: .defaults(for: .album(prunedAlbumID)).updatingDensity(to: .small),
        ))
        .finish()
        let failedAlert = store.withState { $0.presentedGridPreferencesSaveAlert }
        #expect(failedAlert?.destination == .library)
        #expect(failedAlert?.version == 1)
        await store.send(.albumPreferencePruned(
            session,
            epoch: 1,
            albumID: prunedAlbumID,
            version: 2,
            result: .success(true),
        ))
        .finish()
        let finalState = store.withState { $0 }
        #expect(finalState.pendingGridPreferencesSaveAlerts.count == 1)
        #expect(finalState.presentedGridPreferencesSaveAlert == failedAlert)
    }

    @Test("A successful newer save clears its failure and rejects an older failure result")
    @MainActor
    func successfulSaveClearsOnlyItsCurrentFailure() async {
        let session = CollectionSession(id: UUID())
        let attempts = LockIsolated(0)
        let preferencesClient = makePreferencesClient { _, _, _, _ in
            let attempt = attempts.withValue { value in
                value += 1
                return value
            }
            if attempt == 1 {
                throw MediaGridPreferencesError.writeFailed
            }
            return true
        }
        let store = makeStore(
            session: session,
            preferencesClient: preferencesClient,
            currentSession: { session },
        )

        await store.send(.gridPreferencesLoaded(
            session,
            loadID: 0,
            epoch: 1,
            result: .success([:]),
        ))
        .finish()
        await store.send(.gridPreferenceChanged(
            session,
            destination: .library,
            preferences: .defaults(for: .library).updatingDensity(to: .large),
        ))
        .finish()
        #expect(store.withState { $0.presentedGridPreferencesSaveAlert } == GridPreferencesSaveAlert(
            destination: .library,
            version: 1,
        ))

        let latestPreferences = MediaGridPreferences.defaults(for: .library)
            .updatingDensity(to: .small)
        await store.send(.gridPreferenceChanged(
            session,
            destination: .library,
            preferences: latestPreferences,
        ))
        .finish()

        await store.send(.gridPreferencesSaved(
            session,
            loadID: 0,
            destination: .library,
            version: 1,
            result: .failure(.writeFailed),
        ))
        .finish()

        let finalState = store.withState { $0 }
        #expect(finalState.gridPreferences[.library] == latestPreferences)
        #expect(finalState.pendingGridPreferencesSaveAlerts.isEmpty)
    }

    @Test("An unavailable preference archive warns when a view changes")
    @MainActor
    func unavailableArchiveLoadShowsSaveFeedback() async {
        let session = CollectionSession(id: UUID())
        let saveAttempts = LockIsolated(0)
        let preferencesClient = MediaGridPreferencesClient(
            isEnabled: true,
            beginSession: { 1 },
            endSession: { _ in },
            load: { _ in throw MediaGridPreferencesError.unavailable },
            save: { _, _, _, _ in
                saveAttempts.withValue { $0 += 1 }
                return true
            },
            prune: { _, _, _ in true },
            clearAll: {},
        )
        let store = makeStore(
            session: session,
            preferencesClient: preferencesClient,
            currentSession: { session },
        )
        let preferences = MediaGridPreferences.defaults(for: .library).updatingDensity(to: .large)
        await store.send(.gridPreferenceChanged(
            session,
            destination: .library,
            preferences: preferences,
        ))
        .finish()
        #expect(store.withState { $0.pendingGridPreferencesSaveAlerts.isEmpty })

        await store.send(.gridPreferencesLoaded(
            session,
            loadID: 0,
            epoch: 1,
            result: .failure(.unavailable),
        ))
        .finish()

        let state = store.withState { $0 }
        #expect(state.gridPreferences[.library] == preferences)
        #expect(state.gridPreferencesLoadError == .unavailable)
        #expect(state.pendingGridPreferencesSaveAlerts.count == 1)
        #expect(state.presentedGridPreferencesSaveAlert?.destination == .library)
        #expect(saveAttempts.value == 0)
    }

    @Test("Lock clears pending preference save alerts")
    @MainActor
    func lockClearsPendingAlert() async {
        let session = CollectionSession(id: UUID())
        let activeSession = LockIsolated<CollectionSession?>(session)
        let preferencesClient = makePreferencesClient { _, _, _, _ in
            throw MediaGridPreferencesError.writeFailed
        }
        let store = makeStore(
            session: session,
            preferencesClient: preferencesClient,
            currentSession: { activeSession.value },
        )

        await store.send(.gridPreferencesLoaded(
            session,
            loadID: 0,
            epoch: 1,
            result: .success([:]),
        ))
        .finish()
        await store.send(.gridPreferenceChanged(
            session,
            destination: .library,
            preferences: .defaults(for: .library).updatingDensity(to: .compact),
        ))
        .finish()
        #expect(store.withState { !$0.pendingGridPreferencesSaveAlerts.isEmpty })

        activeSession.withValue { $0 = nil }
        await store.send(.observationEnded(session)).finish()

        let lockedState = store.withState { $0 }
        #expect(lockedState.session == nil)
        #expect(lockedState.pendingGridPreferencesSaveAlerts.isEmpty)
    }

    @Test("Album invalidation clears its stale alert while pruning preferences")
    @MainActor
    func albumInvalidationClearsPendingAlert() async {
        let session = CollectionSession(id: UUID())
        let albumID = UUID()
        let album = Album(id: albumID, name: "Trips", createdAt: Date(timeIntervalSince1970: 1_725_000_000))
        let currentProjection = LockIsolated(projection(albums: [album], revision: 1))
        let preferencesClient = makePreferencesClient(
            save: { _, _, _, _ in throw MediaGridPreferencesError.writeFailed },
            prune: { _, _, _ in true },
        )
        let store = withDependencies {
            $0.mediaLibrary.collections.currentSession = { session }
            $0.mediaLibrary.collections.revision = { currentProjection.value.revision }
            $0.mediaLibrary.collections.load = { _ in currentProjection.value }
            $0.mediaLibrary.gridPreferences = preferencesClient
        } operation: {
            Store(
                initialState: MediaCollectionsFeature.State(
                    session: session,
                    projection: currentProjection.value,
                ),
            ) {
                MediaCollectionsFeature()
            }
        }

        let albumPreferences = MediaGridPreferences.defaults(for: .album(albumID))
        await store.send(.gridPreferencesLoaded(
            session,
            loadID: 0,
            epoch: 1,
            result: .success([.album(albumID): albumPreferences]),
        ))
        .finish()
        await store.send(.gridPreferenceChanged(
            session,
            destination: .album(albumID),
            preferences: albumPreferences.updatingDensity(to: .large),
        ))
        .finish()
        #expect(store.withState { !$0.pendingGridPreferencesSaveAlerts.isEmpty })

        currentProjection.withValue { $0 = projection(albums: [], revision: 2) }
        await store.send(.retry(session: session)).finish()

        let stateAfterInvalidation = store.withState { $0 }
        #expect(stateAfterInvalidation.gridPreferences[.album(albumID)] == nil)
        #expect(stateAfterInvalidation.pendingGridPreferencesSaveAlerts.isEmpty)
    }
}

@MainActor
private func makeStore(
    session: CollectionSession,
    preferencesClient: MediaGridPreferencesClient,
    currentSession: @escaping @Sendable () -> CollectionSession?,
) -> StoreOf<MediaCollectionsFeature> {
    withDependencies {
        $0.mediaLibrary.collections.currentSession = currentSession
        $0.mediaLibrary.gridPreferences = preferencesClient
    } operation: {
        Store(initialState: MediaCollectionsFeature.State(session: session)) {
            MediaCollectionsFeature()
        }
    }
}

private func makePreferencesClient(
    save: @escaping @Sendable (
        MediaGridPreferences,
        MediaGridDestination,
        UInt64,
        UInt64,
    ) async throws -> Bool,
    prune: @escaping @Sendable (UUID, UInt64, UInt64) async throws -> Bool = { _, _, _ in true },
) -> MediaGridPreferencesClient {
    MediaGridPreferencesClient(
        isEnabled: true,
        beginSession: { 1 },
        endSession: { _ in },
        load: { _ in [:] },
        save: save,
        prune: prune,
        clearAll: {},
    )
}

private func projection(albums: [Album], revision: UInt64) -> CollectionProjection {
    var contents = AlbumContents()
    contents.albums = albums
    return CollectionProjection(
        library: .init(assets: [], pendingDuplicateDecisions: [], recoveredIngestionIDs: []),
        contents: contents,
        revision: revision,
    )
}
