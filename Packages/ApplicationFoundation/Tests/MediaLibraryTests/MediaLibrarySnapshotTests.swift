//
//  MediaLibrarySnapshotTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import CustomDump
import Dependencies
import Foundation
import FoundationTestSupport
import GRDB
import ObjectiveC
import PersistenceSupport
import SnapshotTesting
import SnapshotTestingCustomDump
import SwiftUI
import Synchronization
import Testing
@testable import MediaLibrary

/// Keeps internal recovery bookkeeping out of Library projection snapshots.
extension MediaLibrarySnapshot: CustomDumpReflectable {
    /// Returns the Library values included in a projection snapshot.
    public var customDumpMirror: Mirror {
        Mirror(
            self,
            children: [
                "assets": assets,
                "pendingDuplicateDecisions": pendingDuplicateDecisions,
            ],
            displayStyle: .struct,
        )
    }
}

@MainActor
@Suite("Media library snapshots")
struct MediaLibrarySnapshotTests {
    @Test("Source-file normalization has a stable structural snapshot")
    func sourceNormalization() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("media-library-normalization-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let sourceURL = root.appendingPathComponent("holiday-photo.png")
        try SnapshotFixtures.imageData.write(to: sourceURL)
        let store = try SQLiteMediaLibraryStore(database: PersistenceStore.makeInMemory())
        let resources = try FileMediaResourceRepository(
            rootURL: root.appendingPathComponent("resources"),
        )
        let ids = SnapshotIDSequence(ids: [SnapshotFixtures.assetID, SnapshotFixtures.resourceID])
        let importer = MediaLibraryImporter(
            store: store,
            resources: resources,
            source: .localFile,
            id: { ids.next() },
            now: { SnapshotFixtures.importedAt },
        )
        let asset = try await importer.importFile(at: sourceURL)

        assertSnapshot(
            of: asset,
            as: .customDump,
        )
    }

    @Test("Compound duplicate identity has a stable structural snapshot and equality invariants")
    func compoundDuplicateIdentity() throws {
        func resource(_ id: String, filename: String, digest: String) -> MediaResource {
            MediaResource(
                id: requiredUUID(id),
                role: .original,
                relativePath: id,
                sourceFilename: filename,
                sourceUTI: "public.png",
                byteCount: 1,
                sha256: digest,
            )
        }

        let digestA = String(repeating: "a", count: 64)
        let digestB = String(repeating: "b", count: 64)
        let resourceA = resource(
            "00000000-0000-0000-0000-000000000050",
            filename: "first.png",
            digest: digestA.uppercased(),
        )
        let resourceB = resource(
            "00000000-0000-0000-0000-000000000051",
            filename: "second.png",
            digest: digestB,
        )
        let identity = try #require(MediaAssetDuplicateIdentity(resources: [resourceB, resourceA]))
        let reorderedIdentity = try #require(MediaAssetDuplicateIdentity(resources: [resourceA, resourceB]))
        let repeatedIdentity = try #require(
            MediaAssetDuplicateIdentity(resources: [resourceB, resourceA, resourceA]),
        )

        #expect(identity == reorderedIdentity)
        #expect(identity != repeatedIdentity)
        #expect(identity.components == [
            .init(role: MediaResourceRole.original.rawValue, sha256: digestA),
            .init(role: MediaResourceRole.original.rawValue, sha256: digestB),
        ])

        assertSnapshot(
            of: identity,
            as: .customDump,
        )
    }

    @Test("The persisted domain mapping has a stable structural snapshot")
    func persistedDomainMapping() async throws {
        let database = try PersistenceStore.makeInMemory()
        let store = SQLiteMediaLibraryStore(database: database)
        try await store.commit(SnapshotFixtures.asset)
        let assets = try await store.loadAssets()

        assertSnapshot(
            of: assets,
            as: .customDump,
        )
    }

    @Test("The ingestion journal mapping has a stable structural snapshot")
    func persistedIngestionJournalMapping() async throws {
        let database = try PersistenceStore.makeInMemory()
        let store = SQLiteMediaLibraryStore(database: database)
        let received = MediaIngestionJournalEntry(
            id: requiredUUID("00000000-0000-0000-0000-000000000040"),
            resourceID: requiredUUID("00000000-0000-0000-0000-000000000041"),
            state: .received,
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        try await store.ingestionJournal.accept(received)
        let validating = try await store.ingestionJournal.transition(received, to: .validating)
        let inspection = ImageInspection(
            uti: "public.png",
            byteCount: 68,
            sha256: String(repeating: "a", count: 64),
            capturedAt: Date(timeIntervalSince1970: 1_724_999_000),
        )
        let duplicateCheck = try await store.ingestionJournal.transition(
            validating,
            to: .duplicateCheck,
            inspection: inspection,
        )
        let ready = try await store.ingestionJournal.transition(
            duplicateCheck,
            to: .ready,
            quotaAdmission: .admitted,
        )
        let persisted = try #require(try await store.ingestionJournal.snapshot().entries.first)

        assertSnapshot(
            of: persisted,
            as: .customDump,
        )
        #expect(persisted == ready)
    }

    @Test("The empty Library state fits a compact phone")
    func emptyLibraryCompactPhone() {
        assertSnapshot(
            of: view(state: .init()),
            as: .image(layout: .device(config: DeterministicTestSupport.compactPhone)),
        )
    }

    @Test("A committed still fits a regular-width iPad")
    func committedStillRegularWidthIPad() {
        var state = MediaLibraryFeature.State(assets: [SnapshotFixtures.asset])
        state.resourceData[SnapshotFixtures.resourceID] = SnapshotFixtures.imageData

        assertSnapshot(
            of: view(state: state),
            as: .image(layout: .device(config: DeterministicTestSupport.regularWidthIPad)),
        )
    }

    @Test("An unsupported import error is readable on a compact phone")
    func unsupportedImportCompactPhone() {
        var state = MediaLibraryFeature.State()
        state.error = .unsupportedMedia

        assertSnapshot(
            of: view(state: state),
            as: .image(layout: .device(config: DeterministicTestSupport.compactPhone)),
        )
    }

    @Test("The stored asset and its two album memberships retain independent dates")
    func persistedAlbumChronology() async throws {
        let database = try PersistenceStore.makeInMemory()
        let store = SQLiteMediaLibraryStore(database: database)
        let asset = SnapshotFixtures.asset
        let firstAlbum = SnapshotFixtures.album
        let secondAlbum = Album(
            id: requiredUUID("00000000-0000-0000-0000-000000000061"),
            name: "Travel",
            createdAt: firstAlbum.createdAt.addingTimeInterval(60),
        )
        let scanID = requiredUUID("00000000-0000-0000-0000-000000000070")
        let scanResourceID = requiredUUID("00000000-0000-0000-0000-000000000071")
        let scan = MediaAsset(
            id: scanID,
            kind: .stillImage,
            importedAt: asset.importedAt.addingTimeInterval(120),
            resources: [MediaResource(
                id: scanResourceID,
                role: .original,
                relativePath: scanResourceID.uuidString.lowercased(),
                sourceFilename: "scan.png",
                sourceUTI: "public.png",
                byteCount: 90,
                sha256: String(repeating: "2", count: 64),
            )],
        )
        try await store.commit(asset)
        try await store.commit(scan)
        let contents = try await database.write { db in
            for (offset, album) in [firstAlbum, secondAlbum].enumerated() {
                try AlbumStorage.apply(
                    .create(id: album.id, name: album.name, assetIDs: [], date: album.createdAt),
                    in: db,
                )
                let addedAt = firstAlbum.createdAt.addingTimeInterval(TimeInterval(3_600 * (offset + 1)))
                try AlbumStorage.apply(.add(albumID: album.id, assetIDs: [asset.id], date: addedAt), in: db)
            }
            try AlbumStorage.apply(.setFavorite(assetID: asset.id, value: true), in: db)
            try AlbumStorage.apply(
                .add(albumID: firstAlbum.id, assetIDs: [scanID], date: firstAlbum.createdAt.addingTimeInterval(90)),
                in: db,
            )
            return try AlbumStorage.contents(in: db, visibleIDs: [asset.id, scanID])
        }
        let projection = try await CollectionProjection(
            library: MediaLibrarySnapshot(assets: store.loadAssets()),
            contents: contents,
            revision: 1,
        )
        assertSnapshot(of: projection, as: .customDump)
    }

    @Test("Collections shows a favorite and a named album on a compact phone")
    func populatedCollectionsCompactPhone() {
        let view = NavigationStack {
            MediaCollectionsView(store: collectionStore(), onLock: {})
                .navigationTitle("Collections")
        }
        assertSnapshot(of: view, as: .image(layout: .device(config: DeterministicTestSupport.compactPhone)))
    }

    @Test("A favorite can be removed from the global Favorites view")
    func favoritesCompactPhone() {
        let view = NavigationStack {
            CollectionDetail(
                destination: .favorites,
                store: collectionStore(),
                session: SnapshotFixtures.session,
                onLock: {},
            )
        }
        assertSnapshot(of: view, as: .image(layout: .device(config: DeterministicTestSupport.compactPhone)))
    }

    @Test("An album exposes its members and membership controls")
    func albumDetailRegularWidthIPad() {
        let view = NavigationStack {
            CollectionDetail(
                destination: .album(SnapshotFixtures.album.id),
                store: collectionStore(),
                session: SnapshotFixtures.session,
                onLock: {},
            )
        }
        assertSnapshot(of: view, as: .image(layout: .device(config: DeterministicTestSupport.regularWidthIPad)))
    }

    @Test("Creating an album from selection uses a dedicated Library picker")
    func newAlbumFromSelectionCompactPhone() {
        assertSnapshot(
            of: editor(.fromSelection),
            as: .image(layout: .device(config: DeterministicTestSupport.compactPhone)),
        )
    }

    @Test("Add to Album offers existing albums and inline creation")
    func addToAlbumCompactPhone() {
        assertSnapshot(
            of: editor(.addToAlbum([SnapshotFixtures.assetID])),
            as: .image(layout: .device(config: DeterministicTestSupport.compactPhone)),
        )
    }

    @Test("Deleting an album explains what happens to its Library items")
    func deleteAlbumConfirmationCompactPhone() {
        assertSnapshot(
            of: editor(.delete(SnapshotFixtures.album.id)),
            as: .image(layout: .device(config: DeterministicTestSupport.compactPhone)),
        )
    }

    @Test("Inline album naming keeps the selected Library item")
    func inlineAlbumNamingCompactPhone() {
        let view = AlbumEditorView(
            route: .init(purpose: .addToAlbum([SnapshotFixtures.assetID]), authority: SnapshotFixtures.authority),
            store: collectionStore(),
            onLock: {},
            name: "Coast",
            namingInline: true,
            close: {},
        )
        assertSnapshot(of: view, as: .image(layout: .device(config: DeterministicTestSupport.compactPhone)))
    }

    private func editor(_ purpose: AlbumEditorPurpose) -> some View {
        AlbumEditorView(
            route: .init(purpose: purpose, authority: SnapshotFixtures.authority),
            store: collectionStore(),
            onLock: {},
            selection: purpose == .fromSelection
                ? [SnapshotFixtures.assetID]
                : [],
            close: {},
        )
    }

    private func collectionStore() -> StoreOf<MediaCollectionsFeature> {
        Store(initialState: MediaCollectionsFeature.State(
            session: SnapshotFixtures.session,
            projection: SnapshotFixtures.projection,
        )) {
            MediaCollectionsFeature()
        }
    }

    private func view(state: MediaLibraryFeature.State) -> some View {
        let store = withDependencies {
            $0.mediaLibrary.loadAssets = { [] }
        } operation: {
            Store(initialState: state) {
                MediaLibraryFeature()
            }
        }
        return MediaLibraryView(store: store, loadsOnAppear: false, collections: collectionStore())
            .environment(\.colorScheme, .light)
    }
}

@MainActor
@Suite("Album editor presentation")
struct AlbumEditorPresentationTests {
    @Test("A failed write preserves the name and requires review against the replacement read")
    func failedWriteKeepsEligibleDraft() async {
        let projection = SnapshotFixtures.projection
        let extraID = requiredUUID("00000000-0000-0000-0000-000000000070")
        let pendingAsset = MediaAsset(
            id: extraID,
            kind: .stillImage,
            importedAt: SnapshotFixtures.importedAt,
            resources: [],
        )
        let initial = CollectionProjection(
            library: .init(assets: projection.library.assets + [pendingAsset]),
            contents: projection.contents,
            revision: projection.revision,
        )
        let store = store(initial: initial, apply: { throw MediaLibraryStoreError.unavailable }, load: { projection })
        var draft = AlbumEditorDraft(
            purpose: .fromSelection,
            authority: SnapshotFixtures.authority,
            name: "Coast",
            selection: [SnapshotFixtures.assetID, extraID],
        )
        let write = store.send(.submit(
            .create(
                id: requiredUUID("00000000-0000-0000-0000-000000000071"),
                name: draft.name,
                assetIDs: draft.selection,
                date: SnapshotFixtures.importedAt,
            ),
            session: SnapshotFixtures.session,
            revision: 1,
            readID: 0,
        ))
        draft.submittedID = store.editID
        await write.finish()
        #expect(store.editFailed)
        #expect(draft.phase(in: store.state) == .refreshNeeded)
        await store.send(.retry(session: SnapshotFixtures.session)).finish()
        #expect(draft.phase(in: store.state) == .review)
        draft.review(projection, readID: store.readID)
        #expect(draft.name == "Coast")
        #expect(draft.selection == [SnapshotFixtures.assetID])
        #expect(draft.phase(in: store.state) == .editing)
        #expect(draft.phase(in: .init()) == .expired)
    }

    @Test("A saved edit followed by a failed refresh can only retry the read")
    func savedEditCanRetryRead() async {
        let projection = SnapshotFixtures.projection
        let reads = Mutex(0)
        let writes = Mutex(0)
        let store = store(apply: { writes.withLock { $0 += 1 } }, load: {
            let attempt = reads.withLock { count in
                count += 1
                return count
            }
            if attempt == 1 {
                throw MediaLibraryStoreError.unavailable
            }
            return projection
        })
        var draft = AlbumEditorDraft(purpose: .empty, authority: SnapshotFixtures.authority, name: "Coast")
        let write = store.send(.submit(
            .create(
                id: SnapshotFixtures.album.id,
                name: draft.name,
                assetIDs: [],
                date: SnapshotFixtures.importedAt,
            ),
            session: SnapshotFixtures.session,
            revision: 1,
            readID: 0,
        ))
        draft.submittedID = store.editID
        await write.finish()
        #expect(!store.editFailed)
        #expect(draft.phase(in: store.state) == .refreshNeeded)
        await store.send(.retry(session: SnapshotFixtures.session)).finish()
        #expect(draft.phase(in: store.state) == .savedReadFailed)
        await store.send(.retry(session: SnapshotFixtures.session)).finish()
        #expect(draft.phase(in: store.state) == .saved)
        #expect(writes.withLock { $0 } == 1)
    }

    @Test("Membership date orders album items and asset ID breaks ties")
    func albumOrder() {
        let ids = [3, 2, 1].map { requiredUUID("00000000-0000-0000-0000-00000000000\($0)") }
        let assets = ids.map { MediaAsset(
            id: $0,
            kind: .stillImage,
            importedAt: SnapshotFixtures.importedAt,
            resources: [],
        ) }
        var contents = AlbumContents()
        contents.memberships = zip(ids, [20, 10, 20]).map { id, date in
            AlbumMembership(albumID: SnapshotFixtures.album.id, assetID: id, addedAt: Date(timeIntervalSince1970: date))
        }
        let projection = CollectionProjection(library: .init(assets: assets), contents: contents, revision: 1)
        #expect(projection.members(of: SnapshotFixtures.album.id).map(\.id) == [ids[2], ids[0], ids[1]])
    }

    private func store(
        initial: CollectionProjection = SnapshotFixtures.projection,
        apply: @escaping @Sendable () throws -> Void,
        load: @escaping @Sendable () throws -> CollectionProjection,
    ) -> StoreOf<MediaCollectionsFeature> {
        let session = SnapshotFixtures.session
        return withDependencies {
            $0.mediaLibrary.collections.currentSession = { session }
            $0.mediaLibrary.collections.revision = { 1 }
            $0.mediaLibrary.collections.apply = { _, _, _ in try apply() }
            $0.mediaLibrary.collections.load = { _ in try load() }
        } operation: {
            Store(initialState: MediaCollectionsFeature.State(
                session: session,
                projection: initial,
            )) {
                MediaCollectionsFeature()
            }
        }
    }
}

private enum SnapshotFixtures {
    static let assetID = requiredUUID("00000000-0000-0000-0000-000000000030")
    static let resourceID = requiredUUID("00000000-0000-0000-0000-000000000031")
    static let importedAt = Date(timeIntervalSince1970: 1_725_000_000)
    static let imageData = requiredData(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
    )
    static let session = CollectionSession(id: requiredUUID("00000000-0000-0000-0000-000000000062"))
    static let authority = CollectionEditAuthority(session: session, revision: 1, readID: 0)
    static let album = Album(
        id: requiredUUID("00000000-0000-0000-0000-000000000060"),
        name: "Summer",
        createdAt: importedAt.addingTimeInterval(3_600),
    )
    static var projection: CollectionProjection {
        var contents = AlbumContents()
        contents.albums = [album]
        contents.favoriteIDs = [assetID]
        contents.memberships = [.init(
            albumID: album.id,
            assetID: assetID,
            addedAt: album.createdAt.addingTimeInterval(3_600),
        )]
        return .init(library: .init(assets: [asset]), contents: contents, revision: 1)
    }

    static let resource = MediaResource(
        id: resourceID,
        role: .original,
        relativePath: resourceID.uuidString.lowercased(),
        sourceFilename: "holiday-photo.png",
        sourceUTI: "public.png",
        byteCount: Int64(imageData.count),
        sha256: "1111111111111111111111111111111111111111111111111111111111111111",
    )
    static let asset = MediaAsset(
        id: assetID,
        kind: .stillImage,
        importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        resources: [resource],
        capturedAt: Date(timeIntervalSince1970: 1_724_999_000),
    )
}

private func requiredUUID(_ string: String) -> UUID {
    guard let uuid = UUID(uuidString: string) else {
        preconditionFailure("Invalid deterministic UUID: \(string)")
    }

    return uuid
}

private func requiredData(base64Encoded string: String) -> Data {
    guard let data = Data(base64Encoded: string) else {
        preconditionFailure("Invalid deterministic base64 fixture")
    }

    return data
}

private final class SnapshotIDSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [UUID]

    init(ids: [UUID]) {
        self.ids = ids
    }

    func next() -> UUID {
        lock.lock()
        defer { lock.unlock() }
        return ids.removeFirst()
    }
}
