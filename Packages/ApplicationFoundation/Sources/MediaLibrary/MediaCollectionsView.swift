//
//  MediaCollectionsView.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import CoreFoundation
import Dependencies
import Foundation
import SwiftUI
import UIKit

/// Lists the albums and global Favorites visible in the current vault session.
@MainActor
public struct MediaCollectionsView: View {
    private let store: StoreOf<MediaCollectionsFeature>
    private let onLock: () -> Void

    /// The shell supplies its Lock action so editors can lock the vault while a sheet is frontmost.
    public init(store: StoreOf<MediaCollectionsFeature>, onLock: @escaping () -> Void) {
        self.store = store
        self.onLock = onLock
    }

    /// Shows the album index after the vault session has loaded its Library.
    public var body: some View {
        if let session = store.session {
            CollectionIndex(store: store, session: session, onLock: onLock)
                .id(session)
                .modifier(GridPreferencesSaveAlertModifier(store: store))
        } else {
            ProgressView("Loading Collections")
        }
    }
}

/// Presents preference save failures for the current collection session.
@MainActor
struct GridPreferencesSaveAlertModifier: ViewModifier {
    let store: StoreOf<MediaCollectionsFeature>?
    @Environment(\.mediaGridViewer)
    private var viewer

    /// A new session can reuse a destination and version from the previous vault.
    struct Warning: Identifiable, Hashable {
        let session: CollectionSession
        let alert: GridPreferencesSaveAlert

        var id: Self {
            self
        }

        var acknowledgement: MediaCollectionsFeature.Action {
            .gridPreferencesSaveAlertDismissed(session, destination: alert.destination, version: alert.version)
        }

        /// A binding dismissal reports presentation state, so it cannot acknowledge a warning.
        static func bindingDismissalAction(
            for newValue: Warning?,
            current: Warning?,
            allowsUnderlyingPresentation: Bool,
        ) -> MediaCollectionsFeature.Action? {
            guard newValue == nil, current != nil, allowsUnderlyingPresentation else {
                return nil
            }

            return nil
        }

        /// Builds the acknowledgement owned by the warning's displayed OK button.
        static func okAcknowledgement(
            for warning: Warning,
            allowsUnderlyingPresentation: Bool,
        ) -> MediaCollectionsFeature.Action? {
            guard allowsUnderlyingPresentation else {
                return nil
            }

            return warning.acknowledgement
        }
    }

    func body(content: Content) -> some View {
        content.alert(item: Binding(
            get: {
                guard viewer?.allowsUnderlyingPresentation() != false,
                      let session = store?.session,
                      let alert = store?.presentedGridPreferencesSaveAlert
                else {
                    return nil
                }

                return Warning(session: session, alert: alert)
            },
            // Dismissal writes can arrive after the next warning has become current.
            // Only the displayed OK button owns an acknowledgement.
            set: { newValue in
                let current: Warning? = store.flatMap { store -> Warning? in
                    guard let session = store.session,
                          let alert = store.presentedGridPreferencesSaveAlert
                    else {
                        return nil
                    }

                    return Warning(session: session, alert: alert)
                }
                guard let action = Warning.bindingDismissalAction(
                    for: newValue,
                    current: current,
                    allowsUnderlyingPresentation: viewer?.allowsUnderlyingPresentation() != false,
                ) else {
                    return
                }

                store?.send(action)
            },
        )) { (warning: Warning) in
            Alert(
                title: Text("Couldn't Save View Preferences"),
                message: Text(
                    "Your changes are applied for now, but may not be remembered the next time you open the app.",
                ),
                dismissButton: .default(Text("OK")) {
                    guard let action = Warning.okAcknowledgement(
                        for: warning,
                        allowsUnderlyingPresentation: viewer?.allowsUnderlyingPresentation() != false,
                    ) else {
                        return
                    }

                    store?.send(action)
                },
            )
        }
    }
}

enum CollectionDestination: Hashable {
    case favorites
    case album(UUID)
}

private struct CollectionIndex: View {
    let store: StoreOf<MediaCollectionsFeature>
    let session: CollectionSession
    let onLock: () -> Void
    @State
    private var editor: AlbumEditorRoute?

    var body: some View {
        Group {
            if let projection = store.projection {
                index(projection)
            } else {
                CollectionLoadStatus(store: store, session: session)
            }
        }
        .albumEditor($editor, store: store, onLock: onLock)
    }

    private func index(_ projection: CollectionProjection) -> some View {
        let authority = CollectionEditAuthority(session: session, revision: projection.revision, readID: store.readID)
        return List {
            Section {
                NavigationLink {
                    CollectionDetail(destination: .favorites, store: store, session: session, onLock: onLock)
                } label: {
                    LabeledContent {
                        Text(projection.contents.favoriteIDs.count.formatted())
                    } label: {
                        Label("Favorites", systemImage: "heart")
                    }
                }
            }

            Section("Albums") {
                ForEach(projection.contents.albums) { album in
                    NavigationLink {
                        CollectionDetail(destination: .album(album.id), store: store, session: session, onLock: onLock)
                    } label: {
                        Label(album.name, systemImage: "rectangle.stack")
                    }
                }
                Button("New Album", systemImage: "plus") { editor = .init(purpose: .empty, authority: authority) }
                    .keyboardShortcut("n", modifiers: .command)
                Button("New Album from Selection", systemImage: "photo.stack") { editor = .init(
                    purpose: .fromSelection,
                    authority: authority,
                ) }
                .disabled(projection.library.assets.isEmpty)
                .accessibilityHint("Create an album from Library items")
            }
            if store.editFailed {
                CollectionEditFailure()
            }
        }
    }
}

private struct CollectionLoadStatus: View {
    let store: StoreOf<MediaCollectionsFeature>
    let session: CollectionSession

    var body: some View {
        if store.failed {
            ContentUnavailableView {
                Label("Collections unavailable", systemImage: "rectangle.stack")
            } actions: {
                Button("Retry") { store.send(.retry(session: session)) }
            }
        } else {
            ProgressView("Loading Collections")
        }
    }
}

struct CollectionDetail: View {
    let destination: CollectionDestination
    let store: StoreOf<MediaCollectionsFeature>
    let session: CollectionSession
    let onLock: () -> Void
    @State
    private var editor: AlbumEditorRoute?
    @State
    private var selectionAuthority: CollectionEditAuthority?
    @State
    private var selectedIDs: Set<UUID> = []
    @State
    private var focusedAssetID: UUID?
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
    @Environment(\.dismiss)
    private var dismiss
    @Dependency(\.mediaLibrary)
    private var mediaLibrary

    private var environmentDateContext: MediaGridDateContext {
        MediaGridDateContext(calendar: calendar, locale: locale, timeZone: timeZone)
    }

    private func refreshDateContext() {
        dateContext = environmentDateContext
    }

    var body: some View {
        Group {
            if store.session == session, let projection = store.projection {
                contents(projection)
            } else if store.session == session {
                CollectionLoadStatus(store: store, session: session)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if let projection = store.projection, !assets(in: projection).isEmpty {
                    Button(selectionAuthority == nil ? "Select Items" : "Cancel Selection") {
                        if selectionAuthority == nil {
                            selectionAuthority = authority(for: projection)
                            focusedAssetID = nil
                        } else {
                            endSelection()
                        }
                    }
                    .accessibilityIdentifier("media-collection.select-items")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let album = currentAlbum, let projection = store.projection {
                    Menu {
                        Button("Add Items", systemImage: "plus") {
                            open(.addItems(album.id), authority: authority(for: projection))
                        }
                        Button("Delete Album", role: .destructive) {
                            open(.delete(album.id), authority: authority(for: projection))
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Album actions")
                }
                CollectionLockButton(onLock: onLock)
            }
        }
        .albumEditor($editor, store: store, onLock: onLock)
        .onChange(of: store.readID) { _, _ in
            endSelection()
            focusedAssetID = nil
        }
        .onAppear { refreshDateContext() }
        .onChange(of: viewer?.isPresented) { _, presented in
            if presented == false, case .album = destination, store.projection != nil, currentAlbum == nil {
                dismissUnavailableAlbum()
            }
        }
        .onChange(of: calendar) { _, _ in refreshDateContext() }
        .onChange(of: locale) { _, _ in refreshDateContext() }
        .onChange(of: timeZone) { _, _ in refreshDateContext() }
        .onReceive(MediaGridSystemDateChanges.publisher) { _ in refreshDateContext() }
        .onDisappear {
            endSelection()
            focusedAssetID = nil
        }
    }

    private func dismissUnavailableAlbum() {
        guard viewer?.isPresented != true else {
            return
        }

        viewer?.restore(in: gridDestination, session: session)
        dismiss()
    }

    private var gridDestination: MediaGridDestination {
        switch destination {
        case .favorites:
            .favorites
        case let .album(id):
            .album(id)
        }
    }

    private var sortFields: [MediaGridSortField] {
        destination == .favorites ? [.dateAdded, .dateCaptured] : []
    }

    private var currentAlbum: Album? {
        guard case let .album(id) = destination else {
            return nil
        }

        return store.projection?.contents.albums.first(where: { $0.id == id })
    }

    @ViewBuilder
    private func contents(_ projection: CollectionProjection) -> some View {
        switch destination {
        case .favorites:
            grid(
                title: "Favorites",
                assets: projection.library.assets.filter { projection.contents.favoriteIDs.contains($0.id) },
                album: nil,
                projection: projection,
            )
        case let .album(id):
            if let album = projection.contents.albums.first(where: { $0.id == id }) {
                grid(
                    title: album.name,
                    assets: projection.members(of: id),
                    album: album,
                    projection: projection,
                )
            } else {
                ContentUnavailableView("Album unavailable", systemImage: "rectangle.stack")
                    .onAppear { dismissUnavailableAlbum() }
            }
        }
    }

    private func grid(
        title: String,
        assets: [MediaAsset],
        album: Album?,
        projection: CollectionProjection,
    ) -> some View {
        let preferenceDestination = album.map { MediaGridDestination.album($0.id) } ?? .favorites
        let preferences = store.gridPreferences[preferenceDestination] ?? .defaults(for: preferenceDestination)
        let albumAddedAtByAssetID = Dictionary(uniqueKeysWithValues: projection.contents
            .memberships
            .filter { $0.albumID == album?.id }
            .map { ($0.assetID, $0.addedAt) })
        let sections = MediaGridProjection.make(
            assets: assets,
            destination: preferenceDestination,
            preferences: preferences,
            dateContext: dateContext,
            albumAddedAtByAssetID: albumAddedAtByAssetID,
        )
        let authority = authority(for: projection)

        return VStack(spacing: 0) {
            HStack {
                Spacer()
                MediaGridOptionsMenu(
                    preferences: preferences,
                    sortFields: sortFields,
                    onChange: { setGridPreferences($0) },
                )
            }
            .padding(.horizontal)
            .padding(.vertical, 4)

            if assets.isEmpty {
                ContentUnavailableView(
                    album == nil ? "No favorites yet." : "This album is empty.",
                    systemImage: album == nil ? "heart" : "rectangle.stack",
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear { viewer?.restore(in: gridDestination, session: session) }
                .onChange(of: viewer?.returnEntry) { _, _ in
                    viewer?.restore(in: gridDestination, session: session)
                }
            } else {
                collectionGrid(sections: sections, preferences: preferences, destination: preferenceDestination)

                if selectionAuthority == nil,
                   let asset = assets.first(where: { $0.id == focusedAssetID }) {
                    HStack {
                        FavoriteButton(
                            assetID: asset.id,
                            projection: projection,
                            store: store,
                            authority: authority,
                        )
                        if let album {
                            Button("Remove from Album", systemImage: "minus") {
                                store.send(.submit(
                                    .remove(albumID: album.id, assetIDs: [asset.id]),
                                    session: authority.session,
                                    revision: authority.revision,
                                    readID: authority.readID,
                                ))
                                focusedAssetID = nil
                            }
                            .disabled(store.isSaving)
                            .accessibilityIdentifier("media-collection.remove-from-album")
                        } else {
                            Button("Add to Album", systemImage: "rectangle.stack.badge.plus") {
                                open(.addToAlbum([asset.id]), authority: authority)
                            }
                            .disabled(store.isSaving)
                            .accessibilityIdentifier("media-collection.add-to-album")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }

                if let selectionAuthority {
                    HStack {
                        Button("Add to Album") {
                            open(.addToAlbum(selectedIDs), authority: selectionAuthority)
                        }
                        .accessibilityIdentifier("media-collection-selection.add-to-album")
                        if let album {
                            Button("Remove from Album", role: .destructive) {
                                store.send(.submit(
                                    .remove(albumID: album.id, assetIDs: selectedIDs),
                                    session: selectionAuthority.session,
                                    revision: selectionAuthority.revision,
                                    readID: selectionAuthority.readID,
                                ))
                                endSelection()
                            }
                            .accessibilityIdentifier("media-collection-selection.remove-from-album")
                        }
                    }
                    .disabled(selectedIDs.isEmpty || store.isSaving)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }

            if store.editFailed {
                CollectionEditFailure()
                    .padding(.horizontal, 12)
            }
        }
        .navigationTitle(title)
    }

    private func collectionGrid(
        sections: [MediaGridSection],
        preferences: MediaGridPreferences,
        destination preferenceDestination: MediaGridDestination,
    ) -> MediaGridCollectionView {
        MediaGridCollectionView(
            sections: sections,
            density: preferences.density,
            focusedAssetID: focusedAssetID,
            selectedAssetIDs: selectedIDs,
            selectionEnabled: selectionAuthority != nil,
            imagePipeline: mediaLibrary.gridImagePipeline,
            isAssetEligible: { assetID, resource in
                store.withState { state in
                    state.session != nil
                        && state.allowsGridRendition(
                            assetID: assetID,
                            resource: resource,
                            in: gridDestination,
                        )
                }
            },
            onAssetTapped: { asset in
                if selectionAuthority != nil {
                    if selectedIDs.contains(asset.id) {
                        selectedIDs.remove(asset.id)
                    } else {
                        selectedIDs.insert(asset.id)
                    }
                } else {
                    focusedAssetID = asset.id
                }
            },
            onDensityChanged: { density in
                var updated = preferences
                updated.density = density
                setGridPreferences(updated, destination: preferenceDestination)
            },
            viewerAccess: viewer?.gridAccess(in: gridDestination, session: session),
        )
    }

    private func assets(in projection: CollectionProjection) -> [MediaAsset] {
        switch destination {
        case .favorites:
            projection.library.assets.filter { projection.contents.favoriteIDs.contains($0.id) }
        case let .album(id):
            projection.members(of: id)
        }
    }

    private func authority(for projection: CollectionProjection) -> CollectionEditAuthority {
        CollectionEditAuthority(session: session, revision: projection.revision, readID: store.readID)
    }

    private func setGridPreferences(
        _ preferences: MediaGridPreferences,
        destination: MediaGridDestination? = nil,
    ) {
        store.send(.gridPreferenceChanged(
            session,
            destination: destination ?? gridDestination,
            preferences: preferences,
        ))
    }

    private func open(_ purpose: AlbumEditorPurpose, authority: CollectionEditAuthority) {
        editor = AlbumEditorRoute(purpose: purpose, authority: authority)
    }

    private func endSelection() {
        selectionAuthority = nil
        selectedIDs.removeAll()
    }
}

struct CollectionEditFailure: View {
    var body: some View {
        Label("Couldn’t save the change. Try again.", systemImage: "exclamationmark.circle")
            .foregroundStyle(.red)
    }
}

struct CollectionLockButton: View {
    let onLock: () -> Void

    var body: some View {
        Button(action: onLock) {
            Text("Lock")
                .foregroundStyle(Color(uiColor: .label))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Locks the vault and returns to the calculator.")
        .accessibilityIdentifier("vault.lock")
    }
}

struct FavoriteButton: View {
    let assetID: UUID
    let projection: CollectionProjection
    let store: StoreOf<MediaCollectionsFeature>
    let authority: CollectionEditAuthority

    var body: some View {
        let isFavorite = projection.contents.favoriteIDs.contains(assetID)
        Button(
            isFavorite ? "Remove from Favorites" : "Add to Favorites",
            systemImage: isFavorite
                ? "heart.fill"
                : "heart",
        ) {
            store.send(.submit(
                .setFavorite(assetID: assetID, value: !isFavorite),
                session: authority.session,
                revision: authority.revision,
                readID: authority.readID,
            ))
        }
        .buttonStyle(.borderless)
        .disabled(store.isSaving)
        .accessibilityIdentifier("media-library.favorite-action")
    }
}

extension CollectionProjection {
    /// Album order follows the date each item joined this album. IDs break ties between items added together.
    func members(of albumID: UUID) -> [MediaAsset] {
        let assets = Dictionary(uniqueKeysWithValues: library.assets.map { ($0.id, $0) })
        return contents.memberships
            .filter { $0.albumID == albumID }
            .sorted { lhs, rhs in
                if lhs.addedAt == rhs.addedAt {
                    return lhs.assetID.uuidString < rhs.assetID.uuidString
                }
                return lhs.addedAt > rhs.addedAt
            }
            .compactMap { assets[$0.assetID] }
    }
}

extension MediaAsset {
    fileprivate var collectionLabel: String {
        resources.first?.sourceFilename ?? "Library item"
    }
}

private struct AssetSelectionRow: View {
    let asset: MediaAsset
    @Binding
    var selection: Set<UUID>

    var body: some View {
        let selected = selection.contains(asset.id)
        Button {
            if selected {
                selection.remove(asset.id)
            } else {
                selection.insert(asset.id)
            }
        } label: {
            Label(asset.collectionLabel, systemImage: selected ? "checkmark.circle.fill" : "circle")
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Each editor keeps the authority that was current when the user opened it.
struct AlbumEditorRoute: Identifiable, Hashable {
    let purpose: AlbumEditorPurpose
    let authority: CollectionEditAuthority
    var id: Self {
        self
    }
}

struct CollectionEditAuthority: Hashable {
    let session: CollectionSession
    let revision: UInt64
    let readID: UInt64
}

enum AlbumEditorPurpose: Hashable {
    case empty
    case fromSelection
    case delete(UUID)
    case addItems(UUID)
    case addToAlbum(Set<UUID>)

    var title: String {
        switch self {
        case .empty:
            "New Album"
        case .fromSelection:
            "New Album"
        case .delete:
            "Delete Album"
        case .addItems:
            "Add Items"
        case .addToAlbum:
            "Add to Album"
        }
    }
}

extension View {
    func albumEditor(
        _ editor: Binding<AlbumEditorRoute?>,
        store: StoreOf<MediaCollectionsFeature>?,
        onLock: @escaping () -> Void,
    ) -> some View {
        modifier(AlbumEditorPresentation(editor: editor, store: store, onLock: onLock))
    }
}

private struct AlbumEditorPresentation: ViewModifier {
    @Binding
    var editor: AlbumEditorRoute?
    let store: StoreOf<MediaCollectionsFeature>?
    let onLock: () -> Void
    @Environment(\.mediaGridViewer)
    private var viewer

    func body(content: Content) -> some View {
        content.sheet(item: presentation) { route in
            if let store, store.session == route.authority.session {
                AlbumEditorView(route: route, store: store, onLock: onLock) { editor = nil }
            }
        }
        .onChange(of: store?.session) { _, _ in editor = nil }
    }

    private var presentation: Binding<AlbumEditorRoute?> {
        Binding(
            get: { viewer?.allowsUnderlyingPresentation() == false ? nil : editor },
            set: {
                if viewer?.allowsUnderlyingPresentation() != false {
                    editor = $0
                }
            },
        )
    }
}

/// The sheet keeps typed input until the user cancels, locks, or confirms a successful write.
struct AlbumEditorDraft {
    let purpose: AlbumEditorPurpose
    var authority: CollectionEditAuthority
    var name = ""
    var selection: Set<UUID> = []
    var namingInline = false
    var submittedID: UInt64?
    var rejected = false

    enum Phase: Equatable {
        case editing
        case saving
        case loading
        case readFailed
        case review
        case refreshNeeded
        case saved
        case savedReadFailed
        case superseded
        case expired
    }

    func phase(in store: MediaCollectionsFeature.State) -> Phase {
        guard store.session == authority.session else {
            return .expired
        }

        if let submittedID {
            guard store.editID == submittedID else {
                return .superseded
            }

            if store.isSaving {
                return .saving
            }
            if !store.editFailed {
                if store.failed {
                    return .savedReadFailed
                }
                if store.projection == nil {
                    return .loading
                }
                return store.readID == authority.readID ? .refreshNeeded : .saved
            }
            if store.projection != nil, store.readID == authority.readID {
                return .refreshNeeded
            }
        }
        guard let projection = store.projection else {
            return store.failed ? .readFailed : .loading
        }

        if rejected || submittedID != nil || authority.readID != store.readID || authority.revision != projection
            .revision {
            return .review
        }
        return .editing
    }

    func canReview(_ projection: CollectionProjection) -> Bool {
        switch purpose {
        case let .addToAlbum(ids):
            ids.isSubset(of: Set(projection.library.assets.map(\.id)))
        case let .addItems(id),
             let .delete(id):
            projection.contents.albums.contains { $0.id == id }
        case .empty,
             .fromSelection:
            true
        }
    }

    /// A refreshed Library can remove picker candidates. Review keeps only the choices that are still eligible.
    mutating func review(_ projection: CollectionProjection, readID: UInt64) {
        var eligible = Set(projection.library.assets.map(\.id))
        if case let .addItems(albumID) = purpose {
            eligible.subtract(projection.contents.memberships.filter { $0.albumID == albumID }.map(\.assetID))
        }
        selection.formIntersection(eligible)
        authority = .init(session: authority.session, revision: projection.revision, readID: readID)
        rejected = false
        submittedID = nil
    }

    /// Sends an edit only while the captured panel visit and draft authority remain current.
    @MainActor
    mutating func submit(
        _ command: CollectionCommand,
        authority: CollectionEditAuthority,
        isPanelCurrent: () -> Bool,
        store: StoreOf<MediaCollectionsFeature>,
    ) {
        guard AlbumEditorView.permitsSubmission(
            isPanelCurrent: isPanelCurrent,
            authoritiesMatch: authority == self.authority,
            phase: { phase(in: store.state) },
        ) else {
            return
        }

        let previousID = store.editID
        store.send(.submit(command, session: authority.session, revision: authority.revision, readID: authority.readID))
        if store.editID != previousID {
            submittedID = store.editID
        } else {
            rejected = true
        }
    }

    /// Builds the add command from the selected album and the Viewer asset captured by the route.
    @MainActor
    mutating func submitAddToAlbum(
        albumID: UUID,
        date: Date,
        authority: CollectionEditAuthority,
        isPanelCurrent: () -> Bool,
        store: StoreOf<MediaCollectionsFeature>,
    ) {
        guard let command = Self.addToAlbumCommand(purpose: purpose, albumID: albumID, date: date) else {
            rejected = true
            return
        }

        submit(
            command,
            authority: authority,
            isPanelCurrent: isPanelCurrent,
            store: store,
        )
    }

    /// Builds the command from the route's asset set and the album selected by the user.
    static func addToAlbumCommand(
        purpose: AlbumEditorPurpose,
        albumID: UUID,
        date: Date,
    ) -> CollectionCommand? {
        guard case let .addToAlbum(assetIDs) = purpose else {
            return nil
        }

        return .add(albumID: albumID, assetIDs: assetIDs, date: date)
    }
}

/// Uses the recovered Library as the picker source. Selection stays local until the user confirms.
struct AlbumEditorView: View {
    let route: AlbumEditorRoute
    let store: StoreOf<MediaCollectionsFeature>
    let onLock: () -> Void
    let close: () -> Void
    let canSubmit: () -> Bool
    @State
    private var draft: AlbumEditorDraft
    @Dependency(\.uuid)
    private var uuid
    @Dependency(\.date.now)
    private var now

    init(
        route: AlbumEditorRoute,
        store: StoreOf<MediaCollectionsFeature>,
        onLock: @escaping () -> Void,
        name: String = "",
        selection: Set<UUID> = [],
        namingInline: Bool = false,
        canSubmit: @escaping () -> Bool = { true },
        close: @escaping () -> Void,
    ) {
        self.route = route
        self.store = store
        self.onLock = onLock
        self.close = close
        self.canSubmit = canSubmit
        _draft = State(initialValue: AlbumEditorDraft(
            purpose: route.purpose,
            authority: route.authority,
            name: name,
            selection: selection,
            namingInline: namingInline,
        ))
    }

    var body: some View {
        NavigationStack {
            Form {
                if store.session == route.authority.session {
                    editorContents
                }
            }
            .navigationTitle(route.purpose.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(
                    draft.submittedID == nil ? "Cancel" : "Close",
                    action: close,
                ) }
                ToolbarItem(placement: .topBarTrailing) { CollectionLockButton(onLock: onLock) }
            }
        }
    }

    @ViewBuilder
    private var editorContents: some View {
        switch draft.phase(in: store.state) {
        case .expired:
            EmptyView()
        case .editing:
            if let projection = store.projection {
                fields(for: projection)
            }
        case .saving:
            ProgressView("Saving")
        case .loading:
            ProgressView("Loading Library")
        case .saved:
            Text("Saved").onAppear(perform: close)
        case .refreshNeeded:
            ProgressView("Refreshing Library").onAppear(perform: retryRead)
        case .savedReadFailed:
            Text("Your change was saved. The Library couldn’t refresh.")
            Button("Retry Refresh", action: retryRead)
        case .readFailed:
            Text("The Library couldn’t refresh.")
            Button("Retry Refresh", action: retryRead)
        case .superseded:
            Text("Another edit has finished. Close this sheet to check your Library.")
        case .review:
            if let projection = store.projection {
                if draft.submittedID != nil {
                    CollectionEditFailure()
                }
                if draft.canReview(projection) {
                    Text("Review the current Library before saving.")
                    let readID = store.readID
                    Button("Review Changes") { draft.review(projection, readID: readID) }
                } else {
                    Text("The album or selected items are no longer available.")
                }
            }
        }
    }

    private func retryRead() {
        store.send(.retry(session: draft.authority.session))
    }

    @ViewBuilder
    private func fields(for projection: CollectionProjection) -> some View {
        let authority = draft.authority
        switch route.purpose {
        case .empty:
            nameField
            createButton(ids: [])
        case .fromSelection:
            nameField
            picker(assets: projection.library.assets)
            createButton(ids: draft.selection)
                .disabled(draft.selection.isEmpty)
        case let .delete(id):
            if let album = projection.contents.albums.first(where: { $0.id == id }) {
                Section {
                    Text("Delete “\(album.name)”? The items in this album will stay in your Library.")
                    Button("Delete Album", role: .destructive) { submit(.delete(albumID: id), authority: authority) }
                        .disabled(store.isSaving)
                }
            }
        case let .addItems(id):
            let members = Set(projection.contents.memberships.filter { $0.albumID == id }.map(\.assetID))
            picker(assets: projection.library.assets.filter { !members.contains($0.id) })
            Button("Add to Album") { submit(
                .add(albumID: id, assetIDs: draft.selection, date: now),
                authority: authority,
            ) }
            .disabled(draft.selection.isEmpty || store.isSaving)
        case let .addToAlbum(ids):
            Section("Albums") {
                ForEach(projection.contents.albums) { album in
                    Button(album.name) {
                        draft.submitAddToAlbum(
                            albumID: album.id,
                            date: now,
                            authority: authority,
                            isPanelCurrent: canSubmit,
                            store: store,
                        )
                    }
                    .disabled(store.isSaving)
                }
                if !draft.namingInline {
                    Button("New Album", systemImage: "plus") { draft.namingInline = true }
                }
            }
            if draft.namingInline {
                nameField
                createButton(ids: ids)
            }
        }
    }

    private var nameField: some View {
        Section("Album Name") { TextField("Name", text: $draft.name) }
    }

    private func createButton(ids: Set<UUID>) -> some View {
        let authority = draft.authority
        return Button("Create Album") {
            submit(.create(
                id: uuid(),
                name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
                assetIDs: ids,
                date: now,
            ), authority: authority)
        }
        .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isSaving)
    }

    private func picker(assets: [MediaAsset]) -> some View {
        Section("Library Items") {
            if assets.isEmpty {
                Text("No items to add.").foregroundStyle(.secondary)
            }
            ForEach(assets) { asset in AssetSelectionRow(asset: asset, selection: $draft.selection) }
        }
    }

    private func submit(_ command: CollectionCommand, authority: CollectionEditAuthority) {
        draft.submit(command, authority: authority, isPanelCurrent: canSubmit, store: store)
    }

    /// Allows a write only while the panel visit and collection authority still match the draft.
    static func permitsSubmission(
        isPanelCurrent: () -> Bool,
        authoritiesMatch: Bool,
        phase: () -> AlbumEditorDraft.Phase,
    ) -> Bool {
        isPanelCurrent() && authoritiesMatch && phase() == .editing
    }
}
