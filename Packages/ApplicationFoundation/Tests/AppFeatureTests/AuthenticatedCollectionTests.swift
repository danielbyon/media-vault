//
//  AuthenticatedCollectionTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import ConcurrencyExtras
import CoreFoundation
import CoreGraphics
import Dependencies
import Foundation
import ObjectiveC
import Testing
import UIKit
import UIUtilities
import VaultFeature
@testable import BrowserFeature
@testable import MediaLibrary

private struct ViewerCommandContext: Equatable, Sendable {
    let command: CollectionCommand
    let destination: MediaGridDestination
    let selectedAssetID: UUID
    let viewerID: UUID
    let token: MediaViewerToken
    let session: CollectionSession
    let readID: String
    let editIDBefore: String
}

@Suite("Authenticated collection projection")
@MainActor
struct AuthenticatedCollectionTests {
    @Test
    func roadTripRemovalFollowsLiveRevision() async throws {
        try await verifyRemoval(eventFirst: true)
        try await verifyRemoval(eventFirst: false)
        try await verifyRemoval(eventFirst: false, reject: true)
    }

    private func verifyRemoval(eventFirst: Bool, reject: Bool = false) async throws {
        let fixture = CollectionFixture()
        let member = Self.asset(1)
        let library = MediaLibrarySnapshot(assets: [member, Self.asset(2), Self.asset(3)])
        let album = Album(id: UUID(4), name: "Road Trip", createdAt: .distantPast)
        var contents = AlbumContents()
        contents.albums = [album]
        contents.memberships = [.init(albumID: album.id, assetID: member.id, addedAt: .distantPast)]
        let initial = CollectionProjection(library: library, contents: contents, revision: 0)
        let committed = LockIsolated(initial)
        let attempts = LockIsolated<[CollectionFixture.AppliedCommand]>([])
        let reads = LockIsolated<[UInt64]>([])
        let completion = AsyncStream<Void>.makeStream()
        defer { completion.continuation.finish() }

        let store = fixture.store(retaining: member, withIncrementingUUID: true)
        store.dependencies.mediaLibrary.collections.load = { session in
            guard session == fixture.active.value else {
                throw CancellationError()
            }

            let projection = committed.value
            reads.withValue { $0.append(projection.revision) }
            return projection
        }
        store.dependencies.mediaLibrary.collections.apply = { command, session, revision in
            attempts.withValue { $0.append(.init(command: command, session: session, revision: revision)) }
            guard !reject, session == fixture.active.value, revision == committed.value.revision,
                  case let .remove(albumID, ids) = command
            else {
                throw CollectionEditError.staleSelection
            }

            committed.withValue { current in
                var updated = current.contents
                updated.memberships.removeAll { $0.albumID == albumID && ids.contains($0.assetID) }
                current = .init(library: current.library, contents: updated, revision: revision + 1)
            }
            fixture.watermark.setValue(revision + 1)
            if eventFirst {
                fixture.observer.value?.yield(revision + 1)
                // Hold the apply return until the observer's read has been accepted.
                for await _ in completion.stream {
                    break
                }
            }
        }

        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        try #require(fixture.observer.value != nil)
        await store.receive(.shell(.collections(.changed(session, 0))))
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(initial)))))
        try #require(store.state.shell.collections.projection == initial)
        await store.send(.shell(.tabSelected(.collections)))
        let entry = MediaViewerEntry(
            destination: .album(album.id),
            session: session,
            anchor: .init(assetID: member.id, screenY: 24, orderedIDs: [member.id]),
        )
        await store.send(.shell(.viewerOpened(entry)))
        let token = try #require(store.state.shell.viewer?.token)
        await store.send(.shell(.viewer(token, .panelChanged(.actions))))
        let viewer = try #require(store.state.shell.viewer)
        try #require(viewer.panel == .actions)
        var forwarded: [VaultFeature.Action] = []
        let callbacks = MediaViewerView.makePanelCallbacks(
            viewer: viewer,
            isCurrentPanel: { token, generation in
                VaultShellView.isCurrentPanel(viewer: store.state.shell.viewer, token: token, generation: generation)
            },
            isCurrent: { store.state.shell.viewer?.accepts($0) == true && !store.state.shell.isViewerConcealed },
            onAction: { forwarded.append(.shell(.viewer($0, $1))) },
        )
        let command = CollectionCommand.remove(albumID: album.id, assetIDs: [member.id])
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        func remaining() throws -> Duration {
            let budget = ContinuousClock.now.duration(to: deadline)
            try #require(budget > .zero, "Remove exceeded five seconds")
            return budget
        }

        callbacks.send(.removeFromAlbumTapped)
        try #require(forwarded == [.shell(.viewer(token, .removeFromAlbumTapped))])
        await store.send(forwarded[0])
        try await store.receive(
            .shell(.collections(.submit(command, session: session, revision: 0, readID: 1))),
            timeout: remaining(),
        )
        let finished = VaultFeature.Action.shell(.collections(.editCompleted(session, editID: 1, succeeded: !reject)))
        if !eventFirst {
            try await store.receive(finished, timeout: remaining())
            if !reject {
                fixture.observer.value?.yield(fixture.watermark.value)
            }
        }
        if !reject {
            try await store.receive(.shell(.collections(.changed(session, 1))), timeout: remaining())
            try #require(fixture.watermark.value == 1)
            try #require(store.state.shell.collections.readID == 2, "Revision must schedule the automatic read")
            try await store.receive(
                .shell(.collections(.loaded(session, readID: 2, .success(committed.value)))),
                timeout: remaining(),
            )
            try #require(store.state.shell.collections.projection == committed.value)
            if eventFirst {
                try #require(store.state.shell.collections.isSaving)
                completion.continuation.finish()
                try await store.receive(finished, timeout: remaining())
            }
        }
        let expected = CollectionFixture.AppliedCommand(command: command, session: session, revision: 0)
        try #require(attempts.value == [expected])
        try #require(!store.state.shell.collections.isSaving)
        try #require(store.state.shell.collections.editFailed == reject)
        try #require(reads.value == (reject ? [0] : [0, 1]))
        let final = try #require(store.state.shell.collections.projection)
        try #require(final.revision == (reject ? 0 : 1))
        try #require(final.contents.albums == [album])
        try #require(final.contents.memberships == (reject ? initial.contents.memberships : []))
        try #require(final.library == library)
        try #require(store.state.shell.library.assets == library.assets)
        let current = try #require(store.state.shell.viewer)
        try #require(current.id == viewer.id && current.entry == entry)
        try #require(current.currentID == member.id && current.panel == nil)
        // Loading temporarily withdraws eligibility and retires the old presentation.
        try #require(current.accepts(token) == reject)
        try #require(current.accepts(current.token))
        callbacks.send(.removeFromAlbumTapped)
        try #require(forwarded.count == 1)
        _ = try remaining()
        await store.send(.shell(.viewer(current.token, .dismissed)))
        #expect(store.state.shell.viewer == nil)
        #expect(store.state.shell.viewerReturnEntry == entry)
        #expect(store.state.shell.selectedTab == .collections)
        await store.send(.lock)
        await store.finish()
        #expect(attempts.value == [expected])
    }

    @Test("collection fixture publishes the revision for each applied membership change")
    func collectionFixtureKeepsProjectionAndRevisionInSync() async throws {
        let access = CollectionAccess()
        let session = access.begin()
        access.didChange()
        let asset = Self.asset(1)
        let albumID = UUID(2)
        var contents = AlbumContents()
        contents.albums = [Album(id: albumID, name: "Road Trip", createdAt: .distantPast)]
        let initialProjection = CollectionProjection(
            library: MediaLibrarySnapshot(assets: [asset]),
            contents: contents,
            revision: 1,
        )
        let projection = LockIsolated(initialProjection)
        let client = MediaCollectionsClient(
            beginSession: { session },
            endSession: { access.end() },
            currentSession: { access.session },
            load: { requestedSession in
                try access.require(requestedSession)
                return projection.value
            },
            apply: { command, requestedSession, expectedRevision in
                try access.require(requestedSession)
                let current = projection.value
                guard current.revision == expectedRevision else {
                    throw CancellationError()
                }
                guard case let .add(commandAlbumID, assetIDs, date) = command,
                      commandAlbumID == albumID,
                      assetIDs == [asset.id]
                else {
                    throw CancellationError()
                }

                projection.withValue { snapshot in
                    var updated = snapshot.contents
                    updated.memberships.append(AlbumMembership(
                        albumID: albumID,
                        assetID: asset.id,
                        addedAt: date,
                    ))
                    snapshot = CollectionProjection(
                        library: snapshot.library,
                        contents: updated,
                        revision: expectedRevision + 1,
                    )
                }
                access.didChange()
            },
            changes: access.changes,
            revision: { access.revision },
        )
        var revisions = client.changes(session).makeAsyncIterator()
        #expect(await revisions.next() == 1)

        try await client.apply(.add(albumID: albumID, assetIDs: [asset.id], date: .distantFuture), session, 1)

        let loaded = try await client.load(session)
        #expect(client.revision() == loaded.revision)
        #expect(loaded.revision == 2)
        #expect(loaded.contents.memberships == [AlbumMembership(
            albumID: albumID,
            assetID: asset.id,
            addedAt: .distantFuture,
        )])
        #expect(await revisions.next() == loaded.revision)
    }

    @Test
    func `reauthentication requires a new recovered read and rejects edits from the previous presentation`(
    ) async throws {
        let fixture = CollectionFixture()
        let first = Self.asset(1)
        let second = Self.asset(2)
        let store = fixture.store(retaining: first)
        var reads = fixture.reads.makeAsyncIterator()

        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        #expect(store.state.shell.library.assets.isEmpty)
        #expect(store.state.shell.collections.projection == nil)
        await store.receive(.shell(.collections(.changed(session, 0))))
        let initialRead = try #require(await reads.next())
        let firstProjection = Self.projection(first)
        initialRead.resume(returning: firstProjection)
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(firstProjection)))))
        #expect(store.state.shell.library.assets == [first])
        #expect(store.state.shell.collections.projection == firstProjection)

        await store.send(.lock)
        #expect(fixture.active.value == nil)
        #expect(store.state.shell.collections == .init())
        #expect(store.state.shell.library.assets == [first])
        let oldEdit = VaultFeature.Action.shell(.collections(.submit(
            .setFavorite(assetID: first.id, value: false),
            session: session,
            revision: 0,
            readID: 1,
        )))
        await store.send(oldEdit)
        await fixture.unlock(store)
        let nextSession = try #require(store.state.shell.collections.session)
        #expect(nextSession != session)
        #expect(store.state.shell.library.assets.isEmpty)
        await store.receive(.shell(.collections(.changed(nextSession, 0))))
        let nextRead = try #require(await reads.next())
        await store.send(.shell(.collections(.loaded(session, readID: 1, .success(firstProjection)))))
        #expect(store.state.shell.collections.projection == nil)
        nextRead.resume(throwing: MediaLibraryStoreError.unavailable)
        await store.receive(.shell(.collections(.loaded(nextSession, readID: 1, .failure(.unavailable)))))
        #expect(store.state.shell.library.assets.isEmpty)
        #expect(store.state.shell.collections.failed)

        let library = MediaLibrarySnapshot(assets: [second])
        await store.send(.shell(.collections(.retry(session: nextSession))))
        let partialRead = try #require(await reads.next())
        partialRead.resume(throwing: CollectionProjectionFailure.organizationUnavailable(
            library: library,
            revision: 0,
            recoveryFiltered: true,
        ))
        await store.receive(.shell(.collections(.organizationUnavailable(
            nextSession,
            readID: 2,
            library: library,
            revision: 0,
            recoveryFiltered: true,
        ))))
        #expect(store.state.shell.library.assets == [second])
        #expect(store.state.shell.collections.failed)
        #expect(store.state.shell.collections.projection == nil)
        let command = CollectionCommand.setFavorite(assetID: second.id, value: false)
        await store.send(.shell(.collections(.submit(command, session: nextSession, revision: 0, readID: 2))))
        #expect(fixture.applied.value.isEmpty)

        await store.send(.shell(.collections(.retry(session: nextSession))))
        let retryRead = try #require(await reads.next())
        let fresh = Self.projection(second)
        retryRead.resume(returning: fresh)
        await store.receive(.shell(.collections(.loaded(nextSession, readID: 3, .success(fresh)))))
        await store.send(oldEdit)
        await store.send(.shell(.collections(.submit(command, session: nextSession, revision: 0, readID: 2))))
        await store.send(.shell(.collections(.submit(
            .setFavorite(assetID: first.id, value: true),
            session: nextSession,
            revision: 0,
            readID: 3,
        ))))
        #expect(fixture.applied.value.isEmpty)
        #expect(store.state.shell.collections.editID == 0)
        #expect(!store.state.shell.collections.isSaving)
        await store.send(.shell(.collections(.submit(command, session: nextSession, revision: 0, readID: 3))))
        await store.receive(.shell(.collections(.editCompleted(nextSession, editID: 1, succeeded: true))))
        #expect(fixture.applied.value == [command])
        #expect(store.state.shell.collections.editID == 1)
        #expect(!store.state.shell.collections.editFailed)
        fixture.failWrites.setValue(true)
        await store.send(.shell(.collections(.submit(command, session: nextSession, revision: 0, readID: 3))))
        await store.receive(.shell(.collections(.editCompleted(nextSession, editID: 2, succeeded: false))))
        await store.send(.shell(.collections(.editCompleted(nextSession, editID: 1, succeeded: true))))
        await store.send(.shell(.collections(.submit(command, session: nextSession, revision: 0, readID: 2))))
        #expect(store.state.shell.collections.editID == 2)
        #expect(store.state.shell.collections.editFailed)
        #expect(fixture.applied.value == [command])
        await store.send(.lock)
        await store.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func `viewer organization commands preserve the five action history`() async throws {
        let fixture = CollectionFixture()
        let favoriteOnAsset = Self.asset(4)
        let favoriteOffAsset = Self.asset(5)
        let albumAsset = Self.asset(6)
        let albumID = UUID(7)
        let addedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let store = fixture.store(retaining: favoriteOnAsset, withIncrementingUUID: true)
        store.exhaustivity = .off(showSkippedAssertions: false)
        var reads = fixture.reads.makeAsyncIterator()

        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        await store.receive(.shell(.collections(.changed(session, 0))))
        let initialRead = try #require(await reads.next())
        var contents = AlbumContents()
        contents.favoriteIDs = [favoriteOffAsset.id]
        contents.albums = [Album(id: albumID, name: "Road Trip", createdAt: addedAt)]
        contents.memberships = [AlbumMembership(
            albumID: albumID,
            assetID: albumAsset.id,
            addedAt: addedAt,
        )]
        let initialProjection = CollectionProjection(
            library: .init(assets: [favoriteOnAsset, favoriteOffAsset, albumAsset]),
            contents: contents,
            revision: 0,
        )
        initialRead.resume(returning: initialProjection)
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(initialProjection)))))

        let favoriteOn = CollectionCommand.setFavorite(assetID: favoriteOnAsset.id, value: true)
        let addToAlbum = CollectionCommand.add(albumID: albumID, assetIDs: [favoriteOnAsset.id], date: addedAt)
        let favoriteOff = CollectionCommand.setFavorite(assetID: favoriteOffAsset.id, value: false)
        let removeFromAlbum = CollectionCommand.remove(albumID: albumID, assetIDs: [albumAsset.id])
        func applied(_ command: CollectionCommand) -> CollectionFixture.AppliedCommand {
            .init(command: command, session: session, revision: 0)
        }
        var commandContexts: [ViewerCommandContext] = []
        let commandClock = ContinuousClock()
        func context(for viewer: MediaViewerState, command: CollectionCommand) -> ViewerCommandContext {
            .init(
                command: command,
                destination: viewer.entry.destination,
                selectedAssetID: viewer.currentID,
                viewerID: viewer.id,
                token: viewer.token,
                session: viewer.entry.session,
                readID: String(describing: store.state.shell.collections.readID),
                editIDBefore: String(describing: store.state.shell.collections.editID),
            )
        }
        func receiveCommand(
            _ command: CollectionCommand,
            editID: UInt64,
            receivesSubmissionEffect: Bool = true,
            after send: () async -> Void,
        ) async throws {
            let appliedBefore = fixture.applied.value
            let deadline = commandClock.now.advanced(by: .seconds(5))
            await send()
            try #require(commandClock.now < deadline, "The command must reach the apply boundary within five seconds")
            if receivesSubmissionEffect {
                let submissionTimeout = commandClock.now.duration(to: deadline)
                await store.receive(
                    .shell(.collections(.submit(command, session: session, revision: 0, readID: 1))),
                    timeout: submissionTimeout,
                )
            }
            try #require(commandClock.now < deadline, "The command must reach the apply boundary within five seconds")
            let completionTimeout = commandClock.now.duration(to: deadline)
            await store.receive(
                .shell(.collections(.editCompleted(session, editID: editID, succeeded: true))),
                timeout: completionTimeout,
            )
            try #require(
                fixture.applied.value == appliedBefore + [command],
                "The command must apply exactly once before the next command starts",
            )
            try #require(
                !store.state.shell.collections.isSaving,
                "The command must finish before the next command starts",
            )
            try #require(
                !store.state.shell.collections.editFailed,
                "The command must succeed before the next command starts",
            )
            try #require(
                commandClock.now < deadline,
                "The command must settle within its original five-second deadline",
            )
        }

        let libraryEntry = MediaViewerEntry(
            destination: .library,
            session: session,
            anchor: .init(
                assetID: favoriteOnAsset.id,
                screenY: 80,
                orderedIDs: [favoriteOnAsset.id, favoriteOffAsset.id, albumAsset.id],
            ),
        )
        await store.send(.shell(.viewerOpened(libraryEntry)))
        let firstViewer = try #require(store.state.shell.viewer)
        #expect(firstViewer.currentID == favoriteOnAsset.id)
        commandContexts.append(context(for: firstViewer, command: favoriteOn))
        try await receiveCommand(favoriteOn, editID: 1) {
            await store.send(.shell(.viewer(firstViewer.token, .favoriteTapped)))
        }
        #expect(fixture.applied.value == [favoriteOn])
        #expect(fixture.appliedWithAuthority.value == [applied(favoriteOn)])

        let viewerForAlbum = try #require(store.state.shell.viewer)
        await store.send(.shell(.viewer(viewerForAlbum.token, .panelChanged(.addToAlbum))))
        try commandContexts.append(context(for: #require(store.state.shell.viewer), command: addToAlbum))
        try await receiveCommand(addToAlbum, editID: 2, receivesSubmissionEffect: false) {
            await store.send(.shell(.collections(.submit(addToAlbum, session: session, revision: 0, readID: 1))))
        }
        #expect(fixture.applied.value == [favoriteOn, addToAlbum])
        #expect(fixture.appliedWithAuthority.value == [applied(favoriteOn), applied(addToAlbum)])

        let viewerBeforePageChange = try #require(store.state.shell.viewer)
        await store.send(.shell(.viewer(viewerBeforePageChange.token, .dismissed)))
        await store.send(.shell(.viewerOpened(libraryEntry)))
        let viewerForFirstFavoriteOff = try #require(store.state.shell.viewer)
        await store.send(.shell(.viewer(
            viewerForFirstFavoriteOff.token,
            .pageSettled(favoriteOffAsset.id),
        )))
        let selectedFavoriteOffPage = try #require(store.state.shell.viewer)
        #expect(selectedFavoriteOffPage.currentID == favoriteOffAsset.id)
        commandContexts.append(context(for: selectedFavoriteOffPage, command: favoriteOff))
        try await receiveCommand(favoriteOff, editID: 3) {
            await store.send(.shell(.viewer(selectedFavoriteOffPage.token, .favoriteTapped)))
        }
        #expect(fixture.applied.value == [favoriteOn, addToAlbum, favoriteOff])
        #expect(fixture.appliedWithAuthority.value == [applied(favoriteOn), applied(addToAlbum), applied(favoriteOff)])

        let favoriteOffViewer = try #require(store.state.shell.viewer)
        await store.send(.shell(.viewer(favoriteOffViewer.token, .dismissed)))
        await store.send(.shell(.tabSelected(.collections)))
        let favoritesEntry = MediaViewerEntry(
            destination: .favorites,
            session: session,
            anchor: .init(assetID: favoriteOffAsset.id, screenY: 80, orderedIDs: [favoriteOffAsset.id]),
        )
        await store.send(.shell(.viewerOpened(favoritesEntry)))
        let favoriteViewer = try #require(store.state.shell.viewer)
        #expect(favoriteViewer.currentID == favoriteOffAsset.id)
        commandContexts.append(context(for: favoriteViewer, command: favoriteOff))
        do {
            try await receiveCommand(favoriteOff, editID: 4) {
                await store.send(.shell(.viewer(favoriteViewer.token, .favoriteTapped)))
            }
        } catch {
            #expect(
                fixture.applied.value == [favoriteOn, addToAlbum, favoriteOff],
                "A failed fourth command must leave the history at its existing applied prefix",
            )
            throw error
        }
        #expect(fixture.applied.value == [favoriteOn, addToAlbum, favoriteOff, favoriteOff])
        #expect(fixture.appliedWithAuthority.value == [
            applied(favoriteOn),
            applied(addToAlbum),
            applied(favoriteOff),
            applied(favoriteOff),
        ])

        let favoritesViewerBeforeAlbum = try #require(store.state.shell.viewer)
        await store.send(.shell(.viewer(favoritesViewerBeforeAlbum.token, .dismissed)))
        let albumEntry = MediaViewerEntry(
            destination: .album(albumID),
            session: session,
            anchor: .init(assetID: albumAsset.id, screenY: 80, orderedIDs: [albumAsset.id]),
        )
        await store.send(.shell(.viewerOpened(albumEntry)))
        let albumViewer = try #require(store.state.shell.viewer)
        #expect(albumViewer.currentID == albumAsset.id)
        commandContexts.append(context(for: albumViewer, command: removeFromAlbum))
        try await receiveCommand(removeFromAlbum, editID: 5) {
            await store.send(.shell(.viewer(albumViewer.token, .removeFromAlbumTapped)))
        }
        #expect(fixture.applied.value == [favoriteOn, addToAlbum, favoriteOff, favoriteOff, removeFromAlbum])
        #expect(fixture.appliedWithAuthority.value == [
            applied(favoriteOn),
            applied(addToAlbum),
            applied(favoriteOff),
            applied(favoriteOff),
            applied(removeFromAlbum),
        ])
        #expect(commandContexts.map(\.command) == [favoriteOn, addToAlbum, favoriteOff, favoriteOff, removeFromAlbum])
        #expect(commandContexts.map(\.destination) == [.library, .library, .library, .favorites, .album(albumID)])
        #expect(commandContexts.map(\.selectedAssetID) == [
            favoriteOnAsset.id,
            favoriteOnAsset.id,
            favoriteOffAsset.id,
            favoriteOffAsset.id,
            albumAsset.id,
        ])
        #expect(commandContexts.map(\.session) == Array(repeating: session, count: 5))
        #expect(commandContexts.map(\.readID) == Array(repeating: "1", count: 5))
        #expect(commandContexts.map(\.editIDBefore) == ["0", "1", "2", "3", "4"])
        #expect(commandContexts.map(\.token).map(\.session) == Array(repeating: session, count: 5))
        #expect(commandContexts[0].viewerID == commandContexts[1].viewerID)
        #expect(commandContexts[0].token == commandContexts[1].token)
        #expect(commandContexts[0].viewerID != commandContexts[2].viewerID)
        #expect(commandContexts[2].viewerID != commandContexts[3].viewerID)
        #expect(commandContexts[3].viewerID != commandContexts[4].viewerID)
        #expect(commandContexts[2].token != commandContexts[3].token)
        #expect(store.state.shell.collections.editID == 5)
        await store.send(.lock)
        #expect(store.state.phase == .locked)
        #expect(store.state.shell.viewer == nil)
        #expect(store.state.shell.collections == .init())
        #expect(fixture.active.value == nil)
        await store.finish()
        #expect(fixture.applied.value == [favoriteOn, addToAlbum, favoriteOff, favoriteOff, removeFromAlbum])
        #expect(fixture.appliedWithAuthority.value == [
            applied(favoriteOn),
            applied(addToAlbum),
            applied(favoriteOff),
            applied(favoriteOff),
            applied(removeFromAlbum),
        ])
    }

    @Test(.timeLimit(.minutes(1)))
    func `collection submissions reject stale authority and duplicates while saving`() async throws {
        let session = CollectionSession(id: UUID(71))
        let staleSession = CollectionSession(id: UUID(72))
        let asset = Self.asset(7)
        let projection = Self.projection(asset)
        let activeSession = LockIsolated<CollectionSession?>(session)
        let loads = LockIsolated(0)
        let revisionReads = LockIsolated(0)
        let appliedCommands = LockIsolated<[CollectionCommand]>([])
        let applyGateReady = AsyncStream<CollectionCommand>.makeStream(bufferingPolicy: .unbounded)
        let applyGate = LockIsolated<CheckedContinuation<Void, Never>?>(nil)
        let client = MediaCollectionsClient(
            beginSession: { session },
            endSession: { activeSession.setValue(nil) },
            currentSession: { activeSession.value },
            load: { _ in
                loads.withValue { $0 += 1 }
                return projection
            },
            apply: { command, _, _ in
                appliedCommands.withValue { $0.append(command) }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    applyGate.setValue(continuation)
                    applyGateReady.continuation.yield(command)
                }
            },
            changes: { _ in AsyncStream { $0.finish() } },
            revision: {
                revisionReads.withValue { $0 += 1 }
                return 0
            },
        )
        let command = CollectionCommand.setFavorite(assetID: asset.id, value: true)
        let store = TestStore(initialState: MediaCollectionsFeature.State(session: session, projection: projection)) {
            MediaCollectionsFeature()
        } withDependencies: {
            $0.mediaLibrary.collections = client
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        var applyStarted = applyGateReady.stream.makeAsyncIterator()
        await store.send(.submit(command, session: staleSession, revision: 0, readID: 0))
        #expect(loads.value == 0, "A stale session must not start a projection reload")
        await store.send(.submit(command, session: session, revision: 1, readID: 0))
        #expect(loads.value == 0, "A locally stale revision must not start a projection reload")
        await store.send(.submit(command, session: session, revision: 0, readID: 1))
        #expect(loads.value == 0, "A locally stale read ID must not start a projection reload")
        #expect(store.state.readState == .ready(projection))
        #expect(store.state.editID == 0)
        #expect(!store.state.isSaving)
        #expect(revisionReads.value == 0)
        #expect(appliedCommands.value.isEmpty)

        await store.send(.submit(command, session: session, revision: 0, readID: 0))
        #expect(await applyStarted.next() == command)
        #expect(store.state.isSaving)
        #expect(store.state.editID == 1)

        await store.send(.submit(command, session: session, revision: 0, readID: 0))
        #expect(store.state.isSaving)
        #expect(loads.value == 0, "A duplicate while saving must not start a projection reload")
        #expect(revisionReads.value == 1)
        #expect(appliedCommands.value == [command])

        let releaseApply = try #require(applyGate.value)
        releaseApply.resume()
        await store.receive(.editCompleted(session, editID: 1, succeeded: true))
        #expect(!store.state.isSaving)
        #expect(store.state.editID == 1)
        await store.finish()

        let missingProjectionStore = TestStore(initialState: MediaCollectionsFeature.State(session: session)) {
            MediaCollectionsFeature()
        } withDependencies: {
            $0.mediaLibrary.collections = client
        }
        missingProjectionStore.exhaustivity = .off(showSkippedAssertions: false)
        await missingProjectionStore.send(.submit(command, session: session, revision: 0, readID: 0))
        #expect(missingProjectionStore.state.readState == .waiting)
        #expect(loads.value == 0, "A submission without an accepted projection must not issue an implicit reload")
        #expect(revisionReads.value == 1)
        #expect(appliedCommands.value == [command])
        await missingProjectionStore.finish()

        activeSession.setValue(staleSession)
        let replacedSessionStore = TestStore(
            initialState: MediaCollectionsFeature.State(session: session, projection: projection),
        ) {
            MediaCollectionsFeature()
        } withDependencies: {
            $0.mediaLibrary.collections = client
        }
        replacedSessionStore.exhaustivity = .off(showSkippedAssertions: false)
        await replacedSessionStore.send(.submit(command, session: session, revision: 0, readID: 0))
        #expect(replacedSessionStore.state.session == nil)
        #expect(replacedSessionStore.state.projection == nil)
        #expect(loads.value == 0, "A replacement-session guard must not reload from the stale submission")
        #expect(revisionReads.value == 1)
        #expect(appliedCommands.value == [command])
        await replacedSessionStore.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func `writer drift reloads before a collection command can apply`() async throws {
        let session = CollectionSession(id: UUID(73))
        let first = Self.asset(8)
        let second = Self.asset(9)
        let original = Self.projection(first, revision: 0)
        let latest = Self.projection(second, revision: 1)
        let activeSession = LockIsolated<CollectionSession?>(session)
        let loads = LockIsolated(0)
        let (readRelease, readReleaseEmitter) = AsyncStream<Void>.makeStream(
            bufferingPolicy: .bufferingNewest(1),
        )
        defer {
            _ = readReleaseEmitter.yield(())
            readReleaseEmitter.finish()
        }
        let appliedCommands = LockIsolated<[CollectionCommand]>([])
        let client = MediaCollectionsClient(
            beginSession: { session },
            endSession: { activeSession.setValue(nil) },
            currentSession: { activeSession.value },
            load: { _ in
                loads.withValue { $0 += 1 }
                for await _ in readRelease {
                    break
                }
                return latest
            },
            apply: { command, _, _ in appliedCommands.withValue { $0.append(command) } },
            changes: { _ in AsyncStream { $0.finish() } },
            revision: { 1 },
        )
        let command = CollectionCommand.setFavorite(assetID: second.id, value: false)
        let store = TestStore(initialState: MediaCollectionsFeature.State(session: session, projection: original)) {
            MediaCollectionsFeature()
        } withDependencies: {
            $0.mediaLibrary.collections = client
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.submit(command, session: session, revision: 0, readID: 0))
        try #require(
            store.state.readID == 1,
            "Writer drift must advance the read ID before the test waits for its replacement read",
        )
        #expect(store.state.readID == 1)
        #expect(store.state.readState == .loading)
        #expect(store.state.editID == 0)
        #expect(!store.state.isSaving)
        #expect(appliedCommands.value.isEmpty)

        await store.send(.loaded(session, readID: 0, .success(original)))
        #expect(store.state.readID == 1)
        #expect(store.state.readState == .loading)
        #expect(appliedCommands.value.isEmpty)

        _ = readReleaseEmitter.yield(())
        readReleaseEmitter.finish()
        await store.receive(.loaded(session, readID: 1, .success(latest)))
        #expect(loads.value == 1)
        #expect(store.state.readID == 1)
        #expect(store.state.readState == .ready(latest))
        #expect(appliedCommands.value.isEmpty)

        await store.send(.submit(command, session: session, revision: 1, readID: 1))
        await store.receive(.editCompleted(session, editID: 1, succeeded: true))
        #expect(store.state.editID == 1)
        #expect(!store.state.isSaving)
        #expect(appliedCommands.value == [command])
        await store.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func `favorite and Unfavorite refresh the accepted viewer projection`() async throws {
        let fixture = CollectionFixture()
        let resource = Self.resource()
        let asset = Self.asset(1, resources: [resource])
        let store = fixture.store(retaining: asset)
        store.dependencies.uuid = .constant(UUID(23))
        var reads = fixture.reads.makeAsyncIterator()
        let fixtureSize = CGSize(width: 128, height: 64)
        let originalBytes = Self.makeImageData(color: .magenta, size: fixtureSize)
        let refreshedBytes = Self.makeImageData(color: .cyan, size: fixtureSize)
        let staleRenditionBytes = Self.makeImageData(
            color: .yellow,
            size: CGSize(width: 256, height: 128),
        )
        let currentImageData = LockIsolated(originalBytes)
        var client = MediaLibraryClient.testValue
        client.resourceData = { _ in currentImageData.value }
        client.collections.currentSession = { fixture.active.value }
        let renditionGate = ViewerRenditionGate()
        let deliveredDimensions = LockIsolated<[CGSize]>([])
        let imageDeliveries = AsyncStream<UInt64>.makeStream()
        var imageEvents = imageDeliveries.stream.makeAsyncIterator()

        func isLiveImageRequestPermitted(_ request: MediaViewerImageRequest) -> Bool {
            guard let liveViewer = store.state.shell.viewer,
                  liveViewer.accepts(request.token),
                  !store.state.shell.isViewerConcealed,
                  request.resourceGeneration == client.currentResourceLoadGeneration,
                  client.collections.currentSession() == request.token.session
            else {
                return false
            }

            let currentCollections = store.state.shell.collections
            guard currentCollections.session == request.token.session,
                  let snapshot = MediaCollectionsFeature.viewerLibrary(in: currentCollections.readState),
                  !snapshot.recoveryWithheldResourceIDs.contains(request.resource.id),
                  let liveAsset = snapshot.assets.first(where: { $0.id == request.assetID })
            else {
                return false
            }

            return liveAsset.resources.contains(request.resource)
        }

        func pagerModel(
            _ viewer: MediaViewerState,
            resources: [UUID: MediaResource],
            readID: UInt64,
            isLoading: Bool,
            isReadFailed: Bool = false,
        ) -> MediaViewerPager {
            MediaViewerPager(
                viewer: viewer,
                client: client,
                resources: resources,
                readID: readID,
                isLoading: isLoading,
                isReadFailed: isReadFailed,
                isEditable: true,
                permits: isLiveImageRequestPermitted,
                onAction: { _ in },
                isInteractionCurrent: { true },
                onDismissal: { _, _ in },
                onDimensions: { _, dimensions in
                    deliveredDimensions.withValue { $0.append(dimensions) }
                    imageDeliveries.continuation.yield(readID)
                },
            )
        }

        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        await store.receive(.shell(.collections(.changed(session, 0))))
        let initialRead = try #require(await reads.next())
        let initial = Self.projection(asset, favorite: false)
        initialRead.resume(returning: initial)
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(initial)))))

        let entry = MediaViewerEntry(
            destination: .library,
            session: session,
            anchor: .init(assetID: asset.id, screenY: 80, orderedIDs: [asset.id]),
        )
        await store.send(.shell(.viewerOpened(entry)))
        let opened = try #require(store.state.shell.viewer)
        #expect(opened.currentID == asset.id)

        let pager = MediaViewerPagerController(
            imageLoader: MediaViewerImageLoader(),
            decodeImage: { request, data in
                await renditionGate.decode(
                    request,
                    data: data,
                    staleData: staleRenditionBytes,
                )
            },
        )
        let initialReadID = store.state.shell.collections.readID
        pager.apply(pagerModel(
            opened,
            resources: [asset.id: resource],
            readID: initialReadID,
            isLoading: false,
        ))
        let collection = try #require(pager.view as? UICollectionView)
        collection.frame = CGRect(x: 0, y: 0, width: 320, height: 400)
        collection.layoutIfNeeded()
        pager.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        pager.viewDidLayoutSubviews()
        var receivedInitialImage = false
        while let readID = await imageEvents.next() {
            if readID == initialReadID {
                receivedInitialImage = true
                break
            }
        }
        #expect(receivedInitialImage)
        let cell = try #require(
            collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? MediaViewerPageCell,
        )
        let scroll = try #require(cell.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
        let imageView = try #require(scroll.subviews.compactMap { $0 as? UIImageView }.first)
        #expect(cell.hasImage)
        let initialRequest = try #require(cell.displayedRequest)
        #expect(isLiveImageRequestPermitted(initialRequest))
        scroll.setZoomScale(2.5, animated: false)
        scroll.setContentOffset(CGPoint(x: 180, y: 120), animated: false)
        func normalizedFocalPoint() -> CGPoint {
            let point = imageView.convert(
                CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY),
                from: scroll,
            )
            return CGPoint(x: point.x / imageView.bounds.width, y: point.y / imageView.bounds.height)
        }
        let initialFocalPoint = normalizedFocalPoint()
        #expect(cell.zoomScale > 1)

        let addFavorite = CollectionCommand.setFavorite(assetID: asset.id, value: true)
        currentImageData.withValue { $0 = refreshedBytes }
        await store.send(.shell(.viewer(opened.token, .favoriteTapped)))
        await store.receive(.shell(.collections(.submit(
            addFavorite,
            session: session,
            revision: 0,
            readID: 1,
        ))))
        await store.receive(.shell(.collections(.editCompleted(session, editID: 1, succeeded: true))))
        #expect(fixture.applied.value == [addFavorite])

        fixture.change(to: 1)
        await store.receive(.shell(.collections(.changed(session, 1))))
        let supersededFavoriteRead = try #require(await reads.next())
        #expect(store.state.shell.collections.isLoading)
        let unavailableViewer = try #require(store.state.shell.viewer)
        #expect(unavailableViewer.token != opened.token)
        #expect(!isLiveImageRequestPermitted(initialRequest))
        pager.apply(pagerModel(
            unavailableViewer,
            resources: [:],
            readID: store.state.shell.collections.readID,
            isLoading: true,
        ))
        #expect(!cell.hasImage)
        #expect(cell.displayedRequest == nil)
        #expect(abs(cell.zoomScale - 1) < 0.01)

        fixture.change(to: 2)
        await store.receive(.shell(.collections(.changed(session, 2))))
        let favoriteRead = try #require(await reads.next())
        #expect(store.state.shell.collections.isLoading)
        let supersedingViewer = try #require(store.state.shell.viewer)
        pager.apply(pagerModel(
            supersedingViewer,
            resources: [:],
            readID: store.state.shell.collections.readID,
            isLoading: true,
        ))
        let favorite = Self.projection(asset, revision: 2)
        favoriteRead.resume(returning: favorite)
        await store.receive(.shell(.collections(.loaded(session, readID: 3, .success(favorite)))))
        supersededFavoriteRead.resume(returning: initial)
        await store.send(.shell(.collections(.loaded(session, readID: 2, .success(initial)))))
        #expect(store.state.shell.collections.projection == favorite)
        #expect(store.state.shell.collections.readID == 3)

        let returned = try #require(store.state.shell.viewer)
        let returnedReadID = store.state.shell.collections.readID
        await renditionGate.suspendAfterNextDecode()
        pager.apply(pagerModel(
            returned,
            resources: [asset.id: resource],
            readID: returnedReadID,
            isLoading: false,
        ))
        collection.layoutIfNeeded()
        pager.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        var receivedFavoriteImage = false
        while let readID = await imageEvents.next() {
            if readID == returnedReadID {
                receivedFavoriteImage = true
                break
            }
        }
        #expect(receivedFavoriteImage)
        #expect(cell.hasImage)
        #expect(cell.displayedRequest?.token == returned.token)
        #expect(abs(cell.zoomScale - 2.5) < 0.01)
        let restoredFocalPoint = normalizedFocalPoint()
        #expect(abs(restoredFocalPoint.x - initialFocalPoint.x) < 0.02)
        #expect(abs(restoredFocalPoint.y - initialFocalPoint.y) < 0.02)
        #expect(returned.id == opened.id)
        #expect(returned.currentID == opened.currentID)
        #expect(returned.token != opened.token)
        let preUnfavoriteZoomScale = cell.zoomScale
        let preUnfavoriteFocalPoint = normalizedFocalPoint()
        let retiredRequest = try #require(await renditionGate.waitForSuspendedRequest())
        #expect(retiredRequest.token == returned.token)
        #expect(retiredRequest.assetID == asset.id)
        #expect(retiredRequest.resource == resource)

        let removeFavorite = CollectionCommand.setFavorite(assetID: asset.id, value: false)
        await store.send(.shell(.viewer(returned.token, .favoriteTapped)))
        await store.receive(.shell(.collections(.submit(
            removeFavorite,
            session: session,
            revision: 2,
            readID: 3,
        ))))
        await store.receive(.shell(.collections(.editCompleted(session, editID: 2, succeeded: true))))
        #expect(fixture.applied.value == [addFavorite, removeFavorite])

        fixture.change(to: 3)
        await store.receive(.shell(.collections(.changed(session, 3))))
        let failedRead = try #require(await reads.next())
        let unavailableUnfavoriteViewer = try #require(store.state.shell.viewer)
        #expect(unavailableUnfavoriteViewer.token != returned.token)
        pager.apply(pagerModel(
            unavailableUnfavoriteViewer,
            resources: [:],
            readID: store.state.shell.collections.readID,
            isLoading: true,
        ))
        #expect(!cell.hasImage)
        #expect(cell.displayedRequest == nil)
        #expect(abs(cell.zoomScale - 1) < 0.01)
        await renditionGate.waitForCancellation()

        failedRead.resume(throwing: MediaLibraryStoreError.unavailable)
        await store.receive(.shell(.collections(.loaded(session, readID: 4, .failure(.unavailable)))))
        #expect(store.state.shell.collections.failed)
        #expect(store.state.shell.collections.projection == nil)
        #expect(store.state.shell.viewer?.id == opened.id)
        let failedViewer = try #require(store.state.shell.viewer)
        pager.apply(pagerModel(
            failedViewer,
            resources: [:],
            readID: store.state.shell.collections.readID,
            isLoading: false,
            isReadFailed: true,
        ))
        #expect(!cell.hasImage)
        #expect(cell.displayedRequest == nil)
        #expect(abs(cell.zoomScale - 1) < 0.01)

        await store.send(.shell(.collections(.retry(session: session))))
        let unfavoriteRead = try #require(await reads.next())
        let retryingViewer = try #require(store.state.shell.viewer)
        pager.apply(pagerModel(
            retryingViewer,
            resources: [:],
            readID: store.state.shell.collections.readID,
            isLoading: true,
        ))
        let unfavorite = Self.projection(asset, revision: 3, favorite: false)
        currentImageData.withValue { $0 = refreshedBytes }
        unfavoriteRead.resume(returning: unfavorite)
        await store.receive(.shell(.collections(.loaded(session, readID: 5, .success(unfavorite)))))
        #expect(store.state.shell.collections.projection == unfavorite)
        let unfavoritedViewer = try #require(store.state.shell.viewer)
        #expect(unfavoritedViewer.id == opened.id)
        #expect(unfavoritedViewer.currentID == opened.currentID)
        #expect(unfavoritedViewer.token != returned.token)
        let unfavoriteReadID = store.state.shell.collections.readID
        let dimensionsBeforeRetry = deliveredDimensions.value.count
        pager.apply(pagerModel(
            unfavoritedViewer,
            resources: [asset.id: resource],
            readID: unfavoriteReadID,
            isLoading: false,
        ))
        collection.layoutIfNeeded()
        pager.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        await renditionGate.release()
        var receivedUnfavoriteImage = false
        while let readID = await imageEvents.next() {
            if readID == unfavoriteReadID {
                receivedUnfavoriteImage = true
                break
            }
        }
        #expect(receivedUnfavoriteImage)
        #expect(cell.hasImage)
        #expect(cell.displayedRequest?.token == unfavoritedViewer.token)
        #expect(cell.displayedRequest?.assetID == asset.id)
        #expect(cell.displayedRequest?.resource == resource)
        #expect(cell.displayedRequest?.resourceGeneration == client.currentResourceLoadGeneration)
        #expect(abs(cell.zoomScale - preUnfavoriteZoomScale) < 0.01)
        let restoredUnfavoriteFocalPoint = normalizedFocalPoint()
        #expect(abs(restoredUnfavoriteFocalPoint.x - preUnfavoriteFocalPoint.x) < 0.02)
        #expect(abs(restoredUnfavoriteFocalPoint.y - preUnfavoriteFocalPoint.y) < 0.02)
        let retryDimensions = deliveredDimensions.value.dropFirst(dimensionsBeforeRetry)
        #expect(retryDimensions.contains(CGSize(width: 128, height: 64)))
        #expect(!retryDimensions.contains(CGSize(width: 256, height: 128)))
        let currentRendition = try #require(imageView.image?.cgImage)
        let currentPixel = try #require(Self.renderedPixel(of: currentRendition))
        #expect(currentPixel[0] < 24 && currentPixel[1] > 231 && currentPixel[2] > 231)

        await store.send(.lock)
        await store.finish()
        pager.clear()
    }

    @Test
    func `the shell refreshes on durable changes and publishes only the newest complete read`() async throws {
        let fixture = CollectionFixture()
        let oldAsset = Self.asset(1)
        let newAsset = Self.asset(2)
        let store = fixture.store(retaining: oldAsset)
        var reads = fixture.reads.makeAsyncIterator()
        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        await store.receive(.shell(.collections(.changed(session, 0))))
        let initial = try #require(await reads.next())
        let old = Self.projection(oldAsset)
        initial.resume(returning: old)
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(old)))))

        await store.send(.shell(.tabSelected(.browser)))
        fixture.change(to: 1)
        await store.receive(.shell(.collections(.changed(session, 1))))
        let delayed = try #require(await reads.next())
        fixture.change(to: 2)
        await store.receive(.shell(.collections(.changed(session, 2))))
        let latest = try #require(await reads.next())
        let fresh = Self.projection(newAsset, revision: 2)
        latest.resume(returning: fresh)
        await store.receive(.shell(.collections(.loaded(session, readID: 3, .success(fresh)))))
        delayed.resume(returning: old)
        // Queued callbacks can still arrive after the writer and the newer read have finished.
        await store.send(.shell(.collections(.loaded(session, readID: 2, .success(old)))))
        await store.send(.shell(.collections(.loaded(session, readID: 2, .failure(.unavailable)))))
        await store.send(.shell(.collections(.organizationUnavailable(
            session,
            readID: 2,
            library: old.library,
            revision: 1,
            recoveryFiltered: true,
        ))))
        await store.send(.shell(.library(.librarySnapshotLoadCompleted(generation: 0, result: .success(old.library)))))
        await store.send(.shell(.library(.importOutcomeCompleted(
            generation: 0,
            result: .success(.imported(oldAsset)),
        ))))
        await store.send(.shell(.library(.duplicateDecisionCompleted(
            id: UUID(),
            generation: 0,
            result: .success(.imported(oldAsset)),
        ))))
        #expect(store.state.shell.collections.projection == fresh)
        #expect(store.state.shell.library.assets == [newAsset])
        #expect(store.state.shell.collections.readID == 3)

        // A change can precede delivery of the stream event to the reducer.
        fixture.watermark.setValue(3)
        await store.send(.shell(.collections(.submit(
            .setFavorite(assetID: newAsset.id, value: false),
            session: session,
            revision: 2,
            readID: 3,
        ))))
        let refresh = try #require(await reads.next())
        #expect(fixture.applied.value.isEmpty)
        #expect(store.state.shell.collections.projection == nil)
        refresh.resume(throwing: MediaLibraryStoreError.unavailable)
        await store.receive(.shell(.collections(.loaded(session, readID: 4, .failure(.unavailable)))))
        #expect(store.state.shell.library.assets.isEmpty)
        #expect(store.state.shell.collections.failed)
        await store.send(.lock)
        await store.finish()
    }

    @Test
    func `a completed read is compared with the writer before the revision notification arrives`() async throws {
        let fixture = CollectionFixture()
        let first = Self.asset(1)
        let second = Self.asset(2)
        let store = fixture.store(retaining: first)
        var reads = fixture.reads.makeAsyncIterator()
        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        await store.receive(.shell(.collections(.changed(session, 0))))
        let initialRead = try #require(await reads.next())
        fixture.watermark.setValue(1)
        let stale = Self.projection(first)
        initialRead.resume(returning: stale)
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(stale)))))
        #expect(store.state.shell.library.assets.isEmpty)
        #expect(store.state.shell.collections.projection == nil)
        let replacement = try #require(await reads.next())

        // A reader waiting for the store gate may observe a newer completed write.
        fixture.watermark.setValue(2)
        let fresh = Self.projection(second, revision: 2)
        replacement.resume(returning: fresh)
        await store.receive(.shell(.collections(.loaded(session, readID: 2, .success(fresh)))))
        #expect(store.state.shell.library.assets == [second])
        #expect(store.state.shell.collections.projection == fresh)
        await store.send(.lock)
        await store.finish()
    }

    @Test
    func `accepted collection projections distinguish temporary gaps from canonical removals`() async throws {
        let fixture = CollectionFixture()
        let first = Self.asset(1)
        let neighbor = Self.asset(2)
        let newcomer = Self.asset(3)
        let store = fixture.store(retaining: first)
        store.dependencies.uuid = .constant(newcomer.id)
        var reads = fixture.reads.makeAsyncIterator()
        await fixture.unlock(store)
        let session = try #require(store.state.shell.collections.session)
        let entry = MediaViewerEntry(destination: .library, session: session, anchor: .init(
            assetID: first.id,
            screenY: 24,
            orderedIDs: [first.id, neighbor.id],
        ))
        let initial = CollectionProjection(library: .init(assets: [first, neighbor]), contents: .init(), revision: 0)
        await store.receive(.shell(.collections(.changed(session, 0))))
        try #require(await reads.next()).resume(returning: initial)
        await store.receive(.shell(.collections(.loaded(session, readID: 1, .success(initial)))))
        await store.send(.shell(.viewerOpened(entry)))
        #expect(store.state.shell.viewer?.currentID == first.id)

        let gap = CollectionProjection(library: .init(
            assets: [newcomer, neighbor],
            pendingDuplicateDecisions: [],
            recoveredIngestionIDs: [],
            committedAssetIDs: [first.id, newcomer.id, neighbor.id],
        ), contents: .init(), revision: 1)
        let removed = CollectionProjection(library: .init(
            assets: [newcomer, neighbor],
            pendingDuplicateDecisions: [],
            recoveredIngestionIDs: [],
            committedAssetIDs: [newcomer.id, neighbor.id],
        ), contents: .init(), revision: 2)
        let final = CollectionProjection(library: .init(
            assets: [newcomer],
            pendingDuplicateDecisions: [],
            recoveredIngestionIDs: [],
            committedAssetIDs: [newcomer.id],
        ), contents: .init(), revision: 3)
        let transitions: [(CollectionProjection, UUID?, [UUID]?)] = [
            (gap, first.id, [first.id, neighbor.id]),
            (removed, neighbor.id, [neighbor.id]),
            (final, nil, nil),
        ]
        for (projection, selectedID, pages) in transitions {
            fixture.change(to: projection.revision)
            await store.receive(.shell(.collections(.changed(session, projection.revision))))
            let read = try #require(await reads.next())
            let readID = projection.revision + 1
            if projection.revision == gap.revision {
                await store.send(.shell(.collections(.loaded(session, readID: 1, .success(final)))))
                #expect(store.state.shell.viewer?.currentID == first.id)
                #expect(store.state.shell.viewer?.pageIDs == [first.id, neighbor.id])
            }
            if projection.revision == removed.revision {
                read.resume(throwing: CollectionProjectionFailure.organizationUnavailable(
                    library: projection.library,
                    revision: projection.revision,
                    recoveryFiltered: false,
                ))
                await store.receive(.shell(.collections(.organizationUnavailable(
                    session,
                    readID: readID,
                    library: projection.library,
                    revision: projection.revision,
                    recoveryFiltered: false,
                ))))
                let accepted = MediaCollectionsFeature.viewerLibrary(in: store.state.shell.collections.readState)
                #expect(accepted == projection.library)
            } else {
                read.resume(returning: projection)
                await store.receive(.shell(.collections(.loaded(session, readID: readID, .success(projection)))))
                #expect(store.state.shell.collections.projection == projection)
            }
            #expect(store.state.shell.viewer?.currentID == selectedID)
            #expect(store.state.shell.viewer?.pageIDs == pages)
        }
        #expect(store.state.shell.viewerReturnEntry == entry)
        await store.send(.lock)
        await store.finish()
    }

    @Test(.timeLimit(.minutes(1)), arguments: ViewerDismissalAuthorizationCase.allCases)
    func `viewer dismissal requires current authorization`(
        _ testCase: ViewerDismissalAuthorizationCase,
    ) async throws {
        if testCase == .parentLockRetiresViewer {
            func makeParentLockStore(
                fixture: CollectionFixture,
                session: CollectionSession,
                asset: MediaAsset,
                preferenceEpoch: UInt64,
                retiredCollectionSessions: LockIsolated<[CollectionSession]>,
                retiredPreferenceEpochs: LockIsolated<[UInt64]>,
                browserGenerations: LockIsolated<[UInt64]>,
            ) -> (TestStoreOf<VaultFeature>, MediaLibraryClient, MediaViewerEntry) {
                fixture.active.setValue(session)
                let baseCollections = fixture.client
                let endCollectionSession = baseCollections.endSession
                var collections = baseCollections
                collections.endSession = {
                    retiredCollectionSessions.withValue { $0.append(session) }
                    endCollectionSession()
                }

                let entry = MediaViewerEntry(
                    destination: .library,
                    session: session,
                    anchor: .init(assetID: asset.id, screenY: 24, orderedIDs: [asset.id]),
                )
                var initialState = VaultFeature.State(phase: .authenticated, configuredKind: .password)
                initialState.shell.library = .init(assets: [asset])
                initialState.shell.collections = .init(
                    session: session,
                    projection: Self.projection(asset, favorite: false),
                )

                var mediaLibrary = MediaLibraryClient.testValue
                mediaLibrary.collections = collections
                mediaLibrary.gridPreferences = MediaGridPreferencesClient(
                    isEnabled: true,
                    beginSession: { nil },
                    endSession: { epoch in
                        retiredPreferenceEpochs.withValue { $0.append(epoch) }
                    },
                    load: { _ in [:] },
                    save: { _, _, _, _ in true },
                    prune: { _, _, _ in true },
                    clearAll: {},
                )

                withDependencies {
                    $0.mediaLibrary = mediaLibrary
                    $0.uuid = .incrementing
                } operation: {
                    _ = VaultFeature().reduce(
                        into: &initialState,
                        action: .shell(.collections(.gridPreferencesLoaded(
                            session,
                            loadID: 0,
                            epoch: preferenceEpoch,
                            result: .success([:]),
                        ))),
                    )
                    _ = VaultFeature().reduce(
                        into: &initialState,
                        action: .shell(.viewerOpened(entry)),
                    )
                }

                #expect(initialState.phase == .authenticated)
                #expect(initialState.shell.collections.session == session)
                #expect(initialState.shell.collections.projection == Self.projection(asset, favorite: false))
                #expect(initialState.shell.viewer?.entry == entry)
                #expect(initialState.shell.viewerReturnEntry == nil)

                let store = TestStore(initialState: initialState) {
                    VaultFeature()
                } withDependencies: {
                    $0.mediaLibrary = mediaLibrary
                    $0.vaultCredential.verify = { _ in .succeeded }
                    $0.browserProfileConfigurationFence = BrowserProfileConfigurationFenceClient(
                        advance: { generation in
                            browserGenerations.withValue { $0.append(generation) }
                        },
                    )
                    $0.uuid = .incrementing
                }
                store.exhaustivity = .on
                return (store, mediaLibrary, entry)
            }

            func expectGlobalLock(_ state: inout VaultFeature.State) {
                state.phase = .locked
                state.sessionGeneration = 1
                state.setupRequestGeneration = 1
                state.authenticationRequestGeneration = 1
                state.hiddenVerificationRequestGeneration = 1
                state.isWorking = false
                state.credentialInput = ""
                state.confirmationInput = ""
                state.setupKind = .pin
                state.error = nil
                state.pendingHiddenVerificationID = nil
                state.shell.settingsPresented = false
                state.shell.viewer = nil
                state.shell.viewerReturnEntry = nil
                state.shell.isViewerConcealed = false
                state.shell.isSessionLocked = true
                state.shell.library.isSessionLocked = true
                state.shell.collections = .init()
                state.shell.browser.isSessionLocked = true
                state.shell.browser.profileConfigurationGeneration = 1
            }

            let activeFixture = CollectionFixture()
            let activeSession = CollectionSession(id: UUID(143_001))
            let activeAsset = Self.asset(143)
            let activeCollectionRetirements = LockIsolated<[CollectionSession]>([])
            let activePreferenceRetirements = LockIsolated<[UInt64]>([])
            let activeBrowserGenerations = LockIsolated<[UInt64]>([])
            let (activeStore, activeMediaLibrary, activeEntry) = makeParentLockStore(
                fixture: activeFixture,
                session: activeSession,
                asset: activeAsset,
                preferenceEpoch: 143,
                retiredCollectionSessions: activeCollectionRetirements,
                retiredPreferenceEpochs: activePreferenceRetirements,
                browserGenerations: activeBrowserGenerations,
            )
            let activeToken = try #require(activeStore.state.shell.viewer?.token)
            #expect(activeMediaLibrary.currentResourceLoadGeneration == 0)
            #expect(activeFixture.active.value == activeSession)
            #expect(activeCollectionRetirements.value.isEmpty)
            #expect(activePreferenceRetirements.value.isEmpty)
            #expect(activeBrowserGenerations.value.isEmpty)

            await activeStore.send(.lock, assert: expectGlobalLock)
            await activeStore.receive(.shell(.browser(.sessionLocked)))
            await activeStore.send(.shell(.viewer(activeToken, .dismissed)))
            await activeStore.finish()
            #expect(activeStore.state.phase == .locked)
            #expect(activeStore.state.shell.viewer == nil)
            #expect(activeStore.state.shell.viewerReturnEntry == nil)
            #expect(activeStore.state.shell.collections == .init())
            #expect(activeStore.state.shell.library.assets == [activeAsset])
            #expect(activeStore.state.shell.library.isSessionLocked)
            #expect(activeStore.state.shell.browser.isSessionLocked)
            #expect(activeFixture.active.value == nil)
            #expect(activeCollectionRetirements.value == [activeSession])
            #expect(activeMediaLibrary.currentResourceLoadGeneration == 1)
            #expect(activePreferenceRetirements.value == [143])
            #expect(activeBrowserGenerations.value == [1])

            let returnFixture = CollectionFixture()
            let returnSession = CollectionSession(id: UUID(143_002))
            let returnAsset = Self.asset(144)
            let returnCollectionRetirements = LockIsolated<[CollectionSession]>([])
            let returnPreferenceRetirements = LockIsolated<[UInt64]>([])
            let returnBrowserGenerations = LockIsolated<[UInt64]>([])
            let (returnStore, returnMediaLibrary, returnEntry) = makeParentLockStore(
                fixture: returnFixture,
                session: returnSession,
                asset: returnAsset,
                preferenceEpoch: 144,
                retiredCollectionSessions: returnCollectionRetirements,
                retiredPreferenceEpochs: returnPreferenceRetirements,
                browserGenerations: returnBrowserGenerations,
            )
            let returnToken = try #require(returnStore.state.shell.viewer?.token)
            #expect(returnMediaLibrary.currentResourceLoadGeneration == 0)
            await returnStore.send(.shell(.viewer(returnToken, .dismissed))) {
                $0.shell.viewer = nil
                $0.shell.viewerReturnEntry = returnEntry
            }
            #expect(returnStore.state.shell.viewer == nil)
            #expect(returnStore.state.shell.viewerReturnEntry == returnEntry)
            #expect(returnCollectionRetirements.value.isEmpty)
            #expect(returnPreferenceRetirements.value.isEmpty)
            #expect(returnBrowserGenerations.value.isEmpty)

            await returnStore.send(.lock, assert: expectGlobalLock)
            await returnStore.receive(.shell(.browser(.sessionLocked)))
            await returnStore.send(.shell(.viewer(returnToken, .dismissed)))
            await returnStore.finish()
            #expect(returnStore.state.phase == .locked)
            #expect(returnStore.state.shell.viewer == nil)
            #expect(returnStore.state.shell.viewerReturnEntry == nil)
            #expect(returnStore.state.shell.collections == .init())
            #expect(returnStore.state.shell.library.assets == [returnAsset])
            #expect(returnStore.state.shell.library.isSessionLocked)
            #expect(returnStore.state.shell.browser.isSessionLocked)
            #expect(returnFixture.active.value == nil)
            #expect(returnCollectionRetirements.value == [returnSession])
            #expect(returnMediaLibrary.currentResourceLoadGeneration == 1)
            #expect(returnPreferenceRetirements.value == [144])
            #expect(returnBrowserGenerations.value == [1])
            return
        }

        let fixture = CollectionFixture()
        let asset = Self.asset(1)
        let setupStore = fixture.store(retaining: asset, withIncrementingUUID: true)
        var reads = fixture.reads.makeAsyncIterator()
        await fixture.unlock(setupStore)

        let initialSession = try #require(setupStore.state.shell.collections.session)
        await setupStore.receive(.shell(.collections(.changed(initialSession, 0))))
        let initialRead = try #require(await reads.next())
        let initialProjection = Self.projection(asset, favorite: false)
        initialRead.resume(returning: initialProjection)
        await setupStore.receive(.shell(.collections(.loaded(
            initialSession,
            readID: 1,
            .success(initialProjection),
        ))))

        let initialEntry = MediaViewerEntry(
            destination: .library,
            session: initialSession,
            anchor: .init(assetID: asset.id, screenY: 0, orderedIDs: [asset.id]),
        )
        await setupStore.send(.shell(.viewerOpened(initialEntry)))
        let initialViewer = try #require(setupStore.state.shell.viewer)
        let staleToken = initialViewer.token
        var currentEntry = initialEntry

        if testCase == .staleAfterSessionReplacement {
            await setupStore.send(.lock)
            await fixture.unlock(setupStore)
            let replacementSession = try #require(setupStore.state.shell.collections.session)
            #expect(replacementSession != initialSession)
            await setupStore.receive(.shell(.collections(.changed(replacementSession, 0))))
            let replacementRead = try #require(await reads.next())
            let replacementProjection = Self.projection(asset, favorite: false)
            replacementRead.resume(returning: replacementProjection)
            await setupStore.receive(.shell(.collections(.loaded(
                replacementSession,
                readID: 1,
                .success(replacementProjection),
            ))))
            currentEntry = MediaViewerEntry(
                destination: .library,
                session: replacementSession,
                anchor: .init(assetID: asset.id, screenY: 24, orderedIDs: [asset.id]),
            )
            await setupStore.send(.shell(.viewerOpened(currentEntry)))
        }

        var initialState = setupStore.state
        if testCase == .staleAfterConcealResume {
            var resumedViewer = try #require(initialState.shell.viewer)
            resumedViewer.setConcealed(true)
            resumedViewer.setConcealed(false)
            initialState.shell.viewer = resumedViewer
        }

        let expectedEntry = currentEntry
        let store = TestStore(initialState: initialState) {
            VaultFeature()
        } withDependencies: {
            $0.mediaLibrary.collections = fixture.client
            $0.vaultCredential.verify = { _ in .succeeded }
            $0.uuid = .incrementing
        }
        store.exhaustivity = .on

        switch testCase {
        case .currentTokenDismissal:
            let token = try #require(store.state.shell.viewer).token
            await store.send(.shell(.viewer(token, .dismissed))) {
                $0.shell.viewer = nil
                $0.shell.viewerReturnEntry = expectedEntry
            }
        case .staleAfterConcealResume,
             .staleAfterSessionReplacement:
            let currentViewer = try #require(store.state.shell.viewer)
            #expect(currentViewer.token != staleToken)
            await store.send(.shell(.viewer(staleToken, .dismissed)))
            #expect(store.state.shell.viewer == currentViewer)
            #expect(store.state.shell.viewerReturnEntry == nil)
            await store.send(.shell(.viewer(currentViewer.token, .dismissed))) {
                $0.shell.viewer = nil
                $0.shell.viewerReturnEntry = expectedEntry
            }
        case .parentLockRetiresViewer:
            Issue.record("parent Lock coverage must run in its exhaustive setup above")
        }
        await store.finish()

        await setupStore.send(.lock)
        await setupStore.finish()
    }

    enum ViewerDismissalAuthorizationCase: CaseIterable {
        case currentTokenDismissal
        case staleAfterConcealResume
        case staleAfterSessionReplacement
        case parentLockRetiresViewer
    }

    @Test(.timeLimit(.minutes(1)))
    func `rejected collection reads return ownership to the fixture`() async {
        enum Rescue: Error {
            case unexpectedRejectionCount
        }

        let projection = Self.projection(Self.asset(1))
        for finished in [false, true] {
            let fixture = CollectionFixture()
            if finished {
                fixture.pendingRead.finish()
            }

            var rejections: [CancellationError] = []
            var enqueued = false
            var terminated = false
            var loaded: CollectionProjection?
            var cancelled = false
            do {
                loaded = try await withCheckedThrowingContinuation { read in
                    let result = fixture.handOff(read) { rejections.append($0) }
                    if case .enqueued = result {
                        enqueued = true
                    }
                    if case .terminated = result {
                        terminated = true
                    }
                    fixture.pendingRead.finish()

                    // Keep completion under test control so a missing or repeated rejection fails without hanging.
                    if !finished, rejections.isEmpty {
                        read.resume(returning: projection)
                    } else if rejections.count == 1 {
                        read.resume(throwing: rejections[0])
                    } else {
                        read.resume(throwing: Rescue.unexpectedRejectionCount)
                    }
                }
            } catch is CancellationError {
                cancelled = true
            } catch {
                // The rejection count below reports the failed handoff after the rescue resumes the read.
            }

            var buffered = 0
            for await _ in fixture.reads {
                buffered += 1
            }
            if finished {
                #expect(terminated)
                #expect(buffered == 0)
                #expect(rejections.count == 1 && cancelled)
            } else {
                #expect(enqueued)
                #expect(rejections.isEmpty)
                #expect(buffered == 1)
                #expect(loaded == projection)
            }
        }

        let fixture = CollectionFixture()
        let client = fixture.client
        let session = client.beginSession()
        defer { client.endSession() }
        fixture.pendingRead.finish()

        await #expect(throws: CancellationError.self) {
            try await client.load(session)
        }
        var reads = fixture.reads.makeAsyncIterator()
        #expect(await reads.next() == nil)
    }

    private static func asset(_ index: Int, resources: [MediaResource] = []) -> MediaAsset {
        MediaAsset(
            id: UUID(),
            kind: .stillImage,
            importedAt: Date(timeIntervalSince1970: Double(index)),
            resources: resources,
        )
    }

    private static func resource() -> MediaResource {
        MediaResource(
            id: UUID(24),
            role: .original,
            relativePath: "favorite-viewport.png",
            sourceFilename: "favorite-viewport.png",
            sourceUTI: "public.png",
            byteCount: 1,
            sha256: "favorite-viewport-fixture",
        )
    }

    private static func makeImageData(
        color: UIColor,
        size: CGSize = CGSize(width: 32, height: 32),
    ) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { renderer in
            color.setFill()
            renderer.fill(CGRect(origin: .zero, size: size))
        }
    }

    private static func renderedPixel(of image: CGImage) -> [UInt8]? {
        var pixel = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        )
        let rendered = pixel.withUnsafeMutableBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: 1,
                      height: 1,
                      bitsPerComponent: 8,
                      bytesPerRow: 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue,
                  )
            else {
                return false
            }

            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return rendered ? pixel : nil
    }

    private static func projection(
        _ asset: MediaAsset,
        revision: UInt64 = 0,
        favorite: Bool = true,
    ) -> CollectionProjection {
        var contents = AlbumContents()
        contents.favoriteIDs = favorite ? [asset.id] : []
        return .init(library: .init(assets: [asset]), contents: contents, revision: revision)
    }
}

private actor ViewerRenditionGate {
    private let suspendedRequests = AsyncStream<MediaViewerImageRequest>.makeStream(
        bufferingPolicy: .bufferingNewest(1),
    )
    private let cancellationEvents = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var permittedDecodesBeforeSuspension = 0
    private var isArmed = false
    private var suspended: CheckedContinuation<Void, Never>?

    func suspendAfterNextDecode() {
        permittedDecodesBeforeSuspension = 1
        isArmed = true
    }

    func decode(
        _ request: MediaViewerImageRequest,
        data: Data,
        staleData: Data,
    ) async -> MediaViewerRendition? {
        guard isArmed else {
            return request.decode(data)
        }

        if permittedDecodesBeforeSuspension > 0 {
            permittedDecodesBeforeSuspension -= 1
            return request.decode(data)
        }

        isArmed = false
        let requests = suspendedRequests.continuation
        let cancellations = cancellationEvents.continuation
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                suspended = continuation
                requests.yield(request)
            }
        } onCancel: {
            cancellations.yield()
        }
        return request.decode(staleData)
    }

    func waitForSuspendedRequest() async -> MediaViewerImageRequest? {
        var events = suspendedRequests.stream.makeAsyncIterator()
        return await events.next()
    }

    func waitForCancellation() async {
        var events = cancellationEvents.stream.makeAsyncIterator()
        _ = await events.next()
    }

    func release() {
        suspended?.resume()
        suspended = nil
    }
}

private final class CollectionFixture: Sendable {
    struct AppliedCommand: Equatable, Sendable {
        let command: CollectionCommand
        let session: CollectionSession
        let revision: UInt64
    }

    typealias Read = CheckedContinuation<CollectionProjection, any Error>
    let (reads, pendingRead) = AsyncStream<Read>.makeStream()
    let active = LockIsolated<CollectionSession?>(nil)
    let watermark = LockIsolated<UInt64>(0)
    let failWrites = LockIsolated(false)
    let applied = LockIsolated<[CollectionCommand]>([])
    let appliedWithAuthority = LockIsolated<[AppliedCommand]>([])
    let observer = LockIsolated<AsyncStream<UInt64>.Continuation?>(nil)

    @MainActor
    func store(retaining asset: MediaAsset, withIncrementingUUID: Bool = false) -> TestStoreOf<VaultFeature> {
        var state = VaultFeature.State(phase: .locked, configuredKind: .password)
        state.shell.library.assets = [asset]
        let store = TestStore(initialState: state) {
            VaultFeature()
        } withDependencies: {
            $0.mediaLibrary.collections = self.client
            $0.vaultCredential.verify = { _ in .succeeded }
            if withIncrementingUUID {
                $0.uuid = .incrementing
            }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        return store
    }

    @MainActor
    func unlock(_ store: TestStoreOf<VaultFeature>) async {
        await store.send(.beginAuthentication)
        await store.send(.authenticationCredentialChanged("password"))
        await store.send(.submitAuthentication)
        await store.receive(.authenticationCompleted(
            sessionGeneration: store.state.sessionGeneration,
            requestGeneration: store.state.authenticationRequestGeneration,
            result: .succeeded,
        ))
    }

    func change(to revision: UInt64) {
        watermark.setValue(revision)
        observer.value?.yield(revision)
    }

    private enum ReadHandoffError: Error {
        case unexpectedRejectionCount(Int)
    }

    func handOff(
        _ read: Read,
        reject: (CancellationError) -> Void,
    ) -> AsyncStream<Read>.Continuation.YieldResult {
        let result = pendingRead.yield(read)
        if case .terminated = result {
            reject(CancellationError())
        }
        return result
    }

    var client: MediaCollectionsClient {
        .init(
            beginSession: {
                let session = CollectionSession(id: UUID())
                self.active.setValue(session)
                return session
            },
            endSession: {
                self.active.setValue(nil)
                self.observer.value?.finish()
            },
            currentSession: { self.active.value },
            load: { _ in
                try await withCheckedThrowingContinuation { continuation in
                    var rejections: [CancellationError] = []
                    let result = self.handOff(continuation) { rejections.append($0) }
                    // The consumer owns an enqueued read. Only a terminated stream returns ownership here.
                    guard case .terminated = result else {
                        return
                    }
                    guard rejections.count == 1 else {
                        continuation.resume(throwing: ReadHandoffError.unexpectedRejectionCount(rejections.count))
                        return
                    }

                    continuation.resume(throwing: rejections[0])
                }
            },
            apply: { command, session, revision in
                if self.failWrites.value {
                    throw MediaLibraryStoreError.unavailable
                }
                self.applied.withValue { $0.append(command) }
                self.appliedWithAuthority.withValue {
                    $0.append(.init(command: command, session: session, revision: revision))
                }
            },
            changes: { _ in
                let (stream, continuation) = AsyncStream<UInt64>.makeStream()
                self.observer.setValue(continuation)
                continuation.yield(self.watermark.value)
                return stream
            },
            revision: { self.watermark.value },
        )
    }
}
