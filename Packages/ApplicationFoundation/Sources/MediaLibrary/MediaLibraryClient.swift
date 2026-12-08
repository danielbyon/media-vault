//
//  MediaLibraryClient.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import Dependencies
import Entitlement
import Foundation
import GRDB
import PersistenceSupport
import Synchronization

/// Records a fresh-import authorization granted by the session fence.
struct MediaLibraryImportAdmission: Sendable {
    private let generation: UInt64?

    fileprivate init(generation: UInt64?) {
        self.generation = generation
    }

    static let unscoped = Self(generation: nil)

    func matches(_ generation: UInt64?) -> Bool {
        self.generation == generation
    }
}

/// Linearizes resource reads and fresh-import admission with the global vault-lock boundary.
final class MediaLibraryResourceLoadFence: Sendable {
    private let generation = Mutex<UInt64>(0)

    var currentGeneration: UInt64 {
        generation.withLock { $0 }
    }

    func advance() {
        generation.withLock { $0 &+= 1 }
    }

    func claimRead(generation requestedGeneration: UInt64) -> Bool {
        generation.withLock { $0 == requestedGeneration }
    }

    func isCurrent(_ requestedGeneration: UInt64) -> Bool {
        generation.withLock { $0 == requestedGeneration }
    }

    /// Grants admission atomically with lock generation changes, then releases the mutex before I/O.
    func claimImportAdmission(generation requestedGeneration: UInt64) -> MediaLibraryImportAdmission? {
        generation.withLock { currentGeneration in
            guard currentGeneration == requestedGeneration else {
                return nil
            }

            return MediaLibraryImportAdmission(generation: requestedGeneration)
        }
    }
}

/// The dependency boundary used by the TCA media-library feature.
public struct MediaLibraryClient: Sendable {
    /// Shares the protected database and its durable-operation gate with the importer.
    public var collections = MediaCollectionsClient.unavailable()
    /// Stores display choices outside the canonical media database.
    public var gridPreferences = MediaGridPreferencesClient.noOp
    /// Shares decoded thumbnail work and cache across Library destinations.
    var gridImagePipeline = MediaGridImagePipeline.unavailable
    var gridImageCache: MediaGridImageCache?
    /// Loads all assets committed to the vault store.
    public var loadAssets: @Sendable () async throws -> [MediaAsset]

    private var loadLibrarySnapshotOperation: (@Sendable () async throws -> MediaLibrarySnapshot)?

    /// Loads committed assets and unresolved duplicate prompts from one durable snapshot.
    public var loadLibrarySnapshot: @Sendable () async throws -> MediaLibrarySnapshot {
        get {
            if let loadLibrarySnapshotOperation {
                return loadLibrarySnapshotOperation
            }
            let loadAssetsOperation = loadAssets
            return { try await MediaLibrarySnapshot(assets: loadAssetsOperation()) }
        }
        set { loadLibrarySnapshotOperation = newValue }
    }

    /// Recovers accepted work, checks fresh-import admission, and returns after canonical commit.
    public var importFile: @Sendable (URL) async throws -> MediaAsset

    private var importFileOutcomeOperation: (@Sendable (URL) async throws -> MediaImportOutcome)?

    /// Imports an image or returns a prompt for a matching committed asset.
    public var importFileOutcome: @Sendable (URL) async throws -> MediaImportOutcome {
        get {
            if let importFileOutcomeOperation {
                return importFileOutcomeOperation
            }
            let importFileOperation = importFile
            return { url in try await .imported(importFileOperation(url)) }
        }
        set { importFileOutcomeOperation = newValue }
    }

    private var resolveDuplicateDecisionOperation: (
        @Sendable (UUID, MediaDuplicateDecisionChoice) async throws -> MediaDuplicateResolutionResult
    )?

    /// Persists a user's choice for a staged duplicate.
    public var resolveDuplicateDecision: @Sendable (
        UUID,
        MediaDuplicateDecisionChoice,
    ) async throws -> MediaDuplicateResolutionResult {
        get {
            if let resolveDuplicateDecisionOperation {
                return resolveDuplicateDecisionOperation
            }
            return { _, _ in throw MediaImportError.persistenceFailed }
        }
        set { resolveDuplicateDecisionOperation = newValue }
    }

    /// Loads exact canonical bytes for rendering a committed resource.
    public var resourceData: @Sendable (MediaResource) async throws -> Data

    private var viewerResourceData: (@Sendable (MediaResource, Int) throws -> Data)?
    private let resourceDataSynchronously: (@Sendable (MediaResource) throws -> Data)?
    private let resourceLoadFence: MediaLibraryResourceLoadFence
    private let importFileOutcomeForSession: (@Sendable (URL, UInt64) async throws -> MediaImportOutcome)?
    private let resolveDuplicateDecisionForSession: (
        @Sendable (UUID, MediaDuplicateDecisionChoice, UInt64) async throws -> MediaDuplicateResolutionResult
    )?

    /// The generation captured by resource-load effects before they start.
    public var currentResourceLoadGeneration: UInt64 {
        resourceLoadFence.currentGeneration
    }

    /// Creates an explicit media-library dependency.
    public init(
        loadAssets: @escaping @Sendable () async throws -> [MediaAsset],
        importFile: @escaping @Sendable (URL) async throws -> MediaAsset,
        resourceData: @escaping @Sendable (MediaResource) async throws -> Data,
        resourceDataSynchronously: (@Sendable (MediaResource) throws -> Data)? = nil,
        loadLibrarySnapshot: (@Sendable () async throws -> MediaLibrarySnapshot)? = nil,
        importFileOutcome: (@Sendable (URL) async throws -> MediaImportOutcome)? = nil,
        resolveDuplicateDecision: (
            @Sendable (UUID, MediaDuplicateDecisionChoice) async throws -> MediaDuplicateResolutionResult
        )? = nil,
    ) {
        let newResourceLoadFence = MediaLibraryResourceLoadFence()
        self.init(
            loadAssets: loadAssets,
            loadLibrarySnapshot: loadLibrarySnapshot,
            importFile: importFile,
            importFileOutcome: importFileOutcome,
            resolveDuplicateDecision: resolveDuplicateDecision,
            resourceData: resourceData,
            resourceDataSynchronously: resourceDataSynchronously,
            resourceLoadFence: newResourceLoadFence,
            importFileOutcomeForSession: nil,
            resolveDuplicateDecisionForSession: nil,
        )
    }

    init(
        loadAssets: @escaping @Sendable () async throws -> [MediaAsset],
        loadLibrarySnapshot: (@Sendable () async throws -> MediaLibrarySnapshot)?,
        importFile: @escaping @Sendable (URL) async throws -> MediaAsset,
        importFileOutcome: (@Sendable (URL) async throws -> MediaImportOutcome)?,
        resolveDuplicateDecision: (
            @Sendable (UUID, MediaDuplicateDecisionChoice) async throws -> MediaDuplicateResolutionResult
        )?,
        resourceData: @escaping @Sendable (MediaResource) async throws -> Data,
        resourceDataSynchronously: (@Sendable (MediaResource) throws -> Data)?,
        resourceLoadFence: MediaLibraryResourceLoadFence,
        importFileOutcomeForSession: (@Sendable (URL, UInt64) async throws -> MediaImportOutcome)?,
        resolveDuplicateDecisionForSession: (
            @Sendable (UUID, MediaDuplicateDecisionChoice, UInt64) async throws -> MediaDuplicateResolutionResult
        )?,
    ) {
        self.loadAssets = loadAssets
        loadLibrarySnapshotOperation = loadLibrarySnapshot
        self.importFile = importFile
        importFileOutcomeOperation = importFileOutcome
        resolveDuplicateDecisionOperation = resolveDuplicateDecision
        self.resourceData = resourceData
        self.resourceDataSynchronously = resourceDataSynchronously
        self.resourceLoadFence = resourceLoadFence
        self.importFileOutcomeForSession = importFileOutcomeForSession
        self.resolveDuplicateDecisionForSession = resolveDuplicateDecisionForSession
    }

    /// Advances the resource-read generation at the synchronous global-lock boundary.
    public func advanceResourceLoadGeneration() {
        collections.endSession()
        resourceLoadFence.advance()
        gridImageCache?.invalidate()
    }

    /// Runs an import only while its starting session remains current.
    ///
    /// The live importer checks again after serialized recovery and entitlement lookup, before it
    /// stages a new file.
    public func importFileIfCurrent(_ url: URL, generation: UInt64) async throws -> MediaAsset {
        switch try await importFileOutcomeIfCurrent(url, generation: generation) {
        case let .imported(asset):
            asset
        case .duplicatePending:
            throw MediaImportError.duplicateDecisionRequired
        }
    }

    /// Imports an image while its starting authenticated session remains current.
    public func importFileOutcomeIfCurrent(
        _ url: URL,
        generation: UInt64,
    ) async throws -> MediaImportOutcome {
        guard resourceLoadFence.isCurrent(generation) else {
            throw CancellationError()
        }
        guard let sessionAwareImport = importFileOutcomeForSession else {
            return try await importFileOutcome(url)
        }

        return try await sessionAwareImport(url, generation)
    }

    /// Resolves a duplicate prompt only for the session that presented it.
    public func resolveDuplicateDecisionIfCurrent(
        _ id: UUID,
        choice: MediaDuplicateDecisionChoice,
        generation: UInt64,
    ) async throws -> MediaDuplicateResolutionResult {
        guard resourceLoadFence.isCurrent(generation) else {
            throw CancellationError()
        }
        guard let sessionAwareResolution = resolveDuplicateDecisionForSession else {
            return try await resolveDuplicateDecision(id, choice)
        }

        return try await sessionAwareResolution(id, choice, generation)
    }

    /// Starts a resource read only when its captured session generation is still current.
    ///
    /// Live file reads claim permission synchronously before starting I/O. A read authorized
    /// before lock may finish afterward, but its result is discarded when its generation is stale.
    public func resourceDataIfCurrent(
        _ resource: MediaResource,
        generation: UInt64,
    ) async throws -> Data? {
        if let resourceDataSynchronously {
            guard resourceLoadFence.claimRead(generation: generation) else {
                return nil
            }

            let data = try resourceDataSynchronously(resource)
            return resourceLoadFence.isCurrent(generation) ? data : nil
        }

        guard resourceLoadFence.claimRead(generation: generation) else {
            return nil
        }

        let data = try await resourceData(resource)
        return resourceLoadFence.isCurrent(generation) ? data : nil
    }

    /// Limits the viewer's encoded read without changing other resource consumers.
    func viewerData(for resource: MediaResource, generation: UInt64, maximumBytes: Int) async throws -> Data? {
        guard resource.byteCount >= 0, resource.byteCount <= maximumBytes else {
            throw MediaLibraryStoreError.unavailable
        }
        guard let viewerResourceData else {
            let data = try await resourceDataIfCurrent(resource, generation: generation)
            guard let data, data.count <= maximumBytes else {
                return nil
            }

            return data
        }
        guard resourceLoadFence.claimRead(generation: generation) else {
            return nil
        }

        let data = try viewerResourceData(resource, maximumBytes)
        return resourceLoadFence.isCurrent(generation) ? data : nil
    }
}

extension MediaLibraryClient: DependencyKey {
    /// The production media-library dependency.
    public static let liveValue = makeLive()

    /// The deterministic dependency used when tests do not override the client.
    public static var testValue: Self {
        Self(
            loadAssets: { [] },
            importFile: { _ in throw MediaLibraryStoreError.unavailable },
            resourceData: { _ in throw MediaLibraryStoreError.unavailable },
        )
    }

    private static func makeLive() -> Self {
        do {
            let appSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true,
            )
            let libraryRoot = appSupport.appendingPathComponent("PrivateLibrary", isDirectory: true)
            try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: libraryRoot.path,
            )

            let databaseURL = libraryRoot.appendingPathComponent("library.sqlite")
            let database = try PersistenceStore.makePersistent(at: databaseURL)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: databaseURL.path,
            )
            var client = try configured(
                database: database,
                resourceRoot: libraryRoot.appendingPathComponent("resources", isDirectory: true),
                source: .live,
                entitlement: .liveValue,
                now: Date.init,
                hooks: .init(),
            )
            client.gridPreferences = .fileBacked(
                directoryURL: libraryRoot.appendingPathComponent("grid-preferences", isDirectory: true),
            )
            return client
        } catch {
            return unavailableValue
        }
    }

    /// Creates the app client with a temporary database and hooks for writer tests.
    ///
    /// - Parameter now: Supplies import timestamps for deterministic ingestion tests.
    @_spi(Testing)
    public static func forCollectionsTesting(
        database: any DatabaseWriter,
        resourceRoot: URL,
        now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_725_000_000) },
        beforeWriterSubmission: @escaping @Sendable () async -> Void = {},
        afterWriterSubmission: @escaping @Sendable () -> Void = {},
        afterCancellationRequested: @escaping @Sendable () -> Void = {},
        beforeAuthorization: @escaping @Sendable () -> Void = {},
        afterAuthorization: @escaping @Sendable () -> Void = {},
        afterTransaction: @escaping @Sendable () -> Void = {},
        afterObserverInstalled: @escaping @Sendable (Database) -> Void = { _ in },
    ) throws -> Self {
        try configured(
            database: database,
            resourceRoot: resourceRoot,
            source: .localFile,
            entitlement: .testValue,
            now: now,
            hooks: .init(
                beforeWriterSubmission: beforeWriterSubmission,
                afterWriterSubmission: afterWriterSubmission,
                afterCancellationRequested: afterCancellationRequested,
                beforeAuthorization: beforeAuthorization,
                afterAuthorization: afterAuthorization,
                afterTransaction: afterTransaction,
                afterObserverInstalled: afterObserverInstalled,
            ),
        )
    }

    private static func configured(
        database: any DatabaseWriter,
        resourceRoot: URL,
        source: MediaSourceClient,
        entitlement: EntitlementClient,
        now: @escaping @Sendable () -> Date,
        hooks: AlbumTransactionHooks,
    ) throws -> Self {
        let store = SQLiteMediaLibraryStore(database: database)
        let resources = try FileMediaResourceRepository(
            rootURL: resourceRoot,
        )
        let resourceLoadFence = MediaLibraryResourceLoadFence()
        let gridImageCache = MediaGridImageCache()
        let gridImagePipeline = MediaGridImagePipeline(
            cache: gridImageCache,
            currentResourceGeneration: { resourceLoadFence.currentGeneration },
        ) { resource, pixelSize, generation in
            guard resourceLoadFence.claimRead(generation: generation) else {
                return nil
            }

            let data = try resources.thumbnailData(for: resource, maximumPixelSize: pixelSize)
            return resourceLoadFence.isCurrent(generation) ? data : nil
        }
        let importer = MediaLibraryImporter(
            store: store,
            resources: resources,
            source: source,
            entitlement: entitlement,
            now: now,
            sessionIsCurrent: { resourceLoadFence.isCurrent($0) },
            sessionAdmission: { resourceLoadFence.claimImportAdmission(generation: $0) },
        )

        var client = Self(
            loadAssets: { try await importer.loadAssets() },
            loadLibrarySnapshot: { try await importer.loadLibrarySnapshot() },
            importFile: { try await importer.importFile(at: $0) },
            importFileOutcome: { try await importer.importFileOutcome(at: $0) },
            resolveDuplicateDecision: { id, choice in
                try await importer.resolveDuplicateDecision(for: id, choice: choice)
            },
            resourceData: { try resources.data(for: $0) },
            resourceDataSynchronously: { try resources.data(for: $0) },
            resourceLoadFence: resourceLoadFence,
            importFileOutcomeForSession: { url, generation in
                try await importer.importFileOutcome(at: url, sessionGeneration: generation)
            },
            resolveDuplicateDecisionForSession: { id, choice, generation in
                try await importer.resolveDuplicateDecision(
                    for: id,
                    choice: choice,
                    sessionGeneration: generation,
                )
            },
        )
        client.collections = importer.makeCollectionsClient(store: store, database: database, hooks: hooks)
        client.gridImagePipeline = gridImagePipeline
        client.gridImageCache = gridImageCache
        client.viewerResourceData = { try resources.verifiedData(for: $0, maximumBytes: $1) }
        return client
    }

    private static var unavailableValue: Self {
        var client = Self(
            loadAssets: { throw MediaLibraryStoreError.unavailable },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in throw MediaLibraryStoreError.unavailable },
        )
        client.collections = .unavailable(grantSession: true)
        return client
    }
}

extension DependencyValues {
    /// The canonical media-library store and import dependency.
    public var mediaLibrary: MediaLibraryClient {
        get { self[MediaLibraryClient.self] }
        set { self[MediaLibraryClient.self] = newValue }
    }
}
