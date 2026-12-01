//
//  MediaLibraryView.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import CoreFoundation
import Dependencies
import Entitlement
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Presents committed Library assets and controls for importing supported still images.
@MainActor
public struct MediaLibraryView: View {
    private let store: StoreOf<MediaLibraryFeature>
    private let loadsOnAppear: Bool
    @State
    private var albumEditor: AlbumEditorRoute?
    @State
    private var focusedAssetID: UUID?
    @State
    private var localGridPreferences = MediaGridPreferences.defaults(for: .library)
    @State
    private var dateContext = MediaGridDateContext.current
    @Environment(\.mediaGridViewer)
    private var viewer
    @Environment(\.calendar)
    private var calendar
    @Environment(\.locale)
    private var locale
    @Environment(\.timeZone)
    private var timeZone
    private let collections: StoreOf<MediaCollectionsFeature>?
    private let onLock: () -> Void
    @Dependency(\.mediaLibrary)
    private var mediaLibrary

    private var environmentDateContext: MediaGridDateContext {
        MediaGridDateContext(calendar: calendar, locale: locale, timeZone: timeZone)
    }

    private func refreshDateContext() {
        dateContext = environmentDateContext
    }

    /// Presents the Library and its import controls.
    public init(store: StoreOf<MediaLibraryFeature>) {
        self.init(store: store, loadsOnAppear: true)
    }

    /// Adds album and Favorite actions to rows visible in this session’s recovered Library.
    public init(
        store: StoreOf<MediaLibraryFeature>,
        collections: StoreOf<MediaCollectionsFeature>,
        onLock: @escaping () -> Void,
    ) {
        self.init(store: store, loadsOnAppear: true, collections: collections, onLock: onLock)
    }

    init(
        store: StoreOf<MediaLibraryFeature>,
        loadsOnAppear: Bool,
        collections: StoreOf<MediaCollectionsFeature>? = nil,
        onLock: @escaping () -> Void = {},
    ) {
        self.store = store
        self.loadsOnAppear = loadsOnAppear
        self.collections = collections
        self.onLock = onLock
    }

    /// Shows Library assets, import controls, and retry actions for failed reads.
    public var body: some View {
        let preferences = collections?.gridPreferences[.library] ?? localGridPreferences
        let sections = MediaGridProjection.make(
            assets: store.assets,
            destination: .library,
            preferences: preferences,
            dateContext: dateContext,
        )

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                MediaGridOptionsMenu(
                    preferences: preferences,
                    sortFields: [.dateAdded, .dateCaptured],
                    onChange: setGridPreferences,
                )
                importButton
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if store.isLoading {
                ProgressView("Loading Library")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.collectionReadUnavailable {
                collectionReadUnavailableState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.assets.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear { viewer?.restore(in: .library, session: collections?.session) }
                    .onChange(of: viewer?.returnEntry) { _, _ in
                        viewer?.restore(in: .library, session: collections?.session)
                    }
            } else {
                grid(sections: sections, preferences: preferences)

                if let collections,
                   let session = collections.session,
                   let projection = collections.projection,
                   let asset = store.assets.first(where: { $0.id == focusedAssetID }) {
                    LibraryAlbumActions(
                        assetID: asset.id,
                        projection: projection,
                        authority: .init(session: session, revision: projection.revision, readID: collections.readID),
                        store: collections,
                        open: { albumEditor = $0 },
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }

            if collections?.editFailed == true {
                CollectionEditFailure()
                    .padding(.horizontal, 12)
            }
            if store.isImporting {
                ProgressView("Importing")
                    .frame(maxWidth: .infinity)
            }
            if let error = store.error {
                errorPanel(error)
                    .padding(.horizontal, 12)
            }
        }
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .albumEditor($albumEditor, store: collections, onLock: onLock)
        .fileImporter(
            isPresented: pickerBinding,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false,
        ) { result in
            switch result {
            case let .success(urls):
                guard let url = urls.first else {
                    store.send(.pickerCancelled)
                    return
                }

                store.send(.fileSelected(url))
            case .failure:
                store.send(.pickerCancelled)
            }
        }
        .confirmationDialog(
            "Duplicate image",
            isPresented: duplicateDecisionBinding,
            titleVisibility: .visible,
        ) {
            if let decision = store.pendingDuplicateDecisions.first,
               let generation = store.duplicateDecisionGeneration {
                Button("Skip") {
                    store.send(.duplicateDecisionTapped(
                        id: decision.id,
                        generation: generation,
                        choice: .skip,
                    ))
                }
                Button("Import Anyway") {
                    store.send(.duplicateDecisionTapped(
                        id: decision.id,
                        generation: generation,
                        choice: .importAnyway,
                    ))
                }
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            if let decision = store.pendingDuplicateDecisions.first {
                Text("\(decision.sourceFilename) matches an image already saved in your Library.")
            }
        }
        .task {
            if loadsOnAppear {
                await store.send(.task).finish()
            }
        }
        .onChange(of: store.assets.map(\.id)) { _, visibleIDs in
            if let focusedAssetID, !visibleIDs.contains(focusedAssetID) {
                self.focusedAssetID = nil
            }
        }
        .onAppear { refreshDateContext() }
        .onChange(of: calendar) { _, _ in refreshDateContext() }
        .onChange(of: locale) { _, _ in refreshDateContext() }
        .onChange(of: timeZone) { _, _ in refreshDateContext() }
        .onReceive(MediaGridSystemDateChanges.publisher) { _ in refreshDateContext() }
        .onDisappear { focusedAssetID = nil }
        .modifier(GridPreferencesSaveAlertModifier(store: collections))
    }

    private func grid(
        sections: [MediaGridSection],
        preferences: MediaGridPreferences,
    ) -> MediaGridCollectionView {
        MediaGridCollectionView(
            sections: sections,
            density: preferences.density,
            focusedAssetID: focusedAssetID,
            selectedAssetIDs: [],
            selectionEnabled: false,
            imagePipeline: mediaLibrary.gridImagePipeline,
            isAssetEligible: { assetID, resource in
                store.withState { state in
                    guard !state.isSessionLocked,
                          let currentAsset = state.assets.first(where: { $0.id == assetID })
                    else {
                        return false
                    }

                    return currentAsset.resources.contains {
                        $0.id == resource.id && $0.byteCount == resource.byteCount && $0.sha256 == resource
                            .sha256
                    }
                }
            },
            onAssetTapped: { focusedAssetID = $0.id },
            onDensityChanged: { density in
                setGridPreferences(preferences.updatingDensity(to: density))
            },
            viewerAccess: viewer?.gridAccess(in: .library, session: collections?.session),
        )
    }

    private func setGridPreferences(_ preferences: MediaGridPreferences) {
        guard let collections, let session = collections.session else {
            localGridPreferences = preferences
            return
        }

        collections.send(.gridPreferenceChanged(session, destination: .library, preferences: preferences))
    }

    private var pickerBinding: Binding<Bool> {
        Binding(
            get: { viewer?.allowsUnderlyingPresentation() != false && store.isPickerPresented },
            set: { isPresented in
                if !isPresented, viewer?.allowsUnderlyingPresentation() != false {
                    store.send(.pickerCancelled)
                }
            },
        )
    }

    private var duplicateDecisionBinding: Binding<Bool> {
        let decisionID = store.pendingDuplicateDecisions.first?.id
        let generation = store.duplicateDecisionGeneration
        return Binding(
            get: { viewer?.allowsUnderlyingPresentation() != false && store.isDuplicatePromptPresented },
            set: { isPresented in
                if !isPresented, viewer?.allowsUnderlyingPresentation() != false, let decisionID, let generation {
                    store.send(.duplicatePromptDismissed(id: decisionID, generation: generation))
                }
            },
        )
    }

    private var canStartImport: Bool {
        !store.isLoading
            && !store.isImporting
            && !store.entitlementStatus.blocksImportSelection
    }

    private var importButton: some View {
        Button("Import", systemImage: "plus") {
            store.send(.importTapped)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!canStartImport)
        .accessibilityHint("Choose one still image from Files")
    }

    private var collectionReadUnavailableState: some View {
        ContentUnavailableView {
            Label("Library unavailable", systemImage: "photo.on.rectangle.angled")
        } description: {
            Text("The Library could not be loaded.")
        } actions: {
            Button("Retry") {
                store.send(.collectionReadRetryTapped)
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Library", systemImage: "photo.on.rectangle.angled")
        } description: {
            Text("Import a still image from Files to add it to the authenticated Library.")
        } actions: {
            Button("Import from Files", systemImage: "folder") {
                store.send(.importTapped)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canStartImport)
        }
    }

    private func errorPanel(_ error: MediaLibraryFeatureError) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title(for: error))
                .font(.headline)
                .foregroundStyle(.red)
            Text(Self.message(for: error))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if error == .assetLimitReached {
                entitlementControls
            } else if error == .entitlementUnavailable
                || error == .libraryUnavailable {
                Button("Retry") {
                    store.send(.retryTapped)
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var entitlementControls: some View {
        switch store.entitlementStatus {
        case .available:
            entitlementActionButtons
        case .purchasing:
            ProgressView("Purchasing Pro")
        case .restoring:
            ProgressView("Restoring Purchases")
        case .refreshing:
            ProgressView("Verifying Pro")
        case .pending:
            Text("The purchase is pending. Wait for the App Store to finish, then check the purchase status.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Check Purchase Status") {
                store.send(.purchaseStatusCheckTapped)
            }
            .buttonStyle(.borderedProminent)
            Button("Restore Purchases") {
                store.send(.restoreTapped)
            }
            .buttonStyle(.bordered)
        case .cancelled:
            Text("The purchase or restore was cancelled. Pro status did not change.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            entitlementActionButtons
        case .activated:
            Text("Pro is active. The staged copy was not retried automatically.")
                .font(.subheadline)
        case .notVerified:
            Text(
                "Pro is not active or could not be verified for this Apple Account. " +
                    "Restore purchases to change the admission result.",
            )
            .font(.subheadline)
            entitlementActionButtons
        case let .failed(error):
            Text(Self.entitlementFailureMessage(for: error))
                .font(.subheadline)
                .foregroundStyle(.red)
            entitlementActionButtons
        }
    }

    private var entitlementActionButtons: some View {
        HStack {
            Button("Purchase Pro") {
                store.send(.purchaseTapped)
            }
            .buttonStyle(.borderedProminent)

            Button("Restore Purchases") {
                store.send(.restoreTapped)
            }
            .buttonStyle(.bordered)
        }
    }

    private func title(for error: MediaLibraryFeatureError) -> String {
        switch error {
        case .assetLimitReached:
            "Free limit reached"
        case .entitlementUnavailable:
            "Could not verify Pro"
        case .libraryUnavailable:
            "Could not check Library"
        case .unsupportedMedia:
            "Image not supported"
        case .importFailed:
            "Import failed"
        }
    }

    static func message(for error: MediaLibraryFeatureError) -> String {
        switch error {
        case .assetLimitReached:
            "Free includes \(MediaLibraryQuota.freeLogicalAssetLimit) Library items. " +
                "This accepted copy remains staged and was not added. Purchase or restore Pro to use Library imports."
        case .entitlementUnavailable:
            "Pro could not be verified. Retry Library recovery to continue any accepted imports."
        case .libraryUnavailable:
            "Library could not check the saved asset count. Retry Library recovery when the store is available."
        case .unsupportedMedia:
            "Choose one ordinary, renderable still image. Videos, animated images, RAW, and compound media are not supported here."
        case .importFailed:
            "No Library item was added. If the source bytes were accepted, they remain staged for recovery."
        }
    }

    static func entitlementFailureMessage(for error: EntitlementError) -> String {
        switch error {
        case .productUnavailable,
             .incompatibleProduct:
            "The Pro purchase is not available right now. Restore purchases or try again later."
        case .noEntitlementFound:
            "No active Pro purchase was found for this Apple Account."
        case .verificationFailed:
            "StoreKit could not verify the purchase, so Pro was not granted."
        case .storeFailure:
            "The App Store could not complete the request. Try again."
        }
    }
}

private struct LibraryAlbumActions: View {
    let assetID: UUID
    let projection: CollectionProjection
    let authority: CollectionEditAuthority
    let store: StoreOf<MediaCollectionsFeature>
    let open: (AlbumEditorRoute) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { actions }
            VStack(alignment: .leading) { actions }
        }
    }

    @ViewBuilder
    private var actions: some View {
        FavoriteButton(assetID: assetID, projection: projection, store: store, authority: authority)
        Button("Add to Album", systemImage: "rectangle.stack.badge.plus") {
            open(AlbumEditorRoute(purpose: .addToAlbum([assetID]), authority: authority))
        }
        .disabled(store.isSaving)
        .accessibilityIdentifier("media-library.add-to-album")
    }
}
