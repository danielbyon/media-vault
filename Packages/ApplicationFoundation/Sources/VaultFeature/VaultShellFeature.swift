//
//  VaultShellFeature.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import BrowserFeature
import ComposableArchitecture
import Dependencies
import Foundation
import MediaLibrary

/// The authenticated top-level destinations.
public enum VaultShellTab: String, CaseIterable, Equatable, Hashable, Sendable {
    /// The authenticated media library destination.
    case library

    /// Albums and Favorites for the current session.
    case collections

    /// The authenticated browser destination.
    case browser
}

/// The authenticated navigation shell.
///
/// Library and Collections share the same recovered snapshot while the shell is unlocked.
@Reducer
public struct VaultShellFeature {
    /// State for the authenticated navigation shell.
    @ObservableState
    public struct State: Equatable, Sendable {
        /// The currently selected top-level destination.
        public var selectedTab: VaultShellTab

        /// Whether navigation-presented settings is visible.
        public var settingsPresented: Bool

        /// Whether shell navigation and presentations are blocked by a vault lock.
        public var isSessionLocked: Bool

        /// The authenticated Library feature state.
        public var library: MediaLibraryFeature.State

        /// Albums, Favorites and their eligible assets for this session.
        public var collections: MediaCollectionsFeature.State

        /// The current viewer route for the authenticated session.
        public var viewer: MediaViewerState?
        /// The grid position to restore after ordinary dismissal.
        public var viewerReturnEntry: MediaViewerEntry?
        /// Whether the privacy lifecycle currently blocks viewer work.
        public var isViewerConcealed = false

        /// The standalone authenticated browser feature state.
        public var browser: BrowserFeature.State

        /// Creates the initial authenticated shell state.
        public init(
            selectedTab: VaultShellTab = .library,
            settingsPresented: Bool = false,
            isSessionLocked: Bool = false,
            library: MediaLibraryFeature.State = .init(),
            collections: MediaCollectionsFeature.State = .init(),
            browser: BrowserFeature.State = .init(),
        ) {
            self.selectedTab = selectedTab
            self.settingsPresented = settingsPresented
            self.isSessionLocked = isSessionLocked
            self.library = library
            self.collections = collections
            self.browser = browser
        }
    }

    /// Navigation actions handled by the shell.
    public enum Action: Equatable, Sendable {
        /// Selects a top-level destination.
        case tabSelected(VaultShellTab)

        /// Presents settings from navigation.
        case settingsTapped

        /// Dismisses navigation-presented settings.
        case settingsDismissed

        /// Opens the viewer from the applied grid snapshot.
        case viewerOpened(MediaViewerEntry)
        /// Routes a callback from one viewer presentation.
        case viewer(MediaViewerToken, MediaViewerAction)
        /// Clears the return position after the grid applies it.
        case viewerGridRestored(MediaViewerEntry)

        /// Forwards Library actions.
        case library(MediaLibraryFeature.Action)

        /// Forwards collection edits and results from the shell's change listener.
        case collections(MediaCollectionsFeature.Action)

        /// Forwards Browser actions.
        case browser(BrowserFeature.Action)
    }

    @Dependency(\.mediaLibrary)
    private var mediaLibrary
    @Dependency(\.uuid)
    private var uuid

    /// Creates the authenticated shell reducer.
    public init() {}

    /// Handles tab and settings navigation.
    public var body: some ReducerOf<Self> {
        Scope(state: \.library, action: \.library) {
            MediaLibraryFeature()
        }
        Scope(state: \.collections, action: \.collections) {
            MediaCollectionsFeature()
        }
        .onChange(of: \State.collections.readState) { _, state in
            let effect = MediaLibraryFeature()
                .publishCollectionRead(state.collections.readState, into: &state.library)
                .map(Action.library)
            reconcileViewer(&state)
            return effect
        }
        Scope(state: \.browser, action: \.browser) {
            BrowserFeature()
        }
        Reduce { state, action in
            switch action {
            case let .tabSelected(tab):
                guard !state.isSessionLocked, state.viewer == nil else {
                    return .none
                }

                let leavesBrowser = state.selectedTab == .browser && tab != .browser
                state.selectedTab = tab
                return leavesBrowser ? .send(.browser(.topLevelDeselected)) : .none
            case .browser(.settingsTapped):
                guard !state.isSessionLocked, state.viewer == nil else {
                    return .none
                }

                state.settingsPresented = true
            case .settingsTapped:
                guard !state.isSessionLocked, state.viewer == nil else {
                    return .none
                }

                state.settingsPresented = true
            case .settingsDismissed:
                state.settingsPresented = false
            case let .viewerOpened(entry):
                openViewer(entry, in: &state)
            case let .viewer(token, action):
                return handleViewer(action, token: token, state: &state)
            case let .viewerGridRestored(entry):
                if state.viewerReturnEntry == entry {
                    state.viewerReturnEntry = nil
                }
            case let .library(.collectionRefreshRequested(session)):
                guard !state.isSessionLocked, state.collections.session == session else {
                    return .none
                }

                return .send(.collections(.retry(session: session)))
            case .library,
                 .collections,
                 .browser:
                return .none
            }
            return .none
        }
    }
}

extension VaultShellFeature.State {
    /// Applies temporary privacy coverage without revoking the vault session.
    public mutating func setViewerConcealed(_ concealed: Bool) {
        isViewerConcealed = concealed
        viewer?.setConcealed(concealed)
    }
}

extension VaultShellFeature {
    private func openViewer(_ entry: MediaViewerEntry, in state: inout State) {
        guard state.viewer == nil,
              !state.isSessionLocked,
              !state.isViewerConcealed,
              !state.settingsPresented,
              !state.library.isPickerPresented,
              state.collections.session == entry.session,
              mediaLibrary.collections.currentSession() == entry.session,
              let library = MediaCollectionsFeature.viewerLibrary(in: state.collections.readState),
              library.assets.contains(where: { $0.id == entry.selectedID })
        else {
            return
        }

        let projection = state.collections.projection
        switch entry.destination {
        case .library:
            guard state.selectedTab == .library else {
                return
            }

        case .favorites:
            guard state.selectedTab == .collections,
                  projection?.contents.favoriteIDs.contains(entry.selectedID) == true else {
                return
            }

        case let .album(id):
            guard state.selectedTab == .collections,
                  projection?.contents.memberships.contains(where: {
                      $0.albumID == id && $0.assetID == entry.selectedID
                  }) == true else {
                return
            }
        }

        state.viewerReturnEntry = nil
        state.viewer = .init(id: uuid(), entry: entry)
    }

    private func reconcileViewer(_ state: inout State) {
        guard var viewer = state.viewer else {
            return
        }
        guard state.collections.session == viewer.entry.session,
              mediaLibrary.collections.currentSession() == viewer.entry.session else {
            state.viewer = nil
            state.viewerReturnEntry = nil
            return
        }

        let read = state.collections.readState
        let eligible = MediaCollectionsFeature.viewerLibrary(in: read)?.assets.map(\.id) ?? []
        if viewer.reconcile(committed: MediaCollectionsFeature.viewerCommittedIDs(in: read), eligible: Set(eligible)) {
            state.viewer = viewer
        } else {
            closeViewer(viewer, in: &state)
        }
    }

    private func closeViewer(_ viewer: MediaViewerState, in state: inout State) {
        state.viewer = nil
        state.viewerReturnEntry = viewer.entry
    }

    private func handleViewer(
        _ action: MediaViewerAction,
        token: MediaViewerToken,
        state: inout State,
    ) -> Effect<Action> {
        guard let viewer = state.viewer, viewer.accepts(token),
              !state.isSessionLocked, !state.isViewerConcealed,
              mediaLibrary.collections.currentSession() == token.session,
              state.collections.session == token.session
        else {
            return .none
        }

        switch action {
        case let .pageSettled(id):
            state.viewer?.settle(on: id)
        case .dismissed:
            closeViewer(viewer, in: &state)
        case let .panelChanged(panel):
            state.viewer?.setPanel(panel)
        case .retryTapped:
            return .send(.collections(.retry(session: token.session)))
        case .favoriteTapped,
             .removeFromAlbumTapped:
            guard let projection = state.collections.projection,
                  projection.library.assets.contains(where: { $0.id == viewer.currentID })
            else {
                return .none
            }

            let command: CollectionCommand
            switch action {
            case .favoriteTapped:
                command = .setFavorite(
                    assetID: viewer.currentID,
                    value: !projection.contents
                        .favoriteIDs
                        .contains(viewer.currentID),
                )
            default:
                guard case let .album(albumID) = viewer.entry.destination,
                      projection.contents.memberships.contains(where: {
                          $0.albumID == albumID && $0.assetID == viewer.currentID
                      }) else {
                    return .none
                }

                state.viewer?.setPanel(nil)
                command = .remove(albumID: albumID, assetIDs: [viewer.currentID])
            }

            return .send(.collections(.submit(
                command,
                session: token.session,
                revision: projection.revision,
                readID: state.collections.readID,
            )))
        }
        return .none
    }
}
