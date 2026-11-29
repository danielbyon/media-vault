//
//  AlbumOrganizationTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import Entitlement
import Foundation
import GRDB
import PersistenceSupport
import Testing
@testable import MediaLibrary

@Suite("Album organization")
struct AlbumOrganizationTests {
    @Test("Album edits preserve originals, global Favorites and membership dates after reopen")
    func durableOrganization() async throws {
        let fixture = try AlbumFixture()
        defer { fixture.clean() }
        let asset = try await fixture.importer.importFile(at: fixture.source)
        let album = UUID()
        let other = UUID()
        let first = Date(timeIntervalSince1970: 100)
        let later = Date(timeIntervalSince1970: 200)
        try await fixture.edit(.create(id: album, name: "  Summer ", assetIDs: [asset.id], date: first))
        try await fixture.edit(.create(id: other, name: "Summer", assetIDs: [], date: later))
        try await fixture.edit(.add(albumID: album, assetIDs: [asset.id], date: later))
        try await fixture.edit(.add(albumID: other, assetIDs: [asset.id], date: later))
        try await fixture.edit(.setFavorite(assetID: asset.id, value: true))
        let both = try await fixture.snapshot()
        #expect(both.contents.albums.map(\.name) == ["Summer", "Summer"])
        #expect(both.contents.memberships.first { $0.albumID == album }?.addedAt == first)
        #expect(both.contents.memberships.first { $0.albumID == other }?.addedAt == later)
        try await fixture.edit(.remove(albumID: album, assetIDs: [asset.id]))
        try await fixture.edit(.remove(albumID: album, assetIDs: [asset.id]))
        try await fixture.edit(.add(albumID: album, assetIDs: [asset.id], date: later))
        #expect(try await fixture.snapshot().contents.memberships.allSatisfy { $0.addedAt == later })
        try await fixture.edit(.delete(albumID: album))

        let reopened = try AlbumFixture(root: fixture.root)
        defer { try? reopened.database.close() }
        let result = try await reopened.snapshot()
        #expect(result.library.assets == [asset])
        #expect(result.contents.albums.map(\.id) == [other])
        #expect(result.contents.memberships.map(\.assetID) == [asset.id])
        #expect(result.contents.favoriteIDs == [asset.id])
        let resource = try #require(asset.resources.first)
        #expect(try reopened.resources.data(for: resource) == Data(contentsOf: reopened.source))
        #expect(try await reopened.store.logicalAssetCount() == 1)
    }

    @Test("Failure on the second selected member rolls back the album and both inserts")
    func atomicCreation() async throws {
        let fixture = try AlbumFixture()
        defer { fixture.clean() }
        let first = try await fixture.importer.importFile(at: fixture.source)
        let second = try await fixture.seedCopy(of: first)
        try await fixture.database.write { db in
            try db.execute(sql: """
            CREATE TRIGGER fail_second_member BEFORE INSERT ON album_memberships
            WHEN EXISTS (SELECT 1 FROM album_memberships WHERE album_id = NEW.album_id)
            BEGIN SELECT RAISE(ABORT, 'injected membership failure'); END
            """)
        }
        await #expect(throws: DatabaseError.self) {
            try await fixture.edit(.create(id: UUID(), name: "Trip", assetIDs: [first.id, second.id], date: Date()))
        }
        let after = try await fixture.snapshot()
        #expect(after.contents.albums.isEmpty)
        #expect(after.contents.memberships.isEmpty)
        #expect(after.library.assets.count == 2)
        await #expect(throws: CollectionEditError.invalidName) {
            try await fixture.edit(.create(id: UUID(), name: " \n", assetIDs: [], date: Date()))
        }
    }

    @Test("Recovery accepts a favorited member and blocks a stale selection when its original fails verification")
    func recoveredVisibility() async throws {
        let fixture = try AlbumFixture()
        defer { fixture.clean() }
        _ = try await fixture.snapshot()
        try await fixture.database.write { db in
            try db.execute(sql: """
            CREATE TRIGGER retain_completion BEFORE DELETE ON media_ingestion_journal
            BEGIN SELECT RAISE(ABORT, 'retain recovery evidence'); END
            """)
        }
        let asset = try await fixture.importer.importFile(at: fixture.source)
        try await fixture.edit(.setFavorite(assetID: asset.id, value: true))
        try await fixture.edit(.create(id: UUID(), name: "Trip", assetIDs: [asset.id], date: Date()))
        let before = try await fixture.snapshot()
        #expect(before.library.assets == [asset])
        #expect(before.contents.favoriteIDs == [asset.id])
        let original = try #require(asset.resources.first)
        try Data([0]).write(to: fixture.resources.url(for: original))
        await #expect(throws: CollectionEditError.staleSelection) {
            try await fixture.client.apply(
                .create(id: UUID(), name: "Stale", assetIDs: [asset.id], date: Date()),
                fixture.session,
                before.revision,
            )
        }
        let after = try await fixture.snapshot()
        #expect(after.library.assets.isEmpty)
        #expect(after.contents.albums.count == 1)
        #expect(after.contents.memberships.isEmpty)
        #expect(after.contents.favoriteIDs.isEmpty)
        #expect(try await fixture.store.logicalAssetCount() == 1)
    }

    @Test("An unreadable journal allows Library browsing and prevents collection edits until recovery")
    func unavailableJournal() async throws {
        let fixture = try AlbumFixture()
        defer { fixture.clean() }
        let asset = try await fixture.importer.importFile(at: fixture.source)
        let ready = try await fixture.snapshot()
        try await fixture.database.write { db in
            try db.execute(sql: "ALTER TABLE media_ingestion_journal RENAME COLUMN source_filename TO unavailable_name")
        }
        do {
            _ = try await fixture.snapshot()
            Issue.record("A fallback Library read enabled collection controls")
        } catch let CollectionProjectionFailure.organizationUnavailable(library, revision, recoveryFiltered) {
            #expect(library.assets == [asset])
            #expect(revision == ready.revision)
            #expect(!recoveryFiltered)
        }
        await #expect(throws: MediaLibraryStoreError.unavailable) {
            try await fixture.edit(.setFavorite(assetID: asset.id, value: true))
        }
        #expect(try await fixture.importer.loadLibrarySnapshot().assets == [asset])
        try await fixture.database.write { db in
            try db.execute(sql: "ALTER TABLE media_ingestion_journal RENAME COLUMN unavailable_name TO source_filename")
        }
        #expect(try await fixture.snapshot().contents.favoriteIDs.isEmpty)
        try await fixture.edit(.setFavorite(assetID: asset.id, value: true))
        #expect(try await fixture.snapshot().contents.favoriteIDs == [asset.id])
    }

    @Test("Free users at and above the cap can organize without an entitlement lookup")
    func organizationAtQuota() async throws {
        let fixture = try AlbumFixture()
        defer { fixture.clean() }
        let asset = try await fixture.importer.importFile(at: fixture.source)
        for _ in 1 ..< MediaLibraryQuota.freeLogicalAssetLimit {
            _ = try await fixture.seedCopy(of: asset)
        }
        try await fixture.edit(.setFavorite(assetID: asset.id, value: true))
        #expect(try await fixture.store.logicalAssetCount() == MediaLibraryQuota.freeLogicalAssetLimit)
        _ = try await fixture.seedCopy(of: asset)
        try await fixture.edit(.create(id: UUID(), name: "Photos", assetIDs: [asset.id], date: Date()))
        try await fixture.edit(.setFavorite(assetID: asset.id, value: false))
        #expect(try await fixture.store.logicalAssetCount() == MediaLibraryQuota.freeLogicalAssetLimit + 1)
        #expect(try await fixture.snapshot().contents.favoriteIDs.isEmpty)
    }

    @Test("Two edits from the same picker revision cannot overwrite the successful add")
    func concurrentMembership() async throws {
        let fixture = try AlbumFixture()
        defer { fixture.clean() }
        let asset = try await fixture.importer.importFile(at: fixture.source)
        let album = UUID()
        let dates = [Date(timeIntervalSince1970: 10), Date(timeIntervalSince1970: 20)]
        try await fixture.edit(.create(id: album, name: "Summer", assetIDs: [], date: dates[0]))
        let revision = try await fixture.snapshot().revision
        let accepted = try await withThrowingTaskGroup(of: Date?.self, returning: [Date].self) { group in
            for date in dates {
                group.addTask {
                    do {
                        try await fixture.client.apply(
                            .add(albumID: album, assetIDs: [asset.id], date: date),
                            fixture.session,
                            revision,
                        )
                        return date
                    } catch CollectionEditError.staleSelection {
                        return nil
                    }
                }
            }
            var acceptedDates: [Date] = []
            for try await date in group {
                if let date {
                    acceptedDates.append(date)
                }
            }
            return acceptedDates
        }
        #expect(accepted.count == 1)
        try await fixture.edit(.add(albumID: album, assetIDs: [asset.id], date: Date(timeIntervalSince1970: 30)))
        #expect(try await fixture.snapshot().contents.memberships.map(\.addedAt) == accepted)
    }
}

private struct AlbumFixture {
    let root: URL
    let source: URL
    let database: any DatabaseWriter
    let store: SQLiteMediaLibraryStore
    let resources: FileMediaResourceRepository
    let importer: MediaLibraryImporter
    let client: MediaCollectionsClient
    let session: CollectionSession

    init(root: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        source = root.appendingPathComponent("original.png")
        let png =
            try #require(
                Data(
                    base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
                ),
            )
        try png.write(to: source)
        database = try PersistenceStore.makePersistent(at: root.appendingPathComponent("library.sqlite"))
        store = SQLiteMediaLibraryStore(database: database)
        resources = try FileMediaResourceRepository(rootURL: root.appendingPathComponent("resources"))
        var entitlement = EntitlementClient.testValue
        entitlement.currentState = {
            Issue.record("Organizing committed media queried entitlement")
            return .notEntitled
        }
        importer = MediaLibraryImporter(
            store: store,
            resources: resources,
            source: .localFile,
            entitlement: entitlement,
            now: { Date(timeIntervalSince1970: 1_725_000_000) },
        )
        client = importer.makeCollectionsClient(store: store, database: database)
        session = client.beginSession()
    }

    func snapshot() async throws -> CollectionProjection {
        try await client.load(session)
    }

    func edit(_ command: CollectionCommand) async throws {
        try await client.apply(command, session, client.revision())
    }

    func seedCopy(of asset: MediaAsset) async throws -> MediaAsset {
        let original = try #require(asset.resources.first)
        let id = UUID()
        let resource = MediaResource(
            id: id,
            role: original.role,
            relativePath: id.uuidString.lowercased(),
            sourceFilename: original.sourceFilename,
            sourceUTI: original.sourceUTI,
            byteCount: original.byteCount,
            sha256: original.sha256,
        )
        try resources.data(for: original).write(to: resources.url(for: resource))
        let copy = MediaAsset(id: UUID(), kind: asset.kind, importedAt: asset.importedAt, resources: [resource])
        try await store.commit(copy)
        return copy
    }

    func clean() {
        try? database.close()
        try? FileManager.default.removeItem(at: root)
    }
}
