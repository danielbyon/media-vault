//
//  MediaLibraryImporter+Collections.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import GRDB

extension MediaLibraryImporter {
    /// Holds the same gate as ingestion from the eligibility check through the final SQLite result.
    nonisolated func makeCollectionsClient(
        store: SQLiteMediaLibraryStore,
        database: any DatabaseWriter,
        hooks: AlbumTransactionHooks = .init(),
    ) -> MediaCollectionsClient {
        let access = store.collectionAccess
        let writer = AlbumWriter(database: database, access: access, hooks: hooks)
        return MediaCollectionsClient(
            beginSession: access.begin,
            endSession: access.end,
            currentSession: { access.session },
            load: { session in
                try access.require(session)
                return try await store.withDurableOperation(notifyingCollections: false) {
                    let authorize: @Sendable () throws -> Void = { try access.require(session) }
                    let (library, journalAvailable, recoveryFiltered) = try await self.loadLibrarySnapshotWhileGated(
                        authorize: authorize,
                    )
                    try authorize()
                    guard journalAvailable else {
                        throw CollectionProjectionFailure.organizationUnavailable(
                            library: library,
                            revision: access.revision,
                            recoveryFiltered: recoveryFiltered,
                        )
                    }

                    let eligible = Set(library.assets.map(\.id))
                    let contents: AlbumContents
                    do {
                        contents = try await database.read { db in
                            try authorize()
                            return try AlbumStorage.contents(in: db, visibleIDs: eligible)
                        }
                    } catch {
                        try Task.checkCancellation()
                        try authorize()
                        throw CollectionProjectionFailure.organizationUnavailable(
                            library: library,
                            revision: access.revision,
                            recoveryFiltered: recoveryFiltered,
                        )
                    }
                    try authorize()
                    return CollectionProjection(
                        library: library,
                        contents: contents,
                        revision: access.revision,
                        recoveryFiltered: recoveryFiltered,
                    )
                }
            },
            apply: { command, session, revision in
                try access.require(session)
                try await store.withDurableOperation(notifyingCollections: false) {
                    let authorize: @Sendable () throws -> Void = { try access.require(session) }
                    try authorize()
                    guard access.revision == revision else {
                        throw CollectionEditError.staleSelection
                    }

                    // Recovery can advance durable work even if the subsequent edit fails.
                    defer { access.didChange() }
                    let (library, journalAvailable, _) = try await self.loadLibrarySnapshotWhileGated(
                        authorize: authorize,
                    )
                    try authorize()
                    guard journalAvailable else {
                        throw MediaLibraryStoreError.unavailable
                    }
                    guard command.assetIDs.isSubset(of: Set(library.assets.map(\.id))) else {
                        throw CollectionEditError.staleSelection
                    }

                    try authorize()
                    try await writer.execute(command, session: session)
                }
                try access.require(session)
            },
            changes: access.changes,
            revision: { access.revision },
        )
    }
}
