//
//  CollectionTransactionOutcomeTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ConcurrencyExtras
import Foundation
import GRDB
@_spi(Testing) import MediaLibrary
import Testing
import UIKit

@Suite("Collection transaction outcomes")
struct CollectionTransactionOutcomeTests {
    enum Outcome: CaseIterable, Sendable {
        case committed
        case unchanged
        case invalidName
        case missingSelection
        case filteredSelection
        case statementFailure
        case automaticRollback
        case independentVeto
        case cancelledBeforeExecution
    }

    @Test(arguments: Outcome.allCases)
    @MainActor
    func `writer reuse after collection edit`(_ outcome: Outcome) async throws {
        let authorized = LockIsolated(0)
        let installations = LockIsolated(0)
        let veto = IndependentCommitVeto()
        let fixture = try CollectionDatabaseFixture { database, root in
            try .forCollectionsTesting(
                database: database,
                resourceRoot: root,
                afterAuthorization: { authorized.withValue { $0 += 1 } },
                afterObserverInstalled: { db in
                    let first = installations.withValue {
                        $0 += 1
                        return $0 == 1
                    }
                    if first, outcome == .independentVeto {
                        db.add(transactionObserver: veto, extent: .nextTransaction)
                    }
                },
            )
        }
        let collections = fixture.client.collections
        let session = collections.beginSession()
        let asset = try await fixture.importImage(.red)
        let ready = try await collections.load(session)
        try #require(ready.library.assets.contains(asset))
        let albumID = UUID()
        let command = try await prepare(outcome, fixture: fixture, session: session, asset: asset, albumID: albumID)

        let attempt = Task {
            if outcome == .cancelledBeforeExecution {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            try await collections.apply(command, session, ready.revision)
        }
        switch outcome {
        case .committed,
             .unchanged:
            try await attempt.value
        case .invalidName:
            await #expect(throws: CollectionEditError.invalidName) { try await attempt.value }
        case .missingSelection,
             .filteredSelection:
            await #expect(throws: CollectionEditError.staleSelection) { try await attempt.value }
        case .statementFailure,
             .automaticRollback:
            do {
                try await attempt.value
                Issue.record("SQLite accepted a membership insert rejected by the trigger")
            } catch let error as DatabaseError {
                #expect(error.extendedResultCode == .SQLITE_CONSTRAINT_TRIGGER)
                #expect(installations.value == 1)
            }
        case .independentVeto:
            await #expect(throws: IndependentCommitVeto.Failure.vetoed) { try await attempt.value }
            #expect(authorized.value == 1)
        case .cancelledBeforeExecution:
            await #expect(throws: CancellationError.self) { try await attempt.value }
            #expect(installations.value == 0)
        }

        #expect(try await fixture.albumExists(albumID) == (outcome == .committed))
        try await fixture.readPersisted { db in
            let members = try String.fetchAll(
                db,
                sql: "SELECT asset_id FROM album_memberships WHERE album_id = ?",
                arguments: [albumID.uuidString],
            )
            #expect(members == (outcome == .committed ? [asset.id.uuidString] : []))
            #expect(try Bool.fetchOne(
                db,
                sql: "SELECT is_favorite FROM media_assets WHERE id = ?",
                arguments: [asset.id.uuidString],
            ) == false)
        }

        collections.endSession()
        if outcome == .filteredSelection {
            // Repair the injected journal damage on another connection so the client's next write is the import.
            let repair = try DatabaseQueue(path: fixture.database.path)
            try await repair.write { db in
                try db.execute(
                    sql: "DELETE FROM media_ingestion_journal WHERE id = ?",
                    arguments: [asset.id.uuidString],
                )
            }
        }
        try await fixture.verifyWriterReuse(
            session: collections.beginSession(),
            authorizationCount: { authorized.value },
        )
    }

    private func prepare(
        _ outcome: Outcome,
        fixture: CollectionDatabaseFixture,
        session: CollectionSession,
        asset: MediaAsset,
        albumID: UUID,
    ) async throws -> CollectionCommand {
        var selection: Set<UUID> = [asset.id]
        var name = "First edit"
        switch outcome {
        case .unchanged:
            return .setFavorite(assetID: asset.id, value: false)
        case .invalidName:
            name = "   "
        case .missingSelection:
            selection.insert(UUID())
        case .filteredSelection:
            let resource = try #require(asset.resources.first)
            try await fixture.database.write { db in
                try db.execute(sql: """
                INSERT INTO media_ingestion_journal (id, resource_id, state, source_filename, imported_at)
                VALUES (?, ?, 'received', 'unreadable.png', 'invalid timestamp')
                """, arguments: [asset.id.uuidString, resource.id.uuidString])
                #expect(try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS (SELECT 1 FROM media_assets WHERE id = ?)",
                    arguments: [asset.id.uuidString],
                ) == true)
            }
            let filtered = try await fixture.client.collections.load(session)
            #expect(!filtered.library.assets.contains { $0.id == asset.id })
        case .statementFailure,
             .automaticRollback:
            let conflict = outcome == .statementFailure ? "ABORT" : "ROLLBACK"
            try await fixture.database.write { db in
                try db.execute(sql: """
                CREATE TRIGGER reject_membership BEFORE INSERT ON album_memberships
                WHEN (SELECT name FROM albums WHERE id = NEW.album_id) = 'First edit'
                BEGIN SELECT RAISE(\(conflict), 'membership rejected'); END
                """)
            }
        case .committed,
             .independentVeto,
             .cancelledBeforeExecution:
            break
        }
        return .create(id: albumID, name: name, assetIDs: selection, date: Date(timeIntervalSince1970: 5))
    }
}

private final class IndependentCommitVeto: TransactionObserver, Sendable {
    enum Failure: Error { case vetoed }

    func observes(eventsOfKind _: DatabaseEventKind) -> Bool {
        false
    }

    func databaseDidChange(with _: DatabaseEvent) {}
    func databaseWillCommit() throws {
        throw Failure.vetoed
    }

    func databaseDidRollback(_: Database) {}
    func databaseDidCommit(_: Database) {}
}
