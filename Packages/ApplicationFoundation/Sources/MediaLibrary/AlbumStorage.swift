//
//  AlbumStorage.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB

/// A named collection. Its identifier survives changes to its contents.
public struct Album: Identifiable, Equatable, Sendable {
    /// The stable key for the album. Display names may repeat.
    public let id: UUID
    /// The name shown inside the authenticated vault.
    public let name: String
    /// When the album was created, including albums that started empty.
    public let createdAt: Date

    /// Restores album metadata from its stored fields.
    public init(id: UUID, name: String, createdAt: Date) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }
}

/// The date belongs to the relationship. Two albums can acquire the same asset at different times.
public struct AlbumMembership: Equatable, Sendable {
    /// The album that owns this membership.
    public let albumID: UUID
    /// The canonical asset referenced by this membership.
    public let assetID: UUID
    /// When the asset most recently joined this album.
    public let addedAt: Date

    /// Creates a membership with its own addition date.
    public init(albumID: UUID, assetID: UUID, addedAt: Date) {
        self.albumID = albumID
        self.assetID = assetID
        self.addedAt = addedAt
    }
}

/// Organization metadata for the assets visible in a recovered Library snapshot.
public struct AlbumContents: Equatable, Sendable {
    /// Albums in display order, including empty albums.
    public var albums: [Album] = []
    /// Visible relationships ordered by newest addition within each album.
    public var memberships: [AlbumMembership] = []
    /// Visible assets whose global Favorite flag is set.
    public var favoriteIDs: Set<UUID> = []

    /// Creates an empty organization projection.
    public init() {}
}

enum AlbumStorage {
    static func prepare(in db: Database) throws {
        if try !db.columns(in: "media_assets").contains(where: { $0.name == "is_favorite" }) {
            try db.execute(sql: """
            ALTER TABLE media_assets ADD COLUMN is_favorite INTEGER NOT NULL
                DEFAULT 0 CHECK (is_favorite IN (0, 1))
            """)
        }
        try db.execute(sql: """
        CREATE TABLE IF NOT EXISTS albums (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL CHECK (length(trim(name)) > 0),
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS album_memberships (
            album_id TEXT NOT NULL REFERENCES albums(id) ON DELETE CASCADE,
            asset_id TEXT NOT NULL REFERENCES media_assets(id) ON DELETE CASCADE,
            added_at REAL NOT NULL,
            PRIMARY KEY (album_id, asset_id)
        );
        CREATE INDEX IF NOT EXISTS album_memberships_asset ON album_memberships(asset_id)
        """)
    }

    static func contents(in db: Database, visibleIDs: Set<UUID>) throws -> AlbumContents {
        var result = AlbumContents()
        result.albums = try Row.fetchAll(db, sql: """
        SELECT id, name, created_at FROM albums ORDER BY name COLLATE NOCASE, id
        """)
        .map { row in
            try Album(
                id: uuid(row, "id"),
                name: row["name"],
                createdAt: Date(timeIntervalSince1970: row["created_at"]),
            )
        }
        result.memberships = try Row.fetchAll(db, sql: """
        SELECT album_id, asset_id, added_at FROM album_memberships
        ORDER BY album_id, added_at DESC, asset_id
        """)
        .compactMap { row in
            let assetID = try uuid(row, "asset_id")
            guard visibleIDs.contains(assetID) else {
                return nil
            }

            return try AlbumMembership(
                albumID: uuid(row, "album_id"),
                assetID: assetID,
                addedAt: Date(timeIntervalSince1970: row["added_at"]),
            )
        }
        result.favoriteIDs = try Set(Row.fetchAll(db, sql: "SELECT id FROM media_assets WHERE is_favorite = 1")
            .map { try uuid($0, "id") }).intersection(visibleIDs)
        return result
    }

    private static func uuid(_ row: Row, _ column: String) throws -> UUID {
        guard let id = UUID(uuidString: row[column]) else {
            throw MediaLibraryStoreError.corrupt
        }

        return id
    }
}
