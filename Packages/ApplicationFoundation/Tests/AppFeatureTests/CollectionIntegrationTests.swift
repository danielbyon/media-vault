//
//  CollectionIntegrationTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import ConcurrencyExtras
import Dependencies
import Foundation
import GRDB
import UIKit
@_spi(Testing) import MediaLibrary
import Testing
import VaultFeature

@Suite("Collection commands through the authenticated shell", .timeLimit(.minutes(1)))
@MainActor
struct CollectionIntegrationTests {
    enum RecoveryReplacement: Equatable, Sendable {
        case recoveryFiltered
        case rawJournalFailure
        case unidentifiedJournalRow
    }

    enum LibraryOnlyRead: Equatable, Sendable {
        case journalQueryFailure
        case recoveryFilteredAlbumFailure
        case unidentifiedRowAlbumFailure
    }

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
            await pause.hold()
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
                await pause.hold()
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

    @Test("Timestamped import stays visible across coordinated reads", arguments: [false, true])
    func timestampRoundTripRecoveryClearsImportFeedback(importCompletesFirst: Bool) async throws {
        let importedAt = Date(timeIntervalSinceReferenceDate: 817_987_654.0000001)
        let fixture = try CollectionDatabaseFixture { database, resourceRoot in
            try .forCollectionsTesting(
                database: database,
                resourceRoot: resourceRoot,
                now: { importedAt },
            )
        }
        let pause = DeliveryPause()
        defer { pause.release() }
        let capturedProjection = LockIsolated<CollectionProjection?>(nil)
        let holdNextRead = LockIsolated(false)
        let withholdChanges = LockIsolated(false)
        var client = fixture.client
        let load = client.collections.load
        let changes = client.collections.changes
        client.collections.load = { session in
            let projection = try await load(session)
            if holdNextRead.withValue({ hold in
                defer { hold = false }
                return hold
            }) {
                capturedProjection.setValue(projection)
                await pause.hold()
            }
            return projection
        }
        client.collections.changes = { session in
            let upstream = changes(session)
            return AsyncStream { continuation in
                let task = Task {
                    var iterator = upstream.makeAsyncIterator()
                    while let revision = await iterator.next() {
                        if !withholdChanges.value {
                            continuation.yield(revision)
                        }
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        let store = await authenticatedStore(client)
        if !importCompletesFirst {
            holdNextRead.setValue(true)
        } else {
            withholdChanges.setValue(true)
        }

        let file = FileManager.default
            .temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try bytes.write(to: file)

        await store.send(.shell(.library(.fileSelected(file)))).finish(timeout: .seconds(10))
        await store.skipReceivedActions(strict: false)
        let recovered: CollectionProjection
        if importCompletesFirst {
            #expect(store.state.shell.library.error == nil)
            withholdChanges.setValue(false)
            let session = try #require(store.state.shell.collections.session)
            await store.send(.shell(.collections(.retry(session: session)))).finish(timeout: .seconds(10))
            await receiveRead(store)
            recovered = try #require(store.state.shell.collections.projection)
        } else {
            try await pause.waitForDelivery()
            #expect(store.state.shell.library.error == nil)
            recovered = try #require(capturedProjection.value)
            pause.release()
            await receiveRead(store)
        }
        #expect(recovered.library.assets.count == 1)
        #expect(recovered.library.assets[0].importedAt == Date(timeIntervalSinceReferenceDate: 817_987_654))

        #expect(store.state.shell.library.error == nil)
        #expect(store.state.shell.library.assets == recovered.library.assets)
        await lock(store)
    }

    @Test("A blocked accepted import keeps feedback until its resource is restored")
    func blockedAcceptedImportKeepsFeedbackUntilResourceRecovery() async throws {
        let fixture = try CollectionDatabaseFixture { database, resourceRoot in
            try .forCollectionsTesting(database: database, resourceRoot: resourceRoot)
        }
        let withholdChanges = LockIsolated(false)
        var client = fixture.client
        let changes = client.collections.changes
        client.collections.changes = { session in
            let upstream = changes(session)
            return AsyncStream { continuation in
                let task = Task {
                    var iterator = upstream.makeAsyncIterator()
                    while let revision = await iterator.next() {
                        if !withholdChanges.value {
                            continuation.yield(revision)
                        }
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        let store = await authenticatedStore(client)
        withholdChanges.setValue(true)

        let file = FileManager.default
            .temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try bytes.write(to: file)

        try await fixture.database.write { database in
            try database.execute(sql: """
            CREATE TRIGGER reject_test_asset_commit BEFORE INSERT ON media_assets
            BEGIN SELECT RAISE(ABORT, 'test blocks canonical commit'); END
            """)
        }

        await store.send(.shell(.library(.fileSelected(file)))).finish(timeout: .seconds(10))
        await store.receive(\.shell.library.acceptedImportFailed, timeout: .seconds(10))
        #expect(store.state.shell.library.error == .importFailed)

        let accepted = try await fixture.readPersisted { database -> (String, String, String)? in
            guard let row = try Row.fetchOne(
                database,
                sql: """
                SELECT id, resource_id, state
                FROM media_ingestion_journal
                ORDER BY imported_at DESC LIMIT 1
                """,
            ) else {
                return nil
            }

            return (row["id"], row["resource_id"], row["state"])
        }
        let (assetIDString, resourceIDString, persistedState) = try #require(accepted)
        #expect(persistedState != "complete")
        let assetID = try #require(UUID(uuidString: assetIDString))
        let resourceID = try #require(UUID(uuidString: resourceIDString))
        let resourceRoot = URL(fileURLWithPath: fixture.database.path)
            .deletingLastPathComponent()
            .appendingPathComponent("resources", isDirectory: true)
        let resources = try FileMediaResourceRepository(
            rootURL: resourceRoot,
            protectionOperation: { _ in },
        )
        let stagingURL = resources.stagingURL(for: resourceID)
        let finalURL = resourceRoot.appendingPathComponent(resourceID.uuidString.lowercased())
        resources.removeStagingIfPresent(at: stagingURL)
        resources.removeFinalizedResourceIfPresent(for: resourceID)
        #expect(!FileManager.default.fileExists(atPath: stagingURL.path))
        #expect(!FileManager.default.fileExists(atPath: finalURL.path))
        try await fixture.database.write { database in
            try database.execute(sql: "DROP TRIGGER reject_test_asset_commit")
        }

        let session = try #require(store.state.shell.collections.session)
        await store.send(.shell(.collections(.retry(session: session)))).finish(timeout: .seconds(10))
        await receiveRead(store)

        #expect(store.state.shell.library.error == .importFailed)
        #expect(store.state.shell.library.assets.isEmpty)
        #expect(store.state.shell.collections.projection?.library.assets.isEmpty == true)
        #expect(try await SQLiteMediaLibraryStore(database: fixture.database).loadAssets().isEmpty)
        #expect(try await fixture.readPersisted { database in
            try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM media_ingestion_journal WHERE id = ?",
                arguments: [assetIDString],
            ) ?? -1
        } == 1)

        try bytes.write(to: resources.stagingURL(for: resourceID))
        try resources.protectStaging(for: resourceID)
        await store.send(.shell(.collections(.retry(session: session)))).finish(timeout: .seconds(10))
        await receiveRead(store)

        let committedAssets = try await SQLiteMediaLibraryStore(database: fixture.database).loadAssets()
        #expect(committedAssets.count == 1)
        #expect(committedAssets[0].id == assetID)
        #expect(store.state.shell.collections.projection?.library.assets == committedAssets)
        #expect(store.state.shell.library.error == nil)

        await store.send(.shell(.collections(.retry(session: session)))).finish(timeout: .seconds(10))
        await receiveRead(store)
        #expect(try await SQLiteMediaLibraryStore(database: fixture.database).loadAssets() == committedAssets)
        #expect(try await fixture.readPersisted { database in
            try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM media_ingestion_journal WHERE id = ?",
                arguments: [assetIDString],
            ) ?? -1
        } == 0)
        #expect(store.state.shell.library.error == nil)
        withholdChanges.setValue(false)
        await lock(store)
    }

    @Test("A replacement read preserves a compacted timestamped import", arguments: [false, true])
    func replacementReadReconcilesCompactedTimestampRecovery(replacementReadFails: Bool) async throws {
        let importedAt = Date(timeIntervalSinceReferenceDate: 817_987_654.0000001)
        let fixture = try CollectionDatabaseFixture { database, resourceRoot in
            try .forCollectionsTesting(
                database: database,
                resourceRoot: resourceRoot,
                now: { importedAt },
            )
        }
        let pause = DeliveryPause()
        defer { pause.release() }
        let capturedProjection = LockIsolated<CollectionProjection?>(nil)
        let holdNextRead = LockIsolated(false)
        let failNextReadAfterLoad = LockIsolated(false)
        let withholdChanges = LockIsolated(false)
        var client = fixture.client
        let load = client.collections.load
        let changes = client.collections.changes
        client.collections.load = { session in
            let projection = try await load(session)
            if holdNextRead.withValue({ hold in
                defer { hold = false }
                return hold
            }) {
                capturedProjection.setValue(projection)
                await pause.hold()
            }
            if failNextReadAfterLoad.withValue({ fail in
                defer { fail = false }
                return fail
            }) {
                throw MediaLibraryStoreError.unavailable
            }
            return projection
        }
        client.collections.changes = { session in
            let upstream = changes(session)
            return AsyncStream { continuation in
                let task = Task {
                    var iterator = upstream.makeAsyncIterator()
                    while let revision = await iterator.next() {
                        if !withholdChanges.value {
                            continuation.yield(revision)
                        }
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        let store = await authenticatedStore(client)
        withholdChanges.setValue(true)

        let file = FileManager.default
            .temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try bytes.write(to: file)

        await store.send(.shell(.library(.fileSelected(file)))).finish(timeout: .seconds(10))
        await store.skipReceivedActions(strict: false)
        #expect(store.state.shell.library.error == nil)

        let session = try #require(store.state.shell.collections.session)
        holdNextRead.setValue(true)
        let supersededReadTask = await store.send(.shell(.collections(.retry(session: session))))
        let supersededReadID = store.state.shell.collections.readID
        try await pause.waitForDelivery()

        let recovered = try #require(capturedProjection.value)
        #expect(recovered.library.assets.count == 1)
        #expect(recovered.library.assets[0].importedAt == Date(timeIntervalSinceReferenceDate: 817_987_654))
        let journalRowCount = try await fixture.readPersisted { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM media_ingestion_journal") ?? -1
        }
        #expect(journalRowCount == 0)

        if replacementReadFails {
            failNextReadAfterLoad.setValue(true)
        }
        let replacementReadTask = await store.send(.shell(.collections(.retry(session: session))))
        await receiveRead(store)
        let replacementReadID = store.state.shell.collections.readID
        #expect(replacementReadID > supersededReadID)

        if replacementReadFails {
            #expect(store.state.shell.collections.failed)
            #expect(store.state.shell.collections.projection == nil)
            #expect(store.state.shell.library.error == nil)

            // A result from the canceled recovery read must not replace the failed replacement read.
            await store.send(.shell(.collections(.loaded(
                session,
                readID: supersededReadID,
                .success(recovered),
            ))))
            #expect(store.state.shell.collections.failed)
            #expect(store.state.shell.collections.projection == nil)
            #expect(store.state.shell.library.error == nil)

            let retryTask = await store.send(.shell(.collections(.retry(session: session))))
            await receiveRead(store)
            await retryTask.finish(timeout: .seconds(10))
        }

        let visible = try #require(store.state.shell.collections.projection)
        #expect(visible.library.assets == recovered.library.assets)
        #expect(store.state.shell.library.assets == recovered.library.assets)
        #expect(store.state.shell.library.error == nil)

        pause.release()
        await supersededReadTask.finish(timeout: .seconds(10))
        await replacementReadTask.finish(timeout: .seconds(10))
        await store.skipReceivedActions(strict: false)
        await lock(store)
    }

    @Test(
        "A delayed accepted-import failure is reconciled only by recovery-filtered visibility",
        arguments: [
            RecoveryReplacement.recoveryFiltered,
            .rawJournalFailure,
            .unidentifiedJournalRow,
        ],
    )
    func delayedAcceptedImportFailureAfterReplacementRead(replacement: RecoveryReplacement) async throws {
        let importedAt = Date(timeIntervalSinceReferenceDate: 817_987_654.0000001)
        let fixture = try CollectionDatabaseFixture { database, resourceRoot in
            try .forCollectionsTesting(
                database: database,
                resourceRoot: resourceRoot,
                now: { importedAt },
            )
        }
        let pause = DeliveryPause()
        defer { pause.release() }
        let capturedProjection = LockIsolated<CollectionProjection?>(nil)
        let holdNextRead = LockIsolated(false)
        let withholdChanges = LockIsolated(false)
        var client = fixture.client
        let load = client.collections.load
        let changes = client.collections.changes
        client.collections.load = { session in
            let projection = try await load(session)
            if holdNextRead.withValue({ hold in
                defer { hold = false }
                return hold
            }) {
                capturedProjection.setValue(projection)
                await pause.hold()
            }
            return projection
        }
        client.collections.changes = { session in
            let upstream = changes(session)
            return AsyncStream { continuation in
                let task = Task {
                    var iterator = upstream.makeAsyncIterator()
                    while let revision = await iterator.next() {
                        if !withholdChanges.value {
                            continuation.yield(revision)
                        }
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        let store = await authenticatedStore(client)
        withholdChanges.setValue(true)

        let file = FileManager.default
            .temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try bytes.write(to: file)

        let generation = client.currentResourceLoadGeneration
        let outcome = try await client.importFileOutcomeIfCurrent(file, generation: generation)
        guard case let .imported(importedAsset) = outcome else {
            Issue.record("The timestamp fixture should commit as a normal import")
            return
        }

        let ingestionID = importedAsset.id
        #expect(try await fixture.readPersisted { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM media_ingestion_journal") ?? -1
        } == 0)

        let session = try #require(store.state.shell.collections.session)
        holdNextRead.setValue(true)
        let supersededReadTask = await store.send(.shell(.collections(.retry(session: session))))
        let supersededReadID = store.state.shell.collections.readID
        try await pause.waitForDelivery()

        let recovered = try #require(capturedProjection.value)
        #expect(recovered.library.assets.map(\.id) == [ingestionID])
        let compactedJournalRowCount = try await fixture.readPersisted { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM media_ingestion_journal") ?? -1
        }
        #expect(compactedJournalRowCount == 0)

        if replacement == .rawJournalFailure {
            try await fixture.database.write { database in
                try database.execute(sql: "ALTER TABLE media_ingestion_journal RENAME COLUMN id TO broken_id")
            }
            let journalIDColumnIsMissing = try await fixture.readPersisted { database in
                try !database.columns(in: "media_ingestion_journal").contains { $0.name == "id" }
            }
            #expect(journalIDColumnIsMissing)
        } else if replacement == .unidentifiedJournalRow {
            try await insertUnidentifiedJournalRow(in: fixture)
        }
        let replacementReadTask = await store.send(.shell(.collections(.retry(session: session))))
        if replacement == .rawJournalFailure {
            await store.receive(\.shell.collections.organizationUnavailable, timeout: .seconds(10))
            await store.skipReceivedActions(strict: false)
            #expect(store.state.shell.collections.failed)
            #expect(store.state.shell.library.assets == recovered.library.assets)
        } else {
            await receiveRead(store)
        }
        #expect(store.state.shell.collections.readID > supersededReadID)
        if replacement != .rawJournalFailure {
            #expect(store.state.shell.collections.projection?.library.assets == recovered.library.assets)
        }
        if replacement == .unidentifiedJournalRow {
            #expect(store.state.shell.collections.projection?.recoveryFiltered == false)
        }

        await store.send(.shell(.library(.acceptedImportFailed(
            generation: generation,
            ingestionID: ingestionID,
            error: .persistenceFailed,
        ))))
        .finish()

        #expect(store.state.shell.library.assets == recovered.library.assets)
        #expect(store.state.shell.library.error == (replacement == .recoveryFiltered ? nil : .importFailed))

        pause.release()
        await supersededReadTask.finish(timeout: .seconds(10))
        await replacementReadTask.finish(timeout: .seconds(10))
        await store.skipReceivedActions(strict: false)
        await lock(store)
    }

    @Test(
        "Library-only visibility reconciles import feedback only after journal validation",
        arguments: [
            LibraryOnlyRead.journalQueryFailure,
            .recoveryFilteredAlbumFailure,
            .unidentifiedRowAlbumFailure,
        ],
    )
    func libraryOnlyReadRequiresRecoveryFilteringBeforeReconciliation(read: LibraryOnlyRead) async throws {
        let fixture = try CollectionDatabaseFixture { try .forCollectionsTesting(database: $0, resourceRoot: $1) }
        let withholdChanges = LockIsolated(false)
        var client = fixture.client
        let changes = client.collections.changes
        client.collections.changes = { session in
            let upstream = changes(session)
            return AsyncStream { continuation in
                let task = Task {
                    var iterator = upstream.makeAsyncIterator()
                    while let revision = await iterator.next() {
                        if !withholdChanges.value {
                            continuation.yield(revision)
                        }
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        let store = await authenticatedStore(client)
        withholdChanges.setValue(true)
        let asset = try await fixture.importImage(.red)
        let generation = client.currentResourceLoadGeneration
        await store.send(.shell(.library(.acceptedImportFailed(
            generation: generation,
            ingestionID: asset.id,
            error: .persistenceFailed,
        ))))
        .finish()
        #expect(store.state.shell.library.error == .importFailed)

        if read == .journalQueryFailure {
            try await fixture.database.write { database in
                try database.execute(sql: "ALTER TABLE media_ingestion_journal RENAME COLUMN id TO broken_id")
            }
        } else if read == .unidentifiedRowAlbumFailure {
            try await insertUnidentifiedJournalRow(in: fixture)
        }
        if read != .journalQueryFailure {
            try await fixture.database.write { database in
                try database.execute(sql: "ALTER TABLE albums RENAME COLUMN name TO broken_name")
            }
        }

        let session = try #require(store.state.shell.collections.session)
        let readTask = await store.send(.shell(.collections(.retry(session: session))))
        await store.receive(\.shell.collections.organizationUnavailable, timeout: .seconds(10))
        await store.skipReceivedActions(strict: false)

        #expect(store.state.shell.collections.failed)
        #expect(store.state.shell.library.assets == [asset])
        #expect(store.state.shell.library.error == (read == .recoveryFilteredAlbumFailure ? nil : .importFailed))

        await readTask.finish(timeout: .seconds(10))
        await lock(store)
    }

    private func insertUnidentifiedJournalRow(in fixture: CollectionDatabaseFixture) async throws {
        try await fixture.database.write { database in
            try database.execute(
                sql: """
                INSERT INTO media_ingestion_journal (
                    id, resource_id, state, source_filename, imported_at,
                    source_uti, byte_count, sha256, captured_at
                ) VALUES (?, ?, 'received', 'unidentified.png', 1725000000, NULL, NULL, NULL, NULL)
                """,
                arguments: ["not-an-asset-uuid", UUID().uuidString],
            )
        }
        let unidentifiedRowCount = try await fixture.readPersisted { database in
            try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM media_ingestion_journal WHERE id = 'not-an-asset-uuid'",
            ) ?? 0
        }
        #expect(unidentifiedRowCount == 1)
    }

    @Test("A stale accepted-import callback cannot replace current feedback after Lock and reauthentication")
    func staleAcceptedImportFailureAfterReauthentication() async throws {
        let fixture = try CollectionDatabaseFixture { try .forCollectionsTesting(database: $0, resourceRoot: $1) }
        let client = fixture.client
        let store = await authenticatedStore(client)
        let staleGeneration = client.currentResourceLoadGeneration

        await lock(store)
        await store.send(.beginAuthentication)
        await store.send(.authenticationCredentialChanged("password"))
        await store.send(.submitAuthentication)
        await receiveRead(store)

        let currentGeneration = client.currentResourceLoadGeneration
        #expect(currentGeneration != staleGeneration)
        await store.send(.shell(.library(.importOutcomeCompleted(
            generation: currentGeneration,
            result: .failure(.assetLimitReached),
        ))))
        .finish()
        await store.send(.shell(.library(.acceptedImportFailed(
            generation: staleGeneration,
            ingestionID: UUID(),
            error: .persistenceFailed,
        ))))
        .finish()

        #expect(store.state.shell.library.error == .assetLimitReached)
        await lock(store)
    }

    @Test("An unrelated duplicate completion preserves quota feedback after reauthentication")
    func unrelatedDuplicateCompletionPreservesQuotaFeedbackAfterReauthentication() async throws {
        let fixture = try CollectionDatabaseFixture { try .forCollectionsTesting(database: $0, resourceRoot: $1) }
        let client = fixture.client
        let store = await authenticatedStore(client)
        let originalGeneration = client.currentResourceLoadGeneration

        await store.send(.shell(.library(.importOutcomeCompleted(
            generation: originalGeneration,
            result: .failure(.assetLimitReached),
        ))))
        .finish()
        #expect(store.state.shell.library.error == .assetLimitReached)

        await lock(store)
        await store.send(.beginAuthentication)
        await store.send(.authenticationCredentialChanged("password"))
        await store.send(.submitAuthentication)
        await receiveRead(store)

        let currentGeneration = client.currentResourceLoadGeneration
        #expect(currentGeneration != originalGeneration)
        await store.send(.shell(.library(.duplicateDecisionCompleted(
            id: UUID(),
            generation: currentGeneration,
            result: .success(.skipped),
        ))))
        .finish()

        #expect(store.state.shell.library.error == .assetLimitReached)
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
    private let entered = CollectionTestSignal()
    private let releaseState = LockIsolated<Release>(.pending)

    private enum Release: Sendable {
        case pending
        case waiting(CheckedContinuation<Void, Never>)
        case released
    }

    func hold() async {
        entered.signal()
        await withCheckedContinuation { continuation in
            let alreadyReleased = releaseState.withValue { state in
                if case .released = state {
                    return true
                }
                state = .waiting(continuation)
                return false
            }
            if alreadyReleased {
                continuation.resume()
            }
        }
    }

    func waitForDelivery() async throws {
        try await entered.wait()
    }

    func release() {
        let previous = releaseState.withValue { state in
            defer { state = .released }
            return state
        }
        if case let .waiting(continuation) = previous {
            continuation.resume()
        }
    }
}
