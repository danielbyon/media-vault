//
//  CollectionRefreshRegressionTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import ConcurrencyExtras
import Foundation
import MediaLibrary
import Testing
import VaultFeature

@Suite("Library feedback and resources during collection refresh")
@MainActor
struct CollectionRefreshRegressionTests {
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
    let favorite = LockIsolated(false)
    let withhold = LockIsolated(false)
    let failRead = LockIsolated(false)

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
                if failRead.value {
                    throw MediaLibraryStoreError.unavailable
                }
                var contents = AlbumContents()
                if favorite.value {
                    contents.favoriteIDs = [asset.id]
                }
                return CollectionProjection(
                    library: .init(assets: withhold.value ? [] : [asset]),
                    contents: contents,
                    revision: favorite.value
                        ? 1
                        : 0,
                )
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
