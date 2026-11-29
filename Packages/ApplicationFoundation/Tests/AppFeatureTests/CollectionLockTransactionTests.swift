//
//  CollectionLockTransactionTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import AppFeature
import ComposableArchitecture
import ConcurrencyExtras
import Dispatch
import Foundation
import GRDB
@_spi(Testing) import MediaLibrary
import Testing
import VaultFeature

@Suite("Lock during an album transaction")
struct CollectionLockTransactionTests {
    enum Boundary: CaseIterable, Sendable {
        case beforeAuthorization
        case afterAuthorization
        case afterTransaction
    }

    @Test(arguments: Boundary.allCases)
    @MainActor
    func `lock during collection commit`(_ boundary: Boundary) async throws {
        let pause = WriterPause()
        let authorizations = LockIsolated(0)
        let fixture = try CollectionDatabaseFixture { database, root in
            try .forCollectionsTesting(
                database: database,
                resourceRoot: root,
                beforeAuthorization: {
                    if boundary == .beforeAuthorization {
                        pause.enter()
                    }
                },
                afterAuthorization: {
                    authorizations.withValue { $0 += 1 }
                    if boundary == .afterAuthorization {
                        pause.enter()
                    }
                },
                afterTransaction: {
                    if boundary == .afterTransaction {
                        pause.enter()
                    }
                },
            )
        }
        let witness = AlbumCommitWitness()
        try await fixture.database.writeWithoutTransaction { db in
            db.add(transactionObserver: witness, extent: .observerLifetime)
        }

        let cancelled = TestSignal()
        let returned = TestSignal()
        let nextAlbumID = UUID()
        let resumeNextEdit = TestSignal()
        var client = fixture.client
        let apply = client.collections.apply
        client.collections.apply = { command, session, revision in
            if case let .create(id, _, _, _) = command, id == nextAlbumID {
                try #require(await resumeNextEdit.wait(), "The new session edit was never released")
            }
            defer { returned.signal() }
            try await withTaskCancellationHandler {
                try await apply(command, session, revision)
            } onCancel: {
                cancelled.signal()
            }
        }
        let store = makeRootStore(
            vault: .init(phase: .locked, configuredKind: .pin),
            verify: { _ in .succeeded },
            mediaLibrary: client,
        )
        let session = try await authenticate(store)
        let ready = try #require(store.state.vault.shell.collections.projection)
        let readID = store.state.vault.shell.collections.readID
        let id = UUID()
        let command = CollectionCommand.create(id: id, name: "Private album", assetIDs: [], date: Date())
        let edit = await store.send(.vault(.shell(.collections(
            .submit(command, session: session, revision: ready.revision, readID: readID),
        ))))
        defer { pause.release() }
        try #require(await pause.entered.wait(), "The edit did not reach the writer checkpoint")
        let oldEditID = store.state.vault.shell.collections.editID
        #expect(store.state.vault.shell.collections.isSaving)
        #expect(authorizations.value == (boundary == .beforeAuthorization ? 0 : 1))
        #expect(witness.phase.value == (boundary == .afterTransaction ? .committed : .committing))
        #expect(try await fixture.albumExists(id) == (boundary == .afterTransaction))

        await store.send(.vault(.lock))
        try #require(await cancelled.wait(), "Lock did not cancel the task awaiting the album edit")
        #expect(store.state.vault.phase == .locked)
        #expect(client.collections.currentSession() == nil)
        #expect(store.state.vault.shell.collections == .init())
        #expect(client.collections.revision() == ready.revision)
        pause.release()
        try #require(await returned.wait(), "The cancelled editor is still awaiting the writer")
        await edit.finish()
        await store.finish()
        #expect(!pause.timedOut.value)
        #expect(store.state.vault.shell.collections == .init())
        #expect(witness.phase.value == (boundary == .beforeAuthorization ? .rolledBack : .committed))
        #expect(try await fixture.albumExists(id) == (boundary != .beforeAuthorization))

        let next = try await authenticate(store)
        #expect(next != session)
        let reopened = try #require(store.state.vault.shell.collections.projection)
        #expect(reopened.contents.albums.contains { $0.id == id } == (boundary != .beforeAuthorization))
        if boundary == .afterTransaction {
            let newCommand = CollectionCommand.create(
                id: nextAlbumID,
                name: "New session album",
                assetIDs: [],
                date: Date(),
            )
            let newEdit = await store.send(.vault(.shell(.collections(.submit(
                newCommand,
                session: next,
                revision: reopened.revision,
                readID: store.state.vault.shell.collections.readID,
            )))))
            let pending = store.state.vault.shell.collections
            #expect(pending.isSaving)
            #expect(pending.editID == oldEditID)
            await store.send(.vault(.shell(.collections(.editCompleted(session, editID: oldEditID, succeeded: true)))))
            #expect(store.state.vault.shell.collections == pending)
            resumeNextEdit.signal()
            await newEdit.finish()
            await store.receive(\.vault.shell.collections.editCompleted)
            #expect(!store.state.vault.shell.collections.isSaving)
            #expect(try await fixture.albumExists(nextAlbumID))
        }
        try await fixture.verifyWriterReuse(session: next, authorizationCount: { authorizations.value })
        await store.send(.vault(.lock))
        await store.finish()
    }

    @MainActor
    private func authenticate(_ store: TestStoreOf<RootFeature>) async throws -> CollectionSession {
        await store.send(.vault(.beginAuthentication))
        await store.send(.vault(.authenticationCredentialChanged("1234")))
        await store.send(.vault(.submitAuthentication))
        await store.receive(\.vault.shell.collections.loaded, timeout: .seconds(8))
        try #require(store.state.vault.phase == .authenticated)
        return try #require(store.state.vault.shell.collections.session)
    }
}

/// GRDB visits observers in registration order. This observer sees the album INSERT enter SQLite's
/// commit hook before the authorization observer runs. The WAL reader checks when it becomes visible.
private final class AlbumCommitWitness: TransactionObserver, Sendable {
    enum Phase { case idle, inserted, committing, committed, rolledBack }
    let phase = LockIsolated(Phase.idle)

    func observes(eventsOfKind kind: DatabaseEventKind) -> Bool {
        if case .insert(tableName: "albums") = kind {
            return true
        }
        return false
    }

    func databaseDidChange(with _: DatabaseEvent) {
        phase.setValue(.inserted)
    }

    func databaseWillCommit() {
        phase.withValue {
            if $0 == .inserted {
                $0 = .committing
            }
        }
    }

    func databaseDidCommit(_: Database) {
        phase.withValue {
            if $0 == .committing {
                $0 = .committed
            }
        }
    }

    func databaseDidRollback(_: Database) {
        phase.withValue {
            if $0 == .committing || $0 == .inserted {
                $0 = .rolledBack
            }
        }
    }
}

/// A timeout turns a missing callback into a failed assertion and lets GRDB reclaim its writer.
private final class WriterPause: Sendable {
    let entered = TestSignal()
    let timedOut = LockIsolated(false)
    private let first = LockIsolated(true)
    private let resume = DispatchSemaphore(value: 0)

    func enter() {
        let shouldPause = first.withValue {
            let previous = $0
            $0 = false
            return previous
        }
        guard shouldPause else {
            return
        }

        entered.signal()
        if resume.wait(timeout: .now() + 20) == .timedOut {
            timedOut.setValue(true)
        }
    }

    func release() {
        resume.signal()
    }
}

private final class TestSignal: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)

    func signal() {
        semaphore.signal()
    }

    func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { [semaphore] in
                continuation.resume(returning: semaphore.wait(timeout: .now() + 8) == .success)
            }
        }
    }
}
