//
//  CollectionRefreshRegressionTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import ConcurrencyExtras
import Foundation
import Testing
import VaultFeature
@testable import MediaLibrary

@Suite("Library feedback and resources during collection refresh")
@MainActor
struct CollectionRefreshRegressionTests {
    @Test("Recovered import failure is reconciled in either callback order", arguments: [false, true])
    func recoveredImportFailureReconcilesInEitherOrder(completionFirst: Bool) async {
        let fixture = Fixture()
        let ingestionID = UUID()
        fixture.recoveredIngestionIDs.setValue([ingestionID])
        let store = fixture.store()
        let failure = VaultShellFeature.Action.library(.acceptedImportFailed(
            generation: 0,
            ingestionID: ingestionID,
            error: .persistenceFailed,
        ))
        let refresh = VaultShellFeature.Action.collections(.retry(session: fixture.session))

        if completionFirst {
            await store.send(failure).finish()
            #expect(store.library.error == .importFailed)
            await store.send(refresh).finish()
        } else {
            await store.send(refresh).finish()
            #expect(store.library.error == nil)
            await store.send(failure).finish()
        }

        #expect(!store.library.collectionReadUnavailable)
        #expect(store.library.error == nil)
    }

    @Test("Recovery of a different ingestion preserves the current import error")
    func recoveryOfDifferentIngestionPreservesImportError() async {
        let fixture = Fixture()
        let failedID = UUID()
        fixture.recoveredIngestionIDs.setValue([UUID()])
        let store = fixture.store()

        await store.send(.library(.acceptedImportFailed(
            generation: 0,
            ingestionID: failedID,
            error: .persistenceFailed,
        )))
        .finish()
        await store.send(.collections(.retry(session: fixture.session))).finish()

        #expect(store.library.error == .importFailed)
    }

    @Test("Recovered import callback preserves quota feedback from another operation")
    func recoveredImportCallbackPreservesQuotaFeedback() async {
        let fixture = Fixture()
        let ingestionID = UUID()
        fixture.recoveredIngestionIDs.setValue([ingestionID])
        let store = fixture.store()

        await store.send(.library(.importOutcomeCompleted(
            generation: 0,
            result: .failure(.assetLimitReached),
        )))
        .finish()
        await store.send(.collections(.retry(session: fixture.session))).finish()
        await store.send(.library(.acceptedImportFailed(
            generation: 0,
            ingestionID: ingestionID,
            error: .persistenceFailed,
        )))
        .finish()

        #expect(store.library.error == .assetLimitReached)
    }

    @Test("Failed coordinated recovery does not reconcile accepted import feedback")
    func failedRecoveryKeepsAcceptedImportFeedback() async {
        let fixture = Fixture()
        fixture.failRead.setValue(true)
        let store = fixture.store()

        await store.send(.collections(.retry(session: fixture.session))).finish()
        await store.send(.library(.acceptedImportFailed(
            generation: 0,
            ingestionID: UUID(),
            error: .persistenceFailed,
        )))
        .finish()

        #expect(store.collections.failed)
        #expect(store.library.collectionReadUnavailable)
        #expect(store.library.error == .importFailed)
    }

    @Test("Recovered duplicate resolution failure is reconciled by journal identity", arguments: [false, true])
    func recoveredDuplicateFailureReconcilesInEitherOrder(completionFirst: Bool) async {
        let fixture = Fixture()
        let decisionID = UUID()
        fixture.recoveredIngestionIDs.setValue([decisionID])
        let store = fixture.store()
        let failure = VaultShellFeature.Action.library(.duplicateDecisionCompleted(
            id: decisionID,
            generation: 0,
            result: .failure(.finalizationFailed),
        ))
        let refresh = VaultShellFeature.Action.collections(.retry(session: fixture.session))

        if completionFirst {
            await store.send(failure).finish()
            #expect(store.library.error == .importFailed)
            await store.send(refresh).finish()
        } else {
            await store.send(refresh).finish()
            await store.send(failure).finish()
        }

        #expect(store.library.error == nil)
    }

    @Test
    func `import feedback and collection read failure`() async {
        for importSucceeds in [false, true] {
            for refreshSucceeds in [false, true] {
                for importCompletesFirst in [false, true] {
                    let fixture = Fixture()
                    fixture.failRead.setValue(!refreshSucceeds)
                    let store = fixture.store()
                    let asset = fixture.asset
                    let completion = VaultShellFeature.Action.library(.importOutcomeCompleted(
                        generation: 0,
                        result: importSucceeds ? .success(.imported(asset)) : .failure(.libraryUnavailable),
                    ))
                    let refresh = VaultShellFeature.Action.collections(.retry(session: fixture.session))

                    if importCompletesFirst {
                        await store.send(completion).finish()
                    }
                    await store.send(refresh).finish()
                    if !importCompletesFirst {
                        await store.send(completion).finish()
                    }

                    #expect(store.collections.failed == !refreshSucceeds)
                    #expect(store.library.collectionReadUnavailable == !refreshSucceeds)
                    if !refreshSucceeds {
                        #expect(store.collections.projection == nil)
                        #expect(store.library.error == (importSucceeds ? .resourceUnavailable : .libraryUnavailable))
                    } else {
                        #expect(store.collections.projection != nil)
                        #expect(store.library.error == (importSucceeds ? nil : .libraryUnavailable))
                    }
                }
            }
        }
    }

    @Test
    func `duplicate resolution feedback and collection read failure`() async {
        for resolutionSucceeds in [false, true] {
            for refreshSucceeds in [false, true] {
                for resolutionCompletesFirst in [false, true] {
                    let fixture = Fixture()
                    fixture.failRead.setValue(!refreshSucceeds)
                    let store = fixture.store()
                    let completion = VaultShellFeature.Action.library(.duplicateDecisionCompleted(
                        id: UUID(),
                        generation: 0,
                        result: resolutionSucceeds ? .success(.imported(fixture.asset)) : .failure(.libraryUnavailable),
                    ))
                    let refresh = VaultShellFeature.Action.collections(.retry(session: fixture.session))

                    if resolutionCompletesFirst {
                        await store.send(completion).finish()
                    }
                    await store.send(refresh).finish()
                    if !resolutionCompletesFirst {
                        await store.send(completion).finish()
                    }

                    #expect(store.collections.failed == !refreshSucceeds)
                    #expect(store.library.collectionReadUnavailable == !refreshSucceeds)
                    #expect(store.library.error == {
                        if !refreshSucceeds, resolutionSucceeds {
                            return .resourceUnavailable
                        }
                        return resolutionSucceeds ? nil : .libraryUnavailable
                    }())
                }
            }
        }
    }

    @Test
    func `successful collection refresh preserves quota feedback`() async {
        for refreshCompletesFirst in [false, true] {
            let fixture = Fixture()
            let store = fixture.store()
            let quota = VaultShellFeature.Action.library(.importOutcomeCompleted(
                generation: 0,
                result: .failure(.assetLimitReached),
            ))
            let refresh = VaultShellFeature.Action.collections(.retry(session: fixture.session))

            if refreshCompletesFirst {
                await store.send(refresh).finish()
            }
            await store.send(quota).finish()
            if !refreshCompletesFirst {
                await store.send(refresh).finish()
            }

            #expect(!store.library.collectionReadUnavailable)
            #expect(store.library.error == .assetLimitReached)
        }
    }

    @Test
    func `collection read retry does not repeat committed writes`() async {
        let fixture = Fixture()
        fixture.failRead.setValue(true)
        fixture.imports.setValue(1)
        fixture.edits.setValue(1)
        let store = fixture.store()

        await store.send(.collections(.retry(session: fixture.session))).finish()
        #expect(store.library.collectionReadUnavailable)

        fixture.failRead.setValue(false)
        await store.send(.library(.collectionReadRetryTapped)).finish()

        #expect(!store.library.collectionReadUnavailable)
        #expect(fixture.collectionLoads.value == 2)
        #expect(fixture.imports.value == 1)
        #expect(fixture.edits.value == 1)
    }

    @Test(arguments: [false, true], [false, true])
    func retryAfterImportError(refreshFirst: Bool, failRead: Bool) async {
        let fixture = Fixture()
        fixture.failRead.setValue(failRead)
        let store = fixture.store()
        let error = VaultShellFeature.Action.library(.importOutcomeCompleted(
            generation: 0,
            result: .failure(.libraryUnavailable),
        ))
        if refreshFirst {
            await store.send(.collections(.retry(session: fixture.session))).finish()
        }
        store.send(error)
        if !refreshFirst {
            await store.send(.collections(.retry(session: fixture.session))).finish()
        }
        if failRead {
            #expect(store.collections.failed)
            #expect(store.collections.projection == nil)
        }
        #expect(store.library.error == .libraryUnavailable)
        await store.send(.library(.retryTapped)).finish()
        #expect(store.library.isPickerPresented)
        #expect(store.library.error == nil)
    }

    @Test
    func inFlightOriginalSurvivesFavoriteRefreshButCannotRepopulateAfterEviction() async throws {
        let fixture = Fixture()
        let (requests, started) = AsyncStream<CheckedContinuation<Data, Never>>.makeStream()
        var iterator = requests.makeAsyncIterator()
        let replacing = LockIsolated(false)
        let store = fixture.store {
            if fixture.reads.value > 1, !replacing.value {
                return Data([8])
            }
            return await withCheckedContinuation { started.yield($0) }
        }
        let refresh = VaultShellFeature.Action.collections(.retry(session: fixture.session))
        let initial = store.send(refresh)
        let oldRead = try #require(await iterator.next())
        fixture.favorite.setValue(true)
        // The original read is still pending when the favorite revision arrives.
        let favorite = store.send(.collections(.changed(fixture.session, 1)))
        await favorite.finish()
        fixture.withhold.setValue(true)
        await store.send(refresh).finish()
        fixture.withhold.setValue(false)
        replacing.setValue(true)
        let replacement = store.send(refresh)
        let newRead = try #require(await iterator.next())
        oldRead.resume(returning: Data([9]))
        await initial.finish()
        #expect(store.library.resourceData.isEmpty)
        newRead.resume(returning: Data([2]))
        await replacement.finish()
        #expect(store.library.resourceData[fixture.resource.id] == Data([2]))
        #expect(fixture.reads.value == 2)
    }

    @Test(arguments: [false, true])
    func favoriteRefreshAndInvalidation(failRead: Bool) async {
        let fixture = Fixture()
        let store = fixture.store()
        let resourceID = fixture.resource.id
        let refresh = VaultShellFeature.Action.collections(.retry(session: fixture.session))
        await store.send(refresh).finish()
        #expect(store.library.resourceData[resourceID] == Data([1]))
        fixture.favorite.setValue(true)
        await store.send(.collections(.changed(fixture.session, 1))).finish()
        #expect(store.collections.projection?.contents.favoriteIDs == [fixture.asset.id])
        #expect(store.library.resourceData[resourceID] == Data([1]))
        #expect(fixture.reads.value == 1)

        fixture.withhold.setValue(true)
        fixture.failRead.setValue(failRead)
        await store.send(refresh).finish()
        #expect(store.library.resourceData.isEmpty)
        #expect(store.library.assets.isEmpty)
        store.send(.library(.resourceLoadCompleted(resourceID: resourceID, generation: 0, result: .success(Data([9])))))
        #expect(store.library.resourceData.isEmpty)
        fixture.withhold.setValue(false)
        fixture.failRead.setValue(false)
        await store.send(refresh).finish()
        #expect(store.library.resourceData[resourceID] == Data([2]))
        #expect(fixture.reads.value == 2)
    }
}

private struct Fixture: Sendable {
    let session = CollectionSession(id: UUID())
    let resource = MediaResource(
        id: UUID(),
        role: .original,
        relativePath: "original",
        sourceFilename: "image.png",
        sourceUTI: "public.png",
        byteCount: 1,
        sha256: "digest",
    )
    let assetID = UUID()
    let reads = LockIsolated(0)
    let collectionLoads = LockIsolated(0)
    let imports = LockIsolated(0)
    let edits = LockIsolated(0)
    let favorite = LockIsolated(false)
    let withhold = LockIsolated(false)
    let failRead = LockIsolated(false)
    let recoveredIngestionIDs = LockIsolated<Set<UUID>>([])

    var asset: MediaAsset {
        MediaAsset(id: assetID, kind: .stillImage, importedAt: .distantPast, resources: [resource])
    }

    @MainActor
    func store(read: (@Sendable () async -> Data)? = nil) -> StoreOf<VaultShellFeature> {
        var state = VaultShellFeature.State(collections: .init(session: session))
        state.library.beginCollectionSession(session)
        return Store(initialState: state) {
            VaultShellFeature()
        } withDependencies: {
            $0.mediaLibrary.collections.currentSession = { session }
            $0.mediaLibrary.collections.revision = { favorite.value ? 1 : 0 }
            $0.mediaLibrary.collections.load = { _ in
                collectionLoads.withValue { $0 += 1 }
                if failRead.value {
                    throw MediaLibraryStoreError.unavailable
                }
                var contents = AlbumContents()
                if favorite.value {
                    contents.favoriteIDs = [asset.id]
                }
                return CollectionProjection(
                    library: .init(
                        assets: withhold.value ? [] : [asset],
                        pendingDuplicateDecisions: [],
                        recoveredIngestionIDs: recoveredIngestionIDs.value,
                    ),
                    contents: contents,
                    revision: favorite.value
                        ? 1
                        : 0,
                )
            }
            $0.mediaLibrary.collections.apply = { _, _, _ in
                edits.withValue { $0 += 1 }
            }
            $0.mediaLibrary.importFileOutcome = { _ in
                imports.withValue { $0 += 1 }
                return .imported(asset)
            }
            $0.mediaLibrary.resourceData = { _ in
                let count = reads.withValue { count in
                    count += 1
                    return count
                }
                if let read {
                    return await read()
                }
                return Data([UInt8(count)])
            }
        }
    }
}
