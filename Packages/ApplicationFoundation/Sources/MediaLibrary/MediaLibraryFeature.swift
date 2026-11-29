//
//  MediaLibraryFeature.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import Dependencies
import Entitlement
import Foundation

/// The user-visible import and loading errors for the minimal Library surface.
public enum MediaLibraryFeatureError: Equatable, Sendable {
    /// A new import requires Pro and StoreKit verified that Pro is absent.
    case assetLimitReached

    /// Pro status could not be verified, so import admission failed closed.
    case entitlementUnavailable

    /// Saved Library state could not be read, so import admission failed closed.
    case libraryUnavailable

    /// The selected source is not a supported ordinary still image.
    case unsupportedMedia

    /// The new or recovered import could not be durably completed.
    case importFailed

    /// The canonical resource could not be read for presentation.
    case resourceUnavailable
}

/// Progress of a contextual Pro purchase or restore requested at the asset cap.
public enum MediaLibraryEntitlementStatus: Equatable, Sendable {
    /// Purchase and restore actions can be offered.
    case available
    /// A purchase request is in flight.
    case purchasing
    /// A restore request is in flight.
    case restoring
    /// StoreKit reported success and the app is reading authoritative state.
    case refreshing
    /// StoreKit has not completed the purchase yet.
    case pending
    /// The user cancelled the App Store request.
    case cancelled
    /// Authoritative state confirms Pro is active.
    case activated
    /// A successful operation was not confirmed by authoritative Pro state.
    case notVerified
    /// Purchase or restore failed with an app-owned entitlement error.
    case failed(EntitlementError)

    /// Whether a pending or active StoreKit operation blocks a new source selection.
    var blocksImportSelection: Bool {
        switch self {
        case .purchasing,
             .restoring,
             .refreshing,
             .pending:
            true
        case .available,
             .cancelled,
             .activated,
             .notVerified,
             .failed:
            false
        }
    }
}

/// The TCA feature that owns committed Library state and the Files import flow.
@Reducer
public struct MediaLibraryFeature {
    fileprivate struct ImportFeedback: Equatable, Sendable {
        let ingestionID: UUID?
        let error: MediaLibraryFeatureError
    }

    private enum CancelID {
        case resourceLoads
        case importOperations
    }

    /// State rendered by the authenticated Library destination.
    @ObservableState
    public struct State: Equatable, Sendable {
        /// Assets whose metadata has been committed to the canonical store.
        public var assets: [MediaAsset]

        /// Resource bytes already loaded for presentation, keyed by opaque resource ID.
        public var resourceData: [UUID: Data]

        /// Whether the initial durable Library load is running.
        public var isLoading: Bool

        /// True when the coordinated read stopped without a Library projection.
        public var collectionReadUnavailable: Bool {
            collectionSession != nil && !isSessionLocked && !hasLoaded && !isLoading
        }

        /// Whether the native document importer should be presented.
        public var isPickerPresented: Bool

        /// Whether a selected source is being imported.
        public var isImporting: Bool

        /// Whether user-initiated Library operations are blocked by a vault lock.
        public var isSessionLocked: Bool

        /// The latest user-visible media error.
        public var error: MediaLibraryFeatureError?

        /// Contextual Pro purchase or restore progress shown at the asset cap.
        public var entitlementStatus: MediaLibraryEntitlementStatus

        /// Duplicate prompts retained until the user resolves them.
        public var pendingDuplicateDecisions: [MediaDuplicateDecisionRequest]

        /// Whether the first pending duplicate prompt is visible.
        public var isDuplicatePromptPresented: Bool

        /// When set, the shell publishes assets and duplicate decisions from the joint collection read.
        fileprivate var collectionSession: CollectionSession?

        /// Bytes hidden until the next collection read confirms which originals are still visible.
        fileprivate var refreshResourceData: [UUID: Data] = [:]
        /// Each original keeps its request ID until the read finishes or recovery withholds it.
        fileprivate var resourceRequests: [UUID: UUID] = [:]

        fileprivate var hasLoaded: Bool
        /// Import feedback tied to its accepted ingestion so recovery clears only the matching error.
        fileprivate var importFeedback: ImportFeedback?
        /// Ingestions recovered before their matching import callback arrives.
        fileprivate var recoveredIngestionIDs: Set<UUID>
        /// Authentication generation that presented the first pending duplicate decision.
        var duplicateDecisionGeneration: UInt64?
        fileprivate var dismissedDuplicatePrompt: Bool

        /// Creates an empty or preloaded Library state.
        public init(assets: [MediaAsset] = []) {
            self.assets = assets
            resourceData = [:]
            isLoading = false
            isPickerPresented = false
            isImporting = false
            isSessionLocked = false
            error = nil
            entitlementStatus = .available
            pendingDuplicateDecisions = []
            isDuplicatePromptPresented = false
            hasLoaded = !assets.isEmpty
            importFeedback = nil
            recoveredIngestionIDs = []
            duplicateDecisionGeneration = nil
            dismissedDuplicatePrompt = false
        }

        /// Clears metadata retained across Lock before starting the authenticated read.
        public mutating func beginCollectionSession(_ session: CollectionSession) {
            collectionSession = session
            importFeedback = nil
            recoveredIngestionIDs.removeAll()
            if error != .assetLimitReached {
                error = nil
            }
            clearProjection()
            isLoading = true
        }

        fileprivate mutating func clearProjection(forRefresh: Bool = false) {
            if forRefresh {
                refreshResourceData.merge(resourceData) { _, current in current }
            } else {
                refreshResourceData.removeAll()
                resourceRequests.removeAll()
            }
            assets.removeAll()
            resourceData.removeAll()
            pendingDuplicateDecisions.removeAll()
            duplicateDecisionGeneration = nil
            isDuplicatePromptPresented = false
            hasLoaded = false
        }

        /// Clears cached preview bytes and marks durable resources for reload after authentication.
        public mutating func commitSessionLock() -> Effect<Action> {
            isSessionLocked = true
            collectionSession = nil
            refreshResourceData.removeAll()
            resourceRequests.removeAll()
            isLoading = false
            isPickerPresented = false
            isImporting = false
            resourceData.removeAll()
            pendingDuplicateDecisions.removeAll()
            isDuplicatePromptPresented = false
            hasLoaded = false
            importFeedback = nil
            recoveredIngestionIDs.removeAll()
            duplicateDecisionGeneration = nil
            dismissedDuplicatePrompt = false
            switch entitlementStatus {
            case .purchasing,
                 .restoring,
                 .refreshing:
                entitlementStatus = .available
            case .available,
                 .pending,
                 .cancelled,
                 .activated,
                 .notVerified,
                 .failed:
                break
            }
            return .merge(
                .cancel(id: MediaLibraryFeature.CancelID.resourceLoads),
                .cancel(id: MediaLibraryFeature.CancelID.importOperations),
            )
        }

        /// Compares user-visible Library state without internal load and feedback-correlation bookkeeping.
        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.assets == rhs.assets
                && lhs.resourceData == rhs.resourceData
                && lhs.isLoading == rhs.isLoading
                && lhs.isPickerPresented == rhs.isPickerPresented
                && lhs.isImporting == rhs.isImporting
                && lhs.isSessionLocked == rhs.isSessionLocked
                && lhs.collectionSession == rhs.collectionSession
                && lhs.error == rhs.error
                && lhs.entitlementStatus == rhs.entitlementStatus
                && lhs.pendingDuplicateDecisions == rhs.pendingDuplicateDecisions
                && lhs.isDuplicatePromptPresented == rhs.isDuplicatePromptPresented
        }
    }

    /// User and lifecycle actions handled by the Library feature.
    public enum Action: Equatable, Sendable {
        /// Starts the durable Library load.
        case task

        /// Requests a fresh joint read from the shell that owns this session.
        case collectionRefreshRequested(CollectionSession)

        /// Retries the coordinated Library read without repeating a write.
        case collectionReadRetryTapped

        /// Requests presentation of the Files picker.
        case importTapped

        /// Receives a URL selected by the native document importer.
        case fileSelected(URL)

        /// Reports that the native picker was cancelled.
        case pickerCancelled

        /// Delivers a durable asset result correlated with the authenticated load generation.
        case assetsLoadCompleted(
            generation: UInt64,
            result: Result<[MediaAsset], MediaLibraryStoreError>,
        )

        /// Delivers committed assets and duplicate prompts from one durable snapshot.
        case librarySnapshotLoadCompleted(
            generation: UInt64,
            result: Result<MediaLibrarySnapshot, MediaLibraryStoreError>,
        )

        /// Delivers a canonical asset refresh after quota denial.
        case assetsRefreshedAfterQuotaDenial(
            generation: UInt64,
            result: Result<[MediaAsset], MediaLibraryStoreError>,
        )

        /// Delivers an import result after canonical commit.
        case importCompleted(
            generation: UInt64,
            result: Result<MediaAsset, MediaImportError>,
        )

        /// Delivers a committed import or a duplicate prompt.
        case importOutcomeCompleted(
            generation: UInt64,
            result: Result<MediaImportOutcome, MediaImportError>,
        )

        /// Reports a failed import whose journal entry was accepted under the supplied identity.
        case acceptedImportFailed(generation: UInt64, ingestionID: UUID, error: MediaImportError)

        /// Resolves a duplicate shown in the supplied authenticated generation.
        case duplicateDecisionTapped(
            id: UUID,
            generation: UInt64,
            choice: MediaDuplicateDecisionChoice,
        )

        /// Dismisses the prompt shown by the matching authenticated generation.
        case duplicatePromptDismissed(id: UUID, generation: UInt64)

        /// Delivers the result of a persisted duplicate decision.
        case duplicateDecisionCompleted(
            id: UUID,
            generation: UInt64,
            result: Result<MediaDuplicateResolutionResult, MediaImportError>,
        )

        /// Delivers a resource result correlated with the authenticated read generation.
        case resourceLoadCompleted(
            resourceID: UUID,
            generation: UInt64,
            requestID: UUID? = nil,
            result: Result<Data, MediaLibraryStoreError>,
        )

        /// Starts an explicit Pro purchase requested from the Library quota notice.
        case purchaseTapped

        /// Starts an explicit App Store restore requested from the Library quota notice.
        case restoreTapped

        /// Checks authoritative Pro state while an App Store operation is pending.
        case purchaseStatusCheckTapped

        /// Delivers the result of an explicit purchase operation.
        case purchaseResult(generation: UInt64, result: EntitlementOperationResult)

        /// Delivers the result of an explicit restore operation.
        case restoreResult(generation: UInt64, result: EntitlementOperationResult)

        /// Delivers authoritative entitlement state after a successful store operation.
        case entitlementStateLoaded(
            generation: UInt64,
            result: Result<ProEntitlementState, EntitlementError>,
        )

        /// Clears the error and reopens Files or reloads Library state as appropriate.
        case retryTapped
    }

    @Dependency(\.mediaLibrary)
    private var mediaLibrary

    @Dependency(\.entitlement)
    private var entitlement

    /// Creates the Library reducer.
    public init() {}

    /// Handles loading, importing, and committed-resource presentation.
    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            reduceLibrary(into: &state, action: action)
        }
    }

    private func reduceLibrary(into state: inout State, action: Action) -> Effect<Action> {
        if state.isSessionLocked {
            switch action {
            case let .assetsLoadCompleted(_, .success(assets)):
                _ = handleAssetsLoaded(.success(assets), state: &state)
                state.resourceData.removeAll()
                state.hasLoaded = false
                return .none
            case let .librarySnapshotLoadCompleted(_, result):
                let assetResult = result.map(\.assets)
                _ = handleAssetsLoaded(assetResult, state: &state)
                state.pendingDuplicateDecisions.removeAll()
                state.isDuplicatePromptPresented = false
                state.duplicateDecisionGeneration = nil
                state.resourceData.removeAll()
                state.hasLoaded = false
                return .none
            case let .importCompleted(generation, result):
                _ = handleImportCompleted(
                    result,
                    generation: generation,
                    state: &state,
                    shouldLoadResources: false,
                )
                state.resourceData.removeAll()
                state.hasLoaded = false
                return .none
            case let .importOutcomeCompleted(generation, result):
                switch result {
                case let .success(.imported(asset)):
                    _ = handleImportCompleted(
                        .success(asset),
                        generation: generation,
                        state: &state,
                        shouldLoadResources: false,
                    )
                case .success(.duplicatePending):
                    state.isImporting = false
                case let .failure(error):
                    _ = handleImportCompleted(
                        .failure(error),
                        generation: generation,
                        state: &state,
                        shouldLoadResources: false,
                    )
                }
                state.pendingDuplicateDecisions.removeAll()
                state.isDuplicatePromptPresented = false
                state.duplicateDecisionGeneration = nil
                state.resourceData.removeAll()
                state.hasLoaded = false
                return .none
            case let .duplicateDecisionCompleted(_, _, result):
                if case let .success(.imported(asset)) = result {
                    if let index = state.assets.firstIndex(where: { $0.id == asset.id }) {
                        state.assets[index] = asset
                    } else {
                        state.assets.append(asset)
                    }
                }
                state.isImporting = false
                state.pendingDuplicateDecisions.removeAll()
                state.isDuplicatePromptPresented = false
                state.duplicateDecisionGeneration = nil
                state.resourceData.removeAll()
                state.hasLoaded = false
                return .none
            default:
                return .none
            }
        }

        if let session = state.collectionSession,
           let effect = reduceJointLibrary(into: &state, action: action, session: session) {
            return effect
        }

        switch action {
        case .collectionRefreshRequested:
            return .none
        case .task:
            return handleTask(state: &state)
        case .importTapped:
            return handleImportTapped(state: &state)
        case let .fileSelected(url):
            return handleFileSelected(url: url, state: &state)
        case .pickerCancelled:
            return handlePickerCancelled(state: &state)
        case let .assetsLoadCompleted(generation, result):
            guard mediaLibrary.currentResourceLoadGeneration == generation else {
                return .none
            }

            return handleAssetsLoaded(result, state: &state)
        case let .librarySnapshotLoadCompleted(generation, result):
            guard mediaLibrary.currentResourceLoadGeneration == generation else {
                state.hasLoaded = false
                return .send(.task)
            }

            return handleLibrarySnapshotLoaded(result, generation: generation, state: &state)
        case let .assetsRefreshedAfterQuotaDenial(generation, result):
            return handleAssetsRefreshedAfterQuotaDenial(
                result,
                generation: generation,
                state: &state,
            )
        case let .importCompleted(generation, result):
            return handleImportCompleted(result, generation: generation, state: &state)
        case let .importOutcomeCompleted(generation, result):
            return handleImportOutcomeCompleted(result, generation: generation, state: &state)
        case let .acceptedImportFailed(generation, ingestionID, error):
            return handleAcceptedImportFailure(
                error,
                ingestionID: ingestionID,
                generation: generation,
                state: &state,
            )
        case let .duplicateDecisionTapped(id, generation, choice):
            return handleDuplicateDecisionTapped(
                id: id,
                generation: generation,
                choice: choice,
                state: &state,
            )
        case let .duplicatePromptDismissed(id, generation):
            return handleDuplicatePromptDismissed(
                id: id,
                generation: generation,
                state: &state,
            )
        case let .duplicateDecisionCompleted(id, generation, result):
            return handleDuplicateDecisionCompleted(
                id: id,
                generation: generation,
                result: result,
                state: &state,
            )
        case let .resourceLoadCompleted(resourceID, generation, requestID, result):
            guard requestID == nil, mediaLibrary.currentResourceLoadGeneration == generation else {
                return .none
            }

            return handleResourceLoaded(resourceID: resourceID, result: result, state: &state)
        case .purchaseTapped:
            return handlePurchaseTapped(state: &state)
        case .restoreTapped:
            return handleRestoreTapped(state: &state)
        case .purchaseStatusCheckTapped:
            return handlePurchaseStatusCheckTapped(state: &state)
        case let .purchaseResult(generation, result):
            guard mediaLibrary.currentResourceLoadGeneration == generation else {
                return .none
            }

            return handleEntitlementOperationResult(result, generation: generation, state: &state)
        case let .restoreResult(generation, result):
            guard mediaLibrary.currentResourceLoadGeneration == generation else {
                return .none
            }

            return handleEntitlementOperationResult(result, generation: generation, state: &state)
        case let .entitlementStateLoaded(generation, result):
            guard mediaLibrary.currentResourceLoadGeneration == generation else {
                return .none
            }

            return handleEntitlementStateLoaded(result, state: &state)
        case .retryTapped,
             .collectionReadRetryTapped:
            return handleRetry(
                state: &state,
                retryCollectionRead: action == .collectionReadRetryTapped,
            )
        }
    }

    /// Updates Library in the same reduction that publishes or invalidates Collections.
    public func publishCollectionRead(
        _ read: MediaCollectionsFeature.ReadState,
        into state: inout State,
    ) -> Effect<Action> {
        guard let session = state.collectionSession, !state.isSessionLocked else {
            return .none
        }

        if mediaLibrary.collections.currentSession() == session {
            switch read {
            case let .ready(projection):
                let effect = handleLibrarySnapshotLoaded(
                    .success(projection.library),
                    generation: mediaLibrary.currentResourceLoadGeneration,
                    state: &state,
                )
                reconcileVisibleImportFeedback(in: projection.library, state: &state)
                return effect
            case let .libraryOnly(library, _):
                let effect = handleLibrarySnapshotLoaded(
                    .success(library),
                    generation: mediaLibrary.currentResourceLoadGeneration,
                    state: &state,
                )
                reconcileVisibleImportFeedback(in: library, state: &state)
                return effect
            case .loading:
                state.clearProjection(forRefresh: true)
                state.isLoading = true
                return .none
            case .waiting,
                 .failed:
                break
            }
        }
        state.clearProjection()
        state.isLoading = read == .loading
        if !state.isLoading, state.error == nil {
            state.error = .resourceUnavailable
        }
        return .cancel(id: CancelID.resourceLoads)
    }

    /// The durable gate schedules the joint read after an import or duplicate decision. Completion
    /// callbacks update operation feedback only, since the read may already include a later edit.
    private func reduceJointLibrary(
        into state: inout State,
        action: Action,
        session: CollectionSession,
    ) -> Effect<Action>? {
        guard session == mediaLibrary.collections.currentSession() else {
            state.clearProjection()
            state.isLoading = false
            return Effect.none
        }

        switch action {
        case .task:
            if state.dismissedDuplicatePrompt {
                state.dismissedDuplicatePrompt = false
                state.isDuplicatePromptPresented = !state.pendingDuplicateDecisions.isEmpty
            }
            return Effect.none
        case .assetsLoadCompleted,
             .librarySnapshotLoadCompleted,
             .assetsRefreshedAfterQuotaDenial:
            return Effect.none
        case let .importCompleted(generation, result):
            let ingestionID: UUID? =
                if case let .success(asset) = result {
                    asset.id
                } else {
                    nil
                }
            return jointImportFeedback(
                result.map { _ in () },
                generation: generation,
                ingestionID: ingestionID,
                state: &state,
            )
        case let .importOutcomeCompleted(generation, result):
            let ingestionID: UUID? =
                switch result {
                case let .success(.imported(asset)):
                    asset.id
                case let .success(.duplicatePending(decision)):
                    decision.id
                case .failure:
                    nil
                }
            if generation == mediaLibrary.currentResourceLoadGeneration, case .success(.duplicatePending) = result {
                state.dismissedDuplicatePrompt = false
                state.isDuplicatePromptPresented = !state.pendingDuplicateDecisions.isEmpty
            }
            return jointImportFeedback(
                result.map { _ in () },
                generation: generation,
                ingestionID: ingestionID,
                state: &state,
            )
        case let .acceptedImportFailed(generation, ingestionID, error):
            return jointImportFeedback(
                .failure(error),
                generation: generation,
                ingestionID: ingestionID,
                state: &state,
            )
        case let .duplicateDecisionCompleted(id, generation, result):
            return jointImportFeedback(
                result.map { _ in () },
                generation: generation,
                ingestionID: id,
                state: &state,
            )
        case let .resourceLoadCompleted(id, generation, requestID, result):
            guard generation == mediaLibrary.currentResourceLoadGeneration,
                  let requestID,
                  state.resourceRequests[id] == requestID
            else {
                return Effect.none
            }

            state.resourceRequests[id] = nil
            if state.isLoading {
                if case let .success(data) = result {
                    state.refreshResourceData[id] = data
                }
                return Effect.none
            }
            return handleResourceLoaded(resourceID: id, result: result, state: &state)
        default:
            return nil
        }
    }

    private func jointImportFeedback(
        _ result: Result<Void, MediaImportError>,
        generation: UInt64,
        ingestionID: UUID?,
        state: inout State,
    ) -> Effect<Action> {
        guard generation == mediaLibrary.currentResourceLoadGeneration else {
            return .none
        }

        state.isImporting = false
        state.entitlementStatus = .available
        switch result {
        case .success:
            finishImportFeedback(ingestionID: ingestionID, state: &state)
        case let .failure(error):
            if let ingestionID, state.recoveredIngestionIDs.remove(ingestionID) != nil {
                return .none
            }
            let feedbackError = featureError(for: error)
            state.error = feedbackError
            state.importFeedback = ImportFeedback(ingestionID: ingestionID, error: feedbackError)
        }
        return .none
    }

    private func finishImportFeedback(ingestionID: UUID?, state: inout State) {
        if let ingestionID {
            state.recoveredIngestionIDs.remove(ingestionID)
        }

        guard let feedback = state.importFeedback,
              feedback.ingestionID == ingestionID
        else {
            // A completion without matching operation feedback cannot clear the current error.
            return
        }

        if state.error == feedback.error {
            state.error = nil
        }
        state.importFeedback = nil
    }

    private func reconcileRecoveredIngestionIDs(_ ingestionIDs: Set<UUID>, state: inout State) {
        for ingestionID in ingestionIDs {
            if let feedback = state.importFeedback, feedback.ingestionID == ingestionID {
                if feedback.error != .assetLimitReached, state.error == feedback.error {
                    state.error = nil
                }
                state.importFeedback = nil
            } else {
                state.recoveredIngestionIDs.insert(ingestionID)
            }
        }
    }

    /// Clears feedback for an import whose asset appears in a successful Library snapshot.
    private func reconcileVisibleImportFeedback(
        in snapshot: MediaLibrarySnapshot,
        state: inout State,
    ) {
        guard let feedback = state.importFeedback,
              let ingestionID = feedback.ingestionID,
              feedback.error != .assetLimitReached,
              snapshot.assets.contains(where: { $0.id == ingestionID })
        else {
            return
        }

        if state.error == feedback.error {
            state.error = nil
        }
        state.importFeedback = nil
    }

    private func handleAcceptedImportFailure(
        _ error: MediaImportError,
        ingestionID: UUID,
        generation: UInt64,
        state: inout State,
    ) -> Effect<Action> {
        guard generation == mediaLibrary.currentResourceLoadGeneration else {
            return .none
        }

        state.isImporting = false
        state.entitlementStatus = .available
        if state.recoveredIngestionIDs.remove(ingestionID) != nil {
            return .none
        }

        let feedbackError = featureError(for: error)
        state.error = feedbackError
        state.importFeedback = ImportFeedback(ingestionID: ingestionID, error: feedbackError)
        return .none
    }

    private func handleTask(state: inout State) -> Effect<Action> {
        guard !state.isLoading,
              !state.hasLoaded || state.dismissedDuplicatePrompt
        else {
            return .none
        }

        state.dismissedDuplicatePrompt = false
        state.isLoading = true
        let loadGeneration = mediaLibrary.currentResourceLoadGeneration
        let loadLibrarySnapshot = mediaLibrary.loadLibrarySnapshot
        return .run { send in
            do {
                let snapshot = try await loadLibrarySnapshot()
                await send(.librarySnapshotLoadCompleted(generation: loadGeneration, result: .success(snapshot)))
            } catch let error as MediaLibraryStoreError {
                await send(.librarySnapshotLoadCompleted(generation: loadGeneration, result: .failure(error)))
            } catch {
                await send(.librarySnapshotLoadCompleted(
                    generation: loadGeneration,
                    result: .failure(.unavailable),
                ))
            }
        }
    }

    private func handleImportTapped(state: inout State) -> Effect<Action> {
        guard !state.isImporting,
              !state.entitlementStatus.blocksImportSelection
        else {
            return .none
        }

        state.error = nil
        state.importFeedback = nil
        state.entitlementStatus = .available
        state.isPickerPresented = true
        return .none
    }

    private func handleFileSelected(url: URL, state: inout State) -> Effect<Action> {
        guard !state.entitlementStatus.blocksImportSelection else {
            state.isPickerPresented = false
            return .none
        }

        state.isPickerPresented = false
        state.isImporting = true
        state.error = nil
        state.importFeedback = nil
        state.entitlementStatus = .available
        let generation = mediaLibrary.currentResourceLoadGeneration
        let importOutcome = mediaLibrary.importFileOutcomeIfCurrent
        return .run { send in
            do {
                let outcome = try await importOutcome(url, generation)
                await send(.importOutcomeCompleted(generation: generation, result: .success(outcome)))
            } catch let failure as AcceptedMediaImportFailure {
                await send(.acceptedImportFailed(
                    generation: generation,
                    ingestionID: failure.ingestionID,
                    error: failure.error,
                ))
            } catch let error as MediaImportError {
                await send(.importOutcomeCompleted(generation: generation, result: .failure(error)))
            } catch is CancellationError {
                return
            } catch {
                await send(.importOutcomeCompleted(
                    generation: generation,
                    result: .failure(.persistenceFailed),
                ))
            }
        }
        .cancellable(id: CancelID.importOperations)
    }

    private func handlePickerCancelled(state: inout State) -> Effect<Action> {
        state.isPickerPresented = false
        return .none
    }

    private func handleAssetsLoaded(
        _ result: Result<[MediaAsset], MediaLibraryStoreError>,
        state: inout State,
    ) -> Effect<Action> {
        switch result {
        case let .success(assets):
            state.isLoading = false
            state.hasLoaded = true
            if state.error != .assetLimitReached {
                state.error = nil
            }
            state.assets = assets
            return loadResourceEffects(for: assets)
        case .failure:
            state.isLoading = false
            state.hasLoaded = false
            state.isDuplicatePromptPresented = false
            state.error = .resourceUnavailable
            return .none
        }
    }

    private func handleLibrarySnapshotLoaded(
        _ result: Result<MediaLibrarySnapshot, MediaLibraryStoreError>,
        generation: UInt64,
        state: inout State,
    ) -> Effect<Action> {
        switch result {
        case let .success(snapshot):
            state.isLoading = false
            state.hasLoaded = true
            state.assets = snapshot.assets
            state.pendingDuplicateDecisions = snapshot.pendingDuplicateDecisions
            state.duplicateDecisionGeneration = generation
            state.isDuplicatePromptPresented =
                !snapshot.pendingDuplicateDecisions.isEmpty && !state.dismissedDuplicatePrompt
            reconcileRecoveredIngestionIDs(snapshot.recoveredIngestionIDs, state: &state)
            guard state.collectionSession != nil else {
                if state.error == .resourceUnavailable {
                    state.error = nil
                }
                return loadResourceEffects(for: snapshot.assets)
            }

            if state.error == .resourceUnavailable {
                state.error = nil
            }
            return reconcileResourceReads(for: snapshot.assets, state: &state)
        case .failure:
            state.isLoading = false
            state.error = .resourceUnavailable
            return .none
        }
    }

    private func handleImportOutcomeCompleted(
        _ result: Result<MediaImportOutcome, MediaImportError>,
        generation: UInt64,
        state: inout State,
    ) -> Effect<Action> {
        guard mediaLibrary.currentResourceLoadGeneration == generation else {
            state.hasLoaded = false
            return .send(.task)
        }

        switch result {
        case let .success(.imported(asset)):
            return handleImportCompleted(.success(asset), generation: generation, state: &state)
        case let .success(.duplicatePending(decision)):
            state.isImporting = false
            finishImportFeedback(ingestionID: decision.id, state: &state)
            state.entitlementStatus = .available
            if !state.pendingDuplicateDecisions.contains(where: { $0.id == decision.id }) {
                state.pendingDuplicateDecisions.append(decision)
                state.pendingDuplicateDecisions.sort {
                    if $0.importedAt == $1.importedAt {
                        return $0.id.uuidString < $1.id.uuidString
                    }
                    return $0.importedAt < $1.importedAt
                }
            }
            state.duplicateDecisionGeneration = generation
            state.dismissedDuplicatePrompt = false
            state.isDuplicatePromptPresented = !state.pendingDuplicateDecisions.isEmpty
            return .none
        case let .failure(error):
            state.isImporting = false
            let feedbackError = featureError(for: error)
            state.error = feedbackError
            state.importFeedback = ImportFeedback(ingestionID: nil, error: feedbackError)
            state.entitlementStatus = .available
            guard error == .assetLimitReached else {
                return .none
            }

            return refreshLibrarySnapshot(generation: generation)
        }
    }

    private func handleDuplicateDecisionTapped(
        id: UUID,
        generation: UInt64,
        choice: MediaDuplicateDecisionChoice,
        state: inout State,
    ) -> Effect<Action> {
        guard !state.isImporting,
              state.isDuplicatePromptPresented,
              state.pendingDuplicateDecisions.first?.id == id,
              state.duplicateDecisionGeneration == generation,
              generation == mediaLibrary.currentResourceLoadGeneration
        else {
            return .none
        }

        state.isImporting = true
        state.isDuplicatePromptPresented = false
        state.dismissedDuplicatePrompt = false
        let resolve = mediaLibrary.resolveDuplicateDecisionIfCurrent
        return .run { send in
            do {
                let result = try await resolve(id, choice, generation)
                await send(.duplicateDecisionCompleted(id: id, generation: generation, result: .success(result)))
            } catch let error as MediaImportError {
                await send(.duplicateDecisionCompleted(id: id, generation: generation, result: .failure(error)))
            } catch is CancellationError {
                return
            } catch {
                await send(.duplicateDecisionCompleted(
                    id: id,
                    generation: generation,
                    result: .failure(.persistenceFailed),
                ))
            }
        }
        .cancellable(id: CancelID.importOperations)
    }

    private func handleDuplicatePromptDismissed(
        id: UUID,
        generation: UInt64,
        state: inout State,
    ) -> Effect<Action> {
        guard state.isDuplicatePromptPresented,
              !state.isImporting,
              state.pendingDuplicateDecisions.first?.id == id,
              state.duplicateDecisionGeneration == generation,
              generation == mediaLibrary.currentResourceLoadGeneration
        else {
            return .none
        }

        state.isDuplicatePromptPresented = false
        state.dismissedDuplicatePrompt = true
        return .none
    }

    private func handleDuplicateDecisionCompleted(
        id: UUID,
        generation: UInt64,
        result: Result<MediaDuplicateResolutionResult, MediaImportError>,
        state: inout State,
    ) -> Effect<Action> {
        guard mediaLibrary.currentResourceLoadGeneration == generation else {
            state.isImporting = false
            state.hasLoaded = false
            return .send(.task)
        }

        switch result {
        case let .success(resolution):
            state.isImporting = false
            finishImportFeedback(ingestionID: id, state: &state)
            state.pendingDuplicateDecisions.removeAll { $0.id == id }
            state.dismissedDuplicatePrompt = false
            state.isDuplicatePromptPresented = !state.pendingDuplicateDecisions.isEmpty
            switch resolution {
            case .skipped:
                return .none
            case let .imported(asset):
                state.entitlementStatus = .available
                if let index = state.assets.firstIndex(where: { $0.id == asset.id }) {
                    state.assets[index] = asset
                } else {
                    state.assets.append(asset)
                }
                return loadResourceEffects(for: [asset])
            }
        case let .failure(error):
            state.isImporting = false
            let feedbackError = featureError(for: error)
            state.error = feedbackError
            state.importFeedback = ImportFeedback(ingestionID: id, error: feedbackError)
            state.entitlementStatus = .available
            state.isDuplicatePromptPresented = false
            return refreshLibrarySnapshot(generation: generation)
        }
    }

    private func refreshLibrarySnapshot(generation: UInt64) -> Effect<Action> {
        let load = mediaLibrary.loadLibrarySnapshot
        return .run { send in
            do {
                let snapshot = try await load()
                await send(.librarySnapshotLoadCompleted(generation: generation, result: .success(snapshot)))
            } catch let error as MediaLibraryStoreError {
                await send(.librarySnapshotLoadCompleted(generation: generation, result: .failure(error)))
            } catch {
                await send(.librarySnapshotLoadCompleted(
                    generation: generation,
                    result: .failure(.unavailable),
                ))
            }
        }
    }

    /// Results from an earlier session can refresh committed assets.
    /// They must leave the current session's import and entitlement state unchanged.
    private func handleImportCompleted(
        _ result: Result<MediaAsset, MediaImportError>,
        generation: UInt64,
        state: inout State,
        shouldLoadResources: Bool = true,
    ) -> Effect<Action> {
        if !state.isSessionLocked,
           generation != mediaLibrary.currentResourceLoadGeneration {
            state.hasLoaded = false
            switch result {
            case .success:
                return .send(.task)
            case let .failure(error):
                guard case .assetLimitReached = error else {
                    return .none
                }

                return .send(.task)
            }
        }

        switch result {
        case let .success(asset):
            state.isImporting = false
            // Keep a pending full snapshot eligible when an import finishes after authentication.
            finishImportFeedback(ingestionID: asset.id, state: &state)
            state.entitlementStatus = .available
            if let existingIndex = state.assets.firstIndex(where: { $0.id == asset.id }) {
                state.assets[existingIndex] = asset
            } else {
                state.assets.append(asset)
            }
            guard shouldLoadResources, !state.isSessionLocked else {
                return .none
            }

            return loadResourceEffects(for: [asset])
        case let .failure(error):
            state.isImporting = false
            let feedbackError = featureError(for: error)
            state.error = feedbackError
            state.importFeedback = ImportFeedback(ingestionID: nil, error: feedbackError)
            state.entitlementStatus = .available
            guard case .assetLimitReached = error, shouldLoadResources, !state.isSessionLocked else {
                return .none
            }

            let loadAssets = mediaLibrary.loadAssets
            return .run { send in
                do {
                    try await send(.assetsRefreshedAfterQuotaDenial(
                        generation: generation,
                        result: .success(loadAssets()),
                    ))
                } catch let error as MediaLibraryStoreError {
                    await send(.assetsRefreshedAfterQuotaDenial(
                        generation: generation,
                        result: .failure(error),
                    ))
                } catch {
                    await send(.assetsRefreshedAfterQuotaDenial(
                        generation: generation,
                        result: .failure(.unavailable),
                    ))
                }
            }
        }
    }

    private func handleAssetsRefreshedAfterQuotaDenial(
        _ result: Result<[MediaAsset], MediaLibraryStoreError>,
        generation: UInt64,
        state: inout State,
    ) -> Effect<Action> {
        guard !state.isSessionLocked else {
            state.hasLoaded = false
            return .none
        }
        guard mediaLibrary.currentResourceLoadGeneration == generation else {
            state.hasLoaded = false
            return .send(.task)
        }
        guard case let .success(canonicalAssets) = result else {
            return .none
        }

        let existingIDs = Set(state.assets.map(\.id))
        let newlyCommittedAssets = canonicalAssets.filter { !existingIDs.contains($0.id) }
        state.assets.append(contentsOf: newlyCommittedAssets)
        state.hasLoaded = true
        return loadResourceEffects(for: newlyCommittedAssets)
    }

    private func handleResourceLoaded(
        resourceID: UUID,
        result: Result<Data, MediaLibraryStoreError>,
        state: inout State,
    ) -> Effect<Action> {
        switch result {
        case let .success(data):
            state.resourceData[resourceID] = data
        case .failure:
            if state.error == nil || (state.collectionSession == nil && state.error != .assetLimitReached) {
                state.error = .resourceUnavailable
            }
        }
        return .none
    }

    private func handlePurchaseTapped(state: inout State) -> Effect<Action> {
        guard state.error == .assetLimitReached,
              canStartEntitlementOperation(from: state.entitlementStatus)
        else {
            return .none
        }

        state.entitlementStatus = .purchasing
        let generation = mediaLibrary.currentResourceLoadGeneration
        let purchase = entitlement.purchase
        return .run { send in
            await send(.purchaseResult(generation: generation, result: purchase()))
        }
    }

    private func handleRestoreTapped(state: inout State) -> Effect<Action> {
        guard state.error == .assetLimitReached,
              state.entitlementStatus == .pending
              || canStartEntitlementOperation(from: state.entitlementStatus)
        else {
            return .none
        }

        state.entitlementStatus = .restoring
        let generation = mediaLibrary.currentResourceLoadGeneration
        let restore = entitlement.restore
        return .run { send in
            await send(.restoreResult(generation: generation, result: restore()))
        }
    }

    private func handlePurchaseStatusCheckTapped(state: inout State) -> Effect<Action> {
        guard state.error == .assetLimitReached,
              state.entitlementStatus == .pending
        else {
            return .none
        }

        state.entitlementStatus = .refreshing
        return refreshEntitlementState(generation: mediaLibrary.currentResourceLoadGeneration)
    }

    private func handleEntitlementOperationResult(
        _ result: EntitlementOperationResult,
        generation: UInt64,
        state: inout State,
    ) -> Effect<Action> {
        switch result {
        case .purchased,
             .restored,
             .alreadyEntitled:
            state.entitlementStatus = .refreshing
            return refreshEntitlementState(generation: generation)
        case .pending:
            state.entitlementStatus = .pending
            return .none
        case .cancelled:
            state.entitlementStatus = .cancelled
            return .none
        case let .failed(error):
            state.entitlementStatus = .failed(error)
            return .none
        }
    }

    private func refreshEntitlementState(generation: UInt64) -> Effect<Action> {
        let currentState = entitlement.currentState
        return .run { send in
            do {
                try await send(.entitlementStateLoaded(
                    generation: generation,
                    result: .success(currentState()),
                ))
            } catch let error as EntitlementError {
                await send(.entitlementStateLoaded(generation: generation, result: .failure(error)))
            } catch {
                await send(.entitlementStateLoaded(
                    generation: generation,
                    result: .failure(.storeFailure),
                ))
            }
        }
    }

    private func handleEntitlementStateLoaded(
        _ result: Result<ProEntitlementState, EntitlementError>,
        state: inout State,
    ) -> Effect<Action> {
        switch result {
        case .success(.entitled):
            state.entitlementStatus = .activated
        case .success(.notEntitled),
             .success(.revoked):
            state.entitlementStatus = .notVerified
        case let .failure(error):
            state.entitlementStatus = .failed(error)
        }
        return .none
    }

    private func handleRetry(state: inout State, retryCollectionRead: Bool) -> Effect<Action> {
        if retryCollectionRead {
            guard state.collectionReadUnavailable,
                  let session = state.collectionSession
            else {
                return .none
            }

            return .send(.collectionRefreshRequested(session))
        }

        switch state.error {
        case .entitlementUnavailable,
             .libraryUnavailable:
            state.error = nil
            state.isPickerPresented = true
            return .none
        case .assetLimitReached
            where state.entitlementStatus == .activated
            || state.entitlementStatus == .notVerified
            || isFailedEntitlementStatus(state.entitlementStatus):
            state.error = nil
            state.isPickerPresented = true
            return .none
        default:
            state.error = nil
            state.hasLoaded = false
            if let session = state.collectionSession {
                return .send(.collectionRefreshRequested(session))
            }
            return .send(.task)
        }
    }

    private func isFailedEntitlementStatus(_ status: MediaLibraryEntitlementStatus) -> Bool {
        if case .failed = status {
            return true
        }
        return false
    }

    private func canStartEntitlementOperation(
        from status: MediaLibraryEntitlementStatus,
    ) -> Bool {
        switch status {
        case .available,
             .cancelled,
             .notVerified,
             .failed:
            true
        case .purchasing,
             .restoring,
             .refreshing,
             .pending,
             .activated:
            false
        }
    }

    private func reconcileResourceReads(for assets: [MediaAsset], state: inout State) -> Effect<Action> {
        let resources = assets.flatMap(\.resources)
        let visibleIDs = Set(resources.map(\.id))
        state.resourceData.merge(state.refreshResourceData) { current, _ in current }
        state.refreshResourceData.removeAll()
        state.resourceData = state.resourceData.filter { visibleIDs.contains($0.key) }
        state.resourceRequests = state.resourceRequests.filter { visibleIDs.contains($0.key) }

        let requestID = UUID()
        let missing = resources.filter { resource in
            guard state.resourceData[resource.id] == nil, state.resourceRequests[resource.id] == nil else {
                return false
            }

            state.resourceRequests[resource.id] = requestID
            return true
        }
        return loadResourceEffects(for: missing, requestID: requestID)
    }

    private func loadResourceEffects(for assets: [MediaAsset]) -> Effect<Action> {
        loadResourceEffects(for: assets.flatMap(\.resources), requestID: nil)
    }

    private func loadResourceEffects(for resources: [MediaResource], requestID: UUID?) -> Effect<Action> {
        let resourceReadGeneration = mediaLibrary.currentResourceLoadGeneration
        let mediaLibraryClient = mediaLibrary
        return .merge(
            resources.map { resource in
                .run { send in
                    guard !Task.isCancelled else {
                        return
                    }

                    do {
                        guard let data = try await mediaLibraryClient.resourceDataIfCurrent(
                            resource,
                            generation: resourceReadGeneration,
                        ), !Task.isCancelled else {
                            return
                        }

                        await send(.resourceLoadCompleted(
                            resourceID: resource.id,
                            generation: resourceReadGeneration,
                            requestID: requestID,
                            result: .success(data),
                        ))
                    } catch let error as MediaLibraryStoreError {
                        guard !Task.isCancelled else {
                            return
                        }

                        await send(.resourceLoadCompleted(
                            resourceID: resource.id,
                            generation: resourceReadGeneration,
                            requestID: requestID,
                            result: .failure(error),
                        ))
                    } catch {
                        guard !Task.isCancelled else {
                            return
                        }

                        await send(.resourceLoadCompleted(
                            resourceID: resource.id,
                            generation: resourceReadGeneration,
                            requestID: requestID,
                            result: .failure(.unavailable),
                        ))
                    }
                }
            },
        )
        .cancellable(id: CancelID.resourceLoads)
    }

    private func featureError(for error: MediaImportError) -> MediaLibraryFeatureError {
        switch error {
        case .assetLimitReached:
            .assetLimitReached
        case .entitlementUnavailable:
            .entitlementUnavailable
        case .libraryUnavailable:
            .libraryUnavailable
        case .unsupportedMedia,
             .unrenderableMedia:
            .unsupportedMedia
        case .sourceAccessFailed,
             .finalizationFailed,
             .duplicateDecisionRequired,
             .persistenceFailed:
            .importFailed
        }
    }
}
