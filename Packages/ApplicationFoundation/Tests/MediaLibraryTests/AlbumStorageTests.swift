//
//  AlbumStorageTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CryptoKit
import Foundation
import GRDB
import PersistenceSupport
import Testing
@testable import MediaLibrary

@Suite("Album storage")
struct AlbumStorageTests {
    @Test("A populated library gains organization metadata without changing its canonical media")
    func populatedMigration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("library.sqlite")
        let resources = try FileMediaResourceRepository(rootURL: root.appendingPathComponent("resources"))
        let bytes = try #require(Data(
            base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
        ))
        let (asset, pending) = try await seedPreCollectionsLibrary(at: url, resources: resources, bytes: bytes)

        // The first load upgrades the database. Each later load opens a new connection to the upgraded file.
        for _ in 0 ..< 3 {
            let database = try PersistenceStore.makePersistent(at: url)
            let store = SQLiteMediaLibraryStore(database: database)
            let loaded = try await store.loadAssets()
            #expect(loaded == [asset])
            let reloaded = try #require(loaded.first)
            #expect(reloaded.capturedAt == nil)
            let original = try #require(reloaded.resources.first)
            #expect(try resources.data(for: original) == bytes)
            let journal = try await store.ingestionJournal.snapshot()
            #expect(journal.entries == [pending])
            #expect(journal.knownResourceIDs == [pending.resourceID])
            #expect(journal.unreadableAssetIDs.isEmpty)
            #expect(!journal.hasUnidentifiedAssetRows)
            #expect(try Data(contentsOf: resources.stagingURL(for: pending.resourceID)) == bytes)
            try await database.read { db in
                let favorite = try Int.fetchOne(
                    db,
                    sql: "SELECT is_favorite FROM media_assets WHERE id = ?",
                    arguments: [asset.id.uuidString],
                )
                let contents = try AlbumStorage.contents(in: db, visibleIDs: [asset.id])
                let foreignKeyFailures = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
                #expect(favorite == 0)
                #expect(contents == AlbumContents())
                #expect(foreignKeyFailures.isEmpty)
            }
            try database.close()
        }
    }

    @Test("SQLite enforces membership constraints and cascades toward memberships")
    func membershipConstraints() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let assetID = UUID()
        let albumID = UUID()
        let secondAlbum = UUID()
        let database = try PersistenceStore.makePersistent(at: url)
        defer { try? database.close() }
        let store = SQLiteMediaLibraryStore(database: database)
        #expect(try await store.logicalAssetCount() == 0)
        try await database.write { db in
            try db.execute(
                sql: "INSERT INTO media_assets (id, kind, imported_at, captured_at) VALUES (?, 'stillImage', 20, 10)",
                arguments: [assetID.uuidString],
            )
        }
        #expect(try await store.logicalAssetCount() == 1)
        try await database.write { db in
            #expect(try Int.fetchOne(db, sql: "SELECT is_favorite FROM media_assets") == 0)
            for id in [albumID, secondAlbum] {
                try db.execute(sql: "INSERT INTO albums VALUES (?, 'Summer', 30)", arguments: [id.uuidString])
                try db.execute(
                    sql: "INSERT INTO album_memberships VALUES (?, ?, ?)",
                    arguments: [id.uuidString, assetID.uuidString, id == albumID ? 40 : 50],
                )
            }
            for (album, asset) in [
                (nil, assetID.uuidString),
                (albumID.uuidString, nil),
                (UUID().uuidString, assetID.uuidString),
                (albumID.uuidString, UUID().uuidString),
                (albumID.uuidString, assetID.uuidString),
            ] as [(String?, String?)] {
                do {
                    try db.execute(sql: "INSERT INTO album_memberships VALUES (?, ?, 60)", arguments: [album, asset])
                    Issue.record("SQLite accepted an invalid membership")
                } catch let failure as DatabaseError {
                    #expect(failure.resultCode == .SQLITE_CONSTRAINT)
                }
            }
            try db.execute(sql: "UPDATE media_assets SET is_favorite = 1")
            try db.execute(sql: "DELETE FROM albums WHERE id = ?", arguments: [albumID.uuidString])
        }
        let reopened = try PersistenceStore.makePersistent(at: url)
        defer { try? reopened.close() }
        #expect(try await SQLiteMediaLibraryStore(database: reopened).logicalAssetCount() == 1)
        try await reopened.read { db in
            let contents = try AlbumStorage.contents(in: db, visibleIDs: [assetID])
            #expect(contents.albums.map(\.id) == [secondAlbum])
            #expect(contents.favoriteIDs == [assetID])
            #expect(contents.memberships == [
                AlbumMembership(albumID: secondAlbum, assetID: assetID, addedAt: Date(timeIntervalSince1970: 50)),
            ])
            #expect(try Double.fetchOne(db, sql: "SELECT imported_at FROM media_assets") == 20)
            #expect(try Double.fetchOne(db, sql: "SELECT captured_at FROM media_assets") == 10)
            #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
        }
        try await reopened.write { db in
            try db.execute(sql: "DELETE FROM media_assets")
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_memberships") == 0)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM albums") == 1)
        }
    }

    private func seedPreCollectionsLibrary(
        at url: URL,
        resources: FileMediaResourceRepository,
        bytes: Data,
    ) async throws -> (MediaAsset, MediaIngestionJournalEntry) {
        let database = try PersistenceStore.makePersistent(at: url)
        let resourceID = UUID()
        let staging = resources.stagingURL(for: resourceID)
        try bytes.write(to: staging)
        let original = try MediaResource(
            id: resourceID,
            role: .original,
            relativePath: resources.finalize(stagingURL: staging, resourceID: resourceID),
            sourceFilename: "original.png",
            sourceUTI: "public.png",
            byteCount: Int64(bytes.count),
            sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
        )
        let asset = MediaAsset(
            id: UUID(),
            kind: .stillImage,
            importedAt: Date(timeIntervalSince1970: 20),
            resources: [original],
            capturedAt: nil,
        )

        // The canonical tables and index come from SQLiteMediaLibraryStore before albums were introduced.
        try await database.write { db in
            try db.execute(sql: """
            CREATE TABLE media_assets (
              id TEXT PRIMARY KEY NOT NULL,
              kind TEXT NOT NULL,
              imported_at REAL NOT NULL,
              captured_at REAL
            );
            CREATE TABLE media_resources (
              id TEXT PRIMARY KEY NOT NULL,
              asset_id TEXT NOT NULL REFERENCES media_assets(id) ON DELETE CASCADE,
              role TEXT NOT NULL,
              relative_path TEXT NOT NULL UNIQUE,
              source_filename TEXT NOT NULL,
              source_uti TEXT NOT NULL,
              byte_count INTEGER NOT NULL CHECK (byte_count >= 0),
              sha256 TEXT NOT NULL CHECK (length(sha256) = 64)
            );
            CREATE INDEX media_resources_asset_id ON media_resources(asset_id);
            """)
            try db.execute(
                sql: "INSERT INTO media_assets VALUES (?, ?, ?, NULL)",
                arguments: [
                    asset.id.uuidString,
                    asset.kind.rawValue,
                    asset.importedAt.timeIntervalSince1970,
                ],
            )
            try db.execute(
                sql: "INSERT INTO media_resources VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                arguments: [
                    original.id.uuidString,
                    asset.id.uuidString,
                    original.role.rawValue,
                    original.relativePath,
                    original.sourceFilename,
                    original.sourceUTI,
                    original.byteCount,
                    original.sha256,
                ],
            )
        }

        let journal = SQLiteMediaLibraryIngestionJournal(database: database)
        let received = MediaIngestionJournalEntry(
            id: UUID(),
            resourceID: UUID(),
            state: .received,
            sourceFilename: "duplicate.png",
            importedAt: Date(timeIntervalSince1970: 40),
        )
        try bytes.write(to: resources.stagingURL(for: received.resourceID))
        try resources.protectStaging(for: received.resourceID)
        try await journal.accept(received)
        let validating = try await journal.transition(received, to: .validating)
        let checked = try await journal.transition(validating, to: .duplicateCheck, inspection: ImageInspection(
            uti: original.sourceUTI,
            byteCount: original.byteCount,
            sha256: original.sha256,
            capturedAt: nil,
        ))
        let pending = try await journal.transition(checked, to: .awaitingUserDecision, duplicateDecision: .pending)
        try await database.read { db in
            let albumsExist = try db.tableExists("albums")
            let membershipsExist = try db.tableExists("album_memberships")
            let columns = try db.columns(in: "media_assets").map(\.name)
            try #require(!albumsExist)
            try #require(!membershipsExist)
            try #require(!columns.contains("is_favorite"))
        }
        try database.close()
        return (asset, pending)
    }
}
