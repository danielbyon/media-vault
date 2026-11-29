//
//  MediaLibraryFeatureTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import ConcurrencyExtras
import Entitlement
import Foundation
import Testing
@testable import MediaLibrary

@Suite("Media library feature")
struct MediaLibraryFeatureTests {
    @Test("Import selection appends only after commit and then loads exact resource bytes")
    @MainActor
    func importsAfterCommitAndLoadsResource() async {
        let sourceURL = URL(fileURLWithPath: "/provider/holiday-photo.png")
        let asset = FeatureFixtures.asset
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = MediaLibraryClient(
                loadAssets: { [] },
                importFile: { _ in asset },
                resourceData: { _ in FeatureFixtures.imageData },
            )
        }

        await store.send(.importTapped) {
            $0.isPickerPresented = true
        }
        await store.send(.fileSelected(sourceURL)) {
            $0.isPickerPresented = false
            $0.isImporting = true
        }
        await store.receive(.importOutcomeCompleted(generation: 0, result: .success(.imported(asset)))) {
            $0.isImporting = false
            $0.assets = [asset]
        }
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.resourceID,
            generation: 0,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.resourceID] = FeatureFixtures.imageData
        }
    }

    @Test("Import completion does not duplicate an asset already present in a fresh snapshot")
    @MainActor
    func importCompletionReconcilesWithFreshAssetSnapshot() async {
        let asset = FeatureFixtures.importedAsset
        let (importStream, importContinuation) = AsyncStream.makeStream(of: MediaAsset.self)
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = MediaLibraryClient(
                loadAssets: { [asset] },
                importFile: { _ in
                    for await committedAsset in importStream {
                        return committedAsset
                    }
                    throw MediaImportError.persistenceFailed
                },
                resourceData: { _ in FeatureFixtures.imageData },
            )
        }

        await store.send(.fileSelected(URL(fileURLWithPath: "/provider/imported.jpg"))) {
            $0.isImporting = true
        }
        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(MediaLibrarySnapshot(assets: [asset])),
        )) {
            $0.isLoading = false
            $0.assets = [asset]
        }
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.importedResourceID,
            generation: 0,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.importedResourceID] = FeatureFixtures.imageData
        }

        importContinuation.yield(asset)
        importContinuation.finish()
        await store.receive(.importOutcomeCompleted(generation: 0, result: .success(.imported(asset)))) {
            $0.isImporting = false
        }
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.importedResourceID,
            generation: 0,
            result: .success(FeatureFixtures.imageData),
        ))

        #expect(store.state.assets == [asset])
        #expect(!store.state.isImporting)
        #expect(store.state.resourceData[FeatureFixtures.importedResourceID] == FeatureFixtures.imageData)
    }

    @Test("Unsupported selection reports an error without adding an asset")
    @MainActor
    func unsupportedSelectionDoesNotAddAsset() async {
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary.importFile = { _ in
                throw MediaImportError.unsupportedMedia
            }
        }

        await store.send(.fileSelected(URL(fileURLWithPath: "/provider/animated.gif"))) {
            $0.isImporting = true
        }
        await store.receive(.importOutcomeCompleted(generation: 0, result: .failure(.unsupportedMedia))) {
            $0.isImporting = false
            $0.error = .unsupportedMedia
        }
        #expect(store.state.assets.isEmpty)
    }

    @Test("Task reloads committed assets and their resources once")
    @MainActor
    func taskReloadsCommittedAssets() async {
        let loadCalls = CallCounter()
        let asset = FeatureFixtures.asset
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary.loadAssets = {
                await loadCalls.increment()
                return [asset]
            }
            $0.mediaLibrary.resourceData = { _ in FeatureFixtures.imageData }
        }

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(MediaLibrarySnapshot(assets: [asset])),
        )) {
            $0.isLoading = false
            $0.assets = [asset]
        }
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.resourceID,
            generation: 0,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.resourceID] = FeatureFixtures.imageData
        }
        await store.send(.task)
        #expect(await loadCalls.value == 1)
    }

    @Test("A duplicate import shows a decision without adding a Library asset")
    @MainActor
    func duplicateImportShowsDecision() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = MediaLibraryClient(
                loadAssets: { [] },
                importFile: { _ in throw MediaImportError.persistenceFailed },
                resourceData: { _ in FeatureFixtures.imageData },
                importFileOutcome: { _ in .duplicatePending(request) },
            )
        }

        await store.send(.fileSelected(URL(fileURLWithPath: "/provider/holiday-photo.png"))) {
            $0.isImporting = true
        }
        await store.receive(.importOutcomeCompleted(
            generation: 0,
            result: .success(.duplicatePending(request)),
        )) {
            $0.isImporting = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }

        #expect(store.state.assets.isEmpty)
    }

    @Test("Skipping a duplicate clears its pending decision")
    @MainActor
    func skippingDuplicateDecisionClearsPendingRequest() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let snapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let probe = DuplicateDecisionCallProbe()
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = MediaLibraryClient(
                loadAssets: { [] },
                importFile: { _ in throw MediaImportError.persistenceFailed },
                resourceData: { _ in FeatureFixtures.imageData },
                loadLibrarySnapshot: { snapshot },
                resolveDuplicateDecision: { id, choice in
                    await probe.record(id: id, choice: choice)
                    return .skipped
                },
            )
        }

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(snapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }
        await store.send(.duplicateDecisionTapped(id: request.id, generation: 0, choice: .skip)) {
            $0.isImporting = true
            $0.isDuplicatePromptPresented = false
        }
        await store.receive(.duplicateDecisionCompleted(
            id: request.id,
            generation: 0,
            result: .success(.skipped),
        )) {
            $0.isImporting = false
            $0.pendingDuplicateDecisions = []
        }

        #expect(await probe.calls() == [DuplicateDecisionCall(id: request.id, choice: .skip)])
    }

    @Test("Importing a duplicate adds its independent asset and loads its resource")
    @MainActor
    func importingDuplicateAddsAssetAndLoadsResource() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let snapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let probe = DuplicateDecisionCallProbe()
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = MediaLibraryClient(
                loadAssets: { [] },
                importFile: { _ in throw MediaImportError.persistenceFailed },
                resourceData: { _ in FeatureFixtures.imageData },
                loadLibrarySnapshot: { snapshot },
                resolveDuplicateDecision: { id, choice in
                    await probe.record(id: id, choice: choice)
                    return .imported(FeatureFixtures.importedAsset)
                },
            )
        }

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(snapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }
        await store.send(.duplicateDecisionTapped(id: request.id, generation: 0, choice: .importAnyway)) {
            $0.isImporting = true
            $0.isDuplicatePromptPresented = false
        }
        await store.receive(.duplicateDecisionCompleted(
            id: request.id,
            generation: 0,
            result: .success(.imported(FeatureFixtures.importedAsset)),
        )) {
            $0.isImporting = false
            $0.pendingDuplicateDecisions = []
            $0.assets = [FeatureFixtures.importedAsset]
            $0.error = nil
            $0.entitlementStatus = .available
        }
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.importedResourceID,
            generation: 0,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.importedResourceID] = FeatureFixtures.imageData
        }

        #expect(await probe.calls() == [DuplicateDecisionCall(id: request.id, choice: .importAnyway)])
        #expect(store.state.pendingDuplicateDecisions.isEmpty)
    }

    @Test("Unexpected duplicate resolver errors become import failures")
    @MainActor
    func unexpectedDuplicateDecisionErrorIsMappedAndRetained() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let snapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let probe = DuplicateDecisionCallProbe()
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = MediaLibraryClient(
                loadAssets: { [] },
                importFile: { _ in throw MediaImportError.persistenceFailed },
                resourceData: { _ in FeatureFixtures.imageData },
                loadLibrarySnapshot: { snapshot },
                resolveDuplicateDecision: { id, choice in
                    await probe.record(id: id, choice: choice)
                    throw UnexpectedDuplicateDecisionFailure.resolverUnavailable
                },
            )
        }

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(snapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }
        await store.send(.duplicateDecisionTapped(id: request.id, generation: 0, choice: .importAnyway)) {
            $0.isImporting = true
            $0.isDuplicatePromptPresented = false
        }
        await store.receive(.duplicateDecisionCompleted(
            id: request.id,
            generation: 0,
            result: .failure(.persistenceFailed),
        )) {
            $0.isImporting = false
            $0.error = .importFailed
            $0.entitlementStatus = .available
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(snapshot),
        )) {
            $0.error = .importFailed
            $0.isDuplicatePromptPresented = true
        }

        #expect(store.state.pendingDuplicateDecisions == [request])
        #expect(await probe.calls() == [DuplicateDecisionCall(id: request.id, choice: .importAnyway)])
    }

    @Test("A stale duplicate tap cannot resolve another session's request")
    @MainActor
    func staleDuplicateDecisionTapDoesNotResolveRequest() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let snapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let probe = DuplicateDecisionCallProbe()
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
            loadLibrarySnapshot: { snapshot },
            resolveDuplicateDecision: { id, choice in
                await probe.record(id: id, choice: choice)
                return .skipped
            },
        )
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(snapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }
        let staleGeneration = mediaLibrary.currentResourceLoadGeneration
        mediaLibrary.advanceResourceLoadGeneration()

        await store.send(.duplicateDecisionTapped(
            id: request.id,
            generation: staleGeneration,
            choice: .importAnyway,
        ))

        #expect(!store.state.isImporting)
        #expect(store.state.pendingDuplicateDecisions == [request])
        #expect(store.state.isDuplicatePromptPresented)
        #expect(await probe.calls().isEmpty)
    }

    @Test("A duplicate action from an earlier session cannot resolve the rediscovered request")
    @MainActor
    func staleDuplicateActionCannotResolveRediscoveredRequest() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let snapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let resolver = DuplicateDecisionSuspension()
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
            loadLibrarySnapshot: { snapshot },
            resolveDuplicateDecision: { id, choice in
                try await resolver.resolve(id: id, choice: choice)
            },
        )
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }
        store.exhaustivity = .off
        let originalGeneration = mediaLibrary.currentResourceLoadGeneration

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: originalGeneration,
            result: .success(snapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }

        mediaLibrary.advanceResourceLoadGeneration()
        let currentGeneration = mediaLibrary.currentResourceLoadGeneration
        await store.send(.librarySnapshotLoadCompleted(
            generation: currentGeneration,
            result: .success(snapshot),
        )) {
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }

        await store.send(.duplicateDecisionTapped(
            id: request.id,
            generation: originalGeneration,
            choice: .skip,
        ))
        await store.send(.duplicateDecisionTapped(
            id: request.id,
            generation: originalGeneration,
            choice: .importAnyway,
        ))

        #expect(!store.state.isImporting)
        #expect(store.state.isDuplicatePromptPresented)
        #expect(store.state.pendingDuplicateDecisions == [request])
        if store.state.isImporting {
            await resolver.waitUntilCalled()
            await resolver.resume(with: .skipped)
            await store.receive(.duplicateDecisionCompleted(
                id: request.id,
                generation: currentGeneration,
                result: .success(.skipped),
            )) {
                $0.isImporting = false
                $0.pendingDuplicateDecisions = []
                $0.isDuplicatePromptPresented = false
            }
        }
        #expect(await resolver.calls().isEmpty)
    }

    @Test("A dismissal from an earlier session cannot hide a rediscovered prompt")
    @MainActor
    func staleDuplicateDismissalCannotHideRediscoveredPrompt() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let snapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
            loadLibrarySnapshot: { snapshot },
        )
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }
        let originalGeneration = mediaLibrary.currentResourceLoadGeneration

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: originalGeneration,
            result: .success(snapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }

        mediaLibrary.advanceResourceLoadGeneration()
        await store.send(.librarySnapshotLoadCompleted(
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(snapshot),
        ))

        await store.send(.duplicatePromptDismissed(id: request.id, generation: originalGeneration))

        #expect(store.state.pendingDuplicateDecisions == [request])
        #expect(store.state.isDuplicatePromptPresented)
    }

    @Test("Conflicting duplicate choices cannot start a second resolution")
    @MainActor
    func conflictingDuplicateChoicesStartOnlyOneResolution() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let snapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let resolver = DuplicateDecisionSuspension()
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = MediaLibraryClient(
                loadAssets: { [] },
                importFile: { _ in throw MediaImportError.persistenceFailed },
                resourceData: { _ in FeatureFixtures.imageData },
                loadLibrarySnapshot: { snapshot },
                resolveDuplicateDecision: { id, choice in
                    try await resolver.resolve(id: id, choice: choice)
                },
            )
        }

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(snapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }
        await store.send(.duplicateDecisionTapped(id: request.id, generation: 0, choice: .skip)) {
            $0.isImporting = true
            $0.isDuplicatePromptPresented = false
        }
        await resolver.waitUntilCalled()

        await store.send(.duplicateDecisionTapped(id: request.id, generation: 0, choice: .importAnyway))

        #expect(store.state.isImporting)
        #expect(!store.state.isDuplicatePromptPresented)
        #expect(await resolver.calls() == [DuplicateDecisionCall(id: request.id, choice: .skip)])

        await resolver.resume(with: .skipped)
        await store.receive(.duplicateDecisionCompleted(
            id: request.id,
            generation: 0,
            result: .success(.skipped),
        )) {
            $0.isImporting = false
            $0.pendingDuplicateDecisions = []
        }
    }

    @Test("Quota denial removes the duplicate prompt and retains entitlement controls")
    @MainActor
    func quotaDeniedDuplicateDecisionRemovesPromptAndKeepsEntitlementControls() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let pendingSnapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let deniedSnapshot = MediaLibrarySnapshot(assets: [])
        let snapshots = LockIsolated([pendingSnapshot, deniedSnapshot])
        let probe = DuplicateDecisionCallProbe()
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = MediaLibraryClient(
                loadAssets: { [] },
                importFile: { _ in throw MediaImportError.persistenceFailed },
                resourceData: { _ in FeatureFixtures.imageData },
                loadLibrarySnapshot: { snapshots.withValue { $0.removeFirst() } },
                resolveDuplicateDecision: { id, choice in
                    await probe.record(id: id, choice: choice)
                    throw MediaImportError.assetLimitReached
                },
            )
        }

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(pendingSnapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }
        await store.send(.duplicateDecisionTapped(id: request.id, generation: 0, choice: .importAnyway)) {
            $0.isImporting = true
            $0.isDuplicatePromptPresented = false
        }
        await store.receive(.duplicateDecisionCompleted(
            id: request.id,
            generation: 0,
            result: .failure(.assetLimitReached),
        )) {
            $0.isImporting = false
            $0.error = .assetLimitReached
            $0.entitlementStatus = .available
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(deniedSnapshot),
        )) {
            $0.pendingDuplicateDecisions = []
            $0.isDuplicatePromptPresented = false
        }

        #expect(store.state.pendingDuplicateDecisions.isEmpty)
        #expect(!store.state.isDuplicatePromptPresented)
        #expect(store.state.error == .assetLimitReached)
        #expect(store.state.entitlementStatus == .available)
        #expect(await probe.calls() == [DuplicateDecisionCall(id: request.id, choice: .importAnyway)])
    }

    @Test("Dismissing a duplicate prompt leaves it pending and a later task shows it again")
    @MainActor
    func dismissingDuplicatePromptDoesNotResolveIt() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let snapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = MediaLibraryClient(
                loadAssets: { [] },
                importFile: { _ in throw MediaImportError.persistenceFailed },
                resourceData: { _ in FeatureFixtures.imageData },
                loadLibrarySnapshot: { snapshot },
            )
        }

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(snapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }
        await store.send(.duplicatePromptDismissed(id: request.id, generation: 0)) {
            $0.isDuplicatePromptPresented = false
        }

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(snapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }
    }

    @Test("Dismissal without a visible prompt does not hide a pending duplicate")
    @MainActor
    func dismissalWithoutVisiblePromptKeepsFuturePromptAvailable() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let snapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = MediaLibraryClient(
                loadAssets: { [] },
                importFile: { _ in throw MediaImportError.persistenceFailed },
                resourceData: { _ in FeatureFixtures.imageData },
                loadLibrarySnapshot: { snapshot },
            )
        }

        await store.send(.duplicatePromptDismissed(id: request.id, generation: 0))
        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(snapshot),
        )) {
            $0.isLoading = false
            $0.pendingDuplicateDecisions = [request]
            $0.isDuplicatePromptPresented = true
        }
    }

    @Test("Stale duplicate results cannot restore a prompt after lock")
    @MainActor
    func staleDuplicateResultsStayHiddenAfterLock() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "holiday-photo.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let snapshot = MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
        )
        mediaLibrary.advanceResourceLoadGeneration()
        var initialState = MediaLibraryFeature.State()
        initialState.pendingDuplicateDecisions = [request]
        initialState.isDuplicatePromptPresented = true
        _ = initialState.commitSessionLock()
        let store = TestStore(initialState: initialState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }
        store.exhaustivity = .off

        await store.send(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(snapshot),
        ))
        await store.send(.importOutcomeCompleted(
            generation: 0,
            result: .success(.duplicatePending(request)),
        ))
        await store.send(.duplicateDecisionCompleted(
            id: request.id,
            generation: 0,
            result: .success(.skipped),
        ))

        #expect(store.state.isSessionLocked)
        #expect(store.state.pendingDuplicateDecisions.isEmpty)
        #expect(!store.state.isDuplicatePromptPresented)
    }

    @Test("Results from another authenticated session reload its duplicate snapshot")
    @MainActor
    func staleDuplicateResultsReloadCurrentSession() async {
        let request = MediaDuplicateDecisionRequest(
            id: UUID(),
            sourceFilename: "old-session.png",
            importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        )
        let currentSnapshot = MediaLibrarySnapshot(assets: [])
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
            loadLibrarySnapshot: { currentSnapshot },
        )
        mediaLibrary.advanceResourceLoadGeneration()
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(MediaLibrarySnapshot(assets: [], pendingDuplicateDecisions: [request])),
        ))
        await store.receive(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 1,
            result: .success(currentSnapshot),
        )) {
            $0.isLoading = false
        }

        await store.send(.importOutcomeCompleted(
            generation: 0,
            result: .success(.duplicatePending(request)),
        ))
        await store.receive(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 1,
            result: .success(currentSnapshot),
        )) {
            $0.isLoading = false
        }

        await store.send(.duplicateDecisionCompleted(
            id: request.id,
            generation: 0,
            result: .success(.skipped),
        ))
        await store.receive(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 1,
            result: .success(currentSnapshot),
        )) {
            $0.isLoading = false
        }

        #expect(store.state.pendingDuplicateDecisions.isEmpty)
        #expect(!store.state.isDuplicatePromptPresented)
    }

    @Test("Assets loaded while locked reload their resources after unlock")
    @MainActor
    func lockedAssetCompletionReloadsResourcesAfterUnlock() async throws {
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
        )
        let staleGeneration = mediaLibrary.currentResourceLoadGeneration
        mediaLibrary.advanceResourceLoadGeneration()
        var lockedState = MediaLibraryFeature.State()
        lockedState.isSessionLocked = true
        let lockedStore = TestStore(initialState: lockedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }
        lockedStore.exhaustivity = .off

        await lockedStore.send(.assetsLoadCompleted(
            generation: staleGeneration,
            result: .success([FeatureFixtures.asset]),
        ))
        await lockedStore.send(.resourceLoadCompleted(
            resourceID: FeatureFixtures.resourceID,
            generation: staleGeneration,
            result: .success(FeatureFixtures.imageData),
        ))
        #expect(lockedStore.state.assets == [FeatureFixtures.asset])
        #expect(lockedStore.state.resourceData.isEmpty)

        var unlockedState = lockedStore.state
        unlockedState.isSessionLocked = false
        let loadCalls = CallCounter()
        let resourceCalls = CallCounter()
        var resumedMediaLibrary = mediaLibrary
        resumedMediaLibrary.loadAssets = {
            await loadCalls.increment()
            return [FeatureFixtures.asset]
        }
        resumedMediaLibrary.resourceData = { _ in
            await resourceCalls.increment()
            return FeatureFixtures.imageData
        }
        let resumedStore = TestStore(initialState: unlockedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = resumedMediaLibrary
        }
        resumedStore.exhaustivity = .off

        await resumedStore.send(.resourceLoadCompleted(
            resourceID: FeatureFixtures.resourceID,
            generation: staleGeneration,
            result: .success(FeatureFixtures.imageData),
        ))
        await resumedStore.send(.resourceLoadCompleted(
            resourceID: FeatureFixtures.resourceID,
            generation: staleGeneration,
            result: .failure(.unavailable),
        ))
        #expect(resumedStore.state.resourceData.isEmpty)
        #expect(resumedStore.state.error == nil)

        await resumedStore.send(.task)
        #expect(resumedStore.state.isLoading)
        try #require(resumedStore.state.isLoading)

        await resumedStore.receive(.librarySnapshotLoadCompleted(
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(MediaLibrarySnapshot(assets: [FeatureFixtures.asset])),
        )) {
            $0.isLoading = false
            $0.assets = [FeatureFixtures.asset]
        }
        await resumedStore.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.resourceID,
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.resourceID] = FeatureFixtures.imageData
        }
        await resumedStore.finish()

        #expect(await loadCalls.value == 1)
        #expect(await resourceCalls.value == 1)
        #expect(resumedStore.state.resourceData[FeatureFixtures.resourceID] == FeatureFixtures.imageData)
    }

    @Test("A resource read that completes after a session-generation change returns no bytes")
    @MainActor
    func resourceReadCompletingAfterLockIsDiscarded() async throws {
        let (readStarted, readStartedContinuation) = AsyncStream.makeStream(of: Void.self)
        let (readRelease, readReleaseContinuation) = AsyncStream.makeStream(of: Data.self)
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in
                readStartedContinuation.yield(())
                for await data in readRelease {
                    return data
                }
                throw MediaLibraryStoreError.unavailable
            },
        )
        let generation = mediaLibrary.currentResourceLoadGeneration
        let read = Task {
            try await mediaLibrary.resourceDataIfCurrent(
                FeatureFixtures.resource,
                generation: generation,
            )
        }

        for await _ in readStarted {
            break
        }
        mediaLibrary.advanceResourceLoadGeneration()
        readReleaseContinuation.yield(FeatureFixtures.imageData)
        readReleaseContinuation.finish()

        #expect(try await read.value == nil)
    }

    @Test("An import completed while locked remains committed and reloads its resource after unlock")
    @MainActor
    func lockedImportCompletionPreservesAssetAndReloadsResourceAfterUnlock() async throws {
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
        )
        let staleGeneration = mediaLibrary.currentResourceLoadGeneration
        mediaLibrary.advanceResourceLoadGeneration()
        var lockedState = MediaLibraryFeature.State()
        lockedState.isSessionLocked = true
        lockedState.isImporting = true
        let lockedStore = TestStore(initialState: lockedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }
        lockedStore.exhaustivity = .off

        await lockedStore.send(.importCompleted(
            generation: staleGeneration,
            result: .success(FeatureFixtures.importedAsset),
        ))
        await lockedStore.send(.resourceLoadCompleted(
            resourceID: FeatureFixtures.importedResourceID,
            generation: staleGeneration,
            result: .success(FeatureFixtures.imageData),
        ))
        #expect(!lockedStore.state.isImporting)
        #expect(lockedStore.state.assets == [FeatureFixtures.importedAsset])
        #expect(lockedStore.state.resourceData.isEmpty)

        var unlockedState = lockedStore.state
        unlockedState.isSessionLocked = false
        let loadCalls = CallCounter()
        let resourceCalls = CallCounter()
        var resumedMediaLibrary = mediaLibrary
        resumedMediaLibrary.loadAssets = {
            await loadCalls.increment()
            return [FeatureFixtures.importedAsset]
        }
        resumedMediaLibrary.resourceData = { _ in
            await resourceCalls.increment()
            return FeatureFixtures.imageData
        }
        let resumedStore = TestStore(initialState: unlockedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = resumedMediaLibrary
        }
        resumedStore.exhaustivity = .off

        await resumedStore.send(.task)
        #expect(resumedStore.state.isLoading)
        try #require(resumedStore.state.isLoading)

        await resumedStore.receive(.librarySnapshotLoadCompleted(
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(MediaLibrarySnapshot(assets: [FeatureFixtures.importedAsset])),
        )) {
            $0.isLoading = false
            $0.assets = [FeatureFixtures.importedAsset]
        }
        await resumedStore.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.importedResourceID,
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.importedResourceID] = FeatureFixtures.imageData
        }
        await resumedStore.finish()

        #expect(await loadCalls.value == 1)
        #expect(await resourceCalls.value == 1)
        #expect(resumedStore.state.assets == [FeatureFixtures.importedAsset])
        #expect(resumedStore.state.resourceData[FeatureFixtures.importedResourceID] == FeatureFixtures.imageData)
    }

    @Test("Import completion before the resumed task preserves the full Library reload")
    @MainActor
    func importCompletionBeforeResumedTaskPreservesFullReload() async {
        let existingAsset = FeatureFixtures.asset
        let importedAsset = FeatureFixtures.importedAsset
        let loadCalls = CallCounter()
        let (existingResourceRelease, existingResourceReleaseContinuation) =
            AsyncStream.makeStream(of: Void.self)
        let mediaLibrary = MediaLibraryClient(
            loadAssets: {
                await loadCalls.increment()
                return [existingAsset, importedAsset]
            },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { resource in
                if resource.id == FeatureFixtures.resourceID {
                    for await _ in existingResourceRelease {
                        break
                    }
                }
                return FeatureFixtures.imageData
            },
        )
        mediaLibrary.advanceResourceLoadGeneration()

        var lockedState = MediaLibraryFeature.State(assets: [existingAsset])
        lockedState.resourceData[FeatureFixtures.resourceID] = FeatureFixtures.imageData
        lockedState.isImporting = true
        _ = lockedState.commitSessionLock()
        #expect(lockedState.isSessionLocked)
        #expect(lockedState.resourceData.isEmpty)

        var unlockedState = lockedState
        unlockedState.isSessionLocked = false
        let store = TestStore(initialState: unlockedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }

        await store.send(.importCompleted(generation: 0, result: .success(importedAsset)))
        await store.receive(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(MediaLibrarySnapshot(assets: [existingAsset, importedAsset])),
        )) {
            $0.isLoading = false
            $0.assets = [existingAsset, importedAsset]
        }
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.importedResourceID,
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.importedResourceID] = FeatureFixtures.imageData
        }
        existingResourceReleaseContinuation.yield(())
        existingResourceReleaseContinuation.finish()
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.resourceID,
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.resourceID] = FeatureFixtures.imageData
        }
        await store.finish()

        #expect(await loadCalls.value == 1)
        #expect(store.state.assets == [existingAsset, importedAsset])
        #expect(store.state.resourceData[FeatureFixtures.resourceID] == FeatureFixtures.imageData)
        #expect(store.state.resourceData[FeatureFixtures.importedResourceID] == FeatureFixtures.imageData)
    }

    @Test("Picker cancellation leaves the Library unchanged")
    @MainActor
    func pickerCancellationDoesNotChangeAssets() async {
        let store = TestStore(
            initialState: MediaLibraryFeature.State(assets: [FeatureFixtures.asset]),
        ) {
            MediaLibraryFeature()
        }

        await store.send(.importTapped) {
            $0.isPickerPresented = true
        }
        await store.send(.pickerCancelled) {
            $0.isPickerPresented = false
        }
        #expect(store.state.assets == [FeatureFixtures.asset])
    }

    @Test("Launch does not read or change entitlement")
    @MainActor
    func launchHasNoPaywallBehavior() async {
        let probe = EntitlementCallProbe()
        let store = TestStore(initialState: MediaLibraryFeature.State()) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.currentState = {
                await probe.recordStateRead()
                return .notEntitled
            }
            $0.entitlement.purchase = {
                await probe.recordPurchase()
                return .cancelled
            }
            $0.entitlement.restore = {
                await probe.recordRestore()
                return .cancelled
            }
        }

        await store.send(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(MediaLibrarySnapshot(assets: [])),
        )) {
            $0.isLoading = false
        }

        #expect(await probe.totalOperationCount() == 0)
    }

    @Test("Quota denial refreshes recovered commits and keeps the quota notice")
    @MainActor
    func quotaDenialRefreshesRecoveredCommittedAssets() async {
        let existingAsset = FeatureFixtures.asset
        let recoveredAsset = FeatureFixtures.recoveredAsset
        let store = TestStore(
            initialState: MediaLibraryFeature.State(assets: [existingAsset]),
        ) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary.loadAssets = { [existingAsset, recoveredAsset] }
            $0.mediaLibrary.importFile = { _ in throw MediaImportError.assetLimitReached }
            $0.mediaLibrary.resourceData = { _ in FeatureFixtures.imageData }
        }

        await store.send(.fileSelected(URL(fileURLWithPath: "/provider/new-photo.png"))) {
            $0.isImporting = true
        }
        await store.receive(.importOutcomeCompleted(generation: 0, result: .failure(.assetLimitReached))) {
            $0.isImporting = false
            $0.error = .assetLimitReached
            $0.entitlementStatus = .available
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(MediaLibrarySnapshot(assets: [existingAsset, recoveredAsset])),
        )) {
            $0.assets.append(recoveredAsset)
        }
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.resourceID,
            generation: 0,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.resourceID] = FeatureFixtures.imageData
        }
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.recoveredResourceID,
            generation: 0,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.recoveredResourceID] = FeatureFixtures.imageData
        }

        #expect(store.state.assets == [existingAsset, recoveredAsset])
        #expect(store.state.error == .assetLimitReached)
    }

    @Test("A quota refresh from a prior lock generation cannot update the resumed Library")
    @MainActor
    func staleQuotaRefreshDoesNotUpdateResumedLibrary() async {
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [FeatureFixtures.asset] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
        )
        let staleGeneration = mediaLibrary.currentResourceLoadGeneration
        mediaLibrary.advanceResourceLoadGeneration()
        var state = FeatureFixtures.quotaLimitedState
        _ = state.commitSessionLock()
        state.isSessionLocked = false
        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }
        store.exhaustivity = .off

        let staleAsset = MediaAsset(
            id: FeatureFixtures.recoveredAssetID,
            kind: .stillImage,
            importedAt: Date(timeIntervalSince1970: 1_725_000_002),
            resources: [],
        )
        await store.send(.assetsRefreshedAfterQuotaDenial(
            generation: staleGeneration,
            result: .success([FeatureFixtures.asset, staleAsset]),
        ))
        await store.receive(.task) {
            $0.isLoading = true
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(MediaLibrarySnapshot(assets: [FeatureFixtures.asset])),
        )) {
            $0.isLoading = false
            $0.assets = [FeatureFixtures.asset]
        }
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.resourceID,
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.resourceID] = FeatureFixtures.imageData
        }
        await store.finish()

        #expect(mediaLibrary.currentResourceLoadGeneration != staleGeneration)
        #expect(store.state.assets == [FeatureFixtures.asset])
        #expect(store.state.error == .assetLimitReached)
    }

    @Test("A late quota denial from a prior session cannot clear a newer import")
    @MainActor
    func staleImportCompletionPreservesNewSessionImportState() async {
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [FeatureFixtures.asset] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
        )
        let staleGeneration = mediaLibrary.currentResourceLoadGeneration
        mediaLibrary.advanceResourceLoadGeneration()
        var state = FeatureFixtures.quotaLimitedState
        _ = state.commitSessionLock()
        state.isSessionLocked = false
        state.isLoading = true
        state.isImporting = true
        state.error = nil

        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }

        await store.send(.importCompleted(
            generation: staleGeneration,
            result: .failure(.assetLimitReached),
        ))
        await store.receive(.task)

        #expect(store.state.isImporting)
        #expect(store.state.error == nil)
        #expect(store.state.entitlementStatus == .available)
        #expect(mediaLibrary.currentResourceLoadGeneration != staleGeneration)
    }

    @Test("A late import failure cannot reset new session entitlement progress")
    @MainActor
    func staleImportFailurePreservesEntitlementProgress() async {
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [FeatureFixtures.asset] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
        )
        let staleGeneration = mediaLibrary.currentResourceLoadGeneration
        mediaLibrary.advanceResourceLoadGeneration()
        var state = FeatureFixtures.quotaLimitedState
        _ = state.commitSessionLock()
        state.isSessionLocked = false
        state.isLoading = true
        state.entitlementStatus = .restoring

        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }

        await store.send(.importCompleted(
            generation: staleGeneration,
            result: .failure(.persistenceFailed),
        ))

        #expect(store.state.entitlementStatus == .restoring)
        #expect(mediaLibrary.currentResourceLoadGeneration != staleGeneration)
    }

    @Test("Purchase and restore results from a prior lock generation cannot activate Pro")
    @MainActor
    func stalePurchaseAndRestoreResultsAreIgnored() async {
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
        )
        let staleGeneration = mediaLibrary.currentResourceLoadGeneration
        mediaLibrary.advanceResourceLoadGeneration()
        let entitlementReads = CallCounter()

        for result in [
            MediaLibraryFeature.Action.purchaseResult(generation: staleGeneration, result: .purchased),
            .restoreResult(generation: staleGeneration, result: .restored),
        ] {
            var state = FeatureFixtures.quotaLimitedState
            _ = state.commitSessionLock()
            state.isSessionLocked = false
            let store = TestStore(initialState: state) {
                MediaLibraryFeature()
            } withDependencies: {
                $0.mediaLibrary = mediaLibrary
                $0.entitlement.currentState = {
                    await entitlementReads.increment()
                    return .entitled
                }
            }
            store.exhaustivity = .off

            await store.send(result)
            await store.finish()

            #expect(store.state.entitlementStatus == .available)
        }

        #expect(mediaLibrary.currentResourceLoadGeneration != staleGeneration)
        #expect(await entitlementReads.value == 0)
    }

    @Test("An entitlement state from a prior lock generation cannot activate Pro")
    @MainActor
    func staleEntitlementStateCannotActivatePro() async {
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { [] },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in FeatureFixtures.imageData },
        )
        let staleGeneration = mediaLibrary.currentResourceLoadGeneration
        mediaLibrary.advanceResourceLoadGeneration()
        var state = FeatureFixtures.quotaLimitedState
        _ = state.commitSessionLock()
        state.isSessionLocked = false
        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary = mediaLibrary
        }
        store.exhaustivity = .off

        await store.send(.entitlementStateLoaded(
            generation: staleGeneration,
            result: .success(.entitled),
        ))

        #expect(mediaLibrary.currentResourceLoadGeneration != staleGeneration)
        #expect(store.state.entitlementStatus == .available)
    }

    @Test("Import taps preserve pending entitlement flow state", arguments: [
        MediaLibraryEntitlementStatus.purchasing,
        MediaLibraryEntitlementStatus.restoring,
        MediaLibraryEntitlementStatus.refreshing,
        MediaLibraryEntitlementStatus.pending,
    ])
    @MainActor
    func importTapDuringEntitlementOperationIsIgnored(_ status: MediaLibraryEntitlementStatus) async {
        var state = FeatureFixtures.quotaLimitedState
        state.entitlementStatus = status
        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        }

        await store.send(.importTapped)

        #expect(store.state.error == .assetLimitReached)
        #expect(store.state.entitlementStatus == status)
        #expect(!store.state.isPickerPresented)
    }

    @Test("Purchase action calls only the purchase entitlement operation")
    @MainActor
    func purchaseUsesPurchaseOperation() async {
        let probe = EntitlementCallProbe()
        let store = TestStore(initialState: FeatureFixtures.quotaLimitedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.purchase = {
                await probe.recordPurchase()
                return .cancelled
            }
        }

        await store.send(.purchaseTapped) {
            $0.entitlementStatus = .purchasing
        }
        await store.receive(.purchaseResult(generation: 0, result: .cancelled)) {
            $0.entitlementStatus = .cancelled
        }

        #expect(await probe.purchaseCount() == 1)
        #expect(await probe.restoreCount() == 0)
    }

    @Test("Restore action calls only the restore entitlement operation")
    @MainActor
    func restoreUsesRestoreOperation() async {
        let probe = EntitlementCallProbe()
        let store = TestStore(initialState: FeatureFixtures.quotaLimitedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.restore = {
                await probe.recordRestore()
                return .cancelled
            }
        }

        await store.send(.restoreTapped) {
            $0.entitlementStatus = .restoring
        }
        await store.receive(.restoreResult(generation: 0, result: .cancelled)) {
            $0.entitlementStatus = .cancelled
        }

        #expect(await probe.restoreCount() == 1)
        #expect(await probe.purchaseCount() == 0)
    }

    @Test("A purchase tap is ignored while purchase is already running")
    @MainActor
    func purchaseWhilePurchasingDoesNothing() async {
        let probe = EntitlementCallProbe()
        var state = FeatureFixtures.quotaLimitedState
        state.entitlementStatus = .purchasing
        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.purchase = {
                await probe.recordPurchase()
                return .cancelled
            }
        }

        await store.send(.purchaseTapped)

        #expect(store.state.entitlementStatus == .purchasing)
        #expect(await probe.totalOperationCount() == 0)
    }

    @Test("A restore tap is ignored while restore is already running")
    @MainActor
    func restoreWhileRestoringDoesNothing() async {
        let probe = EntitlementCallProbe()
        var state = FeatureFixtures.quotaLimitedState
        state.entitlementStatus = .restoring
        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.restore = {
                await probe.recordRestore()
                return .cancelled
            }
        }

        await store.send(.restoreTapped)

        #expect(store.state.entitlementStatus == .restoring)
        #expect(await probe.totalOperationCount() == 0)
    }

    @Test("A failed or unverified entitlement operation can be retried", arguments: [
        MediaLibraryEntitlementStatus.cancelled,
        MediaLibraryEntitlementStatus.failed(.storeFailure),
        MediaLibraryEntitlementStatus.notVerified,
    ])
    @MainActor
    func retriesEntitlementOperation(_ status: MediaLibraryEntitlementStatus) async {
        var state = FeatureFixtures.quotaLimitedState
        state.entitlementStatus = status
        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.purchase = { .cancelled }
        }

        await store.send(.purchaseTapped) {
            $0.entitlementStatus = .purchasing
        }
        await store.receive(.purchaseResult(generation: 0, result: .cancelled)) {
            $0.entitlementStatus = .cancelled
        }
    }

    @Test("A pending purchase offers an explicit restore and verification path")
    @MainActor
    func pendingPurchaseCanRestore() async {
        var state = FeatureFixtures.quotaLimitedState
        state.entitlementStatus = .pending
        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.restore = { .restored }
            $0.entitlement.currentState = { .entitled }
        }

        await store.send(.restoreTapped) {
            $0.entitlementStatus = .restoring
        }
        await store.receive(.restoreResult(generation: 0, result: .restored)) {
            $0.entitlementStatus = .refreshing
        }
        await store.receive(.entitlementStateLoaded(generation: 0, result: .success(.entitled))) {
            $0.entitlementStatus = .activated
        }
    }

    @Test("A pending purchase can verify current Pro status")
    @MainActor
    func pendingPurchaseCanVerifyCurrentStatus() async {
        var state = FeatureFixtures.quotaLimitedState
        state.entitlementStatus = .pending
        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.currentState = { .entitled }
        }

        await store.send(.purchaseStatusCheckTapped) {
            $0.entitlementStatus = .refreshing
        }
        await store.receive(.entitlementStateLoaded(generation: 0, result: .success(.entitled))) {
            $0.entitlementStatus = .activated
        }
    }

    @Test("Purchase status checks are ignored outside pending state", arguments: nonPendingEntitlementStatuses)
    @MainActor
    func purchaseStatusCheckOutsidePendingDoesNothing(_ status: MediaLibraryEntitlementStatus) async {
        let probe = EntitlementCallProbe()
        var state = FeatureFixtures.quotaLimitedState
        state.entitlementStatus = status
        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.currentState = {
                await probe.recordStateRead()
                return .entitled
            }
        }

        await store.send(.purchaseStatusCheckTapped)

        #expect(store.state.entitlementStatus == status)
        #expect(await probe.totalOperationCount() == 0)
    }

    @Test("Every purchase result maps to an explicit state", arguments: purchaseResultCases)
    @MainActor
    func handlesEveryPurchaseResult(_ testCase: PurchaseResultCase) async {
        let stateReads = CallCounter()
        let store = TestStore(initialState: FeatureFixtures.quotaLimitedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.currentState = {
                await stateReads.increment()
                return .entitled
            }
        }

        if testCase.intermediateStatus == .available {
            await store.send(.purchaseResult(generation: 0, result: testCase.result))
        } else {
            await store.send(.purchaseResult(generation: 0, result: testCase.result)) {
                $0.entitlementStatus = testCase.intermediateStatus
            }
        }
        if testCase.refreshesState {
            await store.receive(.entitlementStateLoaded(generation: 0, result: .success(.entitled))) {
                $0.entitlementStatus = .activated
            }
        }

        #expect(await stateReads.value == (testCase.refreshesState ? 1 : 0))
    }

    @Test("A successful result activates only after authoritative Pro state")
    @MainActor
    func activationRequiresAuthoritativeState() async {
        let store = TestStore(initialState: FeatureFixtures.quotaLimitedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.currentState = { .notEntitled }
        }

        await store.send(.restoreResult(generation: 0, result: .restored)) {
            $0.entitlementStatus = .refreshing
        }
        await store.receive(.entitlementStateLoaded(generation: 0, result: .success(.notEntitled))) {
            $0.entitlementStatus = .notVerified
        }
    }

    @Test("Every entitlement failure maps to user-facing copy", arguments: entitlementErrorCopyCases)
    @MainActor
    func entitlementFailureUsesSpecificCopy(_ testCase: EntitlementErrorCopyCase) {
        #expect(MediaLibraryView.entitlementFailureMessage(for: testCase.error) == testCase.message)
    }

    @Test("Free limit copy uses the configured Library quota")
    @MainActor
    func freeLimitCopyUsesConfiguredQuota() {
        let copy = MediaLibraryView.message(for: .assetLimitReached)

        #expect(copy.contains("\(MediaLibraryQuota.freeLogicalAssetLimit)"))
        #expect(copy.contains("Library items"))
    }

    @Test("An entitlement refresh failure remains retryable")
    @MainActor
    func entitlementRefreshFailureRemainsRetryable() async {
        let store = TestStore(initialState: FeatureFixtures.quotaLimitedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.entitlement.currentState = { throw EntitlementError.verificationFailed }
        }

        await store.send(.purchaseResult(generation: 0, result: .purchased)) {
            $0.entitlementStatus = .refreshing
        }
        await store.receive(.entitlementStateLoaded(
            generation: 0,
            result: .failure(.verificationFailed),
        )) {
            $0.entitlementStatus = .failed(.verificationFailed)
        }
        await store.send(.retryTapped) {
            $0.error = nil
            $0.isPickerPresented = true
        }
    }

    @Test("Retry after a temporary check failure opens a fresh picker", arguments: [
        MediaLibraryFeatureError.entitlementUnavailable,
        MediaLibraryFeatureError.libraryUnavailable,
    ])
    @MainActor
    func retryAfterTemporaryFailureOpensPicker(_ error: MediaLibraryFeatureError) async {
        let urls = ImportURLRecorder()
        var state = MediaLibraryFeature.State(assets: [FeatureFixtures.asset])
        state.error = error
        let store = TestStore(initialState: state) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary.loadAssets = { [] }
            $0.mediaLibrary.importFile = { url in
                await urls.append(url)
                throw MediaImportError.sourceAccessFailed
            }
        }

        await store.send(.retryTapped) {
            $0.error = nil
            $0.isPickerPresented = true
        }

        #expect(await urls.value.isEmpty)
        #expect(store.state.assets == [FeatureFixtures.asset])

        let freshURL = URL(fileURLWithPath: "/provider/fresh-selection.png")
        await store.send(.fileSelected(freshURL)) {
            $0.isPickerPresented = false
            $0.isImporting = true
        }
        await store.receive(.importOutcomeCompleted(generation: 0, result: .failure(.sourceAccessFailed))) {
            $0.isImporting = false
            $0.error = .importFailed
        }
        #expect(await urls.value == [freshURL])
    }

    @Test("Retry after confirmed activation imports the newly selected URL")
    @MainActor
    func activatedRetryUsesFreshSelection() async {
        let urls = ImportURLRecorder()
        let originalURL = URL(fileURLWithPath: "/provider/original-selection.png")
        let store = TestStore(initialState: FeatureFixtures.quotaLimitedState) {
            MediaLibraryFeature()
        } withDependencies: {
            $0.mediaLibrary.loadAssets = { [] }
            $0.mediaLibrary.importFile = { url in
                await urls.append(url)
                if url == originalURL {
                    throw MediaImportError.assetLimitReached
                }
                return FeatureFixtures.asset
            }
            $0.mediaLibrary.resourceData = { _ in FeatureFixtures.imageData }
            $0.entitlement.currentState = { .entitled }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.fileSelected(originalURL)) {
            $0.isPickerPresented = false
            $0.isImporting = true
            $0.error = nil
        }
        await store.receive(.importOutcomeCompleted(generation: 0, result: .failure(.assetLimitReached))) {
            $0.isImporting = false
            $0.error = .assetLimitReached
        }
        await store.receive(.librarySnapshotLoadCompleted(
            generation: 0,
            result: .success(MediaLibrarySnapshot(assets: [])),
        ))
        #expect(store.state.assets.isEmpty)
        #expect(store.state.error == .assetLimitReached)
        await store.send(.purchaseResult(generation: 0, result: .alreadyEntitled)) {
            $0.entitlementStatus = .refreshing
        }
        await store.receive(.entitlementStateLoaded(generation: 0, result: .success(.entitled))) {
            $0.entitlementStatus = .activated
        }
        await store.send(.retryTapped) {
            $0.error = nil
            $0.isPickerPresented = true
        }
        #expect(await urls.value == [originalURL])

        let freshURL = URL(fileURLWithPath: "/provider/fresh-selection.png")
        await store.send(.fileSelected(freshURL)) {
            $0.isPickerPresented = false
            $0.isImporting = true
            $0.entitlementStatus = .available
        }
        await store.receive(.importOutcomeCompleted(
            generation: 0,
            result: .success(.imported(FeatureFixtures.asset)),
        )) {
            $0.assets = [FeatureFixtures.asset]
            $0.isImporting = false
            $0.error = nil
            $0.entitlementStatus = .available
        }
        await store.receive(.resourceLoadCompleted(
            resourceID: FeatureFixtures.resourceID,
            generation: 0,
            result: .success(FeatureFixtures.imageData),
        )) {
            $0.resourceData[FeatureFixtures.resourceID] = FeatureFixtures.imageData
        }

        #expect(await urls.value == [originalURL, freshURL])
    }
}

private enum FeatureFixtures {
    static let assetID = requiredUUID("00000000-0000-0000-0000-000000000020")
    static let resourceID = requiredUUID("00000000-0000-0000-0000-000000000021")
    static let recoveredAssetID = requiredUUID("00000000-0000-0000-0000-000000000022")
    static let recoveredResourceID = requiredUUID("00000000-0000-0000-0000-000000000023")
    static let imageData = requiredData(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
    )
    static let resource = MediaResource(
        id: resourceID,
        role: .original,
        relativePath: resourceID.uuidString.lowercased(),
        sourceFilename: "holiday-photo.png",
        sourceUTI: "public.png",
        byteCount: Int64(imageData.count),
        sha256: "0000000000000000000000000000000000000000000000000000000000000000",
    )
    static let importedAssetID = requiredUUID("00000000-0000-0000-0000-000000000022")
    static let importedResourceID = requiredUUID("00000000-0000-0000-0000-000000000023")
    static let importedResource = MediaResource(
        id: importedResourceID,
        role: .original,
        relativePath: importedResourceID.uuidString.lowercased(),
        sourceFilename: "imported-photo.png",
        sourceUTI: "public.png",
        byteCount: Int64(imageData.count),
        sha256: "0000000000000000000000000000000000000000000000000000000000000000",
    )
    static let importedAsset = MediaAsset(
        id: importedAssetID,
        kind: .stillImage,
        importedAt: Date(timeIntervalSince1970: 1_725_000_001),
        resources: [importedResource],
    )
    static let asset = MediaAsset(
        id: assetID,
        kind: .stillImage,
        importedAt: Date(timeIntervalSince1970: 1_725_000_000),
        resources: [resource],
    )
    static let recoveredAsset = MediaAsset(
        id: recoveredAssetID,
        kind: .stillImage,
        importedAt: Date(timeIntervalSince1970: 1_725_000_001),
        resources: [
            MediaResource(
                id: recoveredResourceID,
                role: .original,
                relativePath: recoveredResourceID.uuidString.lowercased(),
                sourceFilename: "recovered-photo.png",
                sourceUTI: "public.png",
                byteCount: Int64(imageData.count),
                sha256: "0000000000000000000000000000000000000000000000000000000000000000",
            ),
        ],
    )

    static var quotaLimitedState: MediaLibraryFeature.State {
        var state = MediaLibraryFeature.State(assets: [asset])
        state.error = .assetLimitReached
        state.entitlementStatus = .available
        return state
    }
}

struct PurchaseResultCase: Sendable {
    let result: EntitlementOperationResult
    let intermediateStatus: MediaLibraryEntitlementStatus
    let refreshesState: Bool
}

private let purchaseResultCases = [
    PurchaseResultCase(
        result: .purchased,
        intermediateStatus: .refreshing,
        refreshesState: true,
    ),
    PurchaseResultCase(
        result: .restored,
        intermediateStatus: .refreshing,
        refreshesState: true,
    ),
    PurchaseResultCase(
        result: .alreadyEntitled,
        intermediateStatus: .refreshing,
        refreshesState: true,
    ),
    PurchaseResultCase(
        result: .pending,
        intermediateStatus: .pending,
        refreshesState: false,
    ),
    PurchaseResultCase(
        result: .cancelled,
        intermediateStatus: .cancelled,
        refreshesState: false,
    ),
    PurchaseResultCase(
        result: .failed(.storeFailure),
        intermediateStatus: .failed(.storeFailure),
        refreshesState: false,
    ),
]

private let nonPendingEntitlementStatuses: [MediaLibraryEntitlementStatus] = [
    .available,
    .purchasing,
    .restoring,
    .refreshing,
    .cancelled,
    .activated,
    .notVerified,
    .failed(.storeFailure),
]

struct EntitlementErrorCopyCase: Sendable {
    let error: EntitlementError
    let message: String
}

private let entitlementErrorCopyCases = [
    EntitlementErrorCopyCase(
        error: .productUnavailable,
        message: "The Pro purchase is not available right now. Restore purchases or try again later.",
    ),
    EntitlementErrorCopyCase(
        error: .incompatibleProduct,
        message: "The Pro purchase is not available right now. Restore purchases or try again later.",
    ),
    EntitlementErrorCopyCase(
        error: .noEntitlementFound,
        message: "No active Pro purchase was found for this Apple Account.",
    ),
    EntitlementErrorCopyCase(
        error: .verificationFailed,
        message: "StoreKit could not verify the purchase, so Pro was not granted.",
    ),
    EntitlementErrorCopyCase(
        error: .storeFailure,
        message: "The App Store could not complete the request. Try again.",
    ),
]

private enum UnexpectedDuplicateDecisionFailure: Error, Sendable {
    case resolverUnavailable
}

private struct DuplicateDecisionCall: Equatable {
    let id: UUID
    let choice: MediaDuplicateDecisionChoice
}

private actor DuplicateDecisionSuspension {
    private var recordedCalls: [DuplicateDecisionCall] = []
    private var callWaiters: [CheckedContinuation<Void, Never>] = []
    private var resultContinuation: CheckedContinuation<MediaDuplicateResolutionResult, Error>?

    func resolve(id: UUID, choice: MediaDuplicateDecisionChoice) async throws -> MediaDuplicateResolutionResult {
        try await withCheckedThrowingContinuation { continuation in
            recordedCalls.append(DuplicateDecisionCall(id: id, choice: choice))
            resultContinuation = continuation
            let waiters = callWaiters
            callWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
    }

    func waitUntilCalled() async {
        guard recordedCalls.isEmpty else {
            return
        }

        await withCheckedContinuation { continuation in
            callWaiters.append(continuation)
        }
    }

    func resume(with result: MediaDuplicateResolutionResult) {
        let continuation = resultContinuation
        resultContinuation = nil
        continuation?.resume(returning: result)
    }

    func calls() -> [DuplicateDecisionCall] {
        recordedCalls
    }
}

private actor DuplicateDecisionCallProbe {
    private var recordedCalls: [DuplicateDecisionCall] = []

    func record(id: UUID, choice: MediaDuplicateDecisionChoice) {
        recordedCalls.append(DuplicateDecisionCall(id: id, choice: choice))
    }

    func calls() -> [DuplicateDecisionCall] {
        recordedCalls
    }
}

private actor EntitlementCallProbe {
    private var purchases = 0
    private var restores = 0
    private var stateReads = 0

    func recordPurchase() {
        purchases += 1
    }

    func recordRestore() {
        restores += 1
    }

    func recordStateRead() {
        stateReads += 1
    }

    func purchaseCount() -> Int {
        purchases
    }

    func restoreCount() -> Int {
        restores
    }

    func totalOperationCount() -> Int {
        purchases + restores + stateReads
    }
}

private actor ImportURLRecorder {
    private(set) var value: [URL] = []

    func append(_ url: URL) {
        value.append(url)
    }
}

private actor CallCounter {
    private(set) var value = 0

    func increment() {
        value += 1
    }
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
