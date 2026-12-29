//
//  VaultShellFeatureTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import BrowserFeature
import ComposableArchitecture
import Dependencies
import Foundation
import Testing
@testable import MediaLibrary
@testable import VaultFeature

@Suite("Vault shell")
struct VaultShellFeatureTests {
    @Test
    @MainActor
    func removeRequiresCurrentPanelAndVisibleViewer() {
        let assetID = UUID()
        let entry = MediaViewerEntry(
            destination: .album(UUID()),
            session: CollectionSession(id: UUID()),
            anchor: .init(assetID: assetID, screenY: 24, orderedIDs: [assetID]),
        )
        var viewer = MediaViewerState(id: UUID(), entry: entry)
        viewer.setPanel(.actions)
        let token = viewer.token
        var visible = true
        var forwarded: [MediaViewerAction] = []
        func capture() -> (MediaViewerAction) -> Void {
            MediaViewerView.makePanelCallbacks(
                viewer: viewer,
                isCurrentPanel: { VaultShellView.isCurrentPanel(viewer: viewer, token: $0, generation: $1) },
                isCurrent: { viewer.accepts($0) && visible },
                onAction: { received, action in
                    #expect(received == token)
                    forwarded.append(action)
                },
            )
            .send
        }

        let retired = capture()
        let firstVisit = viewer.panelGeneration
        viewer.setPanel(nil)
        viewer.setPanel(.actions)
        #expect(viewer.token == token)
        #expect(viewer.panelGeneration != firstVisit && viewer.accepts(token))
        retired(.removeFromAlbumTapped)
        #expect(forwarded.isEmpty, "Retired panel forwarded Remove")

        let current = capture()
        visible = false
        #expect(VaultShellView.isCurrentPanel(viewer: viewer, token: token, generation: viewer.panelGeneration))
        current(.removeFromAlbumTapped)
        #expect(forwarded.isEmpty, "Hidden Viewer forwarded Remove")

        visible = true
        current(.removeFromAlbumTapped)
        #expect(forwarded == [.removeFromAlbumTapped])
    }

    @Test("Top-level destinations and navigation-presented settings are independently controllable")
    @MainActor
    func navigationStateTracksTabsAndSettings() async {
        let store = TestStore(initialState: VaultShellFeature.State()) {
            VaultShellFeature()
        }

        await store.send(.tabSelected(.collections)) {
            $0.selectedTab = .collections
        }
        await store.send(.tabSelected(.browser)) {
            $0.selectedTab = .browser
        }
        await store.send(.settingsTapped) {
            $0.settingsPresented = true
        }
        await store.send(.settingsDismissed) {
            $0.settingsPresented = false
        }
    }

    @Test("Browser-originated Settings requests present authenticated settings")
    @MainActor
    func browserSettingsRequestPresentsAuthenticatedSettings() async {
        let store = TestStore(initialState: VaultShellFeature.State(selectedTab: .browser)) {
            VaultShellFeature()
        }

        await store.send(.browser(.settingsTapped)) {
            $0.settingsPresented = true
        }
    }

    @Test("Leaving Browser deactivates its transient presentation state")
    @MainActor
    func leavingBrowserDeactivatesTransientPresentation() async {
        let store = TestStore(initialState: VaultShellFeature.State(selectedTab: .browser)) {
            VaultShellFeature()
        }

        await store.send(.tabSelected(.library)) {
            $0.selectedTab = .library
        }
        await store.receive(.browser(.topLevelDeselected))
    }

    @Test("A locked shell rejects private navigation and settings actions")
    @MainActor
    func lockedShellRejectsNavigationAndSettings() async {
        var state = VaultShellFeature.State(isSessionLocked: true)
        state.library.isSessionLocked = true
        state.browser.isSessionLocked = true
        let store = TestStore(initialState: state) {
            VaultShellFeature()
        }

        await store.send(.tabSelected(.browser))
        await store.send(.settingsTapped)
        await store.send(.browser(.settingsTapped))

        #expect(store.state.isSessionLocked)
        #expect(store.state.selectedTab == .library)
        #expect(!store.state.settingsPresented)
    }

    @Test
    @MainActor
    func `a panel callback cannot submit after the same viewer opens its next panel`() async throws {
        let session = CollectionSession(id: UUID(1))
        let asset = MediaAsset(
            id: UUID(2),
            kind: .stillImage,
            importedAt: Date(timeIntervalSince1970: 1_725_000_123),
            resources: [],
        )
        let otherAsset = MediaAsset(
            id: UUID(5),
            kind: .stillImage,
            importedAt: Date(timeIntervalSince1970: 1_725_000_067),
            resources: [],
        )
        let albumID = UUID(3)
        let firstAlbumID = UUID(6)
        let fixedDate = Date(timeIntervalSince1970: 1_725_000_456)
        var contents = AlbumContents()
        contents.albums = [
            Album(id: firstAlbumID, name: "Weekend", createdAt: fixedDate),
            Album(id: albumID, name: "Road Trip", createdAt: fixedDate),
        ]
        contents.memberships = [AlbumMembership(albumID: albumID, assetID: otherAsset.id, addedAt: fixedDate)]
        let projection = CollectionProjection(
            library: .init(assets: [otherAsset, asset]),
            contents: contents,
            revision: 7,
        )
        let completions = AsyncStream<UInt64>.makeStream(bufferingPolicy: .unbounded)
        let applied = CollectionCommandWitness()
        var initialState = VaultShellFeature.State(
            collections: MediaCollectionsFeature.State(session: session, projection: projection),
        )
        var viewer = MediaViewerState(
            id: UUID(4),
            entry: MediaViewerEntry(
                destination: .library,
                session: session,
                anchor: MediaGridScrollAnchor(assetID: asset.id, screenY: 48, orderedIDs: [asset.id]),
            ),
        )
        viewer.setPanel(.info)
        initialState.viewer = viewer
        var client = MediaLibraryClient.testValue
        client.collections.currentSession = { session }
        client.collections.revision = { projection.revision }
        client.collections.apply = { command, _, _ in
            await applied.record(command)
        }
        let store = Store(initialState: initialState) {
            Reduce<VaultShellFeature.State, VaultShellFeature.Action> { _, action in
                if case let .collections(.editCompleted(_, editID, _)) = action {
                    completions.continuation.yield(editID)
                }
                return .none
            }
            VaultShellFeature()
        } withDependencies: {
            $0.mediaLibrary = client
            $0.date.now = fixedDate
            $0.uuid = .incrementing
        }
        let callbacks = { (viewer: MediaViewerState) in
            MediaViewerView.makePanelCallbacks(
                viewer: viewer,
                isCurrentPanel: { token, generation in
                    VaultShellView.isCurrentPanel(
                        viewer: store.viewer,
                        token: token,
                        generation: generation,
                    )
                },
                isCurrent: { store.viewer?.accepts($0) == true && !store.isViewerConcealed },
                onAction: { store.send(.viewer($0, $1)) },
            )
        }

        let viewerID = viewer.id
        let token = viewer.token
        let selectedAssetID = viewer.currentID
        #expect(MediaViewerView.dateAddedText(for: selectedAssetID, in: projection.library.assets)
            == asset.importedAt.formatted())
        #expect(MediaViewerView.dateAddedText(for: selectedAssetID, in: projection.library.assets)
            != otherAsset.importedAt.formatted())
        let firstInfoVisit = callbacks(viewer)
        #expect(firstInfoVisit.canSubmit)
        firstInfoVisit.send(.panelChanged(nil))
        #expect(store.viewer?.panel == nil)

        let afterFirstInfo = try #require(store.viewer)
        callbacks(afterFirstInfo).send(.panelChanged(.actions))
        let firstActionsVisit = try #require(store.viewer)
        callbacks(firstActionsVisit).send(.panelChanged(.info))
        let secondInfoVisit = try callbacks(#require(store.viewer))
        #expect(store.viewer?.id == viewerID)
        #expect(store.viewer?.token == token)
        #expect(store.viewer?.entry.session == session)
        #expect(store.viewer?.currentID == selectedAssetID)
        #expect(store.viewer?.panel == .info)
        #expect(secondInfoVisit.token == firstInfoVisit.token)
        #expect(secondInfoVisit.generation != firstInfoVisit.generation)
        #expect(!firstInfoVisit.canSubmit)
        #expect(secondInfoVisit.canSubmit)

        firstInfoVisit.send(.panelChanged(.actions))
        firstInfoVisit.send(.panelChanged(nil))
        #expect(store.viewer?.panel == .info)
        secondInfoVisit.send(.panelChanged(nil))
        #expect(store.viewer?.panel == nil)

        try callbacks(#require(store.viewer)).send(.panelChanged(.actions))
        let firstEditorActions = try #require(store.viewer)
        callbacks(firstEditorActions).send(.panelChanged(.addToAlbum))
        let firstEditorVisit = try callbacks(#require(store.viewer))
        let authority = CollectionEditAuthority(
            session: session,
            revision: projection.revision,
            readID: store.collections.readID,
        )
        let addToAlbumViewer = try #require(store.viewer)
        let route = MediaViewerView.addToAlbumRoute(for: addToAlbumViewer, authority: authority)
        #expect(route.purpose == .addToAlbum([selectedAssetID]))
        #expect(route.purpose != .addToAlbum([otherAsset.id]))
        var draft = AlbumEditorDraft(purpose: route.purpose, authority: route.authority)
        let collectionsStore = store.scope(state: \.collections, action: \.collections)

        firstEditorVisit.send(.panelChanged(nil))
        try callbacks(#require(store.viewer)).send(.panelChanged(.actions))
        let secondEditorActions = try #require(store.viewer)
        callbacks(secondEditorActions).send(.panelChanged(.addToAlbum))
        let secondEditorVisit = try callbacks(#require(store.viewer))
        #expect(store.viewer?.id == viewerID)
        #expect(store.viewer?.token == token)
        #expect(store.viewer?.entry.session == session)
        #expect(store.viewer?.currentID == selectedAssetID)
        #expect(store.viewer?.panel == .addToAlbum)
        #expect(secondEditorVisit.token == firstEditorVisit.token)
        #expect(secondEditorVisit.generation != firstEditorVisit.generation)
        #expect(!firstEditorVisit.canSubmit)
        #expect(secondEditorVisit.canSubmit)

        let command = CollectionCommand.add(albumID: albumID, assetIDs: [selectedAssetID], date: fixedDate)
        #expect(AlbumEditorDraft.addToAlbumCommand(purpose: route.purpose, albumID: albumID, date: fixedDate)
            == command)
        #expect(AlbumEditorDraft.addToAlbumCommand(
            purpose: .addToAlbum([otherAsset.id]),
            albumID: albumID,
            date: fixedDate,
        ) != command)
        #expect(AlbumEditorDraft.addToAlbumCommand(purpose: route.purpose, albumID: firstAlbumID, date: fixedDate)
            != command)
        firstEditorVisit.send(.panelChanged(nil))
        draft.submitAddToAlbum(
            albumID: albumID,
            date: fixedDate,
            authority: authority,
            isPanelCurrent: { firstEditorVisit.canSubmit },
            store: collectionsStore,
        )
        #expect(store.viewer?.panel == .addToAlbum)
        #expect(store.collections.editID == 0)
        #expect(draft.submittedID == nil)
        #expect(!draft.rejected)
        #expect(await applied.commands().isEmpty)

        draft.submitAddToAlbum(
            albumID: albumID,
            date: fixedDate,
            authority: authority,
            isPanelCurrent: { secondEditorVisit.canSubmit },
            store: collectionsStore,
        )
        #expect(store.collections.editID == 1)
        #expect(draft.submittedID == 1)
        var receivedCompletions = completions.stream.makeAsyncIterator()
        #expect(await receivedCompletions.next() == 1)
        let submittedCommands = await applied.commands()
        #expect(
            submittedCommands == [command],
            "The production editor must target the chosen Road Trip album and its captured Viewer asset",
        )
        #expect(!store.collections.editFailed)

        secondEditorVisit.send(.panelChanged(nil))
        let finishedViewer = try #require(store.viewer)
        await store.send(.viewer(finishedViewer.token, .dismissed))
        await store.send(.tabSelected(.collections))
        let albumEntry = MediaViewerEntry(
            destination: .album(albumID),
            session: session,
            anchor: MediaGridScrollAnchor(assetID: otherAsset.id, screenY: 48, orderedIDs: [otherAsset.id]),
        )
        await store.send(.viewerOpened(albumEntry))
        let albumViewer = try #require(store.viewer)
        #expect(albumViewer.currentID == otherAsset.id)
        #expect(albumViewer.entry.destination == .album(albumID))
        let retiredAlbumVisit = callbacks(albumViewer)
        retiredAlbumVisit.send(.panelChanged(.actions))
        let liveAlbumVisit = try callbacks(#require(store.viewer))
        #expect(!retiredAlbumVisit.canSubmit)
        #expect(liveAlbumVisit.canSubmit)
        retiredAlbumVisit.send(.removeFromAlbumTapped)
        #expect(store.collections.editID == 1)
        #expect(store.viewer?.panel == .actions)

        let removeCommand = CollectionCommand.remove(albumID: albumID, assetIDs: [otherAsset.id])
        liveAlbumVisit.send(.removeFromAlbumTapped)
        #expect(store.viewer?.panel == nil)
        #expect(store.collections.editID == 2)
        #expect(await receivedCompletions.next() == 2)
        #expect(await applied.commands() == [command, removeCommand])
        #expect(!store.collections.editFailed)
    }
}

private actor CollectionCommandWitness {
    private var recorded: [CollectionCommand] = []

    func record(_ command: CollectionCommand) {
        recorded.append(command)
    }

    func commands() -> [CollectionCommand] {
        recorded
    }
}
