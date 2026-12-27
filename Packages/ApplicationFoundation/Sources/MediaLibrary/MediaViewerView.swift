//
//  MediaViewerView.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import CoreFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Binds panel actions to the visit that opened the visible panel.
@MainActor
package struct MediaViewerPanelCallbacks {
    package let token: MediaViewerToken
    package let generation: UInt64

    private let isCurrentPanel: (MediaViewerToken, UInt64) -> Bool
    private let isCurrent: (MediaViewerToken) -> Bool
    private let onAction: (MediaViewerToken, MediaViewerAction) -> Void

    package init(
        token: MediaViewerToken,
        generation: UInt64,
        isCurrentPanel: @escaping (MediaViewerToken, UInt64) -> Bool,
        isCurrent: @escaping (MediaViewerToken) -> Bool,
        onAction: @escaping (MediaViewerToken, MediaViewerAction) -> Void,
    ) {
        self.token = token
        self.generation = generation
        self.isCurrentPanel = isCurrentPanel
        self.isCurrent = isCurrent
        self.onAction = onAction
    }

    package var canSubmit: Bool {
        isCurrentPanel(token, generation)
    }

    package func send(_ action: MediaViewerAction) {
        guard canSubmit, isCurrent(token) else {
            return
        }

        onAction(token, action)
    }
}

/// Renders the viewer inside the authenticated shell's protected hierarchy.
@MainActor
public struct MediaViewerView: View {
    let viewer: MediaViewerState
    let collections: StoreOf<MediaCollectionsFeature>
    let isCurrent: (MediaViewerToken) -> Bool
    let isCurrentPanel: (MediaViewerToken, UInt64) -> Bool
    let onAction: (MediaViewerToken, MediaViewerAction) -> Void
    let onLock: () -> Void

    let client: MediaLibraryClient
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State
    private var dragDistance: CGFloat = 0
    @State
    private var dismissal: MediaViewerDismissal?
    @State
    private var isDismissing = false
    @State
    private var dimensions: (resource: MediaResource, size: CGSize)?

    /// Supplies the current route, media client, and shell action handlers.
    public init(
        viewer: MediaViewerState,
        client: MediaLibraryClient,
        collections: StoreOf<MediaCollectionsFeature>,
        isCurrent: @escaping (MediaViewerToken) -> Bool,
        isCurrentPanel: @escaping (MediaViewerToken, UInt64) -> Bool,
        onAction: @escaping (MediaViewerToken, MediaViewerAction) -> Void,
        onLock: @escaping () -> Void,
    ) {
        self.viewer = viewer
        self.client = client
        self.collections = collections
        self.isCurrent = isCurrent
        self.isCurrentPanel = isCurrentPanel
        self.onAction = onAction
        self.onLock = onLock
    }

    /// Displays the pager, controls, and the active child panel.
    public var body: some View {
        GeometryReader { geometry in
            ZStack {
                if !canRevealGrid {
                    Color.black.ignoresSafeArea()
                }
                viewerContent(height: geometry.size.height)
                    .background { Color.black.ignoresSafeArea() }
                    .offset(y: dragDistance)
                    .disabled(viewer.panel != nil)
                    .accessibilityHidden(viewer.panel != nil)
                if let panel = viewer.panel {
                    Color.black.opacity(0.5).ignoresSafeArea()
                    panelContent(panel)
                        .accessibilityAddTraits(.isModal)
                }
            }
            .contentShape(Rectangle())
            .accessibilityAddTraits(.isModal)
            .onChange(of: geometry.size) { _, _ in resetDrag() }
            .onChange(of: viewer.token) { _, _ in
                resetDrag()
                dimensions = nil
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func viewerContent(height: CGFloat) -> some View {
        let readID = collections.readID
        let isLoading = collections.isLoading
        let isInteractionCurrent = {
            isCurrent(viewer.token) && viewer.panel == nil
                && collections.readID == readID && collections.isLoading == isLoading
                && isCurrentPanel(viewer.token, viewer.panelGeneration)
        }
        return VStack(spacing: 0) {
            HStack {
                Button("Back", systemImage: "chevron.left") {
                    send(.dismissed)
                }
                .accessibilityIdentifier("media-viewer.back")
                Spacer()
                CollectionLockButton(onLock: lock)
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            MediaViewerPager(
                viewer: viewer,
                client: client,
                resources: resourceLookup,
                readID: readID,
                isLoading: isLoading,
                isReadFailed: collections.readState == .failed,
                isEditable: viewer.panel == nil && !isDismissing,
                permits: permits,
                onAction: send,
                isInteractionCurrent: isInteractionCurrent,
                onDismissal: { interaction, event in
                    handleDismissal(event, interaction: interaction, height: height, isCurrent: isInteractionCurrent)
                },
                onDimensions: { resource, size in dimensions = (resource, size) },
            )
            .accessibilityAction(named: Text("Previous Photo")) { changePage(by: -1) }
            .accessibilityAction(named: Text("Next Photo")) { changePage(by: 1) }

            HStack {
                Button(
                    isFavorite ? "Remove from Favorites" : "Add to Favorites",
                    systemImage: isFavorite ? "heart.fill" : "heart",
                ) {
                    send(.favoriteTapped)
                }
                .accessibilityIdentifier("media-library.favorite-action")
                .disabled(!canEdit)
                Spacer()
                Button("Share", systemImage: "square.and.arrow.up") {}
                    .disabled(true)
                    .accessibilityHint("Sharing from the viewer is unavailable.")
                    .accessibilityIdentifier("media-viewer.share")
                Spacer()
                Button("Delete", systemImage: "trash", role: .destructive) {}
                    .disabled(true)
                    .accessibilityHint("Permanent deletion from the viewer is unavailable.")
                    .accessibilityIdentifier("media-viewer.delete")
                Spacer()
                Button("More", systemImage: "ellipsis.circle") {
                    send(.panelChanged(.actions))
                }
                .accessibilityIdentifier("media-viewer.more")
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .buttonStyle(.bordered)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func panelContent(_ panel: MediaViewerPanel) -> some View {
        switch panel {
        case .actions:
            panelCard("Photo Actions") {
                Button("Info", systemImage: "info.circle") { panelCallbacks.send(.panelChanged(.info)) }
                    .disabled(currentAsset == nil)
                switch viewer.entry.destination {
                case .library,
                     .favorites:
                    Button("Add to Album", systemImage: "rectangle.stack.badge.plus") {
                        panelCallbacks.send(.panelChanged(.addToAlbum))
                    }
                    .disabled(!canEdit)
                case let .album(albumID):
                    Button("Remove from Album", systemImage: "minus.circle") {
                        panelCallbacks.send(.removeFromAlbumTapped)
                    }
                    .disabled(!canEdit || collections.projection?.contents.memberships.contains {
                        $0.albumID == albumID && $0.assetID == viewer.currentID
                    } != true)
                }
            }
        case .info:
            panelCard("Info") {
                if let asset = currentAsset, let resource = asset.resources.first {
                    Text(resource.sourceFilename).font(.headline)
                    LabeledContent(
                        "File Type",
                        value: UTType(resource.sourceUTI)?.localizedDescription
                            ?? resource.sourceUTI,
                    )
                    if let dimensions, dimensions.resource == resource {
                        let width = Int(dimensions.size.width).formatted()
                        let height = Int(dimensions.size.height).formatted()
                        LabeledContent("Dimensions", value: "\(width) × \(height)")
                    }
                    if let dateAddedText = Self.dateAddedText(
                        for: viewer.currentID,
                        in: library?.assets ?? [],
                    ) {
                        LabeledContent("Date Added", value: dateAddedText)
                            .accessibilityIdentifier("media-viewer.info.date-added")
                    }
                    if let capturedAt = asset.capturedAt {
                        LabeledContent("Date Captured", value: capturedAt.formatted())
                    }
                }
            }
        case .addToAlbum:
            if let projection = collections.projection, currentAsset != nil {
                let authority = CollectionEditAuthority(
                    session: viewer.entry.session,
                    revision: projection.revision,
                    readID: collections.readID,
                )
                AlbumEditorView(
                    route: Self.addToAlbumRoute(for: viewer, authority: authority),
                    store: collections,
                    onLock: lock,
                    canSubmit: { panelCallbacks.canSubmit },
                    close: { panelCallbacks.send(.panelChanged(nil)) },
                )
            } else {
                panelCard("Add to Album") {
                    Text("Album actions are unavailable.")
                }
            }
        }
    }

    private func panelCard(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    CollectionLockButton(onLock: lock)
                }
                content()
                Button("Done") {
                    panelCallbacks.send(.panelChanged(nil))
                }
                .accessibilityIdentifier("media-viewer.panel.done")
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: 440, maxHeight: 440)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding(24)
    }

    private var panelCallbacks: MediaViewerPanelCallbacks {
        Self.makePanelCallbacks(
            viewer: viewer,
            isCurrentPanel: isCurrentPanel,
            isCurrent: isCurrent,
            onAction: onAction,
        )
    }

    package static func makePanelCallbacks(
        viewer: MediaViewerState,
        isCurrentPanel: @escaping (MediaViewerToken, UInt64) -> Bool,
        isCurrent: @escaping (MediaViewerToken) -> Bool,
        onAction: @escaping (MediaViewerToken, MediaViewerAction) -> Void,
    ) -> MediaViewerPanelCallbacks {
        MediaViewerPanelCallbacks(
            token: viewer.token,
            generation: viewer.panelGeneration,
            isCurrentPanel: isCurrentPanel,
            isCurrent: isCurrent,
            onAction: onAction,
        )
    }

    /// Captures the selected asset and current edit authority when album choice begins.
    static func addToAlbumRoute(
        for viewer: MediaViewerState,
        authority: CollectionEditAuthority,
    ) -> AlbumEditorRoute {
        AlbumEditorRoute(purpose: .addToAlbum([viewer.currentID]), authority: authority)
    }

    private var library: MediaLibrarySnapshot? {
        MediaCollectionsFeature.viewerLibrary(in: collections.readState)
    }

    private var currentAsset: MediaAsset? {
        library?.assets.first(where: { $0.id == viewer.currentID })
    }

    /// Formats the import time for the asset selected by the viewer.
    package static func dateAddedText(for assetID: UUID, in assets: [MediaAsset]) -> String? {
        assets.first(where: { $0.id == assetID })?.importedAt.formatted()
    }

    private var resourceLookup: [UUID: MediaResource] {
        guard let library else {
            return [:]
        }

        let pageIDs = Set(viewer.pageIDs)
        return Dictionary(uniqueKeysWithValues: library.assets.compactMap { asset in
            guard pageIDs.contains(asset.id), let resource = asset.resources.first,
                  !library.recoveryWithheldResourceIDs.contains(resource.id)
            else {
                return nil
            }

            return (asset.id, resource)
        })
    }

    private var isFavorite: Bool {
        collections.projection?.contents.favoriteIDs.contains(viewer.currentID) == true
    }

    private var canEdit: Bool {
        currentAsset != nil && collections.projection != nil && !collections.isSaving
    }

    private var canRevealGrid: Bool {
        guard dragDistance > 0 else {
            return false
        }

        if viewer.entry.destination == .library {
            return library != nil
        }
        return collections.projection != nil
    }

    private func permits(_ request: MediaViewerImageRequest) -> Bool {
        guard isCurrent(request.token), client.currentResourceLoadGeneration == request.resourceGeneration,
              client.collections.currentSession() == request.token.session else {
            return false
        }

        return collections.withState { state in
            guard state.session == request.token.session,
                  let snapshot = MediaCollectionsFeature.viewerLibrary(in: state.readState),
                  !snapshot.recoveryWithheldResourceIDs.contains(request.resource.id)
            else {
                return false
            }

            return snapshot.assets.first(where: { $0.id == request.assetID })?.resources.contains(request.resource)
                == true
        }
    }

    private func send(_ action: MediaViewerAction) {
        guard isCurrent(viewer.token) else {
            return
        }

        onAction(viewer.token, action)
    }

    private func lock() {
        guard isCurrent(viewer.token) else {
            return
        }

        onLock()
    }

    private func changePage(by offset: Int) {
        let ids = viewer.pageIDs
        guard let index = ids.firstIndex(of: viewer.currentID), ids.indices.contains(index + offset) else {
            return
        }

        send(.pageSettled(ids[index + offset]))
    }

    private func handleDismissal(
        _ event: MediaViewerDismissalEvent,
        interaction: MediaViewerDismissal,
        height: CGFloat,
        isCurrent: @escaping () -> Bool,
    ) {
        switch event {
        case .cancelled:
            Task { @MainActor in
                guard dismissal === interaction else {
                    return
                }

                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { resetDrag() }
            }
        case let .moved(distance):
            guard isCurrent(), !interaction.isCancelled, !isDismissing else {
                return
            }

            dismissal = interaction
            dragDistance = distance
        case .finished:
            guard isCurrent(), !interaction.isCancelled,
                  dismissal === interaction, !isDismissing
            else {
                return
            }

            isDismissing = true
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                dragDistance = height + 128
            } completion: {
                guard dismissal === interaction, !interaction.isCancelled else {
                    return
                }
                guard isCurrent() else {
                    resetDrag()
                    return
                }

                send(.dismissed)
            }
        }
    }

    private func resetDrag() {
        dismissal?.isCancelled = true
        dismissal = nil
        isDismissing = false
        dragDistance = 0
    }
}
