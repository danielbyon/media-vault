//
//  MediaGridPreferencesStoreTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import ConcurrencyExtras
import Darwin
import Foundation
import Testing
@testable import MediaLibrary

@Suite("Media grid preference storage")
struct MediaGridPreferencesStoreTests {
    @Test("A fresh session prunes preferences for albums removed before Lock")
    @MainActor
    func freshSessionPrunesPreferencesForMissingAlbums() async {
        let session = CollectionSession(id: UUID())
        let deletedAlbumID = UUID()
        let albumPreferences = MediaGridPreferences.defaults(for: .album(deletedAlbumID))
        let prunedAlbumIDs = LockIsolated<[UUID]>([])
        let preferencesClient = MediaGridPreferencesClient(
            isEnabled: true,
            beginSession: { 1 },
            endSession: { _ in },
            load: { _ in [.album(deletedAlbumID): albumPreferences] },
            save: { _, _, _, _ in true },
            prune: { albumID, _, _ in
                prunedAlbumIDs.withValue { $0.append(albumID) }
                return true
            },
            clearAll: {},
        )
        let projection = CollectionProjection(
            library: .init(assets: [], pendingDuplicateDecisions: [], recoveredIngestionIDs: []),
            contents: AlbumContents(),
            revision: 1,
        )
        let store = Store(initialState: MediaCollectionsFeature.State(session: session)) {
            MediaCollectionsFeature()
        } withDependencies: {
            $0.mediaLibrary.collections.currentSession = { session }
            $0.mediaLibrary.collections.revision = { projection.revision }
            $0.mediaLibrary.collections.load = { _ in projection }
            $0.mediaLibrary.gridPreferences = preferencesClient
        }
        await store.send(.retry(session: session)).finish()
        #expect(store.state.projection == projection)

        await store.send(.gridPreferencesLoaded(
            session,
            loadID: 0,
            epoch: 1,
            result: .success([.album(deletedAlbumID): albumPreferences]),
        ))
        .finish()

        #expect(prunedAlbumIDs.value == [deletedAlbumID])
        #expect(store.state.gridPreferences[.album(deletedAlbumID)] == nil)
    }

    @Test("Ending a collection session invalidates its loaded preference epoch")
    @MainActor
    func endingCollectionSessionUsesItsPreferenceEpoch() async {
        let session = CollectionSession(id: UUID())
        let activeSession = LockIsolated<CollectionSession?>(session)
        let endedEpochs = LockIsolated<[UInt64]>([])
        let preferencesClient = MediaGridPreferencesClient(
            isEnabled: true,
            beginSession: { 42 },
            endSession: { epoch in endedEpochs.withValue { $0.append(epoch) } },
            load: { _ in [:] },
            save: { _, _, _, _ in true },
            prune: { _, _, _ in true },
            clearAll: {},
        )
        let store = TestStore(initialState: MediaCollectionsFeature.State(session: session)) {
            MediaCollectionsFeature()
        } withDependencies: {
            $0.mediaLibrary.collections.currentSession = { activeSession.value }
            $0.mediaLibrary.gridPreferences = preferencesClient
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.gridPreferencesLoaded(
            session,
            loadID: 0,
            epoch: 42,
            result: .success([:]),
        ))
        .finish()
        activeSession.withValue { $0 = nil }

        await store.send(.observationEnded(session)).finish()

        #expect(endedEpochs.value == [42])
    }

    @Test("Destination preferences persist independently in a protected local file")
    func preferencesSurviveReloadAndHaveVaultProtection() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let albumID = UUID()
        let store = MediaGridPreferencesStore(directoryURL: directory)
        let epoch = try #require(await store.beginSession())
        #expect(try await loadPreferences(from: store, epoch: epoch).isEmpty)

        try await store.save(
            .init(density: .compact, sortField: .dateCaptured, sortDirection: .oldestFirst),
            for: .library,
            epoch: epoch,
            version: 1,
        )
        try await store.save(
            .init(density: .large, sortField: .dateAddedToAlbum, sortDirection: .newestFirst),
            for: .album(albumID),
            epoch: epoch,
            version: 2,
        )

        let reloaded = MediaGridPreferencesStore(directoryURL: directory)
        let reloadedEpoch = try #require(await reloaded.beginSession())
        let values = try await loadPreferences(from: reloaded, epoch: reloadedEpoch)
        #expect(values[.library] == .init(density: .compact, sortField: .dateCaptured, sortDirection: .oldestFirst))
        #expect(values[.album(albumID)] == .init(
            density: .large,
            sortField: .dateAddedToAlbum,
            sortDirection: .newestFirst,
        ))
        #expect(values[.favorites] == nil)

        let directoryProtection = try FileManager.default.attributesOfItem(atPath: directory.path)[.protectionKey]
        let fileURL = directory.appendingPathComponent("grid-preferences.plist")
        let fileProtection = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.protectionKey]
        let directoryBackup = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        let fileBackup = try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #if targetEnvironment(simulator)
        #expect((directoryProtection as? FileProtectionType).map { $0 == .complete } ?? true)
        #expect((fileProtection as? FileProtectionType).map { $0 == .complete } ?? true)
        #else
        #expect((directoryProtection as? FileProtectionType) == .complete)
        #expect((fileProtection as? FileProtectionType) == .complete)
        #endif
        #expect(directoryBackup == true)
        #expect(fileBackup == true)
    }

    @Test("Atomic preference publication preserves vault protection attributes")
    func atomicPublicationPreservesVaultProtection() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = MediaGridPreferencesStore(directoryURL: directory)
        let epoch = try #require(await store.beginSession())
        #expect(try await store.load(epoch: epoch) == [:])
        let fileURL = directory.appendingPathComponent("grid-preferences.plist")

        func expectProtectedArchive() throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            #if targetEnvironment(simulator)
            #expect((attributes[.protectionKey] as? FileProtectionType).map { $0 == .complete } ?? true)
            #else
            #expect((attributes[.protectionKey] as? FileProtectionType) == .complete)
            #endif
            let isExcludedFromBackup = try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
                .isExcludedFromBackup
            #expect(isExcludedFromBackup == true)
        }

        let firstPreferences = MediaGridPreferences(
            density: .compact,
            sortField: .dateCaptured,
            sortDirection: .oldestFirst,
        )
        let didSaveInitialPreferences = try await store.save(
            firstPreferences,
            for: .library,
            epoch: epoch,
            version: 1,
        )
        try #require(didSaveInitialPreferences)
        try expectProtectedArchive()
        let initialArchive = try Data(contentsOf: fileURL)

        let replacementPreferences = MediaGridPreferences(
            density: .large,
            sortField: .dateCaptured,
            sortDirection: .oldestFirst,
        )
        let didSaveReplacementPreferences = try await store.save(
            replacementPreferences,
            for: .library,
            epoch: epoch,
            version: 2,
        )
        try #require(didSaveReplacementPreferences)
        try expectProtectedArchive()
        let replacementArchive = try Data(contentsOf: fileURL)
        try #require(initialArchive != replacementArchive)
        #expect(try await store.load(epoch: epoch)?[.library] == replacementPreferences)
    }

    @Test("Preference changes save under the requested destination")
    @MainActor
    func preferenceChangesUseTheirDestination() async {
        let session = CollectionSession(id: UUID())
        let saved = LockIsolated<[(MediaGridDestination, MediaGridPreferences)]>([])
        let preferencesClient = MediaGridPreferencesClient(
            isEnabled: true,
            beginSession: { 1 },
            endSession: { _ in },
            load: { _ in [:] },
            save: { preferences, destination, _, _ in
                saved.withValue { $0.append((destination, preferences)) }
                return true
            },
            prune: { _, _, _ in true },
            clearAll: {},
        )
        let store = Store(initialState: MediaCollectionsFeature.State(session: session)) {
            MediaCollectionsFeature()
        } withDependencies: {
            $0.mediaLibrary.collections.currentSession = { session }
            $0.mediaLibrary.gridPreferences = preferencesClient
        }
        await store.send(.gridPreferencesLoaded(
            session,
            loadID: 0,
            epoch: 1,
            result: .success([:]),
        ))
        .finish()

        let changes: [(MediaGridDestination, MediaGridPreferences)] = [
            (.library, .init(density: .compact, sortField: .dateCaptured, sortDirection: .oldestFirst)),
            (.favorites, .init(density: .small, sortField: .dateAdded, sortDirection: .newestFirst)),
            (.album(UUID()), .init(density: .large, sortField: .dateAddedToAlbum, sortDirection: .oldestFirst)),
        ]
        for (destination, preferences) in changes {
            await store.send(.gridPreferenceChanged(
                session,
                destination: destination,
                preferences: preferences,
            ))
            .finish()
            #expect(store.state.gridPreferences[destination] == preferences)
        }

        #expect(saved.withValue { $0.map(\.0) } == changes.map(\.0))
        #expect(saved.withValue { $0.map(\.1) } == changes.map(\.1))
    }

    @Test("A stale save cannot recreate a deleted album preference")
    func staleSaveAfterDeletionIsIgnored() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MediaGridPreferencesStore(directoryURL: directory)
        let albumID = UUID()
        let epoch = try #require(await store.beginSession())
        _ = try await loadPreferences(from: store, epoch: epoch)

        try await store.save(
            .init(density: .small, sortField: .dateAddedToAlbum, sortDirection: .newestFirst),
            for: .album(albumID),
            epoch: epoch,
            version: 1,
        )
        try await store.prune(albumID: albumID, epoch: epoch, version: 2)
        let applied = try await store.save(
            .init(density: .compact, sortField: .dateCaptured, sortDirection: .oldestFirst),
            for: .album(albumID),
            epoch: epoch,
            version: 1,
        )

        #expect(!applied)
        #expect(try await loadPreferences(from: store, epoch: epoch)[.album(albumID)] == nil)
    }

    @Test("A stale save cannot restore preferences cleared for vault reset")
    func clearingRejectsOlderWrites() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MediaGridPreferencesStore(directoryURL: directory)
        let epoch = try #require(await store.beginSession())
        _ = try await loadPreferences(from: store, epoch: epoch)
        try await store.save(.defaults(for: .library), for: .library, epoch: epoch, version: 1)
        try await store.clearAll()

        let applied = try await store.save(.defaults(for: .library), for: .library, epoch: epoch, version: 2)

        #expect(!applied)
        let clearedEpoch = try #require(await store.beginSession())
        #expect(try await loadPreferences(from: store, epoch: clearedEpoch).isEmpty)
        #expect(!FileManager.default
            .fileExists(atPath: directory.appendingPathComponent("grid-preferences.plist").path))
    }

    @Test("A late lock clear cannot invalidate a reauthenticated preference session")
    func lateLockClearDoesNotInvalidateReauthenticatedSession() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MediaGridPreferencesStore(directoryURL: directory)
        let previousEpoch = try #require(await store.beginSession())
        _ = try await loadPreferences(from: store, epoch: previousEpoch)

        let currentEpoch = try #require(await store.beginSession())
        _ = try await loadPreferences(from: store, epoch: currentEpoch)

        // A lock effect queued for the previous session must not clear the new one.
        await store.endSession(epoch: previousEpoch)
        _ = try await loadPreferences(from: store, epoch: currentEpoch)

        let preferences = MediaGridPreferences(
            density: .compact,
            sortField: .dateCaptured,
            sortDirection: .oldestFirst,
        )
        let didSave = try await store.save(
            preferences,
            for: .library,
            epoch: currentEpoch,
            version: 1,
        )

        #expect(didSave)
        #expect(try await loadPreferences(from: store, epoch: currentEpoch)[.library] == preferences)
        #expect(previousEpoch < currentEpoch)
    }

    @Test("A canceled pending session start does not advance the preference epoch")
    func canceledPendingSessionStartDoesNotAdvanceEpoch() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MediaGridPreferencesStore(directoryURL: directory)
        let initialEpoch = try #require(await store.beginSession())
        let gate = PreferenceOperationGate()
        let pendingStart = Task {
            await gate.pause()
            return await store.beginSession()
        }
        await gate.waitUntilPaused()

        pendingStart.cancel()
        await gate.resume()

        let canceledEpoch = await pendingStart.value
        #expect(canceledEpoch == nil)
        let nextEpoch = try #require(await store.beginSession())
        #expect(nextEpoch == initialEpoch + 1)
    }

    @Test("A canceled stale load cannot poison a reauthenticated preference session")
    func canceledStaleLoadDoesNotPoisonReauthenticatedSession() async throws {
        let temporaryRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let directory = temporaryRoot.appendingPathComponent("preferences", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = MediaGridPreferencesStore(directoryURL: directory)
        let previousEpoch = try #require(await store.beginSession())
        _ = try await loadPreferences(from: store, epoch: previousEpoch)

        let gate = PreferenceOperationGate()
        let pendingLoad = Task<Void, Never> {
            await gate.pause()
            _ = try? await store.load(epoch: previousEpoch)
        }
        await gate.waitUntilPaused()

        let currentEpoch = try #require(await store.beginSession())
        _ = try await loadPreferences(from: store, epoch: currentEpoch)
        let displacedDirectory = temporaryRoot.appendingPathComponent("saved-preferences", isDirectory: true)
        try FileManager.default.moveItem(at: directory, to: displacedDirectory)
        let unreadableSentinel = Data("unavailable".utf8)
        #expect(FileManager.default.createFile(atPath: directory.path, contents: unreadableSentinel))

        pendingLoad.cancel()
        await gate.resume()
        await pendingLoad.value
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: displacedDirectory, to: directory)

        let didSave = try await store.save(
            .defaults(for: .library),
            for: .library,
            epoch: currentEpoch,
            version: 1,
        )
        #expect(didSave)
        #expect(previousEpoch < currentEpoch)
    }

    @Test("Malformed preferences remain untouched until an explicit replacement")
    func malformedFileIsNotSilentlyReplaced() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("grid-preferences.plist")
        let malformed = Data([0xff, 0x00, 0xa5])
        try malformed.write(to: fileURL)
        let store = MediaGridPreferencesStore(directoryURL: directory)
        let epoch = try #require(await store.beginSession())

        await #expect(throws: MediaGridPreferencesError.malformed) {
            try await store.load(epoch: epoch)
        }

        #expect(try Data(contentsOf: fileURL) == malformed)
        try await store.save(.defaults(for: .library), for: .library, epoch: epoch, version: 1)
        #expect(try await loadPreferences(from: store, epoch: epoch)[.library] == .defaults(for: .library))
    }

    @Test("A failed newer save rejects an older save delayed before storage admission")
    func failedNewerSaveRejectsDelayedOlderSave() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let initial = MediaGridPreferences.defaults(for: .library)
        let initialStore = MediaGridPreferencesStore(directoryURL: directory)
        let initialEpoch = try #require(await initialStore.beginSession())
        _ = try await loadPreferences(from: initialStore, epoch: initialEpoch)
        _ = try await initialStore.save(initial, for: .library, epoch: initialEpoch, version: 1)
        let archiveURL = directory.appendingPathComponent("grid-preferences.plist")
        let archiveBeforeFailure = try Data(contentsOf: archiveURL)

        let replacementCalls = LockIsolated(0)
        let store = MediaGridPreferencesStore(
            directoryURL: directory,
            replaceFile: { source, destination in
                let attempt = replacementCalls.withValue { count in
                    count += 1
                    return count
                }
                guard attempt > 1 else {
                    throw MediaGridPreferencesError.writeFailed
                }

                let result = source.path.withCString { sourcePath in
                    destination.path.withCString { destinationPath in
                        Darwin.rename(sourcePath, destinationPath)
                    }
                }
                guard result == 0 else {
                    throw MediaGridPreferencesError.writeFailed
                }
            },
        )
        let epoch = try #require(await store.beginSession())
        _ = try await loadPreferences(from: store, epoch: epoch)

        let gate = PreferenceOperationGate()
        let olderPreferences = initial.updatingDensity(to: .compact)
        let olderSave = Task {
            await gate.pause()
            return try await store.save(olderPreferences, for: .library, epoch: epoch, version: 2)
        }
        await gate.waitUntilPaused()

        var newerSaveFailed = false
        do {
            _ = try await store.save(initial.updatingDensity(to: .large), for: .library, epoch: epoch, version: 3)
        } catch let error as MediaGridPreferencesError {
            newerSaveFailed = error == .writeFailed
        }

        await gate.resume()
        let olderSaveWasAccepted = try await olderSave.value

        #expect(newerSaveFailed)
        #expect(!olderSaveWasAccepted)
        #expect(try Data(contentsOf: archiveURL) == archiveBeforeFailure)
        #expect(try await loadPreferences(from: store, epoch: epoch)[.library] == initial)

        let retryPreferences = initial.updatingDensity(to: .small)
        let retrySucceeded = try await store.save(
            retryPreferences,
            for: .library,
            epoch: epoch,
            version: 4,
        )
        #expect(retrySucceeded)
        #expect(try await loadPreferences(from: store, epoch: epoch)[.library] == retryPreferences)
        #expect(try Data(contentsOf: archiveURL) != archiveBeforeFailure)
    }

    @Test("Unavailable protected storage does not overwrite the existing archive")
    func transientReadFailureDoesNotReplacePreferences() async throws {
        let temporaryRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let directory = temporaryRoot.appendingPathComponent("preferences", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = MediaGridPreferencesStore(directoryURL: directory)
        let epoch = try #require(await store.beginSession())
        _ = try await loadPreferences(from: store, epoch: epoch)
        try await store.save(.defaults(for: .library), for: .library, epoch: epoch, version: 1)
        let expectedArchive = try Data(contentsOf: directory.appendingPathComponent("grid-preferences.plist"))

        let displacedDirectory = temporaryRoot.appendingPathComponent("saved-preferences", isDirectory: true)
        try FileManager.default.moveItem(at: directory, to: displacedDirectory)
        let unreadableSentinel = Data("unavailable".utf8)
        #expect(FileManager.default.createFile(atPath: directory.path, contents: unreadableSentinel))

        await #expect(throws: MediaGridPreferencesError.unavailable) {
            try await store.load(epoch: epoch)
        }
        await #expect(throws: MediaGridPreferencesError.unavailable) {
            try await store.save(.defaults(for: .favorites), for: .favorites, epoch: epoch, version: 2)
        }

        #expect(try Data(contentsOf: displacedDirectory.appendingPathComponent("grid-preferences.plist")) ==
            expectedArchive)
        #expect(try Data(contentsOf: directory) == unreadableSentinel)
    }
}

private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default
        .temporaryDirectory
        .appendingPathComponent("media-grid-preferences-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func loadPreferences(
    from store: MediaGridPreferencesStore,
    epoch: UInt64,
) async throws -> [MediaGridDestination: MediaGridPreferences] {
    try #require(await store.load(epoch: epoch))
}

private actor PreferenceOperationGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var waitingContinuation: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            waitingContinuation?.resume()
            waitingContinuation = nil
        }
    }

    func waitUntilPaused() async {
        guard continuation == nil else {
            return
        }

        await withCheckedContinuation { waitingContinuation in
            self.waitingContinuation = waitingContinuation
        }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}
