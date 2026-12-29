//
//  MediaLibrarySnapshotTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import CoreFoundation
import CoreGraphics
import CustomDump
import Dependencies
import Foundation
import FoundationTestSupport
import GRDB
import ObjectiveC
import PersistenceSupport
import QuartzCore
import SnapshotTesting
import SnapshotTestingCustomDump
import SwiftUI
import Synchronization
import Testing
import UIKit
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
    @Test("Viewer chrome and unavailable states adapt to phone and iPad")
    func stillImageViewer() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let asset = SnapshotFixtures.asset
        let session = CollectionSession(id: asset.id)
        var contents = AlbumContents()
        contents.favoriteIDs = [asset.id]
        let projection = CollectionProjection(
            library: MediaLibrarySnapshot(assets: [asset]),
            contents: contents,
            revision: 1,
        )
        let store = Store(initialState: MediaCollectionsFeature.State(session: session, projection: projection)) {
            MediaCollectionsFeature()
        }
        var viewer = MediaViewerState(id: asset.id, entry: .init(
            destination: .library,
            session: session,
            anchor: .init(assetID: asset.id, screenY: 0, orderedIDs: [asset.id]),
        ))
        for (name, layout) in [
            ("phone", DeterministicTestSupport.compactPhone),
            ("tablet", DeterministicTestSupport.regularWidthIPad),
            ("unavailable", DeterministicTestSupport.compactPhone),
        ] {
            let config = scale.configuration(layout)
            viewer.setPanel(name == "tablet" ? .actions : nil)
            let unavailable = Store(initialState: MediaCollectionsFeature.State(
                session: session,
                projection: .init(library: .init(assets: []), contents: .init(), revision: 1),
            )) { MediaCollectionsFeature() }
            let view = MediaViewerView(
                viewer: viewer,
                client: .testValue,
                collections: name == "unavailable" ? unavailable : store,
                isCurrent: { _ in false },
                isCurrentPanel: { _, _ in false },
                onAction: { _, _ in },
                onLock: {},
            )
            assertSnapshotComparison(
                of: view,
                as: .image(layout: .device(config: config), traits: config.traits),
                named: scale.referenceName(name),
            )
        }
    }

    @Test("Native photo zoom fills a viewport with the selected detail")
    func stillImageViewerZoom() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let size = CGSize(width: 320, height: 360)
        let cell = MediaViewerPageCell(frame: CGRect(origin: .zero, size: size))
        cell.configure(id: SnapshotFixtures.assetID, position: "1 of 1", loading: false)
        cell.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let fixture = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 64, y: 80, width: 192, height: 200))
        }
        let asset = SnapshotFixtures.asset
        try cell.show(image: #require(fixture.cgImage), for: .init(
            token: .init(viewerID: asset.id, session: .init(id: asset.id), presentationGeneration: 0),
            assetID: asset.id,
            resource: #require(asset.resources.first),
            resourceGeneration: 0,
            maximumPixelSize: 360,
            rasterBytes: MediaViewerImageRequest.currentRasterBytes,
        ))
        let traits = scale.configuration(DeterministicTestSupport.compactPhone).traits
        assertSnapshotComparison(
            of: cell as UIView,
            as: .image(size: size, traits: traits),
            named: scale.referenceName("fit"),
        )
        UIView.performWithoutAnimation { cell.toggleCenteredZoom() }
        #expect(cell.zoomScale == 2)
        assertSnapshotComparison(
            of: cell as UIView,
            as: .image(size: size, traits: traits),
            named: scale.referenceName("zoomed"),
        )
    }

    @Test("Decoded photos are visible in the phone and iPad viewer layouts")
    func populatedStillImageViewer() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let asset = SnapshotFixtures.asset
        let session = CollectionSession(id: SnapshotFixtures.assetID)
        let projection = CollectionProjection(library: .init(assets: [asset]), contents: .init(), revision: 1)
        let store = Store(initialState: MediaCollectionsFeature.State(session: session, projection: projection)) {
            MediaCollectionsFeature()
        }
        let photoSize = CGSize(width: 480, height: 320)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bytes = UIGraphicsImageRenderer(size: photoSize, format: format).pngData { canvas in
            UIColor(red: 0.08, green: 0.38, blue: 0.50, alpha: 1).setFill()
            canvas.fill(CGRect(origin: .zero, size: photoSize))
            UIColor(red: 0.98, green: 0.64, blue: 0.25, alpha: 1).setFill()
            canvas.fill(CGRect(x: 64, y: 52, width: 180, height: 184))
            UIColor(red: 0.39, green: 0.69, blue: 0.63, alpha: 1).setFill()
            canvas.fill(CGRect(x: 246, y: 194, width: 234, height: 126))
        }
        var client = MediaLibraryClient.testValue
        client.collections.currentSession = { session }
        let viewer = MediaViewerState(id: asset.id, entry: .init(
            destination: .library,
            session: session,
            anchor: .init(assetID: asset.id, screenY: 0, orderedIDs: [asset.id]),
        ))
        let resource = try #require(asset.resources.first)
        let image = try #require(UIImage(data: bytes)?.cgImage)
        let request = MediaViewerImageRequest(
            token: viewer.token,
            assetID: asset.id,
            resource: resource,
            resourceGeneration: client.currentResourceLoadGeneration,
            maximumPixelSize: Int(max(photoSize.width, photoSize.height)),
            rasterBytes: MediaViewerImageRequest.currentRasterBytes,
        )
        for (name, layout) in [
            ("phone", DeterministicTestSupport.compactPhone),
            ("tablet", DeterministicTestSupport.regularWidthIPad),
        ] {
            let config = scale.configuration(layout)
            let size = try #require(config.size)
            let viewerView = MediaViewerView(
                viewer: viewer,
                client: client,
                collections: store,
                isCurrent: { _ in false },
                isCurrentPanel: { _, _ in false },
                onAction: { _, _ in },
                onLock: {},
            )
            let host = UIHostingController(rootView: viewerView)
            host.traitOverrides.horizontalSizeClass = config.traits.horizontalSizeClass
            host.traitOverrides.verticalSizeClass = config.traits.verticalSizeClass
            host.traitOverrides.userInterfaceStyle = .dark
            let window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            let view = try #require(host.view)
            window.layoutIfNeeded()
            let cell = try #require(viewerCell(in: view, assetID: asset.id))
            try #require(cell.assetID == asset.id)
            cell.show(image: image, for: request)
            try #require(cell.displayedRequest == request)
            try #require(cell.hasImage)
            let snapshotFormat = UIGraphicsImageRendererFormat()
            snapshotFormat.scale = scale.value
            let image = UIGraphicsImageRenderer(size: size, format: snapshotFormat).image { canvas in
                view.layer.render(in: canvas.cgContext)
            }
            assertSnapshotComparison(of: image, as: .image, named: scale.referenceName(name))
        }
    }

    private func viewerCell(in view: UIView, assetID: UUID) -> MediaViewerPageCell? {
        if let cell = view as? MediaViewerPageCell, cell.assetID == assetID {
            return cell
        }
        return view.subviews.lazy.compactMap { viewerCell(in: $0, assetID: assetID) }.first
    }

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

        assertSnapshotComparison(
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

        assertSnapshotComparison(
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

        assertSnapshotComparison(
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

        assertSnapshotComparison(
            of: persisted,
            as: .customDump,
        )
        #expect(persisted == ready)
    }

    @Test("The empty Library state fits a compact phone")
    func emptyLibraryCompactPhone() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let configuration = scale.configuration(DeterministicTestSupport.compactPhone)
        assertSnapshotComparison(
            of: view(state: .init()),
            as: .image(layout: .device(config: configuration), traits: configuration.traits),
            named: scale.referenceName(nil),
        )
    }

    @Test("Adaptive library grid renders UIKit images and date headers at twelve sizes")
    func adaptiveLibraryGridSnapshots() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let imageData = (0 ..< 28).map(gridImageData(index:))
        let assets = gridAssets(imageData: imageData)
        let dataByResourceID = Dictionary(uniqueKeysWithValues: zip(assets, imageData).compactMap { asset, data in
            asset.resources.first.map { ($0.id, data) }
        })
        let cache = MediaGridImageCache(byteLimit: 128 * 1_024 * 1_024)
        for width: CGFloat in [320, 428, 640] {
            let pixelSizes = gridRenditionPixelSizes(for: width)
            for (asset, data) in zip(assets, imageData) {
                guard let resource = asset.resources.first, let image = UIImage(data: data) else {
                    continue
                }

                let rendition = MediaGridImage(value: image)
                for pixelSize in pixelSizes {
                    let key = MediaGridRenditionKey(resource: resource, maximumPixelSize: pixelSize)
                    cache.insert(rendition, for: key, generation: cache.generation)
                }
            }
        }
        let imagePipeline = MediaGridImagePipeline(cache: cache, currentResourceGeneration: { 0 }) { resource, _, _ in
            dataByResourceID[resource.id]
        }
        let state = MediaLibraryFeature.State(assets: assets)
        let layouts: [(String, ViewImageConfig)] = [
            ("compact-phone", DeterministicTestSupport.compactPhone),
            ("large-phone", DeterministicTestSupport.largePhone),
            ("regular-ipad", DeterministicTestSupport.regularWidthIPad),
        ]

        for (widthName, originalConfiguration) in layouts {
            let configuration = scale.configuration(originalConfiguration)
            for density in MediaGridDensity.allCases {
                assertSnapshotComparison(
                    of: view(state: state, density: density, pipeline: imagePipeline),
                    as: .image(layout: .device(config: configuration), traits: configuration.traits),
                    named: scale.referenceName("library-grid-\(widthName)-\(density.rawValue)"),
                )
            }
        }
    }

    @Test("A committed still fits a regular-width iPad")
    func committedStillRegularWidthIPad() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let configuration = scale.configuration(DeterministicTestSupport.regularWidthIPad)
        let state = MediaLibraryFeature.State(assets: [SnapshotFixtures.asset])
        assertSnapshotComparison(
            of: view(state: state),
            as: .image(layout: .device(config: configuration), traits: configuration.traits),
            named: scale.referenceName(nil),
        )
    }

    @Test("An unsupported import error is readable on a compact phone")
    func unsupportedImportCompactPhone() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let configuration = scale.configuration(DeterministicTestSupport.compactPhone)
        var state = MediaLibraryFeature.State()
        state.error = .unsupportedMedia

        assertSnapshotComparison(
            of: view(state: state),
            as: .image(layout: .device(config: configuration), traits: configuration.traits),
            named: scale.referenceName(nil),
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
        assertSnapshotComparison(of: projection, as: .customDump)
    }

    @Test("Collections shows a favorite and a named album on a compact phone")
    func populatedCollectionsCompactPhone() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let configuration = scale.configuration(DeterministicTestSupport.compactPhone)
        let view = NavigationStack {
            MediaCollectionsView(store: collectionStore(), onLock: {})
                .navigationTitle("Collections")
        }
        assertSnapshotComparison(
            of: view,
            as: .image(layout: .device(config: configuration), traits: configuration.traits),
            named: scale.referenceName(nil),
        )
    }

    @Test("A favorite can be removed from the global Favorites view")
    func favoritesCompactPhone() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let configuration = scale.configuration(DeterministicTestSupport.compactPhone)
        let view = NavigationStack {
            CollectionDetail(
                destination: .favorites,
                store: collectionStore(),
                session: SnapshotFixtures.session,
                onLock: {},
            )
        }
        .environment(\.locale, DeterministicTestSupport.referenceLocale)
        .environment(\.calendar, DeterministicTestSupport.referenceCalendar)
        .environment(\.timeZone, DeterministicTestSupport.referenceTimeZone)
        assertSnapshotComparison(
            of: view,
            as: .image(layout: .device(config: configuration), traits: configuration.traits),
            named: scale.referenceName(nil),
        )
    }

    @Test("An album exposes its members and membership controls")
    func albumDetailRegularWidthIPad() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let configuration = scale.configuration(DeterministicTestSupport.regularWidthIPad)
        let view = NavigationStack {
            CollectionDetail(
                destination: .album(SnapshotFixtures.album.id),
                store: collectionStore(),
                session: SnapshotFixtures.session,
                onLock: {},
            )
        }
        assertSnapshotComparison(
            of: view,
            as: .image(layout: .device(config: configuration), traits: configuration.traits),
            named: scale.referenceName(nil),
        )
    }

    @Test("Creating an album from selection uses a dedicated Library picker")
    func newAlbumFromSelectionCompactPhone() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let configuration = scale.configuration(DeterministicTestSupport.compactPhone)
        assertSnapshotComparison(
            of: editor(.fromSelection),
            as: .image(layout: .device(config: configuration), traits: configuration.traits),
            named: scale.referenceName(nil),
        )
    }

    @Test("Add to Album offers existing albums and inline creation")
    func addToAlbumCompactPhone() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let configuration = scale.configuration(DeterministicTestSupport.compactPhone)
        assertSnapshotComparison(
            of: editor(.addToAlbum([SnapshotFixtures.assetID])),
            as: .image(layout: .device(config: configuration), traits: configuration.traits),
            named: scale.referenceName(nil),
        )
    }

    @Test("Deleting an album explains what happens to its Library items")
    func deleteAlbumConfirmationCompactPhone() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let configuration = scale.configuration(DeterministicTestSupport.compactPhone)
        assertSnapshotComparison(
            of: editor(.delete(SnapshotFixtures.album.id)),
            as: .image(layout: .device(config: configuration), traits: configuration.traits),
            named: scale.referenceName(nil),
        )
    }

    @Test("Inline album naming keeps the selected Library item")
    func inlineAlbumNamingCompactPhone() throws {
        let scale = try NativeSnapshotScale.current(capture: #function, target: "ApplicationFoundation")
        let configuration = scale.configuration(DeterministicTestSupport.compactPhone)
        let view = AlbumEditorView(
            route: .init(purpose: .addToAlbum([SnapshotFixtures.assetID]), authority: SnapshotFixtures.authority),
            store: collectionStore(),
            onLock: {},
            name: "Coast",
            namingInline: true,
            close: {},
        )
        assertSnapshotComparison(
            of: view,
            as: .image(layout: .device(config: configuration), traits: configuration.traits),
            named: scale.referenceName(nil),
        )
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

    private func collectionStore(density: MediaGridDensity? = nil) -> StoreOf<MediaCollectionsFeature> {
        var state = MediaCollectionsFeature.State(
            session: SnapshotFixtures.session,
            projection: SnapshotFixtures.projection,
        )
        if let density {
            var preferences = MediaGridPreferences.defaults(for: .library)
            preferences.density = density
            state.gridPreferences[.library] = preferences
        }
        return Store(initialState: state) {
            MediaCollectionsFeature()
        }
    }

    private func view(
        state: MediaLibraryFeature.State,
        density: MediaGridDensity? = nil,
        pipeline injectedPipeline: MediaGridImagePipeline? = nil,
    ) -> some View {
        let imagePipeline = injectedPipeline ?? MediaGridImagePipeline(
            cache: MediaGridImageCache(),
            currentResourceGeneration: { 0 },
        ) { _, _, _ in
            SnapshotFixtures.imageData
        }
        let store = withDependencies {
            $0.mediaLibrary.loadAssets = { [] }
            $0.mediaLibrary.gridImagePipeline = imagePipeline
        } operation: {
            Store(initialState: state) {
                MediaLibraryFeature()
            }
        }
        return withDependencies {
            $0.mediaLibrary.gridImagePipeline = imagePipeline
        } operation: {
            MediaLibraryView(store: store, loadsOnAppear: false, collections: collectionStore(density: density))
                .environment(\.colorScheme, .light)
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.calendar, Calendar(identifier: .gregorian))
                .environment(\.timeZone, snapshotUTCTimeZone())
        }
    }

    private func gridAssets(imageData: [Data]) -> [MediaAsset] {
        imageData.enumerated().map { index, data in
            let assetID = requiredUUID(String(format: "00000000-0000-0000-0000-%012d", 80_000 + index))
            let resourceID = requiredUUID(String(format: "00000000-0000-0000-0000-%012d", 81_000 + index))
            let resource = MediaResource(
                id: resourceID,
                role: .original,
                relativePath: "grid/\(resourceID.uuidString.lowercased()).png",
                sourceFilename: String(format: "photo-%02d.png", index),
                sourceUTI: "public.png",
                byteCount: Int64(data.count),
                sha256: String(repeating: "a", count: 64),
            )
            return MediaAsset(
                id: assetID,
                kind: .stillImage,
                importedAt: SnapshotFixtures.importedAt.addingTimeInterval(TimeInterval(-(index / 7) * 86_400)),
                resources: [resource],
            )
        }
    }

    private func gridImageData(index: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format)
        let color = UIColor(
            hue: CGFloat(index % 12) / 12,
            saturation: 0.72,
            brightness: 0.88,
            alpha: 1,
        )
        return renderer.image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            UIColor.white.withAlphaComponent(0.82).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 8 + index % 12, y: 10, width: 26, height: 26))
            UIColor.black.withAlphaComponent(0.24).setFill()
            context.fill(CGRect(x: 0, y: 48, width: 64, height: 16))
        }
        .pngData() ?? SnapshotFixtures.imageData
    }

    private func snapshotUTCTimeZone() -> TimeZone {
        guard let timeZone = TimeZone(secondsFromGMT: 0) else {
            preconditionFailure("The zero-offset time zone must be available to Library snapshots.")
        }

        return timeZone
    }

    private func gridRenditionPixelSizes(for width: CGFloat) -> Set<Int> {
        let horizontalSectionInsets: CGFloat = 4
        let spacing: CGFloat = 2
        return Set(MediaGridDensity.allCases.flatMap { density in
            let cellWidth = density.itemWidth(in: width - horizontalSectionInsets, spacing: spacing)
            return [CGFloat(2), 3].flatMap { scale in
                let expected = Int((cellWidth * scale).rounded(.up))
                // Nearby entries absorb UIKit's point-to-pixel rounding at the configured widths.
                return (-4 ... 4).map { max(1, expected + $0) }
            }
        })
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
