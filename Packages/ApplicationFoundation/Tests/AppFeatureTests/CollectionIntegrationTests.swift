//
//  CollectionIntegrationTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import ConcurrencyExtras
import Dependencies
import Dispatch
import Foundation
import GRDB
import UIKit
@_spi(Testing) import MediaLibrary
import Testing
import VaultFeature

@Suite("Collection commands through the authenticated shell")
@MainActor
struct CollectionIntegrationTests {
    @Test("Empty, multi-selection and inline creation persist the submitted memberships together")
    func creationRoutesAndRollback() async throws {
        let fixture = try CollectionDatabaseFixture { try .forCollectionsTesting(database: $0, resourceRoot: $1) }
        let red = try await fixture.importImage(.red)
        let blue = try await fixture.importImage(.blue)
        let store = await authenticatedStore(fixture.client)
        let cases: [(id: UUID, name: String, selection: Set<UUID>)] = [
            (UUID(100), "Empty", []),
            (UUID(101), "From selection", [red.id, blue.id]),
            (UUID(102), "Inline from Library", [blue.id]),
        ]
        let date = Date(timeIntervalSince1970: 1_725_100_000)
        var expectedAlbums: [Album] = []
        var expectedMembers: [AlbumMembership] = []
        for (offset, item) in cases.enumerated() {
            let createdAt = date.addingTimeInterval(Double(offset))
            let projection = try await edit(
                .create(id: item.id, name: item.name, assetIDs: item.selection, date: createdAt),
                in: store,
            )
            expectedAlbums.append(.init(id: item.id, name: item.name, createdAt: createdAt))
            expectedMembers.append(contentsOf: item.selection.map {
                AlbumMembership(albumID: item.id, assetID: $0, addedAt: createdAt)
            })
            #expect(projection.contents.albums == expectedAlbums)
            #expect(projection.contents.memberships.count == expectedMembers.count)
            #expect(expectedMembers.allSatisfy(projection.contents.memberships.contains))
            #expect(Set(store.state.shell.library.assets.map(\.id)) == [red.id, blue.id])
        }

        // SQLite accepts one member before the second insert fails inside the same transaction.
        try await fixture.database.write { db in
            try db.execute(sql: """
            CREATE TRIGGER reject_second_member BEFORE INSERT ON album_memberships
            WHEN EXISTS (SELECT 1 FROM album_memberships WHERE album_id = NEW.album_id)
            BEGIN SELECT RAISE(ABORT, 'second member rejected'); END
            """)
        }
        let failedID = UUID(103)
        let afterFailure = try await edit(
            .create(id: failedID, name: "Broken batch", assetIDs: [red.id, blue.id], date: date),
            in: store,
            succeeds: false,
        )
        #expect(try await !fixture.albumExists(failedID))
        #expect(afterFailure.contents.albums == expectedAlbums)
        #expect(afterFailure.contents.memberships.count == expectedMembers.count)
        #expect(expectedMembers.allSatisfy(afterFailure.contents.memberships.contains))
        #expect(afterFailure.library.assets == store.state.shell.library.assets)
        await lock(store)
    }

    @Test(
        "Competing Favorite controls retain the accepted value in Library and Favorites after reopening SQLite",
        arguments: [true, false],
    )
    func competingFavoriteValues(_ winningValue: Bool) async throws {
        let resources = LockIsolated<URL?>(nil)
        let fixture = try CollectionDatabaseFixture { database, root in
            resources.setValue(root)
            return try .forCollectionsTesting(database: database, resourceRoot: root)
        }
        let asset = try await fixture.importImage(.red)
        if !winningValue {
            let collections = fixture.client.collections
            let session = collections.beginSession()
            let ready = try await collections.load(session)
            try await collections.apply(.setFavorite(assetID: asset.id, value: true), session, ready.revision)
            collections.endSession()
        }
        let pause = DeliveryPause()
        defer { pause.release() }
        var client = fixture.client
        let apply = client.collections.apply
        client.collections.apply = { command, session, revision in
            try await pause.hold()
            try await apply(command, session, revision)
        }
        let store = await authenticatedStore(client)
        assertFavorite(!winningValue, asset: asset, in: store)
        let ready = store.state.shell.collections
        let session = try #require(ready.session)
        let revision = try #require(ready.projection?.revision)
        let accepted = VaultFeature.Action.shell(.collections(.submit(
            .setFavorite(assetID: asset.id, value: winningValue),
            session: session,
            revision: revision,
            readID: ready.readID,
        )))
        let opposite = VaultFeature.Action.shell(.collections(.submit(
            .setFavorite(assetID: asset.id, value: !winningValue),
            session: session,
            revision: revision,
            readID: ready.readID,
        )))
        let write = await store.send(accepted)
        try await pause.waitForDelivery()
        await store.send(opposite)
        #expect(store.state.shell.collections.editID == ready.editID + 1)
        #expect(store.state.shell.collections.isSaving)
        pause.release()
        await write.finish(timeout: .seconds(10))
        await receiveRead(store)
        await store.send(opposite)
        #expect(!store.state.shell.collections.editFailed)
        #expect(store.state.shell.collections.editID == ready.editID + 1)
        assertFavorite(winningValue, asset: asset, in: store)
        await lock(store)

        let database = try DatabaseQueue(path: fixture.database.path)
        let reopened = try MediaLibraryClient.forCollectionsTesting(
            database: database,
            resourceRoot: #require(resources.value),
        )
        let reopenedStore = await authenticatedStore(reopened)
        assertFavorite(winningValue, asset: asset, in: reopenedStore)
        await lock(reopenedStore)
    }

    @Test("Real imports and duplicate resolution publish a newer joint read while an older response is held")
    func ingestionDuringCollectionRefresh() async throws {
        let fixture = try CollectionDatabaseFixture { try .forCollectionsTesting(database: $0, resourceRoot: $1) }
        let original = try await fixture.importImage(.red)
        let pause = DeliveryPause()
        defer { pause.release() }
        let holdNextRead = LockIsolated(false)
        var client = fixture.client
        let load = client.collections.load
        client.collections.load = { session in
            let result = try await load(session)
            if holdNextRead.withValue({ flag in
                defer { flag = false }
                return flag
            }) {
                try await pause.hold()
            }
            return result
        }
        let store = await authenticatedStore(client)
        let albumID = UUID(200)
        let before = try await edit(.create(
            id: albumID,
            name: "First import",
            assetIDs: [original.id],
            date: Date(timeIntervalSince1970: 200),
        ), in: store)
        let session = try #require(store.state.shell.collections.session)
        holdNextRead.setValue(true)
        let delayed = await store.send(.shell(.collections(.retry(session: session))))
        try await pause.waitForDelivery()

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try bytes.write(to: file)
        await store.send(.shell(.library(.fileSelected(file)))).finish(timeout: .seconds(10))
        await receiveRead(store)
        let afterImport = try #require(store.state.shell.collections.projection)
        let imported = try #require(afterImport.library.assets.first { $0.id != original.id })
        #expect(afterImport.revision > before.revision)
        #expect(afterImport.library.assets.count == 2)
        #expect(afterImport.contents == before.contents)

        await store.send(.shell(.library(.fileSelected(file)))).finish(timeout: .seconds(10))
        await receiveRead(store)
        let pending = try #require(store.state.shell.collections.projection)
        let decision = try #require(pending.library.pendingDuplicateDecisions.first)
        #expect(pending.revision > afterImport.revision)
        #expect(pending.library.assets == afterImport.library.assets)
        #expect(store.state.shell.library.isDuplicatePromptPresented)
        await store.send(.shell(.library(.duplicateDecisionTapped(
            id: decision.id,
            generation: client.currentResourceLoadGeneration,
            choice: .importAnyway,
        ))))
        .finish(timeout: .seconds(10))
        await receiveRead(store)
        let resolved = try #require(store.state.shell.collections.projection)
        #expect(resolved.revision > pending.revision)
        #expect(resolved.contents == before.contents)
        #expect(Set(resolved.library.assets.map(\.id)) == [original.id, imported.id, decision.id])
        #expect(resolved.library.pendingDuplicateDecisions.isEmpty)
        #expect(!store.state.shell.library.isDuplicatePromptPresented)

        pause.release()
        await delayed.finish(timeout: .seconds(10))
        await store.skipReceivedActions(strict: false)
        #expect(store.state.shell.collections.projection == resolved)
        #expect(store.state.shell.library.assets == resolved.library.assets)
        #expect(try await load(session) == resolved)
        await lock(store)
    }

    private func authenticatedStore(_ client: MediaLibraryClient) async -> TestStoreOf<VaultFeature> {
        let store = TestStore(initialState: VaultFeature.State(phase: .locked, configuredKind: .password)) {
            VaultFeature()
        } withDependencies: {
            $0.mediaLibrary = client
            $0.vaultCredential.verify = { _ in .succeeded }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        await store.send(.beginAuthentication)
        await store.send(.authenticationCredentialChanged("password"))
        await store.send(.submitAuthentication)
        await receiveRead(store)
        return store
    }

    private func receiveRead(_ store: TestStoreOf<VaultFeature>) async {
        await store.receive(\.shell.collections.loaded, timeout: .seconds(10))
        await store.skipReceivedActions(strict: false)
    }

    private func edit(
        _ command: CollectionCommand,
        in store: TestStoreOf<VaultFeature>,
        succeeds: Bool = true,
    ) async throws -> CollectionProjection {
        let state = store.state.shell.collections
        let session = try #require(state.session)
        let revision = try #require(state.projection?.revision)
        await store.send(.shell(.collections(.submit(
            command,
            session: session,
            revision: revision,
            readID: state.readID,
        ))))
        .finish(timeout: .seconds(10))
        await receiveRead(store)
        #expect(store.state.shell.collections.editID == state.editID + 1)
        #expect(!store.state.shell.collections.isSaving)
        #expect(store.state.shell.collections.editFailed == !succeeds)
        let projection = try #require(store.state.shell.collections.projection)
        #expect(projection.revision > revision)
        return projection
    }

    private func assertFavorite(_ value: Bool, asset: MediaAsset, in store: TestStoreOf<VaultFeature>) {
        let projection = store.state.shell.collections.projection
        #expect(store.state.shell.library.assets == [asset])
        #expect(projection?.library.assets == [asset])
        #expect(projection?.contents.favoriteIDs == (value ? [asset.id] : []))
        let favorites = projection?.library.assets.filter { projection?.contents.favoriteIDs.contains($0.id) == true }
        #expect(favorites == (value ? [asset] : []))
    }

    private func lock(_ store: TestStoreOf<VaultFeature>) async {
        await store.send(.lock)
        await store.finish(timeout: .seconds(10))
    }
}

/// Holds a response after the real read has released the database gate, or before an edit enters it.
private final class DeliveryPause: Sendable {
    enum Failure: Error { case timedOut }
    private let entered = DispatchSemaphore(value: 0)
    private let resume = DispatchSemaphore(value: 0)

    func hold() async throws {
        entered.signal()
        try await wait(resume)
    }

    func waitForDelivery() async throws {
        try await wait(entered)
    }

    func release() {
        resume.signal()
    }

    private func wait(_ semaphore: DispatchSemaphore) async throws {
        let reached = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: semaphore.wait(timeout: .now() + 30) == .success)
            }
        }
        if !reached {
            throw Failure.timedOut
        }
    }
}
