//
//  AuthenticatedCollectionTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import ConcurrencyExtras
import Dependencies
import Foundation
import Testing
import VaultFeature
@testable import MediaLibrary

@Suite("Authenticated collection projection")
@MainActor
struct AuthenticatedCollectionTests {
    @Test("Reauthentication requires a new recovered read and rejects edits from the previous presentation")
    func currentSessionRead() async throws {
        let fixture = CollectionFixture()
        let first = Self.asset(1)
        let second = Self.asset(2)
        let store = fixture.store(retaining: first)
        var reads = fixture.reads.makeAsyncIterator()

        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        #expect(store.state.shell.library.assets.isEmpty)
        #expect(store.state.shell.collections.projection == nil)
        await store.receive(.shell(.collections(.changed(session, 0))))
        let initialRead = try #require(await reads.next())
        let firstProjection = Self.projection(first)
        initialRead.resume(returning: firstProjection)
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(firstProjection)))))
        #expect(store.state.shell.library.assets == [first])
        #expect(store.state.shell.collections.projection == firstProjection)

        await store.send(.lock)
        #expect(fixture.active.value == nil)
        #expect(store.state.shell.collections == .init())
        #expect(store.state.shell.library.assets == [first])
        let oldEdit = VaultFeature.Action.shell(.collections(.submit(
            .setFavorite(assetID: first.id, value: false),
            session: session,
            revision: 0,
            readID: 1,
        )))
        await store.send(oldEdit)
        await fixture.unlock(store)
        let nextSession = try #require(store.state.shell.collections.session)
        #expect(nextSession != session)
        #expect(store.state.shell.library.assets.isEmpty)
        await store.receive(.shell(.collections(.changed(nextSession, 0))))
        let nextRead = try #require(await reads.next())
        await store.send(.shell(.collections(.loaded(session, readID: 1, .success(firstProjection)))))
        #expect(store.state.shell.collections.projection == nil)
        nextRead.resume(throwing: MediaLibraryStoreError.unavailable)
        await store.receive(.shell(.collections(.loaded(nextSession, readID: 1, .failure(.unavailable)))))
        #expect(store.state.shell.library.assets.isEmpty)
        #expect(store.state.shell.collections.failed)

        let library = MediaLibrarySnapshot(assets: [second])
        await store.send(.shell(.collections(.retry(session: nextSession))))
        let partialRead = try #require(await reads.next())
        partialRead.resume(throwing: CollectionProjectionFailure.organizationUnavailable(
            library: library,
            revision: 0,
            recoveryFiltered: true,
        ))
        await store.receive(.shell(.collections(.organizationUnavailable(
            nextSession,
            readID: 2,
            library: library,
            revision: 0,
            recoveryFiltered: true,
        ))))
        #expect(store.state.shell.library.assets == [second])
        #expect(store.state.shell.collections.failed)
        #expect(store.state.shell.collections.projection == nil)
        let command = CollectionCommand.setFavorite(assetID: second.id, value: false)
        await store.send(.shell(.collections(.submit(command, session: nextSession, revision: 0, readID: 2))))
        #expect(fixture.applied.value.isEmpty)

        await store.send(.shell(.collections(.retry(session: nextSession))))
        let retryRead = try #require(await reads.next())
        let fresh = Self.projection(second)
        retryRead.resume(returning: fresh)
        await store.receive(.shell(.collections(.loaded(nextSession, readID: 3, .success(fresh)))))
        await store.send(oldEdit)
        await store.send(.shell(.collections(.submit(command, session: nextSession, revision: 0, readID: 2))))
        await store.send(.shell(.collections(.submit(
            .setFavorite(assetID: first.id, value: true),
            session: nextSession,
            revision: 0,
            readID: 3,
        ))))
        #expect(fixture.applied.value.isEmpty)
        #expect(store.state.shell.collections.editID == 0)
        #expect(!store.state.shell.collections.isSaving)
        await store.send(.shell(.collections(.submit(command, session: nextSession, revision: 0, readID: 3))))
        await store.receive(.shell(.collections(.editCompleted(nextSession, editID: 1, succeeded: true))))
        #expect(fixture.applied.value == [command])
        #expect(store.state.shell.collections.editID == 1)
        #expect(!store.state.shell.collections.editFailed)
        fixture.failWrites.setValue(true)
        await store.send(.shell(.collections(.submit(command, session: nextSession, revision: 0, readID: 3))))
        await store.receive(.shell(.collections(.editCompleted(nextSession, editID: 2, succeeded: false))))
        await store.send(.shell(.collections(.editCompleted(nextSession, editID: 1, succeeded: true))))
        await store.send(.shell(.collections(.submit(command, session: nextSession, revision: 0, readID: 2))))
        #expect(store.state.shell.collections.editID == 2)
        #expect(store.state.shell.collections.editFailed)
        #expect(fixture.applied.value == [command])
        await store.send(.lock)
        await store.finish()
    }

    @Test("The shell refreshes on durable changes and publishes only the newest complete read")
    func overlappingReads() async throws {
        let fixture = CollectionFixture()
        let oldAsset = Self.asset(1)
        let newAsset = Self.asset(2)
        let store = fixture.store(retaining: oldAsset)
        var reads = fixture.reads.makeAsyncIterator()
        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        await store.receive(.shell(.collections(.changed(session, 0))))
        let initial = try #require(await reads.next())
        let old = Self.projection(oldAsset)
        initial.resume(returning: old)
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(old)))))

        await store.send(.shell(.tabSelected(.browser)))
        fixture.change(to: 1)
        await store.receive(.shell(.collections(.changed(session, 1))))
        let delayed = try #require(await reads.next())
        fixture.change(to: 2)
        await store.receive(.shell(.collections(.changed(session, 2))))
        let latest = try #require(await reads.next())
        let fresh = Self.projection(newAsset, revision: 2)
        latest.resume(returning: fresh)
        await store.receive(.shell(.collections(.loaded(session, readID: 3, .success(fresh)))))
        delayed.resume(returning: old)
        // Queued callbacks can still arrive after the writer and the newer read have finished.
        await store.send(.shell(.collections(.loaded(session, readID: 2, .success(old)))))
        await store.send(.shell(.collections(.loaded(session, readID: 2, .failure(.unavailable)))))
        await store.send(.shell(.collections(.organizationUnavailable(
            session,
            readID: 2,
            library: old.library,
            revision: 1,
            recoveryFiltered: true,
        ))))
        await store.send(.shell(.library(.librarySnapshotLoadCompleted(generation: 0, result: .success(old.library)))))
        await store.send(.shell(.library(.importOutcomeCompleted(
            generation: 0,
            result: .success(.imported(oldAsset)),
        ))))
        await store.send(.shell(.library(.duplicateDecisionCompleted(
            id: UUID(),
            generation: 0,
            result: .success(.imported(oldAsset)),
        ))))
        #expect(store.state.shell.collections.projection == fresh)
        #expect(store.state.shell.library.assets == [newAsset])
        #expect(store.state.shell.collections.readID == 3)

        // A change can precede delivery of the stream event to the reducer.
        fixture.watermark.setValue(3)
        await store.send(.shell(.collections(.submit(
            .setFavorite(assetID: newAsset.id, value: false),
            session: session,
            revision: 2,
            readID: 3,
        ))))
        let refresh = try #require(await reads.next())
        #expect(fixture.applied.value.isEmpty)
        #expect(store.state.shell.collections.projection == nil)
        refresh.resume(throwing: MediaLibraryStoreError.unavailable)
        await store.receive(.shell(.collections(.loaded(session, readID: 4, .failure(.unavailable)))))
        #expect(store.state.shell.library.assets.isEmpty)
        #expect(store.state.shell.collections.failed)
        await store.send(.lock)
        await store.finish()
    }

    @Test("A completed read is compared with the writer before the revision notification arrives")
    func revisionAdvancedDuringRead() async throws {
        let fixture = CollectionFixture()
        let first = Self.asset(1)
        let second = Self.asset(2)
        let store = fixture.store(retaining: first)
        var reads = fixture.reads.makeAsyncIterator()
        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        await store.receive(.shell(.collections(.changed(session, 0))))
        let initialRead = try #require(await reads.next())
        fixture.watermark.setValue(1)
        let stale = Self.projection(first)
        initialRead.resume(returning: stale)
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(stale)))))
        #expect(store.state.shell.library.assets.isEmpty)
        #expect(store.state.shell.collections.projection == nil)
        let replacement = try #require(await reads.next())

        // A reader waiting for the store gate may observe a newer completed write.
        fixture.watermark.setValue(2)
        let fresh = Self.projection(second, revision: 2)
        replacement.resume(returning: fresh)
        await store.receive(.shell(.collections(.loaded(session, readID: 2, .success(fresh)))))
        #expect(store.state.shell.library.assets == [second])
        #expect(store.state.shell.collections.projection == fresh)
        await store.send(.lock)
        await store.finish()
    }

    @Test("Accepted collection projections distinguish temporary gaps from canonical removals")
    func viewerCanonicalRemoval() async throws {
        let fixture = CollectionFixture()
        let first = Self.asset(1)
        let neighbor = Self.asset(2)
        let newcomer = Self.asset(3)
        let store = fixture.store(retaining: first)
        store.dependencies.uuid = .constant(newcomer.id)
        var reads = fixture.reads.makeAsyncIterator()
        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        let entry = MediaViewerEntry(destination: .library, session: session, anchor: .init(
            assetID: first.id,
            screenY: 24,
            orderedIDs: [first.id, neighbor.id],
        ))
        let initial = CollectionProjection(library: .init(assets: [first, neighbor]), contents: .init(), revision: 0)
        await store.receive(.shell(.collections(.changed(session, 0))))
        try #require(await reads.next()).resume(returning: initial)
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(initial)))))
        await store.send(.shell(.viewerOpened(entry)))
        #expect(store.state.shell.viewer?.currentID == first.id)

        let gap = CollectionProjection(library: .init(
            assets: [newcomer, neighbor],
            pendingDuplicateDecisions: [],
            recoveredIngestionIDs: [],
            committedAssetIDs: [first.id, newcomer.id, neighbor.id],
        ), contents: .init(), revision: 1)
        let removed = CollectionProjection(library: .init(
            assets: [newcomer, neighbor],
            pendingDuplicateDecisions: [],
            recoveredIngestionIDs: [],
            committedAssetIDs: [newcomer.id, neighbor.id],
        ), contents: .init(), revision: 2)
        let final = CollectionProjection(library: .init(
            assets: [newcomer],
            pendingDuplicateDecisions: [],
            recoveredIngestionIDs: [],
            committedAssetIDs: [newcomer.id],
        ), contents: .init(), revision: 3)
        let transitions: [(CollectionProjection, UUID?, [UUID]?)] = [
            (gap, first.id, [first.id, neighbor.id]),
            (removed, neighbor.id, [neighbor.id]),
            (final, nil, nil),
        ]
        for (projection, selectedID, pages) in transitions {
            fixture.change(to: projection.revision)
            await store.receive(.shell(.collections(.changed(session, projection.revision))))
            let read = try #require(await reads.next())
            let readID = projection.revision + 1
            if projection.revision == gap.revision {
                await store.send(.shell(.collections(.loaded(session, readID: 1, .success(final)))))
                #expect(store.state.shell.viewer?.currentID == first.id)
                #expect(store.state.shell.viewer?.pageIDs == [first.id, neighbor.id])
            }
            if projection.revision == removed.revision {
                read.resume(throwing: CollectionProjectionFailure.organizationUnavailable(
                    library: projection.library,
                    revision: projection.revision,
                    recoveryFiltered: false,
                ))
                await store.receive(.shell(.collections(.organizationUnavailable(
                    session,
                    readID: readID,
                    library: projection.library,
                    revision: projection.revision,
                    recoveryFiltered: false,
                ))))
                let accepted = MediaCollectionsFeature.viewerLibrary(in: store.state.shell.collections.readState)
                #expect(accepted == projection.library)
            } else {
                read.resume(returning: projection)
                await store.receive(.shell(.collections(.loaded(session, readID: readID, .success(projection)))))
                #expect(store.state.shell.collections.projection == projection)
            }
            #expect(store.state.shell.viewer?.currentID == selectedID)
            #expect(store.state.shell.viewer?.pageIDs == pages)
        }
        #expect(store.state.shell.viewerReturnEntry == entry)
        await store.send(.lock)
        await store.finish()
    }

    private static func asset(_ index: Int) -> MediaAsset {
        MediaAsset(id: UUID(), kind: .stillImage, importedAt: Date(timeIntervalSince1970: Double(index)), resources: [])
    }

    private static func projection(_ asset: MediaAsset, revision: UInt64 = 0) -> CollectionProjection {
        var contents = AlbumContents()
        contents.favoriteIDs = [asset.id]
        return .init(library: .init(assets: [asset]), contents: contents, revision: revision)
    }
}

private final class CollectionFixture: Sendable {
    typealias Read = CheckedContinuation<CollectionProjection, any Error>
    let (reads, pendingRead) = AsyncStream<Read>.makeStream()
    let active = LockIsolated<CollectionSession?>(nil)
    let watermark = LockIsolated<UInt64>(0)
    let failWrites = LockIsolated(false)
    let applied = LockIsolated<[CollectionCommand]>([])
    let observer = LockIsolated<AsyncStream<UInt64>.Continuation?>(nil)

    @MainActor
    func store(retaining asset: MediaAsset) -> TestStoreOf<VaultFeature> {
        var state = VaultFeature.State(phase: .locked, configuredKind: .password)
        state.shell.library.assets = [asset]
        let store = TestStore(initialState: state) {
            VaultFeature()
        } withDependencies: {
            $0.mediaLibrary.collections = self.client
            $0.vaultCredential.verify = { _ in .succeeded }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        return store
    }

    @MainActor
    func unlock(_ store: TestStoreOf<VaultFeature>) async {
        await store.send(.beginAuthentication)
        await store.send(.authenticationCredentialChanged("password"))
        await store.send(.submitAuthentication)
        await store.receive(.authenticationCompleted(
            sessionGeneration: store.state.sessionGeneration,
            requestGeneration: store.state.authenticationRequestGeneration,
            result: .succeeded,
        ))
    }

    func change(to revision: UInt64) {
        watermark.setValue(revision)
        observer.value?.yield(revision)
    }

    var client: MediaCollectionsClient {
        .init(
            beginSession: {
                let session = CollectionSession(id: UUID())
                self.active.setValue(session)
                return session
            },
            endSession: {
                self.active.setValue(nil)
                self.observer.value?.finish()
            },
            currentSession: { self.active.value },
            load: { _ in
                try await withCheckedThrowingContinuation { continuation in
                    self.pendingRead.yield(continuation)
                }
            },
            apply: { command, _, _ in
                if self.failWrites.value {
                    throw MediaLibraryStoreError.unavailable
                }
                self.applied.withValue { $0.append(command) }
            },
            changes: { _ in
                let (stream, continuation) = AsyncStream<UInt64>.makeStream()
                self.observer.setValue(continuation)
                continuation.yield(self.watermark.value)
                return stream
            },
            revision: { self.watermark.value },
        )
    }
}
