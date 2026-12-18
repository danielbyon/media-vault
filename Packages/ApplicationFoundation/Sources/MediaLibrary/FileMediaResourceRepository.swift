//
//  FileMediaResourceRepository.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import CryptoKit
import Entitlement
import Foundation
import ImageIO
import ObjectiveC
import UniformTypeIdentifiers

/// Provides the protected app-controlled filesystem boundary for canonical resources.
public struct FileMediaResourceRepository: Sendable {
    private let rootURL: URL
    private let stagingURL: URL
    private let protectionOperation: @Sendable (URL) throws -> Void
    private let acceptedResourceReadOperation: @Sendable (URL) async throws -> Data

    /// Creates protected resource and staging directories below the supplied root.
    public init(rootURL: URL) throws {
        try self.init(
            rootURL: rootURL,
            protectionOperation: { url in
                try Self.applyCompleteProtection(to: url, using: FileManager.default)
            },
        )
    }

    /// Creates a repository with injected filesystem operations for deterministic failure tests.
    @_spi(Testing)
    public init(
        rootURL: URL,
        protectionOperation: @escaping @Sendable (URL) throws -> Void,
        acceptedResourceReadOperation: @escaping @Sendable (URL) async throws -> Data = { url in
            try Data(contentsOf: url, options: [.mappedIfSafe])
        },
    ) throws {
        let normalizedRootURL = rootURL.standardizedFileURL
        self.rootURL = normalizedRootURL
        stagingURL = normalizedRootURL.appendingPathComponent(".staging", isDirectory: true)
        self.protectionOperation = protectionOperation
        self.acceptedResourceReadOperation = acceptedResourceReadOperation
        let fileManager = FileManager.default

        try fileManager.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
        try protectionOperation(self.rootURL)
        try protectionOperation(stagingURL)
    }

    /// Returns a unique staging path for one import operation.
    public func stagingURL(for identifier: UUID) -> URL {
        stagingURL.appendingPathComponent(identifier.uuidString.lowercased(), isDirectory: false)
    }

    /// Lists UUID-named staging files that have no matching journal record.
    func stagedResourceIDs() -> [UUID] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: stagingURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles],
        ) else {
            return []
        }

        return urls.compactMap { url in
            guard let identifier = UUID(uuidString: url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true
            else {
                return nil
            }

            return identifier
        }
        .sorted { $0.uuidString < $1.uuidString }
    }

    /// Applies complete Data Protection to one copied staging resource before validation.
    public func protectStaging(for identifier: UUID) throws {
        let fileManager = FileManager.default
        let url = stagingURL(for: identifier)
        do {
            guard fileManager.fileExists(atPath: url.path) else {
                throw MediaImportError.finalizationFailed
            }

            try protectionOperation(url)
        } catch let error as MediaImportError {
            throw error
        } catch {
            throw MediaImportError.finalizationFailed
        }
    }

    /// Promotes protected staging bytes or verifies an already promoted resource.
    ///
    /// An existing final path is reusable only when its size and digest match the
    /// journal. Failed verification leaves both paths untouched for reconciliation.
    func promoteOrVerify(
        stagingURL: URL,
        resourceID: UUID,
        byteCount: Int64,
        sha256: String,
    ) throws -> String {
        let relativePath = resourceID.uuidString.lowercased()
        let finalURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        let expectedStagingURL = self.stagingURL(for: resourceID)
        let fileManager = FileManager.default

        guard stagingURL.standardizedFileURL == expectedStagingURL,
              byteCount >= 0,
              sha256.count == 64
        else {
            throw MediaImportError.finalizationFailed
        }

        do {
            if fileManager.fileExists(atPath: finalURL.path) {
                try verify(finalURL, byteCount: byteCount, sha256: sha256)
                try protectionOperation(finalURL)
                return relativePath
            }

            guard fileManager.fileExists(atPath: expectedStagingURL.path) else {
                throw MediaImportError.finalizationFailed
            }

            try verify(expectedStagingURL, byteCount: byteCount, sha256: sha256)
            try protectionOperation(expectedStagingURL)
            try fileManager.moveItem(at: expectedStagingURL, to: finalURL)
            try protectionOperation(finalURL)
            try verify(finalURL, byteCount: byteCount, sha256: sha256)
            return relativePath
        } catch let error as MediaImportError {
            throw error
        } catch {
            throw MediaImportError.finalizationFailed
        }
    }

    /// Moves a staged resource to its opaque final path and returns the database-relative path.
    ///
    /// If protecting the moved file fails, the repository attempts to remove that new final file.
    public func finalize(stagingURL: URL, resourceID: UUID) throws -> String {
        let relativePath = resourceID.uuidString.lowercased()
        let finalURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        let fileManager = FileManager.default
        var didMove = false
        defer {
            if didMove {
                removeFinalizedResourceIfPresent(for: resourceID)
            }
        }

        do {
            guard stagingURL.standardizedFileURL == self.stagingURL(for: resourceID),
                  fileManager.fileExists(atPath: stagingURL.path),
                  !fileManager.fileExists(atPath: finalURL.path)
            else {
                throw MediaImportError.finalizationFailed
            }

            try protectionOperation(stagingURL)
            try fileManager.moveItem(at: stagingURL, to: finalURL)
            didMove = true
            try protectionOperation(finalURL)
            didMove = false
            return relativePath
        } catch let error as MediaImportError {
            throw error
        } catch {
            throw MediaImportError.finalizationFailed
        }
    }

    /// Returns the final URL for a resource's opaque relative path.
    public func url(for resource: MediaResource) -> URL {
        rootURL.appendingPathComponent(resource.relativePath, isDirectory: false)
    }

    /// Reads accepted bytes before image decoding classifies their contents.
    func readAcceptedResource(at url: URL) async throws -> Data {
        try await acceptedResourceReadOperation(url)
    }

    /// Loads canonical bytes after validating that the database path remains relative and opaque.
    public func data(for resource: MediaResource) throws -> Data {
        try verifiedData(for: resource, maximumBytes: nil)
    }

    func verifiedData(for resource: MediaResource, maximumBytes: Int?) throws -> Data {
        guard resource.relativePath == resource.id.uuidString.lowercased(),
              !resource.relativePath.contains("/"),
              !resource.relativePath.contains("\\"),
              resource.byteCount >= 0,
              resource.sha256.count == 64
        else {
            throw MediaLibraryStoreError.corrupt
        }

        do {
            let url = url(for: resource)
            let data: Data
            if let maximumBytes {
                guard resource.byteCount <= maximumBytes, resource.byteCount < Int.max else {
                    throw MediaLibraryStoreError.unavailable
                }

                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                data = try handle.read(upToCount: Int(resource.byteCount) + 1) ?? Data()
            } else {
                data = try Data(contentsOf: url, options: [.mappedIfSafe])
            }
            guard Int64(data.count) == resource.byteCount,
                  SHA256.hash(data: data).hexString == resource.sha256
            else {
                throw MediaLibraryStoreError.corrupt
            }

            return data
        } catch let error as MediaLibraryStoreError {
            throw error
        } catch {
            throw MediaLibraryStoreError.unavailable
        }
    }

    /// Returns a bounded PNG thumbnail after verifying the canonical resource bytes.
    func thumbnailData(for resource: MediaResource, maximumPixelSize: Int) throws -> Data {
        let sourceData = try data(for: resource)
        guard let source = CGImageSourceCreateWithData(sourceData as CFData, nil) else {
            throw MediaLibraryStoreError.corrupt
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(maximumPixelSize, 1), 4_096),
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw MediaLibraryStoreError.corrupt
        }

        let thumbnailData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            thumbnailData,
            UTType.png.identifier as CFString,
            1,
            nil,
        ) else {
            throw MediaLibraryStoreError.unavailable
        }

        CGImageDestinationAddImage(destination, thumbnail, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw MediaLibraryStoreError.unavailable
        }

        return thumbnailData as Data
    }

    /// Removes an unfinalized staging file when cleanup is certain.
    public func removeStagingIfPresent(at url: URL) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else {
            return
        }

        try? fileManager.removeItem(at: url)
    }

    /// Removes a finalized resource when its metadata commit did not complete.
    public func removeFinalizedResourceIfPresent(for resourceID: UUID) {
        let fileManager = FileManager.default
        let url = rootURL.appendingPathComponent(resourceID.uuidString.lowercased(), isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else {
            return
        }

        try? fileManager.removeItem(at: url)
    }

    private static func applyCompleteProtection(to url: URL, using fileManager: FileManager) throws {
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: url.path,
        )
    }

    private func verify(_ url: URL, byteCount: Int64, sha256: String) throws {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard Int64(data.count) == byteCount,
              SHA256.hash(data: data).hexString == sha256
        else {
            throw MediaImportError.finalizationFailed
        }
    }
}

/// Copies a document-provider URL while any security-scoped access is valid.
public struct MediaSourceClient: Sendable {
    private let copyOperation: @Sendable (URL, URL) throws -> Void

    /// Creates a source client from a caller-owned copy operation.
    public init(copyOperation: @escaping @Sendable (URL, URL) throws -> Void) {
        self.copyOperation = copyOperation
    }

    /// Copies a source URL into the supplied staging URL.
    public func copyToStaging(from sourceURL: URL, to stagingURL: URL) throws {
        try copyOperation(sourceURL, stagingURL)
    }

    /// The production adapter for Files/document-provider URLs.
    public static let live = Self { sourceURL, stagingURL in
        let hasSecurityScopedAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScopedAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let fileManager = FileManager.default
        guard fileManager.isReadableFile(atPath: sourceURL.path),
              let values = try? sourceURL.resourceValues(forKeys: [.isDirectoryKey]),
              values.isDirectory != true
        else {
            throw MediaImportError.sourceAccessFailed
        }

        do {
            try fileManager.copyItem(at: sourceURL, to: stagingURL)
        } catch {
            throw MediaImportError.sourceAccessFailed
        }
    }

    /// A test adapter for local temporary files that uses the same byte-copy operation.
    public static let localFile = Self { sourceURL, stagingURL in
        do {
            try FileManager.default.copyItem(at: sourceURL, to: stagingURL)
        } catch {
            throw MediaImportError.sourceAccessFailed
        }
    }
}

/// Imports one source file into the canonical media model and protected resource store.
public actor MediaLibraryImporter {
    private let store: SQLiteMediaLibraryStore
    private let resources: FileMediaResourceRepository
    private let source: MediaSourceClient
    private let entitlement: EntitlementClient
    private let sessionIsCurrent: @Sendable (UInt64) -> Bool
    private let sessionAdmission: @Sendable (UInt64) -> MediaLibraryImportAdmission?
    private let id: @Sendable () -> UUID
    private let now: @Sendable () -> Date
    private var journalAcceptance: @Sendable (@Sendable () async throws -> Void) async throws -> Void = { operation in
        try await operation()
    }

    private var beforeJournalAcceptanceForTesting: @Sendable () async -> Void = {}
    private var beforeQuotaAdmissionForTesting: @Sendable () async -> Void = {}
    private var afterQuotaAdmissionForTesting: @Sendable () async -> Void = {}
    private var afterDuplicateDecisionPersistenceForTesting: @Sendable () async -> Void = {}

    /// Lets import tests suspend journal acceptance at a deterministic point.
    func setJournalAcceptanceForTesting(
        _ journalAcceptance: @escaping @Sendable (@Sendable () async throws -> Void) async throws -> Void,
    ) {
        self.journalAcceptance = journalAcceptance
    }

    func setBeforeJournalAcceptanceForTesting(_ operation: @escaping @Sendable () async -> Void) {
        beforeJournalAcceptanceForTesting = operation
    }

    func setBeforeQuotaAdmissionForTesting(_ operation: @escaping @Sendable () async -> Void) {
        beforeQuotaAdmissionForTesting = operation
    }

    func setAfterQuotaAdmissionForTesting(_ operation: @escaping @Sendable () async -> Void) {
        afterQuotaAdmissionForTesting = operation
    }

    func setAfterDuplicateDecisionPersistenceForTesting(_ operation: @escaping @Sendable () async -> Void) {
        afterDuplicateDecisionPersistenceForTesting = operation
    }

    /// Creates an importer with explicit storage and source-access seams.
    ///
    /// The session check runs before fresh staging. Work already accepted in the journal can still
    /// finish recovery after the session changes.
    public init(
        store: SQLiteMediaLibraryStore,
        resources: FileMediaResourceRepository,
        source: MediaSourceClient = .live,
        entitlement: EntitlementClient = .testValue,
        id: @escaping @Sendable () -> UUID = UUID.init,
        now: @escaping @Sendable () -> Date = Date.init,
        sessionIsCurrent: @escaping @Sendable (UInt64) -> Bool = { _ in true },
    ) {
        self.init(
            store: store,
            resources: resources,
            source: source,
            entitlement: entitlement,
            id: id,
            now: now,
            sessionIsCurrent: sessionIsCurrent,
            sessionAdmission: { _ in nil },
        )
    }

    init(
        store: SQLiteMediaLibraryStore,
        resources: FileMediaResourceRepository,
        source: MediaSourceClient = .live,
        entitlement: EntitlementClient = .testValue,
        id: @escaping @Sendable () -> UUID = UUID.init,
        now: @escaping @Sendable () -> Date = Date.init,
        sessionIsCurrent: @escaping @Sendable (UInt64) -> Bool = { _ in true },
        sessionAdmission: @escaping @Sendable (UInt64) -> MediaLibraryImportAdmission?,
    ) {
        self.store = store
        self.resources = resources
        self.source = source
        self.entitlement = entitlement
        self.sessionIsCurrent = sessionIsCurrent
        self.sessionAdmission = sessionAdmission
        self.id = id
        self.now = now
    }

    /// Imports one image or reports that it needs a duplicate decision.
    public func importFileOutcome(at sourceURL: URL) async throws -> MediaImportOutcome {
        do {
            return try await store.withDurableOperation {
                try await importFileOutcomeWhileGated(at: sourceURL, sessionGeneration: nil)
            }
        } catch let failure as AcceptedMediaImportFailure {
            throw failure.error
        }
    }

    /// Recovers accepted work before staging a new image and returns its committed asset.
    public func importFile(at sourceURL: URL) async throws -> MediaAsset {
        try await Self.requireCommittedAsset(from: importFileOutcome(at: sourceURL))
    }

    /// Imports one image only while the authenticated session remains current.
    func importFile(at sourceURL: URL, sessionGeneration: UInt64) async throws -> MediaAsset {
        try await Self.requireCommittedAsset(
            from: importFileOutcome(at: sourceURL, sessionGeneration: sessionGeneration),
        )
    }

    func importFileOutcome(
        at sourceURL: URL,
        sessionGeneration: UInt64,
    ) async throws -> MediaImportOutcome {
        try await store.withDurableOperation {
            try await importFileOutcomeWhileGated(at: sourceURL, sessionGeneration: sessionGeneration)
        }
    }

    private static func requireCommittedAsset(from outcome: MediaImportOutcome) throws -> MediaAsset {
        switch outcome {
        case let .imported(asset):
            return asset
        case .duplicatePending:
            throw MediaImportError.duplicateDecisionRequired
        }
    }

    private func importFileOutcomeWhileGated(
        at sourceURL: URL,
        sessionGeneration: UInt64?,
    ) async throws -> MediaImportOutcome {
        try Task.checkCancellation()

        try await recoverAcceptedImportsBeforeAdmission()
        try Task.checkCancellation()
        try requireCurrentSession(sessionGeneration)

        let assetID = id()
        let resourceID = id()
        let stagingFileURL = resources.stagingURL(for: resourceID)
        try copySourceToStaging(from: sourceURL, resourceID: resourceID)
        try protectStagedSource(resourceID: resourceID, sessionGeneration: sessionGeneration)

        let entry = MediaIngestionJournalEntry(
            id: assetID,
            resourceID: resourceID,
            state: .received,
            sourceFilename: sourceURL.lastPathComponent,
            importedAt: now(),
        )

        do {
            await beforeJournalAcceptanceForTesting()
            let admission: MediaLibraryImportAdmission
            if let sessionGeneration {
                guard let currentAdmission = sessionAdmission(sessionGeneration) else {
                    throw CancellationError()
                }

                admission = currentAdmission
            } else {
                admission = .unscoped
            }

            try await journalAcceptance {
                try Task.checkCancellation()
                try await store.ingestionJournal.accept(
                    entry,
                    admittedBy: admission,
                    sessionGeneration: sessionGeneration,
                )
            }
        } catch is CancellationError {
            resources.removeStagingIfPresent(at: stagingFileURL)
            throw CancellationError()
        } catch {
            throw MediaImportError.persistenceFailed
        }

        try Task.checkCancellation()
        try requireCurrentSession(sessionGeneration)

        do {
            return try await resume(entry, sessionGeneration: sessionGeneration)
        } catch let error as MediaImportError {
            throw AcceptedMediaImportFailure(ingestionID: entry.id, error: error)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AcceptedMediaImportFailure(ingestionID: entry.id, error: .persistenceFailed)
        }
    }

    private func copySourceToStaging(from sourceURL: URL, resourceID: UUID) throws {
        let stagingFileURL = resources.stagingURL(for: resourceID)
        do {
            try source.copyToStaging(from: sourceURL, to: stagingFileURL)
        } catch let error as MediaImportError {
            resources.removeStagingIfPresent(at: stagingFileURL)
            throw error
        } catch {
            resources.removeStagingIfPresent(at: stagingFileURL)
            throw MediaImportError.sourceAccessFailed
        }
    }

    private func protectStagedSource(resourceID: UUID, sessionGeneration: UInt64?) throws {
        let stagingFileURL = resources.stagingURL(for: resourceID)
        do {
            try resources.protectStaging(for: resourceID)
            try Task.checkCancellation()
            try requireCurrentSession(sessionGeneration)
        } catch is CancellationError {
            resources.removeStagingIfPresent(at: stagingFileURL)
            throw CancellationError()
        } catch {
            resources.removeStagingIfPresent(at: stagingFileURL)
            throw error
        }
    }

    private func requireCurrentSession(_ generation: UInt64?) throws {
        guard let generation else {
            return
        }
        guard sessionIsCurrent(generation) else {
            throw CancellationError()
        }
    }

    private func requireAdmissionForNewImport() async throws {
        try Task.checkCancellation()
        let committedAssetCount: Int
        do {
            committedAssetCount = try await store.logicalAssetCount()
        } catch {
            throw MediaImportError.libraryUnavailable
        }
        guard MediaLibraryQuota.requiresEntitlementLookup(
            forCommittedAssetCount: committedAssetCount,
        ) else {
            return
        }

        try Task.checkCancellation()
        let entitlementState: ProEntitlementState
        do {
            entitlementState = try await entitlement.currentState()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MediaImportError.entitlementUnavailable
        }
        try Task.checkCancellation()
        guard MediaLibraryQuota.admitsNewImport(
            committedAssetCount: committedAssetCount,
            entitlementState: entitlementState,
        ) else {
            throw MediaImportError.assetLimitReached
        }
    }

    private func matchingAssets(for entry: MediaIngestionJournalEntry) async throws -> [MediaAsset] {
        guard let candidateIdentity = MediaAssetDuplicateIdentity(resources: [resource(for: entry)]) else {
            throw MediaLibraryStoreError.corrupt
        }

        let assets: [MediaAsset]
        do {
            assets = try await store.loadAssets()
        } catch {
            throw MediaImportError.libraryUnavailable
        }

        var matches: [MediaAsset] = []
        for asset in assets where asset.id != entry.id {
            guard let identity = MediaAssetDuplicateIdentity(resources: asset.resources) else {
                throw MediaLibraryStoreError.corrupt
            }

            if identity == candidateIdentity {
                matches.append(asset)
            }
        }
        return matches
    }

    private func markReadyAfterQuotaAdmission(
        _ entry: MediaIngestionJournalEntry,
        sessionGeneration: UInt64?,
    ) async throws -> MediaIngestionJournalEntry {
        guard let quotaAdmission = entry.quotaAdmission else {
            guard entry.duplicateDecision == nil else {
                throw MediaLibraryStoreError.corrupt
            }

            try requireCurrentSession(sessionGeneration)
            return try await store.ingestionJournal.transition(entry, to: .ready)
        }
        guard quotaAdmission == .pending else {
            throw MediaLibraryStoreError.corrupt
        }

        await beforeQuotaAdmissionForTesting()
        try Task.checkCancellation()

        do {
            try await requireAdmissionForNewImport()
        } catch let error as MediaImportError where error == .assetLimitReached {
            try requireCurrentSession(sessionGeneration)
            _ = try await store.ingestionJournal.transition(
                entry,
                to: .failed,
                quotaAdmission: .denied,
            )
            throw error
        }

        try requireCurrentSession(sessionGeneration)
        let admitted = try await store.ingestionJournal.transition(
            entry,
            to: .ready,
            quotaAdmission: .admitted,
        )
        await afterQuotaAdmissionForTesting()
        try Task.checkCancellation()
        return admitted
    }

    /// Reconciles accepted journal work before a fresh import is counted or staged.
    private func recoverAcceptedImportsBeforeAdmission() async throws {
        let existingAssets: [MediaAsset]
        do {
            existingAssets = try await store.loadAssets()
        } catch {
            throw MediaImportError.libraryUnavailable
        }

        let snapshot: MediaIngestionJournalSnapshot
        do {
            snapshot = try await store.ingestionJournal.snapshot()
        } catch {
            throw MediaImportError.persistenceFailed
        }

        guard !snapshot.hasUnidentifiedAssetRows else {
            throw MediaImportError.persistenceFailed
        }

        let blockedIDs = await reconcile(snapshot: snapshot, using: existingAssets)
        guard blockedIDs.isEmpty else {
            throw MediaImportError.persistenceFailed
        }
    }

    /// Reconciles durable imports before returning canonical Library assets.
    public func loadAssets() async throws -> [MediaAsset] {
        try await loadLibrarySnapshot().assets
    }

    /// Loads committed assets and valid duplicate decisions waiting for the user.
    public func loadLibrarySnapshot() async throws -> MediaLibrarySnapshot {
        try await store.withDurableOperation {
            try await loadLibrarySnapshotWhileGated().library
        }
    }

    /// A journal query failure still permits ordinary Library browsing. Organization needs a complete read.
    func loadLibrarySnapshotWhileGated(authorize: @Sendable () throws -> Void = {}) async throws
        -> (library: MediaLibrarySnapshot, journalAvailable: Bool, recoveryFiltered: Bool) {
        try Task.checkCancellation()
        try authorize()

        let existingAssets = try await store.loadAssets()
        let snapshot: MediaIngestionJournalSnapshot
        do {
            try authorize()
            snapshot = try await store.ingestionJournal.snapshot()
        } catch {
            // Journal read failures do not invalidate already committed assets.
            try authorize()
            let assets = try await store.loadAssets()
            return (MediaLibrarySnapshot(
                assets: assets,
                pendingDuplicateDecisions: [],
                recoveredIngestionIDs: [],
                committedAssetIDs: Set(assets.map(\.id)),
            ), false, false)
        }

        guard !snapshot.hasUnidentifiedAssetRows else {
            // Unknown rows prevent recovery and admission, but do not hide valid committed assets.
            // Keep this projection from reconciling feedback because recovery did not finish.
            let visibleAssets = existingAssets.filter { !snapshot.unreadableAssetIDs.contains($0.id) }
            let visibleResourceIDs = Set(visibleAssets.flatMap(\.resources).map(\.id))
            let withheldResourceIDs = Set(
                existingAssets
                    .filter { snapshot.unreadableAssetIDs.contains($0.id) }
                    .flatMap(\.resources)
                    .map(\.id),
            ).subtracting(visibleResourceIDs)
            return (MediaLibrarySnapshot(
                assets: visibleAssets,
                pendingDuplicateDecisions: pendingDuplicateDecisions(in: snapshot.entries),
                recoveredIngestionIDs: [],
                recoveryWithheldResourceIDs: withheldResourceIDs,
                committedAssetIDs: Set(existingAssets.map(\.id)),
            ), true, false)
        }

        try authorize()
        let blockedIDs = await reconcile(snapshot: snapshot, using: existingAssets)
        try authorize()
        let committedAssets = try await store.loadAssets()
        let committedAssetIDs = Set(committedAssets.map(\.id))
        let assets = committedAssets.filter { !blockedIDs.contains($0.id) }
        let eligibleAssetIDs = Set(assets.map(\.id))
        let eligibleResourceIDs = Set(assets.flatMap(\.resources).map(\.id))
        let withheldResourceIDs = Set(
            existingAssets
                .filter { blockedIDs.contains($0.id) }
                .flatMap(\.resources)
                .map(\.id),
        ).subtracting(eligibleResourceIDs)
        let recoveredIngestionIDs = Set(snapshot.entries.map(\.id)).intersection(eligibleAssetIDs)
        let latestSnapshot: MediaIngestionJournalSnapshot
        do {
            try authorize()
            latestSnapshot = try await store.ingestionJournal.snapshot()
        } catch {
            try authorize()
            return (
                MediaLibrarySnapshot(
                    assets: assets,
                    pendingDuplicateDecisions: [],
                    recoveredIngestionIDs: recoveredIngestionIDs,
                    recoveryWithheldResourceIDs: withheldResourceIDs,
                    committedAssetIDs: committedAssetIDs,
                ),
                false,
                true,
            )
        }
        return (MediaLibrarySnapshot(
            assets: assets,
            pendingDuplicateDecisions: pendingDuplicateDecisions(in: latestSnapshot.entries),
            recoveredIngestionIDs: recoveredIngestionIDs,
            recoveryWithheldResourceIDs: withheldResourceIDs,
            committedAssetIDs: committedAssetIDs,
        ), true, true)
    }

    private func pendingDuplicateDecisions(
        in entries: [MediaIngestionJournalEntry],
    ) -> [MediaDuplicateDecisionRequest] {
        entries.compactMap { entry in
            guard entry.state == .awaitingUserDecision,
                  entry.duplicateDecision == .pending
            else {
                return nil
            }

            return MediaDuplicateDecisionRequest(
                id: entry.id,
                sourceFilename: entry.sourceFilename,
                importedAt: entry.importedAt,
            )
        }
    }

    /// Resolves one pending duplicate decision under the durable-operation gate.
    public func resolveDuplicateDecision(
        for id: UUID,
        choice: MediaDuplicateDecisionChoice,
    ) async throws -> MediaDuplicateResolutionResult {
        try await store.withDurableOperation {
            try await resolveDuplicateDecisionWhileGated(
                for: id,
                choice: choice,
                sessionGeneration: nil,
            )
        }
    }

    /// Resolves a duplicate decision only for the authenticated session that presented it.
    func resolveDuplicateDecision(
        for id: UUID,
        choice: MediaDuplicateDecisionChoice,
        sessionGeneration: UInt64,
    ) async throws -> MediaDuplicateResolutionResult {
        try await store.withDurableOperation {
            try await resolveDuplicateDecisionWhileGated(
                for: id,
                choice: choice,
                sessionGeneration: sessionGeneration,
            )
        }
    }

    private func resolveDuplicateDecisionWhileGated(
        for id: UUID,
        choice: MediaDuplicateDecisionChoice,
        sessionGeneration: UInt64?,
    ) async throws -> MediaDuplicateResolutionResult {
        try Task.checkCancellation()
        if let sessionGeneration {
            guard let admission = sessionAdmission(sessionGeneration),
                  admission.matches(sessionGeneration)
            else {
                throw CancellationError()
            }
        }

        if choice == .importAnyway {
            try await recoverAcceptedImportsBeforeAdmission()
        }

        let snapshot = try await store.ingestionJournal.snapshot()
        guard !snapshot.hasUnidentifiedAssetRows,
              !snapshot.unreadableAssetIDs.contains(id),
              let entry = snapshot.entries.first(where: { $0.id == id })
        else {
            throw MediaLibraryStoreError.corrupt
        }

        if entry.state == .cancelled, entry.duplicateDecision == .skipped {
            resources.removeStagingIfPresent(at: resources.stagingURL(for: entry.resourceID))
            return .skipped
        }
        if entry.state == .failed,
           entry.duplicateDecision == .overridden,
           entry.quotaAdmission == .denied {
            throw MediaImportError.assetLimitReached
        }

        switch choice {
        case .skip:
            guard entry.state == .awaitingUserDecision,
                  entry.duplicateDecision == .pending
            else {
                throw MediaLibraryStoreError.corrupt
            }

            try requireCurrentSession(sessionGeneration)
            let skipped = try await store.ingestionJournal.transition(
                entry,
                to: .cancelled,
                duplicateDecision: .skipped,
            )
            await afterDuplicateDecisionPersistenceForTesting()
            try Task.checkCancellation()
            try requireCurrentSession(sessionGeneration)
            resources.removeStagingIfPresent(at: resources.stagingURL(for: skipped.resourceID))
            return .skipped
        case .importAnyway:
            let overridden: MediaIngestionJournalEntry
            if entry.state == .awaitingUserDecision, entry.duplicateDecision == .pending {
                try requireCurrentSession(sessionGeneration)
                overridden = try await store.ingestionJournal.transition(
                    entry,
                    to: .duplicateCheck,
                    duplicateDecision: .overridden,
                )
            } else if entry.duplicateDecision == .overridden,
                      [.duplicateCheck, .ready, .committing, .complete].contains(entry.state) {
                overridden = entry
            } else {
                throw MediaLibraryStoreError.corrupt
            }

            if entry.duplicateDecision == .pending {
                await afterDuplicateDecisionPersistenceForTesting()
            }
            try Task.checkCancellation()
            try requireCurrentSession(sessionGeneration)
            switch try await resume(overridden, sessionGeneration: sessionGeneration) {
            case let .imported(asset):
                return .imported(asset)
            case .duplicatePending:
                throw MediaLibraryStoreError.corrupt
            }
        }
    }

    /// Resumes eligible imports without exposing journal transitions to clients.
    public func reconcile() async throws {
        try await store.withDurableOperation {
            try Task.checkCancellation()
            let existingAssets = try await store.loadAssets()
            _ = try await reconcile(using: existingAssets)
        }
    }

    /// Waits until another durable operation is queued for importer concurrency tests.
    func waitForDurableOperationWaiterForTesting() async {
        await store.waitForDurableOperationWaiterForTesting()
    }

    /// Returns gate state for deterministic cancellation and failure tests.
    func durableOperationGateStateForTesting() async -> (isActive: Bool, waiterCount: Int) {
        await store.durableOperationGateStateForTesting()
    }

    private func reconcile(using existingAssets: [MediaAsset]) async throws -> Set<UUID> {
        let snapshot: MediaIngestionJournalSnapshot
        do {
            snapshot = try await store.ingestionJournal.snapshot()
        } catch {
            // A journal read failure cannot invalidate already committed canonical rows.
            return []
        }

        guard !snapshot.hasUnidentifiedAssetRows else {
            throw MediaLibraryStoreError.corrupt
        }

        return await reconcile(snapshot: snapshot, using: existingAssets)
    }

    private func reconcile(
        snapshot: MediaIngestionJournalSnapshot,
        using existingAssets: [MediaAsset],
    ) async -> Set<UUID> {
        var blockedIDs = snapshot.unreadableAssetIDs
        let existingIDs = Set(existingAssets.map(\.id))
        var occupiedAssetIDs = existingIDs
        occupiedAssetIDs.formUnion(snapshot.entries.map(\.id))
        occupiedAssetIDs.formUnion(snapshot.unreadableAssetIDs)
        for resourceID in resources.stagedResourceIDs() where !snapshot.knownResourceIDs.contains(resourceID) {
            var orphanAssetID = UUID()
            while occupiedAssetIDs.contains(orphanAssetID) {
                orphanAssetID = UUID()
            }
            occupiedAssetIDs.insert(orphanAssetID)
            do {
                try resources.protectStaging(for: resourceID)
            } catch {
                continue
            }
            try? await store.ingestionJournal.preserveUnjournaledStaging(
                assetID: orphanAssetID,
                resourceID: resourceID,
                recordedAt: now(),
            )
        }
        // Previously admitted rows must finish before pending work checks the remaining quota.
        let orderedEntries = snapshot.entries.filter { $0.quotaAdmission != .pending }
            + snapshot.entries.filter { $0.quotaAdmission == .pending }
        var hasUnresolvedPriorAdmission = false
        for entry in orderedEntries {
            if entry.quotaAdmission == .pending {
                // Do not spend quota while an earlier admitted import may still commit.
                guard !hasUnresolvedPriorAdmission else {
                    return blockedIDs
                }
            }

            if await reconcileEntry(entry) {
                blockedIDs.insert(entry.id)
                // This entry may have gained admission before recovery became blocked.
                hasUnresolvedPriorAdmission = true
            }
        }
        return blockedIDs
    }

    /// Reconciles one journal entry and reports whether recovery remains blocked.
    private func reconcileEntry(_ entry: MediaIngestionJournalEntry) async -> Bool {
        if entry.state == .awaitingUserDecision,
           entry.duplicateDecision == .pending {
            return false
        }

        if entry.state == .cancelled {
            if entry.duplicateDecision == .skipped {
                resources.removeStagingIfPresent(at: resources.stagingURL(for: entry.resourceID))
            }
            return false
        }

        // Failed entries retain evidence and wait for an explicit recovery path.
        guard entry.state != .failed else {
            return false
        }

        do {
            _ = try await resume(entry)
            return false
        } catch {
            let hasVerifiedTerminalState = await hasVerifiedTerminalRecoveryState(for: entry.id)
            return !hasVerifiedTerminalState
        }
    }

    private func hasVerifiedTerminalRecoveryState(for assetID: UUID) async -> Bool {
        do {
            let snapshot = try await store.ingestionJournal.snapshot()
            guard !snapshot.hasUnidentifiedAssetRows,
                  snapshot.unreadableAssetIDs.isEmpty,
                  let state = snapshot.entries.first(where: { $0.id == assetID })?.state
            else {
                return false
            }

            return state == .failed || state == .cancelled
        } catch {
            return false
        }
    }

    private func resume(
        _ initialEntry: MediaIngestionJournalEntry,
        sessionGeneration: UInt64? = nil,
    ) async throws -> MediaImportOutcome {
        var entry = initialEntry

        while true {
            try Task.checkCancellation()
            switch entry.state {
            case .received:
                entry = try await store.ingestionJournal.transition(entry, to: .validating)
            case .validating:
                let inspection = try await inspectAcceptedResource(for: entry)
                entry = try await store.ingestionJournal.transition(
                    entry,
                    to: .duplicateCheck,
                    inspection: inspection,
                )
            case .duplicateCheck:
                if entry.duplicateDecision == .overridden {
                    entry = try await markReadyAfterQuotaAdmission(
                        entry,
                        sessionGeneration: sessionGeneration,
                    )
                    continue
                }
                guard entry.duplicateDecision == nil else {
                    throw MediaLibraryStoreError.corrupt
                }

                let matches = try await matchingAssets(for: entry)
                try requireCurrentSession(sessionGeneration)
                if entry.quotaAdmission == nil {
                    // Legacy rows passed quota admission before this metadata existed.
                    entry = try await markReadyAfterQuotaAdmission(
                        entry,
                        sessionGeneration: sessionGeneration,
                    )
                    continue
                }
                if !matches.isEmpty {
                    entry = try await store.ingestionJournal.transition(
                        entry,
                        to: .awaitingUserDecision,
                        duplicateDecision: .pending,
                    )
                    return .duplicatePending(
                        MediaDuplicateDecisionRequest(
                            id: entry.id,
                            sourceFilename: entry.sourceFilename,
                            importedAt: entry.importedAt,
                        ),
                    )
                }

                entry = try await markReadyAfterQuotaAdmission(
                    entry,
                    sessionGeneration: sessionGeneration,
                )
            case .ready:
                entry = try await store.ingestionJournal.transition(entry, to: .committing)
            case .committing:
                let asset = try makeAsset(from: entry)
                _ = try resources.promoteOrVerify(
                    stagingURL: resources.stagingURL(for: entry.resourceID),
                    resourceID: entry.resourceID,
                    byteCount: requiredByteCount(in: entry),
                    sha256: requiredSHA256(in: entry),
                )
                try await store.commit(asset, completingIngestion: entry.id)
                entry = entry.advancing(to: .complete)
            case .complete:
                let asset = try makeAsset(from: entry)
                _ = try resources.promoteOrVerify(
                    stagingURL: resources.stagingURL(for: entry.resourceID),
                    resourceID: entry.resourceID,
                    byteCount: requiredByteCount(in: entry),
                    sha256: requiredSHA256(in: entry),
                )
                let storedAssets = try await store.loadAssets()
                if let storedAsset = storedAssets.first(where: { $0.id == entry.id }) {
                    guard samePersistedAsset(storedAsset, asset) else {
                        throw MediaLibraryStoreError.corrupt
                    }
                } else {
                    try await store.commit(asset, completingIngestion: entry.id)
                }
                guard let resource = asset.resources.first else {
                    throw MediaLibraryStoreError.corrupt
                }

                _ = try resources.data(for: resource)
                do {
                    try await store.ingestionJournal.compactCompleteEntry(for: entry.id)
                } catch {
                    // Verified canonical state remains visible if compaction can be retried later.
                }
                return .imported(asset)
            case .awaitingUserDecision,
                 .failed,
                 .cancelled:
                throw MediaLibraryStoreError.corrupt
            }
        }
    }

    private func inspectAcceptedResource(for entry: MediaIngestionJournalEntry) async throws -> ImageInspection {
        let stageURL = resources.stagingURL(for: entry.resourceID)
        let finalURL = resources.url(for: resource(for: entry))

        do {
            if FileManager.default.fileExists(atPath: stageURL.path) {
                return try await inspectStillImage(at: stageURL)
            }
            if FileManager.default.fileExists(atPath: finalURL.path) {
                return try await inspectStillImage(at: finalURL)
            }

            throw AcceptedResourceReadError()
        } catch let error as MediaImportError {
            _ = try await store.ingestionJournal.transition(entry, to: .failed)
            throw error
        }
    }

    private func makeAsset(from entry: MediaIngestionJournalEntry) throws -> MediaAsset {
        let resource = resource(for: entry)
        guard resource.byteCount >= 0, resource.sha256.count == 64,
              let sourceUTI = entry.sourceUTI, !sourceUTI.isEmpty
        else {
            throw MediaLibraryStoreError.corrupt
        }

        return MediaAsset(
            id: entry.id,
            kind: .stillImage,
            importedAt: entry.importedAt,
            resources: [
                MediaResource(
                    id: resource.id,
                    role: resource.role,
                    relativePath: resource.relativePath,
                    sourceFilename: resource.sourceFilename,
                    sourceUTI: sourceUTI,
                    byteCount: resource.byteCount,
                    sha256: resource.sha256,
                ),
            ],
            capturedAt: entry.capturedAt,
        )
    }

    private func resource(for entry: MediaIngestionJournalEntry) -> MediaResource {
        MediaResource(
            id: entry.resourceID,
            role: .original,
            relativePath: entry.resourceID.uuidString.lowercased(),
            sourceFilename: entry.sourceFilename,
            sourceUTI: entry.sourceUTI ?? "",
            byteCount: entry.byteCount ?? -1,
            sha256: entry.sha256 ?? "",
        )
    }

    private func requiredByteCount(in entry: MediaIngestionJournalEntry) throws -> Int64 {
        guard let byteCount = entry.byteCount, byteCount >= 0 else {
            throw MediaLibraryStoreError.corrupt
        }

        return byteCount
    }

    private func requiredSHA256(in entry: MediaIngestionJournalEntry) throws -> String {
        guard let sha256 = entry.sha256, sha256.count == 64 else {
            throw MediaLibraryStoreError.corrupt
        }

        return sha256
    }

    private func inspectStillImage(at url: URL) async throws -> ImageInspection {
        let bytes: Data
        do {
            bytes = try await resources.readAcceptedResource(at: url)
        } catch {
            throw AcceptedResourceReadError()
        }

        guard let imageSource = CGImageSourceCreateWithData(bytes as CFData, nil) else {
            throw MediaImportError.unrenderableMedia
        }

        let count = CGImageSourceGetCount(imageSource)
        guard count > 0 else {
            throw MediaImportError.unrenderableMedia
        }
        guard count == 1 else {
            throw MediaImportError.unsupportedMedia
        }
        guard let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil), image.width > 0, image.height > 0 else {
            throw MediaImportError.unrenderableMedia
        }
        guard let sourceType = CGImageSourceGetType(imageSource) else {
            throw MediaImportError.unrenderableMedia
        }

        let sourceTypeString = sourceType as String
        guard let type = UTType(sourceTypeString),
              type.conforms(to: .image),
              !type.conforms(to: .rawImage),
              type != .livePhoto
        else {
            throw MediaImportError.unsupportedMedia
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [String: Any]
        return ImageInspection(
            uti: sourceTypeString,
            byteCount: Int64(bytes.count),
            sha256: SHA256.hash(data: bytes).hexString,
            capturedAt: captureDate(from: properties),
        )
    }

    private func captureDate(from properties: [String: Any]?) -> Date? {
        let exifKey = kCGImagePropertyExifDictionary as String
        let dateKey = kCGImagePropertyExifDateTimeOriginal as String
        let value = properties?[exifKey] as? [String: Any]
        guard let dateString = value?[dateKey] as? String else {
            return nil
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: dateString)
    }
}

/// Keeps accepted work resumable when its bytes cannot currently be read.
private struct AcceptedResourceReadError: Error, Sendable {}

struct ImageInspection: Sendable {
    let uti: String
    let byteCount: Int64
    let sha256: String
    let capturedAt: Date?
}

private func samePersistedAsset(_ stored: MediaAsset, _ expected: MediaAsset) -> Bool {
    stored.id == expected.id
        && stored.kind == expected.kind
        && Date(timeIntervalSince1970: stored.importedAt.timeIntervalSince1970)
            == Date(timeIntervalSince1970: expected.importedAt.timeIntervalSince1970)
        && stored.capturedAt == expected.capturedAt
        && stored.resources == expected.resources
}

extension SHA256.Digest {
    fileprivate var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
