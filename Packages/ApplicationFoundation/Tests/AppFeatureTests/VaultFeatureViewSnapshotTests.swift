//
//  VaultFeatureViewSnapshotTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import AppFeature
import BrowserFeature
import CalculatorFeature
import ComposableArchitecture
import Dependencies
import Foundation
import FoundationTestSupport
import MediaLibrary
import SnapshotTesting
import SwiftUI
import Testing
import VaultFeature

@MainActor
@Suite("Vault feature view snapshots")
struct VaultFeatureViewSnapshotTests {
    @Test("Setup fits the compact phone configuration")
    func setupCompactPhone() {
        assertSnapshotComparison(
            of: credentialView(state: VaultFeature.State(phase: .setup)),
            as: .image(layout: .device(config: DeterministicTestSupport.compactPhone)),
        )
    }

    @Test("Password authentication fits the large phone configuration")
    func authenticationLargePhone() {
        assertSnapshotComparison(
            of: credentialView(
                state: VaultFeature.State(
                    phase: .authentication,
                    configuredKind: .password,
                ),
            ),
            as: .image(layout: .device(config: DeterministicTestSupport.largePhone)),
        )
    }

    @Test("The authenticated shell exposes its initial library destination")
    func authenticatedShellRegularWidthIPad() {
        assertSnapshotComparison(
            of: rootView(
                vault: VaultFeature.State(
                    phase: .authenticated,
                    configuredKind: .pin,
                    usesHiddenEntry: true,
                ),
            ),
            as: .image(layout: .device(config: DeterministicTestSupport.regularWidthIPad)),
        )
    }

    @Test("The authenticated shell fits a compact phone")
    func authenticatedShellCompactPhone() {
        assertSnapshotComparison(
            of: rootView(vault: authenticatedShellState()),
            as: .image(layout: .device(config: DeterministicTestSupport.compactPhone)),
        )
    }

    @Test("The authenticated shell renders its collections destination")
    func authenticatedShellCollectionsRegularWidthIPad() {
        var state = authenticatedShellState(selectedTab: .collections)
        let session = CollectionSession(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)))
        state.shell.collections = .init(session: session, projection: .init(
            library: .init(assets: []),
            contents: .init(),
            revision: 0,
        ))
        assertSnapshotComparison(
            of: rootView(vault: state),
            as: .image(layout: .device(config: DeterministicTestSupport.regularWidthIPad)),
        )
    }

    @Test("The authenticated shell renders its browser destination")
    func authenticatedShellBrowserRegularWidthIPad() {
        assertSnapshotComparison(
            of: rootView(vault: authenticatedShellState(selectedTab: .browser)),
            as: .image(layout: .device(config: DeterministicTestSupport.regularWidthIPad)),
        )
    }

    @Test("The browser Tab Overview retains the accessible lock control")
    func authenticatedShellBrowserOverviewRegularWidthIPad() {
        var state = authenticatedShellState(selectedTab: .browser)
        let selectedTabID = BrowserTabID(
            UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)),
        )
        let otherTabID = BrowserTabID(
            UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2)),
        )
        state.shell.browser = BrowserFeature.State(
            tabs: [
                .startPage(id: selectedTabID),
                .startPage(id: otherTabID),
            ],
            selectedTabID: selectedTabID,
            presentation: .tabOverview,
        )

        assertSnapshotComparison(
            of: rootView(vault: state),
            as: .image(layout: .device(config: DeterministicTestSupport.regularWidthIPad)),
        )
    }

    private func credentialView(state: VaultFeature.State) -> some View {
        let store = Store(initialState: state) {
            VaultFeature()
        }
        return VaultCredentialView(store: store)
            .environment(\.colorScheme, .light)
    }

    private func authenticatedShellState(selectedTab: VaultShellTab = .library) -> VaultFeature.State {
        var state = VaultFeature.State(
            phase: .authenticated,
            configuredKind: .pin,
            usesHiddenEntry: true,
        )
        state.shell.selectedTab = selectedTab
        return state
    }

    private func rootView(vault: VaultFeature.State) -> some View {
        let store = withDependencies {
            $0.uuid = .incrementing
            $0.calculatorPersistence.load = { nil }
            $0.calculatorPersistence.save = { _ in }
        } operation: {
            RootComposition.makeStore(vault: vault)
        }
        return RootView(store: store)
            .environment(\.scenePhase, .active)
            .environment(\.colorScheme, .light)
    }
}
