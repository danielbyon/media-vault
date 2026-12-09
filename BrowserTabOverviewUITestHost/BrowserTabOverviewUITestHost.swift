//
//  BrowserTabOverviewUITestHost.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import AppFeature
import CalculatorFeature
import Combine
import ComposableArchitecture
import CoreFoundation
import CoreGraphics
import Dependencies
import Entitlement
import Foundation
import ObjectiveC
import Observation
import QuartzCore
import SwiftUI
import UIKit
import VaultFeature
@testable import BrowserFeature
@testable import MediaLibrary

@main
struct BrowserTabOverviewUITestHost: App {
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("--calculator-basic") {
                CalculatorUITestHostView()
                    .environment(\.horizontalSizeClass, .regular)
            } else if ProcessInfo.processInfo.arguments.contains("--library-quota-review") {
                LibraryQuotaReviewUITestHostView()
                    .environment(\.horizontalSizeClass, .compact)
            } else if ProcessInfo.processInfo.arguments.contains("--library-organization") {
                LibraryOrganizationUITestHostView()
                    .environment(\.horizontalSizeClass, .compact)
            } else if ProcessInfo.processInfo.arguments.contains("--vault-lock-control") {
                VaultLockControlUITestHostView()
                    .environment(\.horizontalSizeClass, .compact)
            } else if let configuration = ShowTabsPlacementConfiguration.current {
                ShowTabsPlacementHostView(configuration: configuration)
                    .environment(\.horizontalSizeClass, configuration.sizeClass.value)
            } else {
                BrowserTabOverviewUITestHostView()
                    .environment(\.horizontalSizeClass, .compact)
            }
        }
    }
}

/// Shows the production Library quota notice in a controlled UI-test state.
@MainActor
private struct LibraryQuotaReviewUITestHostView: View {
    private let store: StoreOf<MediaLibraryFeature>

    init() {
        let assets = Self.quotaAssets
        let isRevoked = ProcessInfo.processInfo.arguments.contains("--library-revoked")
        var state = MediaLibraryFeature.State(assets: assets)
        state.error = .assetLimitReached
        state.entitlementStatus = isRevoked ? .refreshing : .available
        let mediaLibrary = MediaLibraryClient(
            loadAssets: { assets },
            importFile: { _ in throw MediaImportError.persistenceFailed },
            resourceData: { _ in throw MediaLibraryStoreError.unavailable },
        )
        store = withDependencies {
            $0.mediaLibrary = mediaLibrary
        } operation: {
            Store(initialState: state) {
                MediaLibraryFeature()
            }
        }
        if isRevoked {
            store.send(.entitlementStateLoaded(generation: 0, result: .success(.revoked)))
        }
    }

    var body: some View {
        MediaLibraryView(store: store)
    }

    private static var quotaAssets: [MediaAsset] {
        (0 ..< MediaLibraryQuota.freeLogicalAssetLimit).map { index in
            let assetID = requiredUUID(100 + index * 2)
            let resourceID = requiredUUID(101 + index * 2)
            let resource = MediaResource(
                id: resourceID,
                role: .original,
                relativePath: resourceID.uuidString.lowercased(),
                sourceFilename: "quota-item-\(index + 1).png",
                sourceUTI: "public.png",
                byteCount: 1,
                sha256: String(repeating: "0", count: 64),
            )
            return MediaAsset(
                id: assetID,
                kind: .stillImage,
                importedAt: Date(timeIntervalSince1970: 1_725_000_000 + Double(index)),
                resources: [resource],
            )
        }
    }

    private static func requiredUUID(_ suffix: Int) -> UUID {
        guard let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", suffix)) else {
            preconditionFailure("Invalid deterministic quota fixture identifier")
        }

        return id
    }
}

/// Presents production Library and Collections controls with deterministic organization commands.
@MainActor
private struct LibraryOrganizationUITestHostView: View {
    @State
    private var commandLog: LibraryOrganizationCommandLog
    private let sessionForPreferenceLoad: CollectionSession
    private let viewerClient: MediaLibraryClient
    private let shellStore: StoreOf<VaultShellFeature>?
    private let queueAlertDuringViewer: Bool
    private let preferenceLoadFailureEnabled: Bool
    private let preferenceSaveFailureEnabled: Bool
    private let libraryStore: StoreOf<MediaLibraryFeature>
    private let collectionsStore: StoreOf<MediaCollectionsFeature>

    init() {
        let launchArguments = ProcessInfo.processInfo.arguments
        let failPreferenceLoad = launchArguments.contains("--grid-preference-load-failure")
        let showViewer = launchArguments.contains("--media-viewer")
        queueAlertDuringViewer = launchArguments.contains("--viewer-queued-alert")
        let failPreferenceSave = launchArguments.contains("--grid-preference-save-failure") || queueAlertDuringViewer
        let showQueuedPreferenceAlerts = launchArguments.contains("--grid-preference-queued-alerts")
        preferenceLoadFailureEnabled = failPreferenceLoad
        preferenceSaveFailureEnabled = failPreferenceSave
        let mediaAssets = Self.assets
        let session = CollectionSession(id: Self.requiredUUID(1))
        let roadTrip = Album(id: Self.requiredUUID(2), name: "Road Trip", createdAt: Self.fixtureDate)
        let weekend = Album(id: Self.requiredUUID(3), name: "Weekend", createdAt: Self.fixtureDate)
        var contents = AlbumContents()
        contents.albums = [roadTrip, weekend]
        contents.favoriteIDs = [Self.requiredUUID(5)]
        contents.memberships = [AlbumMembership(
            albumID: roadTrip.id,
            assetID: Self.requiredUUID(6),
            addedAt: Self.fixtureDate,
        )]
        let projection = CollectionProjection(
            library: MediaLibrarySnapshot(assets: mediaAssets),
            contents: contents,
            revision: 1,
        )
        let log = LibraryOrganizationCommandLog(assets: mediaAssets, albums: [roadTrip, weekend])
        _commandLog = State(initialValue: log)
        sessionForPreferenceLoad = session
        var collectionState = MediaCollectionsFeature.State(session: session, projection: projection)
        if showQueuedPreferenceAlerts {
            collectionState.pendingGridPreferencesSaveAlerts = [
                GridPreferencesSaveAlert(destination: .library, version: 1),
                GridPreferencesSaveAlert(destination: .favorites, version: 2),
            ]
        }

        var mediaLibrary = MediaLibraryClient.testValue
        if failPreferenceLoad || failPreferenceSave {
            mediaLibrary.gridPreferences = MediaGridPreferencesClient(
                isEnabled: true,
                beginSession: { 1 },
                endSession: { _ in },
                load: { _ in
                    if failPreferenceLoad {
                        throw MediaGridPreferencesError.unavailable
                    }
                    return [:]
                },
                save: { _, _, _, _ in
                    if failPreferenceSave {
                        throw MediaGridPreferencesError.writeFailed
                    }
                    return true
                },
                prune: { _, _, _ in true },
                clearAll: {},
            )
        }
        mediaLibrary.loadAssets = { mediaAssets }
        let image = Self.fixtureImage
        mediaLibrary.resourceData = { _ in image }
        mediaLibrary.collections = MediaCollectionsClient(
            beginSession: { session },
            endSession: {},
            currentSession: { session },
            load: { _ in projection },
            apply: { command, _, _ in await log.record(command) },
            changes: { _ in
                AsyncStream { continuation in
                    continuation.yield(1)
                }
            },
            revision: { 1 },
        )

        libraryStore = withDependencies {
            $0.mediaLibrary = mediaLibrary
        } operation: {
            Store(initialState: MediaLibraryFeature.State(assets: mediaAssets)) {
                MediaLibraryFeature()
            }
        }
        viewerClient = mediaLibrary
        shellStore = showViewer
            ? withDependencies {
                $0.mediaLibrary = mediaLibrary
            } operation
            : {
                Store(initialState: VaultShellFeature.State(
                    library: .init(assets: mediaAssets),
                    collections: collectionState,
                )) { VaultShellFeature() }
            }: nil
        collectionsStore = withDependencies {
            $0.mediaLibrary = mediaLibrary
        } operation: {
            Store(initialState: collectionState) {
                MediaCollectionsFeature()
            }
        }
    }

    var body: some View {
        Group {
            if let shellStore {
                VaultShellView(
                    store: shellStore,
                    sessionSettings: .init(),
                    viewerClient: viewerClient,
                    onLock: {},
                    onEmergencyLockGesture: { _, _ in },
                    onSessionSettingsChanged: { _ in },
                )
                .overlay(alignment: .topLeading) {
                    if ProcessInfo.processInfo.arguments.contains("--observe-viewer-dismissal"),
                       shellStore.viewer != nil {
                        ViewerDismissalEvidenceOverlay(store: shellStore)
                            .frame(width: 1, height: 1)
                            .allowsHitTesting(false)
                    }
                }
                .task(id: shellStore.viewer?.id) {
                    guard queueAlertDuringViewer, shellStore.viewer != nil else {
                        return
                    }

                    await queueViewerAlert(in: shellStore)
                }
            } else {
                standaloneLibrary
            }
        }
        .overlay(alignment: .topLeading) {
            Text(verbatim: commandLog.summary.isEmpty ? "ready" : commandLog.summary)
                .font(.system(size: 1))
                .accessibilityIdentifier("organization-command-log")
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
        }
    }

    private var standaloneLibrary: some View {
        TabView {
            NavigationStack {
                MediaLibraryView(store: libraryStore, collections: collectionsStore, onLock: {})
                    .navigationTitle("Library")
            }
            .tabItem { Label("Library", systemImage: "photo.on.rectangle") }

            NavigationStack {
                MediaCollectionsView(store: collectionsStore, onLock: {})
                    .navigationTitle("Collections")
            }
            .tabItem { Label("Collections", systemImage: "rectangle.stack") }
        }
        .task {
            guard preferenceLoadFailureEnabled || preferenceSaveFailureEnabled else {
                return
            }

            let result: Result<[MediaGridDestination: MediaGridPreferences], MediaGridPreferencesError> =
                preferenceLoadFailureEnabled ? .failure(.unavailable) : .success([:])

            await collectionsStore.send(.gridPreferencesLoaded(
                sessionForPreferenceLoad,
                loadID: 0,
                epoch: 1,
                result: result,
            ))
            .finish()
        }
    }

    private func queueViewerAlert(in store: StoreOf<VaultShellFeature>) async {
        await store.send(.collections(.gridPreferencesLoaded(
            sessionForPreferenceLoad,
            loadID: 0,
            epoch: 1,
            result: .success([:]),
        )))
        .finish()
        await store.send(.collections(.gridPreferenceChanged(
            sessionForPreferenceLoad,
            destination: .library,
            preferences: MediaGridPreferences.defaults(for: .library).updatingDensity(to: .compact),
        )))
        .finish()
    }

    private static let fixtureImage: Data = UIGraphicsImageRenderer(size: CGSize(width: 1_000, height: 700))
        .pngData { renderer in
            UIColor.systemTeal.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 1_000, height: 700))
            UIColor.systemOrange.setFill()
            renderer.fill(CGRect(x: 270, y: 120, width: 460, height: 460))
        }

    private static var fixtureDate: Date {
        Date(timeIntervalSince1970: 1_725_000_000)
    }

    private static var assets: [MediaAsset] {
        [
            asset(id: 4, filename: "library-action-item.png"),
            asset(id: 5, filename: "favorite-action-item.png"),
            asset(id: 6, filename: "album-action-item.png"),
        ]
    }

    private static func asset(id: Int, filename: String) -> MediaAsset {
        let assetID = requiredUUID(id)
        let resourceID = requiredUUID(id + 10)
        let resource = MediaResource(
            id: resourceID,
            role: .original,
            relativePath: resourceID.uuidString.lowercased(),
            sourceFilename: filename,
            sourceUTI: "public.png",
            byteCount: Int64(fixtureImage.count),
            sha256: String(repeating: "0", count: 64),
        )
        return MediaAsset(id: assetID, kind: .stillImage, importedAt: fixtureDate, resources: [resource])
    }

    private static func requiredUUID(_ suffix: Int) -> UUID {
        guard let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", suffix)) else {
            preconditionFailure("Invalid deterministic organization fixture identifier")
        }

        return id
    }
}

/// Records the exact organization command submitted by a visible UI control.
/// Publishes the native viewer's dismissal evidence only in the opted-in UI test host.
private struct ViewerDismissalEvidenceOverlay: UIViewRepresentable {
    let store: StoreOf<VaultShellFeature>

    func makeUIView(context _: Context) -> ViewerDismissalObservationView {
        ViewerDismissalObservationView { store.viewer }
    }

    func updateUIView(_: ViewerDismissalObservationView, context _: Context) {}

    static func dismantleUIView(_ view: ViewerDismissalObservationView, coordinator _: ()) {
        view.stop()
    }
}

@MainActor
private final class ViewerDismissalObservationView: UIView {
    private struct Geometry: Equatable {
        let pager: CGRect
        let image: CGRect

        var description: String {
            "pager \(NSCoder.string(for: pager)), image \(NSCoder.string(for: image))"
        }
    }

    private struct Identity: Equatable {
        let token: MediaViewerToken
        let asset: UUID
        let pager: ObjectIdentifier
        let cell: ObjectIdentifier
        let image: ObjectIdentifier
    }

    private enum Phase: String {
        case waiting
        case zoomed
        case fit
        case recognized
        case displaced
        case reset
        case invalid
    }

    @MainActor
    private final class DisplayTarget: NSObject {
        weak var observer: ViewerDismissalObservationView?

        @objc
        func sample(_ link: CADisplayLink) {
            observer?.sample(timestamp: link.timestamp)
        }
    }

    private let viewer: () -> MediaViewerState?
    private var displayLink: CADisplayLink?
    private weak var pan: UIPanGestureRecognizer?
    private var identity: Identity?
    private var epoch = UUID()
    private var phase = Phase.waiting
    private var previousStableSample: Geometry?
    private var baseline: Geometry?
    private var displacement: Geometry?
    private var displacementTime: CFTimeInterval?
    private var interactionEnded = false

    init(viewer: @escaping () -> MediaViewerState?) {
        self.viewer = viewer
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "viewer-dismissal-evidence"
        accessibilityTraits = .staticText
        accessibilityLabel = Phase.waiting.rawValue
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("The dismissal probe is constructed by the UI test host")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        stop()
        guard window != nil else {
            return
        }

        let target = DisplayTarget()
        target.observer = self
        let link = CADisplayLink(target: target, selector: #selector(DisplayTarget.sample(_:)))
        // Common modes include the run loop mode used while UIKit tracks a gesture.
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        invalidateObservation()
    }

    private func invalidateObservation() {
        pan?.removeTarget(self, action: #selector(panChanged(_:)))
        pan = nil
        identity = nil
        resetEpoch()
        publish(.invalid)
    }

    private func resetEpoch() {
        epoch = UUID()
        previousStableSample = nil
        baseline = nil
        displacement = nil
        displacementTime = nil
        interactionEnded = false
    }

    private func publish(_ phase: Phase, detail: String = "") {
        self.phase = phase
        let label = "\(phase.rawValue)|\(epoch.uuidString)|\(detail)"
        if accessibilityLabel != label {
            accessibilityLabel = label
        }
    }

    private func sample(timestamp: CFTimeInterval) {
        guard let window, let selection = viewer(),
              let target = resolveViewer(in: window, asset: selection.currentID)
        else {
            if identity != nil {
                invalidateObservation()
            }
            return
        }

        let (pager, cell, scroll, image, gesture) = target
        let current = Identity(
            token: selection.token,
            asset: selection.currentID,
            pager: ObjectIdentifier(pager),
            cell: ObjectIdentifier(cell),
            image: ObjectIdentifier(image),
        )
        if identity != current || pan !== gesture {
            invalidateObservation()
            identity = current
            pan = gesture
            gesture.addTarget(self, action: #selector(panChanged(_:)))
            publish(.waiting)
        }
        guard let pagerRect = presentationRect(of: pager, in: window),
              let imageRect = presentationRect(of: image, in: window)
        else {
            if baseline != nil {
                invalidateObservation()
            }
            previousStableSample = nil
            return
        }

        let geometry = Geometry(pager: pagerRect, image: imageRect)
        let panIsActive = gesture.state == .began || gesture.state == .changed
        let idle = !panIsActive && !pager.isTracking && !pager.isDragging && !pager.isDecelerating
            && !scroll.isTracking && !scroll.isDragging && !scroll.isDecelerating
            && !scroll.isZooming && !scroll.isZoomAnimating && !scroll.isZoomBouncing
        let settled = idle && geometry == previousStableSample
        previousStableSample = idle ? geometry : nil

        switch phase {
        case .waiting,
             .zoomed,
             .fit,
             .reset:
            observeFit(geometry, cell: cell, idle: idle, settled: settled, timestamp: timestamp)
        case .recognized,
             .displaced:
            observeDismissal(
                geometry,
                atFit: cell.isAtFit,
                settled: settled,
                panIsActive: panIsActive,
                timestamp: timestamp,
            )
        case .invalid:
            break
        }
    }

    private func observeFit(
        _ geometry: Geometry,
        cell: MediaViewerPageCell,
        idle: Bool,
        settled: Bool,
        timestamp: CFTimeInterval,
    ) {
        if let baseline {
            guard !cell.isAtFit || geometry != baseline else {
                return
            }

            resetEpoch()
            publish(.waiting)
        }
        if settled, cell.isAtFit {
            baseline = geometry
            publish(.fit, detail: "\(geometry.description), display time \(timestamp)")
        } else if idle, !cell.isAtFit, phase != .zoomed {
            resetEpoch()
            publish(.zoomed, detail: "zoom scale \(cell.zoomScale), display time \(timestamp)")
        }
    }

    private func observeDismissal(
        _ geometry: Geometry,
        atFit: Bool,
        settled: Bool,
        panIsActive: Bool,
        timestamp: CFTimeInterval,
    ) {
        guard let baseline else {
            return
        }

        if displacement == nil, geometry.pager.minY > baseline.pager.minY,
           geometry.image.minY > baseline.image.minY {
            displacement = geometry
            displacementTime = timestamp
            publish(.displaced, detail: "\(geometry.description), display time \(timestamp)")
        }

        // UIKit may reset its recognizer before the next display sample.
        interactionEnded = interactionEnded || !panIsActive
        if interactionEnded, settled, atFit, geometry == baseline,
           let displacement, let displacementTime {
            publish(.reset, detail: """
            displaced \(displacement.description), display time \(displacementTime),             reset \(geometry.description), display time \(timestamp)
            """)
        }
    }

    @objc
    private func panChanged(_ gesture: UIPanGestureRecognizer) {
        guard gesture === pan else {
            return
        }

        switch gesture.state {
        case .began:
            if phase == .fit, let identity, let selection = viewer(),
               identity.token == selection.token, identity.asset == selection.currentID {
                interactionEnded = false
                previousStableSample = nil
                publish(.recognized)
            } else {
                invalidateObservation()
            }
        case .ended,
             .cancelled,
             .failed:
            interactionEnded = true
        default:
            break
        }
    }

    private func resolveViewer(
        in window: UIWindow,
        asset: UUID,
    ) -> (UICollectionView, MediaViewerPageCell, UIScrollView, UIImageView, UIPanGestureRecognizer)? {
        let pagers = descendants(of: window).compactMap { view -> UICollectionView? in
            guard let controller = view.next as? MediaViewerPagerController,
                  controller.viewIfLoaded === view else {
                return nil
            }

            return view as? UICollectionView
        }
        guard pagers.count == 1, let pager = pagers.first else {
            return nil
        }

        let cells = pager.visibleCells.compactMap { $0 as? MediaViewerPageCell }.filter { $0.assetID == asset }
        guard cells.count == 1, let cell = cells.first, cell.hasImage else {
            return nil
        }

        let images = descendants(of: cell.contentView)
            .compactMap { $0 as? UIImageView }
            .filter { $0.accessibilityIdentifier == "media-viewer.image" }
        guard images.count == 1, let image = images.first, let scroll = image.superview as? UIScrollView
        else {
            return nil
        }

        let pans = (pager.gestureRecognizers ?? [])
            .compactMap { $0 as? UIPanGestureRecognizer }
            .filter { $0 !== pager.panGestureRecognizer && $0.delegate === pager.next }
        guard pans.count == 1, let dismissPan = pans.first else {
            return nil
        }

        return (pager, cell, scroll, image, dismissPan)
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func presentationRect(of view: UIView, in window: UIWindow) -> CGRect? {
        guard view.window === window, let layer = view.layer.presentation() else {
            return nil
        }

        // Use the window from the same presentation tree to include every animated ancestor.
        var ancestor = layer.superlayer
        while let candidate = ancestor {
            if candidate.model() === window.layer {
                let rect = layer.convert(layer.bounds, to: candidate)
                let components = [rect.minX, rect.minY, rect.width, rect.height]
                return !rect.isEmpty && components.allSatisfy(\.isFinite) ? rect : nil
            }
            ancestor = candidate.superlayer
        }
        return nil
    }
}

@Observable
@MainActor
private final class LibraryOrganizationCommandLog {
    private let assetNames: [UUID: String]
    private let albumNames: [UUID: String]
    private(set) var commands: [String] = []

    var summary: String {
        commands.joined(separator: "|")
    }

    init(assets: [MediaAsset], albums: [Album]) {
        assetNames = Dictionary(uniqueKeysWithValues: assets.map { asset in
            (asset.id, asset.resources.first?.sourceFilename ?? "Library item")
        })
        albumNames = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0.name) })
    }

    func record(_ command: CollectionCommand) {
        switch command {
        case let .setFavorite(assetID, value):
            commands.append("favorite:\(assetNames[assetID] ?? "unknown"):\(value)")
        case let .add(albumID, assetIDs, _):
            commands.append("add:\(albumNames[albumID] ?? "unknown"):\(names(for: assetIDs))")
        case let .remove(albumID, assetIDs):
            commands.append("remove:\(albumNames[albumID] ?? "unknown"):\(names(for: assetIDs))")
        case let .create(_, name, assetIDs, _):
            commands.append("create:\(name):\(names(for: assetIDs))")
        case let .delete(albumID):
            commands.append("delete:\(albumNames[albumID] ?? "unknown")")
        }
    }

    private func names(for assetIDs: Set<UUID>) -> String {
        assetIDs.compactMap { assetNames[$0] }.sorted().joined(separator: ",")
    }
}

/// Hosts the production authenticated root with isolated, inert Browser dependencies.
@MainActor
private struct VaultLockControlUITestHostView: View {
    @State
    private var store: StoreOf<RootFeature>
    @Environment(\.scenePhase)
    private var scenePhase

    init() {
        let destinationArgument = ProcessInfo.processInfo
            .arguments
            .first(where: { $0.hasPrefix("--vault-lock-destination=") })?
            .replacing("--vault-lock-destination=", with: "")
        var initialVaultState = VaultFeature.State(phase: .authenticated)
        switch destinationArgument {
        case "collections":
            initialVaultState.shell.selectedTab = .collections
        case "browser-start":
            initialVaultState.shell.selectedTab = .browser
            let selectedTabID = initialVaultState.shell.browser.selectedTabID
            initialVaultState.shell.browser.tabs = [.startPage(id: selectedTabID)]
            initialVaultState.shell.browser.presentation = .browsing
        case "browser-navigation":
            initialVaultState.shell.selectedTab = .browser
            let selectedTabID = initialVaultState.shell.browser.selectedTabID
            if let url = URL(string: "https://example.com") {
                var webTab = BrowserTab.web(id: selectedTabID, url: url)
                webTab.metadata.committedURL = url
                initialVaultState.shell.browser.tabs = [webTab]
            }
            initialVaultState.shell.browser.presentation = .browsing
        case "tab-overview":
            initialVaultState.shell.selectedTab = .browser
            initialVaultState.shell.browser.presentation = .tabOverview
        default:
            initialVaultState.shell.selectedTab = .library
        }

        let vaultState = initialVaultState
        let rootStore = withDependencies {
            $0.vaultSessionSettings.load = { .init() }
            $0.vaultSessionSettings.save = { _ in }
            $0.vaultCredential.loadConfiguration = { nil }
            $0.calculatorPersistence.load = { nil }
            $0.calculatorPersistence.save = { _ in }
            $0.browserOpenTabsSession.load = { .missing }
            $0.browserSettings.load = { .init() }
            $0.browserLibrary.loadBookmarks = { [] }
            $0.browserLibrary.loadHistory = { [] }
            $0.browserClipboard.readHTTPURL = { nil }
            $0.browserWebKit = BrowserWebKitClient(
                execute: { _ in },
                events: { AsyncStream { $0.finish() } },
            )
        } operation: {
            RootComposition.makeStore(vault: vaultState)
        }
        _store = State(initialValue: rootStore)
    }

    var body: some View {
        RootView(store: store)
            .overlay(alignment: .topLeading) {
                Text(verbatim: "vault-phase:\(store.vault.phase)")
                    .font(.system(size: 1))
                    .accessibilityIdentifier("vault-lock-control.fixture-phase")
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .active:
                    store.send(.applicationPhaseChanged(.active))
                case .inactive:
                    store.send(.applicationPhaseChanged(.inactive))
                case .background:
                    store.send(.applicationPhaseChanged(.background))
                @unknown default:
                    store.send(.applicationPhaseChanged(.unknown))
                }
            }
    }
}

/// Presents the production calculator in isolation for focused accessibility and keyboard tests.
@MainActor
private struct CalculatorUITestHostView: View {
    private let store: StoreOf<CalculatorFeature>

    init() {
        var state = CalculatorFeature.State()
        if ProcessInfo.processInfo.arguments.contains("--calculator-seeded-history") {
            state.history = [
                CalculatorHistoryEntry(
                    id: UUID(),
                    expression: "2 + 2",
                    result: "4",
                    date: Date(timeIntervalSince1970: 0),
                ),
            ]
        }
        store = Store(initialState: state) {
            CalculatorFeature()
        }
    }

    var body: some View {
        CalculatorView(store: store, loadsPersistenceOnAppear: false)
    }
}

/// Hosts the production overview with deterministic tabs and a reducer-backed scroll anchor.
@MainActor
private struct BrowserTabOverviewUITestHostView: View {
    private let store: StoreOf<BrowserFeature>
    private let transitionRegistry: BrowserTabTransitionSurfaceRegistry
    @StateObject
    private var scrollPosition: BrowserTabOverviewScrollPosition
    @StateObject
    private var scrollVisibility = BrowserTabOverviewScrollVisibility()
    @State
    private var committedPositionCount = 0
    @AccessibilityFocusState
    private var accessibilityFocusedTabID: BrowserTabID?

    init() {
        let tabs = (0 ..< 40).map { _ in BrowserTab.startPage(id: BrowserTabID()) }
        let arguments = ProcessInfo.processInfo.arguments
        let startsAtLastTab = arguments.contains("--restore-last-tab")
            || arguments.contains("--reconcile-close-last-tab")
        let initialAnchor = startsAtLastTab ? tabs[tabs.count - 1].id : tabs[0].id
        var initialState = BrowserFeature.State(
            tabs: tabs,
            selectedTabID: initialAnchor,
            presentation: .tabOverview,
        )
        initialState.tabOverviewScrollPosition = initialAnchor

        store = Store(initialState: initialState) {
            BrowserFeature()
        }
        transitionRegistry = BrowserTabTransitionSurfaceRegistry()
        let restoredScrollPosition = BrowserTabOverviewScrollPosition()
        restoredScrollPosition.restore(with: initialAnchor, liveTabIDs: Set(tabs.map(\.id)))
        _scrollPosition = StateObject(wrappedValue: restoredScrollPosition)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("\(savedAnchorDescription)|commits-\(committedPositionCount)")
                .font(.caption)
                .accessibilityIdentifier("browser.tab-overview.saved-anchor")

            BrowserTabOverviewRestoreSettlementLabel(observation: scrollPosition.scrollObservation)

            BrowserTabOverviewView(
                store: store,
                transitionRegistry: transitionRegistry,
                previewAspectRatio: 4.0 / 3.0,
                reduceMotionEnabled: true,
                accessibilityFocusedTabID: $accessibilityFocusedTabID,
                onCommitScrollPosition: commitScrollPosition,
                onExitOverview: handleOverviewExit,
                scrollPosition: scrollPosition,
                scrollVisibility: scrollVisibility,
            )
        }
        .onChange(of: store.state.tabOverviewScrollPosition) { _, _ in
            BrowserView.synchronizeTabOverviewScrollPosition(store: store, adapter: scrollPosition)
        }
        .onChange(of: store.state.tabs.map(\.id)) { _, _ in
            BrowserView.synchronizeTabOverviewScrollPosition(store: store, adapter: scrollPosition)
        }
    }

    private var savedAnchorDescription: String {
        guard let savedAnchor = store.state.tabOverviewScrollPosition,
              let index = store.state.tabs.firstIndex(where: { $0.id == savedAnchor })
        else {
            return "anchor-missing"
        }

        return "anchor-\(index)"
    }

    /// Mirrors BrowserView's parent callback after the overview reports a stable scroll position.
    private func commitScrollPosition(_ position: BrowserTabID?) {
        guard BrowserView.commitTabOverviewScrollPosition(
            position,
            store: store,
            adapter: scrollPosition,
        ) else {
            return
        }

        committedPositionCount += 1
    }

    private func handleOverviewExit(
        _ position: BrowserTabID?,
        _ action: BrowserTabOverviewExitAction,
    ) {
        commitScrollPosition(position)
        if case let .closeTab(tabID) = action {
            store.send(.closeTab(tabID))
        }

        BrowserView.synchronizeTabOverviewScrollPosition(store: store, adapter: scrollPosition)
    }
}

/// Exposes the production scroll-state snapshot to UI-test synchronization.
@MainActor
private struct BrowserTabOverviewRestoreSettlementLabel: View {
    @ObservedObject
    var observation: BrowserTabOverviewScrollObservation

    var body: some View {
        Text(observation.state.isSettled ? "settled" : "scrolling")
            .accessibilityIdentifier("browser.tab-overview.programmatic-restore-state")
    }
}

private struct ShowTabsPlacementConfiguration {
    enum SizeClass: String {
        case compact
        case regular

        var value: UserInterfaceSizeClass {
            self == .compact ? .compact : .regular
        }
    }

    enum Fixture: String {
        case a = "A"
        case b = "B"
        case c = "C"

        var selectedIndex: Int {
            switch self {
            case .a:
                8
            case .b:
                0
            case .c:
                8
            }
        }

        var anchorIndex: Int {
            switch self {
            case .a:
                0
            case .b:
                12
            case .c:
                8
            }
        }
    }

    let fixture: Fixture
    let sizeClass: SizeClass

    static var current: Self? {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--show-tabs-placement") else {
            return nil
        }
        guard let value = argumentValue(
            prefix: "--show-tabs-placement-fixture=",
            in: arguments,
        ),
            let selectedFixture = Fixture(rawValue: value)
        else {
            return nil
        }

        let selectedSizeClass = argumentValue(
            prefix: "--show-tabs-placement-size-class=",
            in: arguments,
        ).flatMap(SizeClass.init(rawValue:)) ?? .regular

        return Self(fixture: selectedFixture, sizeClass: selectedSizeClass)
    }

    private static func argumentValue(prefix: String, in arguments: [String]) -> String? {
        arguments.first(where: { $0.hasPrefix(prefix) }).map {
            String($0.dropFirst(prefix.count))
        }
    }
}

/// Owns the stable fixture and observes the production transition branches for one UI-test launch.
@MainActor
private final class ShowTabsPlacementHostModel: ObservableObject {
    let store: StoreOf<BrowserFeature>
    let transitionCoordinator: BrowserTabTransitionUIKitCoordinator
    let scrollPosition: BrowserTabOverviewScrollPosition
    let scrollVisibility: BrowserTabOverviewScrollVisibility
    let status: ShowTabsPlacementStatus

    private let tabs: [BrowserTab]
    private let selectedTabID: BrowserTabID
    private let transitionRegistry: BrowserTabTransitionSurfaceRegistry

    init(configuration: ShowTabsPlacementConfiguration) {
        let initialTabs = (0 ..< 24).map { _ in BrowserTab.startPage(id: BrowserTabID()) }
        let initialSelectedTabID = initialTabs[configuration.fixture.selectedIndex].id
        let initialAnchorTabID = initialTabs[configuration.fixture.anchorIndex].id

        var state = BrowserFeature.State(
            tabs: initialTabs,
            selectedTabID: initialSelectedTabID,
        )
        state.profileLifecycle = .ready
        state.openTabsEntryLifecycle = .completed
        state.settings.preserveOpenTabs = false
        state.tabOverviewScrollPosition = initialAnchorTabID

        let initialScrollPosition = BrowserTabOverviewScrollPosition(
            persistedPosition: initialAnchorTabID,
        )
        let initialScrollVisibility = BrowserTabOverviewScrollVisibility()
        let initialStatus = ShowTabsPlacementStatus(
            fixture: configuration.fixture.rawValue,
            selectedIndex: configuration.fixture.selectedIndex,
            anchorIndex: configuration.fixture.anchorIndex,
            selectedTabID: initialSelectedTabID,
        )
        let diagnostics = BrowserTabTransitionDiagnostics(
            onExecution: { [weak initialStatus] execution in
                initialStatus?.record(execution: execution)
            },
            onAnimatorCreated: { [weak initialStatus] animator in
                initialStatus?.recordAnimatorCreated(animator)
            },
            onEvent: { [weak initialStatus] event in
                initialStatus?.record(event: event)
            },
        )
        let initialTransitionRegistry = BrowserTabTransitionSurfaceRegistry()
        let initialTransitionCoordinator = BrowserTabTransitionUIKitCoordinator(
            registry: initialTransitionRegistry,
            diagnostics: diagnostics,
        )

        tabs = initialTabs
        selectedTabID = initialSelectedTabID
        store = Store(initialState: state) {
            BrowserFeature()
        }
        transitionCoordinator = initialTransitionCoordinator
        scrollPosition = initialScrollPosition
        scrollVisibility = initialScrollVisibility
        status = initialStatus
        transitionRegistry = initialTransitionRegistry
    }

    func updateAnchor(_ anchor: BrowserTabID?) {
        status.updateAnchor(anchor.flatMap { tabID in
            tabs.firstIndex(where: { $0.id == tabID })
        })
    }

    func updateFullyVisibleTargetIDs(_ targetIDs: Set<BrowserTabID>) {
        status.updateContainment(
            targetIDs.contains(selectedTabID),
            scrollPhase: scrollPosition.scrollPhase,
        )
    }

    func updateRequestedTarget(_ target: BrowserTabID?) {
        let isSelectedTarget = target == selectedTabID
        status.updateRequestedTarget(isSelectedTarget)
        status.updateTransitionTarget(isSelectedTarget)
        status.updateLiveAnchor(scrollPosition.livePosition.flatMap { tabID in
            tabs.firstIndex(where: { $0.id == tabID })
        })
    }

    func refreshRegistryReadiness() {
        status.updateRegistryReadiness(
            transitionRegistry.isReady(for: .card(selectedTabID)),
        )
    }

    func updateScrollState(_ state: BrowserTabOverviewScrollState) {
        status.updateContainment(
            scrollVisibility.fullyVisibleTargetIDs.contains(selectedTabID),
            scrollPhase: state.phase,
        )
    }
}

/// Publishes only the scalar transition facts needed by the permanent UI regression.
@MainActor
private final class ShowTabsPlacementStatus: ObservableObject {
    struct Snapshot: Equatable {
        var fixture = ""
        var selected = 0
        var anchor: Int?
        var live: Int?
        var terminal = "pending"
        var execution = "none"
        var targetRequested = false
        var targetAttached = false
        var targetReady = false
        var targetContainedAtReady = false
        var readySettled = false
        var readyObservationCount = 0
        var readinessViolation = false
        var sawMissingDestination = false
        var sawPresentationUnavailable = false
        var animatorCreated = false
        var animatorCompleted = false
        var animatorCompletion = "pending"
        var scrollPhase = "idle"
        var targetContained = false
        var transitionActive = false
        var transitionRequestCount = 0
        var transitionReleaseCount = 0
        var transitionReleased = true
        var anchorChangeCount = 0
        var anchorMissing = false

        var label: String {
            [
                "fixture=\(fixture)",
                "selected=\(selected)",
                "anchor=\(anchor.map(String.init) ?? "nil")",
                "live=\(live.map(String.init) ?? "nil")",
                "terminal=\(terminal)",
                "execution=\(execution)",
                "targetRequested=\(targetRequested)",
                "targetAttached=\(targetAttached)",
                "targetReady=\(targetReady)",
                "targetContainedAtReady=\(targetContainedAtReady)",
                "readySettled=\(readySettled)",
                "readyObservationCount=\(readyObservationCount)",
                "readinessViolation=\(readinessViolation)",
                "sawMissingDestination=\(sawMissingDestination)",
                "sawPresentationUnavailable=\(sawPresentationUnavailable)",
                "animatorCreated=\(animatorCreated)",
                "animatorCompleted=\(animatorCompleted)",
                "animatorCompletion=\(animatorCompletion)",
                "scrollPhase=\(scrollPhase)",
                "targetContained=\(targetContained)",
                "transitionActive=\(transitionActive)",
                "transitionRequestCount=\(transitionRequestCount)",
                "transitionReleaseCount=\(transitionReleaseCount)",
                "transitionReleased=\(transitionReleased)",
                "anchorChangeCount=\(anchorChangeCount)",
                "anchorMissing=\(anchorMissing)",
            ].joined(separator: "|")
        }
    }

    @Published
    private(set) var snapshot: Snapshot

    private let selectedTabID: BrowserTabID

    init(
        fixture: String,
        selectedIndex: Int,
        anchorIndex: Int,
        selectedTabID: BrowserTabID,
    ) {
        self.selectedTabID = selectedTabID
        snapshot = Snapshot(
            fixture: fixture,
            selected: selectedIndex,
            anchor: anchorIndex,
        )
    }

    func record(execution: BrowserTabTransitionExecution) {
        mutate { snapshot in
            guard !snapshot.sawMissingDestination else {
                return
            }

            if case .missingDestination = execution {
                snapshot.sawMissingDestination = true
            }
            snapshot.execution =
                switch execution {
                case .geometry:
                    "geometry"
                case .reduceMotion:
                    "reduceMotion"
                case .missingSource:
                    "missingSource"
                case .missingDestination:
                    "missingDestination"
                case .aspectMismatch:
                    "aspectMismatch"
                }
        }
    }

    func record(event: BrowserTabTransitionEvent) {
        mutate { snapshot in
            switch event {
            case let .targetAttached(tabID):
                snapshot.targetAttached = tabID == selectedTabID
            case let .targetPresentationBlocked(tabID):
                if tabID == selectedTabID, !snapshot.sawPresentationUnavailable {
                    snapshot.terminal = "blocked"
                }
            case let .targetPresentationUnavailable(tabID):
                if tabID == selectedTabID {
                    snapshot.sawPresentationUnavailable = true
                    snapshot.terminal = "unavailable"
                }
            case let .targetPresentationReady(tabID):
                guard tabID == selectedTabID else {
                    return
                }

                captureReadinessIfNeeded(&snapshot)
            case .geometryAnimatorCreated:
                snapshot.animatorCreated = true
            case .destinationRevealed:
                if !snapshot.sawPresentationUnavailable {
                    snapshot.terminal = "revealed"
                }
            case .cloneRemoved:
                break
            }
        }
    }

    private func captureReadinessIfNeeded(_ snapshot: inout Snapshot) {
        guard !snapshot.targetReady else {
            return
        }

        snapshot.targetReady = true
        snapshot.readyObservationCount += 1
        snapshot.targetContainedAtReady = snapshot.targetContained
        snapshot.readySettled = snapshot.targetContained && snapshot.scrollPhase == "idle"
        if !snapshot.readySettled {
            snapshot.readinessViolation = true
        }
    }

    func recordAnimatorCreated(_ animator: UIViewPropertyAnimator) {
        mutate { $0.animatorCreated = true }
        animator.addCompletion { [weak self] position in
            Task { @MainActor [weak self] in
                self?.recordAnimatorCompletion(position)
            }
        }
    }

    func updateAnchor(_ index: Int?) {
        mutate { snapshot in
            snapshot.anchor = index
            snapshot.anchorChangeCount += 1
            snapshot.anchorMissing = snapshot.anchorMissing || index == nil
        }
    }

    func updateLiveAnchor(_ index: Int?) {
        mutate { $0.live = index }
    }

    func updateRequestedTarget(_ isSelectedTarget: Bool) {
        guard isSelectedTarget else {
            return
        }

        mutate { $0.targetRequested = true }
    }

    func updateTransitionTarget(_ isActive: Bool) {
        mutate { snapshot in
            guard isActive != snapshot.transitionActive else {
                return
            }

            snapshot.transitionActive = isActive
            if isActive {
                snapshot.transitionRequestCount += 1
                snapshot.transitionReleased = false
            } else {
                if snapshot.transitionRequestCount > 0 {
                    snapshot.transitionReleaseCount += 1
                }
                snapshot.transitionReleased = true
            }
        }
    }

    func updateRegistryReadiness(_ isReady: Bool) {
        guard isReady else {
            return
        }

        mutate { snapshot in
            captureReadinessIfNeeded(&snapshot)
        }
    }

    func updateContainment(_ isContained: Bool, scrollPhase: ScrollPhase) {
        let phase =
            switch scrollPhase {
            case .idle:
                "idle"
            case .tracking:
                "tracking"
            case .interacting:
                "interacting"
            case .decelerating:
                "decelerating"
            case .animating:
                "animating"
            @unknown default:
                "unknown"
            }
        mutate { snapshot in
            snapshot.targetContained = isContained
            snapshot.scrollPhase = phase
        }
    }

    private func recordAnimatorCompletion(_ position: UIViewAnimatingPosition) {
        mutate { snapshot in
            snapshot.animatorCompleted = position == .end
            snapshot.animatorCompletion =
                switch position {
                case .end:
                    "end"
                case .start:
                    "start"
                case .current:
                    "current"
                @unknown default:
                    "unknown"
                }
        }
    }

    private func mutate(_ update: (inout Snapshot) -> Void) {
        var next = snapshot
        update(&next)
        guard next != snapshot else {
            return
        }

        snapshot = next
    }
}

/// Hosts the real BrowserView for the genuine Show Tabs transition regression.
@MainActor
private struct ShowTabsPlacementHostView: View {
    let configuration: ShowTabsPlacementConfiguration

    @StateObject
    private var model: ShowTabsPlacementHostModel

    init(configuration: ShowTabsPlacementConfiguration) {
        self.configuration = configuration
        _model = StateObject(wrappedValue: ShowTabsPlacementHostModel(configuration: configuration))
    }

    var body: some View {
        BrowserView(
            store: model.store,
            transitionCoordinator: model.transitionCoordinator,
            scrollPosition: model.scrollPosition,
            scrollVisibility: model.scrollVisibility,
        )
        .overlay(alignment: .topLeading) {
            ShowTabsPlacementStatusView(status: model.status)
        }
        .onReceive(model.scrollVisibility.$fullyVisibleTargetIDs) {
            model.updateFullyVisibleTargetIDs($0)
            Task { @MainActor in
                model.refreshRegistryReadiness()
            }
        }
        .onReceive(model.scrollPosition.scrollObservation.$state) {
            model.updateScrollState($0)
            Task { @MainActor in
                model.refreshRegistryReadiness()
            }
        }
        .onReceive(model.transitionCoordinator.$lifecycleRevision) { _ in
            Task { @MainActor in
                model.refreshRegistryReadiness()
            }
        }
        .onReceive(model.scrollPosition.objectWillChange) { _ in
            Task { @MainActor in
                model.updateRequestedTarget(model.scrollPosition.transitionDrivenPosition)
            }
        }
        .onChange(of: model.store.state.tabOverviewScrollPosition) { _, anchor in
            model.updateAnchor(anchor)
        }
    }
}

@MainActor
private struct ShowTabsPlacementStatusView: View {
    @ObservedObject
    var status: ShowTabsPlacementStatus

    @Environment(\.horizontalSizeClass)
    private var horizontalSizeClass

    var body: some View {
        Text(status.snapshot.label + "|sizeClass=" + sizeClassName)
            .font(.caption2)
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .allowsHitTesting(false)
            .accessibilityIdentifier("browser.show-tabs-placement.status")
    }

    private var sizeClassName: String {
        if horizontalSizeClass == .regular {
            "regular"
        } else if horizontalSizeClass == .compact {
            "compact"
        } else {
            "unspecified"
        }
    }
}
