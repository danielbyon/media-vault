//
//  AlbumWriter.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import GRDB
import Synchronization

/// Lets tests pause the SQLite writer at queue and commit boundaries.
struct AlbumTransactionHooks: Sendable {
    var beforeWriterSubmission: @Sendable () async -> Void = {}
    var afterWriterSubmission: @Sendable () -> Void = {}
    var afterCancellationRequested: @Sendable () -> Void = {}
    var beforeAuthorization: @Sendable () -> Void = {}
    var afterAuthorization: @Sendable () -> Void = {}
    var afterTransaction: @Sendable () -> Void = {}
    var afterObserverInstalled: @Sendable (Database) -> Void = { _ in }
}

private final class CollectionCommitObserver: TransactionObserver {
    let access: CollectionAccess
    let session: CollectionSession
    let hooks: AlbumTransactionHooks

    init(access: CollectionAccess, session: CollectionSession, hooks: AlbumTransactionHooks) {
        self.access = access
        self.session = session
        self.hooks = hooks
    }

    func observes(eventsOfKind _: DatabaseEventKind) -> Bool {
        false
    }

    func databaseDidChange(with _: DatabaseEvent) {}
    func databaseWillCommit() throws {
        hooks.beforeAuthorization()
        try access.require(session)
        hooks.afterAuthorization()
    }

    func databaseDidCommit(_: Database) {}
    func databaseDidRollback(_: Database) {}
}

/// A callback owns the transaction until GRDB returns from COMMIT or ROLLBACK.
/// Canceling a presentation can suppress a queued edit. It cannot interrupt SQLite after writer entry.
struct AlbumWriter: Sendable {
    let database: any DatabaseWriter
    let access: CollectionAccess
    let hooks: AlbumTransactionHooks

    func execute(_ command: CollectionCommand, session: CollectionSession) async throws {
        let cancelled = Mutex(false)
        try await withTaskCancellationHandler {
            await hooks.beforeWriterSubmission()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                database.asyncWriteWithoutTransaction { db in
                    let result = Result {
                        guard !cancelled.withLock({ $0 }) else {
                            throw CancellationError()
                        }

                        try access.require(session)
                        try transaction(command, in: db, session: session)
                    }
                    hooks.afterTransaction()
                    continuation.resume(with: result)
                }
                hooks.afterWriterSubmission()
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            hooks.afterCancellationRequested()
        }
    }

    private func transaction(_ command: CollectionCommand, in db: Database, session: CollectionSession) throws {
        let observer = CollectionCommitObserver(access: access, session: session, hooks: hooks)
        var observing = false
        defer {
            if observing {
                db.remove(transactionObserver: observer)
            }
        }
        try db.inTransaction(.immediate) {
            // Validate before observing so an unchanged edit can finish without a synthetic commit.
            guard try AlbumStorage.needsChange(command, in: db) else {
                try access.require(session)
                return .rollback
            }

            db.add(transactionObserver: observer, extent: .observerLifetime)
            observing = true
            hooks.afterObserverInstalled(db)
            try AlbumStorage.apply(command, in: db)
            return .commit
        }
    }
}

extension AlbumStorage {
    static func needsChange(_ command: CollectionCommand, in db: Database) throws -> Bool {
        switch command {
        case let .create(_, name, _, _):
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CollectionEditError.invalidName
            }

            return true
        case let .setFavorite(id, value):
            guard let old = try Bool.fetchOne(
                db,
                sql: "SELECT is_favorite FROM media_assets WHERE id = ?",
                arguments: [id.uuidString],
            ) else {
                throw CollectionEditError.staleSelection
            }

            return old != value
        case let .delete(id):
            try requireAlbum(id, in: db)
            return true
        case let .add(albumID, ids, _),
             let .remove(albumID, ids):
            try requireAlbum(albumID, in: db)
            let members = try Set(String.fetchAll(
                db,
                sql: "SELECT asset_id FROM album_memberships WHERE album_id = ?",
                arguments: [albumID.uuidString],
            ))
            let selected = Set(ids.map(\.uuidString))
            if case .add = command {
                return !selected.isSubset(of: members)
            }
            return !members.isDisjoint(with: selected)
        }
    }

    private static func requireAlbum(_ id: UUID, in db: Database) throws {
        guard try Int.fetchOne(db, sql: "SELECT 1 FROM albums WHERE id = ?", arguments: [id.uuidString]) != nil else {
            throw CollectionEditError.staleSelection
        }
    }

    static func apply(_ command: CollectionCommand, in db: Database) throws {
        switch command {
        case let .create(id, name, ids, date):
            try db.execute(
                sql: "INSERT INTO albums (id, name, created_at) VALUES (?, ?, ?)",
                arguments: [
                    id.uuidString,
                    name.trimmingCharacters(in: .whitespacesAndNewlines),
                    date.timeIntervalSince1970,
                ],
            )
            try add(ids, to: id, on: date, in: db)
        case let .add(id, ids, date):
            try add(ids, to: id, on: date, in: db)
        case let .remove(id, ids):
            for asset in ids {
                try db.execute(
                    sql: "DELETE FROM album_memberships WHERE album_id = ? AND asset_id = ?",
                    arguments: [id.uuidString, asset.uuidString],
                )
            }
        case let .setFavorite(id, value):
            try db.execute(
                sql: "UPDATE media_assets SET is_favorite = ? WHERE id = ?",
                arguments: [value, id.uuidString],
            )
        case let .delete(id):
            try db.execute(sql: "DELETE FROM albums WHERE id = ?", arguments: [id.uuidString])
        }
    }

    private static func add(_ ids: Set<UUID>, to album: UUID, on date: Date, in db: Database) throws {
        for asset in ids {
            try db.execute(sql: """
            INSERT INTO album_memberships (album_id, asset_id, added_at) VALUES (?, ?, ?)
            ON CONFLICT (album_id, asset_id) DO NOTHING
            """, arguments: [album.uuidString, asset.uuidString, date.timeIntervalSince1970])
        }
    }
}
