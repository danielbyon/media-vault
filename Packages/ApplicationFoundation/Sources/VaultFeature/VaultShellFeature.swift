//
//  VaultShellFeature.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import BrowserFeature
import ComposableArchitecture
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

        /// Forwards Library actions.
        case library(MediaLibraryFeature.Action)

        /// Forwards collection edits and results from the shell's change listener.
        case collections(MediaCollectionsFeature.Action)

        /// Forwards Browser actions.
        case browser(BrowserFeature.Action)
    }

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
            MediaLibraryFeature()
                .publishCollectionRead(state.collections.readState, into: &state.library)
                .map(Action.library)
        }
        Scope(state: \.browser, action: \.browser) {
            BrowserFeature()
        }
        Reduce { state, action in
            switch action {
            case let .tabSelected(tab):
                guard !state.isSessionLocked else {
                    return .none
                }

                let leavesBrowser = state.selectedTab == .browser && tab != .browser
                state.selectedTab = tab
                return leavesBrowser ? .send(.browser(.topLevelDeselected)) : .none
            case .browser(.settingsTapped):
                guard !state.isSessionLocked else {
                    return .none
                }

                state.settingsPresented = true
            case .settingsTapped:
                guard !state.isSessionLocked else {
                    return .none
                }

                state.settingsPresented = true
            case .settingsDismissed:
                state.settingsPresented = false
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
