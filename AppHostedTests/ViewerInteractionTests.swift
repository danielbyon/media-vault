//
//  ViewerInteractionTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import ConcurrencyExtras
import CoreFoundation
import CoreGraphics
import Dependencies
import Foundation
import ObjectiveC
import QuartzCore
import SwiftUI
import Testing
import UIKit
import VaultFeature
@testable import MediaLibrary

struct ViewerDisplayFrameWaitError: Error, Equatable {
    let expected: Int
    let observed: Int
}

@MainActor
enum ViewerDisplayFrameWait {
    /// Requires timestamped frames before the deadline and reports early stream completion.
    static func wait(
        for frames: AsyncStream<ContinuousClock.Instant>,
        count: Int,
        deadline: ContinuousClock.Instant,
        now: () -> ContinuousClock.Instant = { ContinuousClock.now },
        check: (Int) throws -> Void,
    ) async throws {
        var observed = 0
        for await acquiredAt in frames {
            guard acquiredAt < deadline else {
                throw ViewerDisplayFrameWaitError(expected: count, observed: observed)
            }
            observed += 1
            try check(observed)
            guard now() < deadline else {
                throw ViewerDisplayFrameWaitError(expected: count, observed: observed)
            }
            if observed >= count {
                return
            }
        }
        throw ViewerDisplayFrameWaitError(expected: count, observed: observed)
    }
}

extension AppHostedUITests {
    @Suite("Viewer interactions")
    @MainActor
    struct ViewerInteractionTests {
        @Test
        func displayFrameWaitRejectsMissingInsufficientAndLateSamples() async {
            let (frames, emitter) = AsyncStream<ContinuousClock.Instant>.makeStream()
            emitter.finish()

            var observedError: ViewerDisplayFrameWaitError?
            do {
                try await ViewerDisplayFrameWait.wait(
                    for: frames,
                    count: 2,
                    deadline: ContinuousClock.now.advanced(by: .seconds(5)),
                    check: { _ in },
                )
            } catch let error as ViewerDisplayFrameWaitError {
                observedError = error
            } catch {
                Issue.record("Unexpected display-frame error: \(error)")
            }

            #expect(observedError == ViewerDisplayFrameWaitError(expected: 2, observed: 0))

            do {
            let clock = ContinuousClock()
            let (frames, emitter) = AsyncStream<ContinuousClock.Instant>.makeStream()
            emitter.yield(clock.now)
            emitter.finish()

            var observedError: ViewerDisplayFrameWaitError?
            do {
                try await ViewerDisplayFrameWait.wait(
                    for: frames,
                    count: 2,
                    deadline: clock.now.advanced(by: .seconds(5)),
                    check: { _ in },
                )
            } catch let error as ViewerDisplayFrameWaitError {
                observedError = error
            } catch {
                Issue.record("Unexpected display-frame error: \(error)")
            }

            #expect(observedError == ViewerDisplayFrameWaitError(expected: 2, observed: 1))
            }

            do {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            let (frames, emitter) = AsyncStream<ContinuousClock.Instant>.makeStream()
            emitter.yield(clock.now)
            emitter.finish()

            var observedError: ViewerDisplayFrameWaitError?
            do {
                try await ViewerDisplayFrameWait.wait(
                    for: frames,
                    count: 1,
                    deadline: deadline,
                    now: { deadline },
                    check: { _ in },
                )
            } catch let error as ViewerDisplayFrameWaitError {
                observedError = error
            } catch {
                Issue.record("Unexpected display-frame error: \(error)")
            }

            #expect(observedError == ViewerDisplayFrameWaitError(expected: 1, observed: 1))
            }
        }

        private struct BackFrameSample {
            let acquiredAt: ContinuousClock.Instant
            let sessionID: String
            let selectedTab: String
            let viewerID: String
            let selectedAssetID: String
            let viewerDetached: Bool
            let gridRestored: Bool
            let libraryCellAttached: Bool
            let libraryCellVisible: Bool
            let pendingWarnings: [GridPreferencesSaveAlert]
            let warning: GridPreferencesSaveAlert?
            let alertAttached: Bool
            let alertIdentifier: String?
            let alertTitle: String?
            let alertMessage: String?
            let actionCount: Int
            let actionTitle: String?
            let actionIsEnabled: Bool
            let isBeingPresented: Bool
            let isBeingDismissed: Bool
            let hasTransitionCoordinator: Bool

            var diagnostic: String {
                let queue = pendingWarnings.map { "\($0.destination)/v\($0.version)" }
                let presented = warning.map { "\($0.destination)/v\($0.version)" } ?? "none"
                return "frame session=\(sessionID) selected=\(selectedTab) viewer=\(viewerID)"
                    + " asset=\(selectedAssetID) detached=\(viewerDetached) grid=\(gridRestored)"
                    + " cellAttached=\(libraryCellAttached) cellVisible=\(libraryCellVisible)"
                    + " queue=[\(queue.joined(separator: ","))] presented=\(presented)"
                    + " alert=\(alertIdentifier ?? "none") attached=\(alertAttached)"
                    + " title=\(alertTitle ?? "-") message=\(alertMessage ?? "-")"
                    + " actions=\(actionCount)/\(actionTitle ?? "-")/enabled=\(actionIsEnabled)"
                    + " presenting=\(isBeingPresented) dismissing=\(isBeingDismissed)"
                    + " transition=\(hasTransitionCoordinator)"
            }
        }

        @Test
        func `a failed preference save stays queued until the visible Viewer closes`() async throws {
            let session = CollectionSession(id: Self.requiredUUID(1))
            let assets = Self.fixtureAssets
            let image = Self.fixtureImage
            let projection = CollectionProjection(
                library: MediaLibrarySnapshot(assets: assets),
                contents: AlbumContents(),
                revision: 1,
            )
            let saveRequests = LockIsolated<[String]>([])
            let initialLibraryPreferences = MediaGridPreferences.defaults(for: .library)
            let initialFavoritesPreferences = MediaGridPreferences.defaults(for: .favorites)
            var client = MediaLibraryClient.testValue
            client.resourceData = { _ in image }
            client.loadAssets = { assets }
            client.collections = MediaCollectionsClient(
                beginSession: { session },
                endSession: {},
                currentSession: { session },
                load: { _ in projection },
                apply: { _, _, _ in },
                changes: { _ in AsyncStream { $0.finish() } },
                revision: { 1 },
            )
            client.gridPreferences = MediaGridPreferencesClient(
                isEnabled: true,
                beginSession: { 1 },
                endSession: { _ in },
                load: { _ in
                    [
                        .library: initialLibraryPreferences,
                        .favorites: initialFavoritesPreferences,
                    ]
                },
                save: { _, destination, epoch, version in
                    saveRequests.withValue { $0.append("\(destination)/epoch=\(epoch)/v\(version)") }
                    if destination == .library, version == 3 {
                        return false
                    }
                    throw MediaGridPreferencesError.writeFailed
                },
                prune: { _, _, _ in true },
                clearAll: {},
            )

            let trace = WarningTrace()
            let store = warningStore(session: session, projection: projection, client: client, trace: trace)

            await store.send(.collections(.gridPreferencesLoaded(
                session,
                loadID: 0,
                epoch: 1,
                result: .success([
                    .library: initialLibraryPreferences,
                    .favorites: initialFavoritesPreferences,
                ]),
            )))
            .finish()

            let window = UIKitTestSupport.makeWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            trace.window = window
            let libraryStartedAt = ContinuousClock.now
            let libraryDeadline = libraryStartedAt.advanced(by: .seconds(10))
            window.rootViewController = UIHostingController(rootView: VaultShellView(
                store: store,
                sessionSettings: .init(),
                viewerClient: client,
                onLock: {},
                onEmergencyLockGesture: { _, _ in },
                onSessionSettingsChanged: { _ in },
            ).environment(\.accessibilityEnabled, true))
            defer {
                window.isHidden = true
                window.rootViewController = nil
                trace.attach()
            }

            trace.record("mounted Library entry and preference load begin", state: store.state)
            window.makeKeyAndVisible()
            try #require(await waitForObservation(
                "Library grid and preference archive ready before Viewer entry",
                startedAt: libraryStartedAt,
                deadline: libraryDeadline,
                store: store,
                trace: trace,
            ) {
                store.viewer == nil
                    && descendants(of: MediaGridCell.self, in: window).contains {
                        $0.assetID == assets[0].id && $0.window === window
                    }
                    && store.collections.gridPreferences[.library] == initialLibraryPreferences
                    && store.collections.gridPreferences[.favorites] == initialFavoritesPreferences
                    && window.rootViewController?.presentedViewController == nil
            })
            try #require(activateLibraryCell(for: assets[0].id, in: window))
            let viewerID = try #require(store.viewer?.id)
            let viewerToken = try #require(store.viewer?.token)
            #expect(store.viewer?.entry.destination == .library)
            #expect(store.viewer?.currentID == assets[0].id)
            let viewerStartedAt = ContinuousClock.now
            let viewerDeadline = viewerStartedAt.advanced(by: .seconds(5))
            try #require(await waitForObservation(
                "mounted Library selection attaches the Viewer pager",
                startedAt: viewerStartedAt,
                deadline: viewerDeadline,
                store: store,
                trace: trace,
            ) {
                store.viewer?.id == viewerID
                    && store.viewer?.token == viewerToken
                    && descendants(of: UICollectionView.self, in: window).contains {
                        $0.accessibilityIdentifier == "media-viewer.pager" && $0.window === window
                    }
            })
            let viewerPager = try #require(descendants(of: UICollectionView.self, in: window).first {
                $0.accessibilityIdentifier == "media-viewer.pager" && $0.window === window
            })
            let libraryCell = try #require(descendants(of: MediaGridCell.self, in: window).first {
                $0.assetID == assets[0].id && $0.window === window
            })

            let libraryWarning = GridPreferencesSaveAlert(destination: .library, version: 1)
            let favoritesWarning = GridPreferencesSaveAlert(destination: .favorites, version: 2)
            let libraryPreferences = initialLibraryPreferences.updatingDensity(to: .large)
            await store.send(.collections(.gridPreferenceChanged(
                session,
                destination: .library,
                preferences: libraryPreferences,
            )))
            .finish()
            #expect(saveRequests.value == ["library/epoch=1/v1"])
            #expect(store.collections.gridPreferences[.library] == libraryPreferences)
            #expect(store.collections.pendingGridPreferencesSaveAlerts == [libraryWarning])
            #expect(store.viewer?.id == viewerID)
            #expect(store.viewer?.token == viewerToken)
            #expect(store.viewer?.currentID == assets[0].id)
            #expect(window.rootViewController?.presentedViewController == nil)
            trace.record("production Library/v1 failure queued behind Viewer", state: store.state)

            let favoritesPreferences = initialFavoritesPreferences.updatingDensity(to: .compact)
            await store.send(.collections(.gridPreferenceChanged(
                session,
                destination: .favorites,
                preferences: favoritesPreferences,
            )))
            .finish()
            #expect(saveRequests.value == [
                "library/epoch=1/v1",
                "favorites/epoch=1/v2",
                "library/epoch=1/v3",
            ])
            #expect(store.collections.gridPreferences[.favorites] == favoritesPreferences)
            #expect(store.collections.pendingGridPreferencesSaveAlerts == [libraryWarning, favoritesWarning])
            #expect(store.viewer?.id == viewerID)
            #expect(store.viewer?.token == viewerToken)
            #expect(store.viewer?.currentID == assets[0].id)
            #expect(window.rootViewController?.presentedViewController == nil)
            trace.record("production Favorites/v2 failure preserves exact FIFO queue", state: store.state)

            try await waitForDisplayFrames(2) { _ in
                #expect(store.viewer?.id == viewerID)
                #expect(store.viewer?.token == viewerToken)
                #expect(store.collections.pendingGridPreferencesSaveAlerts == [libraryWarning, favoritesWarning])
                #expect(window.rootViewController?.presentedViewController == nil)
            }

            let clock = ContinuousClock()
            let (frames, emitter) = AsyncStream<BackFrameSample>.makeStream(bufferingPolicy: .unbounded)
            let frameTarget = FrameTarget {
                let acquiredAt = clock.now
                let alert = window.rootViewController?.presentedViewController as? UIAlertController
                let attachedAlert = alert?.viewIfLoaded?.window === window
                let viewerDetached = store.viewer == nil && viewerPager.window !== window
                let libraryCellAttached = libraryCell.window === window
                let libraryCellVisible = !libraryCell.isHidden && libraryCell.alpha > 0
                let selectedAssetID = store.library.assets.first?.id.uuidString ?? "none"
                emitter.yield(BackFrameSample(
                    acquiredAt: acquiredAt,
                    sessionID: store.collections.session?.id.uuidString ?? "none",
                    selectedTab: String(describing: store.selectedTab),
                    viewerID: store.viewer?.id.uuidString ?? "none",
                    selectedAssetID: selectedAssetID,
                    viewerDetached: viewerDetached,
                    gridRestored: viewerDetached
                        && store.selectedTab == .library
                        && selectedAssetID == assets[0].id.uuidString
                        && libraryCellAttached
                        && libraryCellVisible,
                    libraryCellAttached: libraryCellAttached,
                    libraryCellVisible: libraryCellVisible,
                    pendingWarnings: store.collections.pendingGridPreferencesSaveAlerts,
                    warning: store.collections.presentedGridPreferencesSaveAlert,
                    alertAttached: attachedAlert,
                    alertIdentifier: alert.map { String(describing: ObjectIdentifier($0)) },
                    alertTitle: alert?.title,
                    alertMessage: alert?.message,
                    actionCount: alert?.actions.count ?? 0,
                    actionTitle: alert?.actions.first?.title,
                    actionIsEnabled: alert?.actions.first?.isEnabled ?? false,
                    isBeingPresented: alert?.isBeingPresented ?? false,
                    isBeingDismissed: alert?.isBeingDismissed ?? false,
                    hasTransitionCoordinator: alert?.transitionCoordinator != nil,
                ))
            }
            let link = CADisplayLink(target: frameTarget, selector: #selector(FrameTarget.frame))
            link.add(to: .main, forMode: .common)
            let backToken = try #require(store.viewer?.token)
            trace.record("continuous mounted Back-to-alert observer ready", state: store.state)

            var viewerDetachedAt: ContinuousClock.Instant?
            var gridRestoredAt: ContinuousClock.Instant?
            var lastPresentation = ""
            var stableFrames = 0
            var presentationCount = 0
            var presentationActive = false
            var alertDecisionTime: ContinuousClock.Instant?
            let backStartedAt = clock.now
            let backDeadline = backStartedAt.advanced(by: .seconds(5))
            let timeout = Task {
                try await clock.sleep(until: backDeadline)
                emitter.finish()
            }
            defer {
                link.invalidate()
                emitter.finish()
                timeout.cancel()
            }
            trace.record("mounted production Back action begins", state: store.state)
            let backEffect = store.send(.viewer(backToken, .dismissed))
            let backTask = Task {
                await backEffect.finish()
                trace.record("mounted production Back action completed", state: store.state)
            }

            for await sample in frames {
                let acquiredAt = sample.acquiredAt
                guard acquiredAt < backDeadline else {
                    break
                }

                trace.recordFrame(sample.diagnostic, sampledAt: acquiredAt, relativeTo: backStartedAt)
                if sample.viewerDetached, viewerDetachedAt == nil {
                    viewerDetachedAt = acquiredAt
                    trace.recordFrame(
                        "Viewer detachment milestone; \(sample.diagnostic)",
                        sampledAt: acquiredAt,
                        relativeTo: backStartedAt,
                    )
                }

                if sample.gridRestored, gridRestoredAt == nil {
                    gridRestoredAt = acquiredAt
                    trace.recordFrame(
                        "Library grid restoration milestone; \(sample.diagnostic)",
                        sampledAt: acquiredAt,
                        relativeTo: backStartedAt,
                    )
                }

                #expect(sample.pendingWarnings == [libraryWarning, favoritesWarning])
                if sample.alertAttached {
                    #expect(sample.viewerDetached, "The alert appeared while the Viewer was attached")
                    #expect(sample.gridRestored, "The alert appeared before the Library grid returned")
                    #expect(
                        trace.gridRestoreTimes.first.map { backStartedAt < $0 && $0 < acquiredAt } == true,
                        "The production grid-restoration callback did not precede alert presentation",
                    )
                    #expect(sample.warning == libraryWarning)
                }

                guard sample.alertAttached else {
                    presentationActive = false
                    stableFrames = 0
                    continue
                }

                let presentation = "\(sample.alertIdentifier ?? "missing")/\(String(describing: sample.warning))"
                if presentationActive, presentation == lastPresentation {
                    stableFrames += 1
                } else {
                    presentationCount += 1
                    lastPresentation = presentation
                    stableFrames = 1
                }
                presentationActive = true
                #expect(sample.alertTitle == "Couldn't Save View Preferences")
                #expect(
                    sample.alertMessage ==
                        "Your changes are applied for now, but may not be remembered the next time you open the app.",
                )
                #expect(sample.actionCount == 1)
                #expect(sample.actionTitle == "OK")
                #expect(sample.actionIsEnabled)
                #expect(sample.warning == libraryWarning)
                #expect(!sample.isBeingDismissed)

                if stableFrames >= 2, alertDecisionTime == nil,
                   !sample.isBeingPresented, !sample.hasTransitionCoordinator {
                    let decisionAt = clock.now
                    #expect(
                        decisionAt < backDeadline,
                        "The successful settled decision must occur before the shared Back deadline",
                    )
                    alertDecisionTime = decisionAt
                    trace.recordFrame(
                        "settled decision after \(sample.diagnostic)",
                        sampledAt: decisionAt,
                        relativeTo: backStartedAt,
                    )
                }
            }

            #expect(viewerDetachedAt != nil, "The Viewer did not detach before the shared Back deadline")
            #expect(gridRestoredAt != nil, "The Library grid did not return before the shared Back deadline")
            #expect(alertDecisionTime != nil, "The exact warning did not settle before the shared Back deadline")
            #expect(
                alertDecisionTime.map { $0 < backDeadline } == true,
                "The alert's settled decision must occur before the shared Back deadline",
            )
            #expect(ContinuousClock.now >= backDeadline)
            #expect(presentationCount == 1, "The logical warning presented more than once after Back")
            #expect(viewerPager.window !== window)
            #expect(store.collections.pendingGridPreferencesSaveAlerts == [libraryWarning, favoritesWarning])
            #expect(store.collections.presentedGridPreferencesSaveAlert == libraryWarning)
            #expect(store.viewer == nil)
            await backTask.value
            window.isHidden = true

            try await verifyStandaloneSingleWarningJourney()
        }

        private func warningStore(
            session: CollectionSession,
            projection: CollectionProjection,
            client: MediaLibraryClient,
            trace: WarningTrace,
        ) -> StoreOf<VaultShellFeature> {
            let collections = MediaCollectionsFeature.State(session: session, projection: projection)
            return Store(initialState: VaultShellFeature.State(
                library: .init(assets: projection.library.assets),
                collections: collections,
            )) {
                Reduce<VaultShellFeature.State, VaultShellFeature.Action> { state, action in
                    if case let .collections(event) = action {
                        trace.reduction("before", event: event, state: state)
                    }
                    if case let .viewerGridRestored(entry) = action {
                        trace.recordGridRestore(entry, state: state)
                    }
                    return .none
                }
                VaultShellFeature()
                Reduce<VaultShellFeature.State, VaultShellFeature.Action> { state, action in
                    if case let .collections(event) = action {
                        trace.reduction("after", event: event, state: state)
                    }
                    return .none
                }
            } withDependencies: {
                $0.mediaLibrary = client
                $0.uuid = .incrementing
            }
        }

        private func singleWarningStore(
            singleSession: CollectionSession,
            singleProjection: CollectionProjection,
            singleClient: MediaLibraryClient,
            singleTrace: WarningTrace,
            acknowledgementKeys: LockIsolated<[GridPreferencesSaveAlert]>,
        ) -> StoreOf<VaultShellFeature> {
            Store(initialState: VaultShellFeature.State(
                library: .init(assets: singleProjection.library.assets),
                collections: MediaCollectionsFeature.State(session: singleSession, projection: singleProjection),
            )) {
                Reduce<VaultShellFeature.State, VaultShellFeature.Action> { state, action in
                    if case let .viewerGridRestored(entry) = action {
                        singleTrace.recordGridRestore(entry, state: state)
                    }
                    if case let .collections(.gridPreferencesSaveAlertDismissed(session, destination, version)) =
                        action {
                        acknowledgementKeys.withValue {
                            $0.append(.init(destination: destination, version: version))
                        }
                        #expect(session == singleSession)
                    }
                    return .none
                }
                VaultShellFeature()
            } withDependencies: {
                $0.mediaLibrary = singleClient
                $0.uuid = .incrementing
            }
        }

        private func verifyStandaloneSingleWarningJourney() async throws {
            let image = Self.fixtureImage
            let singleSession = CollectionSession(id: Self.requiredUUID(30))
            let singleAssets = Self.fixtureAssets
            let singleProjection = CollectionProjection(
                library: MediaLibrarySnapshot(assets: singleAssets),
                contents: AlbumContents(),
                revision: 1,
            )
            let singleLibraryPreferences = MediaGridPreferences.defaults(for: .library)
            let singleFavoritesPreferences = MediaGridPreferences.defaults(for: .favorites)
            let singleWarning = GridPreferencesSaveAlert(destination: .library, version: 1)
            let singleSaveRequests = LockIsolated<[String]>([])
            let acknowledgementKeys = LockIsolated<[GridPreferencesSaveAlert]>([])
            var singleClient = MediaLibraryClient.testValue
            singleClient.resourceData = { _ in image }
            singleClient.loadAssets = { singleAssets }
            singleClient.collections = MediaCollectionsClient(
                beginSession: { singleSession },
                endSession: {},
                currentSession: { singleSession },
                load: { _ in singleProjection },
                apply: { _, _, _ in },
                changes: { _ in AsyncStream { $0.finish() } },
                revision: { 1 },
            )
            singleClient.gridPreferences = MediaGridPreferencesClient(
                isEnabled: true,
                beginSession: { 1 },
                endSession: { _ in },
                load: { _ in [
                    .library: singleLibraryPreferences,
                    .favorites: singleFavoritesPreferences,
                ] },
                save: { _, destination, epoch, version in
                    singleSaveRequests.withValue { $0.append("\(destination)/epoch=\(epoch)/v\(version)") }
                    throw MediaGridPreferencesError.writeFailed
                },
                prune: { _, _, _ in true },
                clearAll: {},
            )
            let singleTrace = WarningTrace()
            let singleStore = singleWarningStore(
                singleSession: singleSession,
                singleProjection: singleProjection,
                singleClient: singleClient,
                singleTrace: singleTrace,
                acknowledgementKeys: acknowledgementKeys,
            )
            await singleStore.send(.collections(.gridPreferencesLoaded(
                singleSession,
                loadID: 0,
                epoch: 1,
                result: .success([
                    .library: singleLibraryPreferences,
                    .favorites: singleFavoritesPreferences,
                ]),
            )))
            .finish()
            let singleWindow = UIKitTestSupport.makeWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            singleTrace.window = singleWindow
            let singleLibraryStartedAt = ContinuousClock.now
            let singleLibraryDeadline = singleLibraryStartedAt.advanced(by: .seconds(10))
            singleWindow.rootViewController = UIHostingController(rootView: VaultShellView(
                store: singleStore,
                sessionSettings: .init(),
                viewerClient: singleClient,
                onLock: {},
                onEmergencyLockGesture: { _, _ in },
                onSessionSettingsChanged: { _ in },
            ).environment(\.accessibilityEnabled, true))
            defer {
                singleWindow.isHidden = true
                singleWindow.rootViewController = nil
                singleTrace.attach()
            }
            singleTrace.record("standalone single-warning Library mount begins", state: singleStore.state)
            singleWindow.makeKeyAndVisible()
            try #require(await waitForObservation(
                "standalone single-warning Library readiness",
                startedAt: singleLibraryStartedAt,
                deadline: singleLibraryDeadline,
                store: singleStore,
                trace: singleTrace,
            ) {
                descendants(of: MediaGridCell.self, in: singleWindow).contains {
                    $0.assetID == singleAssets[0].id && $0.window === singleWindow
                }
                    && singleStore.collections.gridPreferences[.library] == singleLibraryPreferences
            })
            let singleViewerStartedAt = ContinuousClock.now
            let singleViewerDeadline = singleViewerStartedAt.advanced(by: .seconds(5))
            try #require(
                activateLibraryCell(for: singleAssets[0].id, in: singleWindow),
                "The standalone warning route must activate its Library item within the row 25 window",
            )
            let singleViewerID = try #require(singleStore.viewer?.id)
            let singleViewerToken = try #require(singleStore.viewer?.token)
            try #require(await waitForObservation(
                "standalone single-warning Viewer attachment",
                startedAt: singleViewerStartedAt,
                deadline: singleViewerDeadline,
                store: singleStore,
                trace: singleTrace,
            ) {
                singleStore.viewer?.id == singleViewerID
                    && singleStore.viewer?.token == singleViewerToken
                    && descendants(of: UICollectionView.self, in: singleWindow).contains {
                        $0.accessibilityIdentifier == "media-viewer.pager" && $0.window === singleWindow
                    }
            })
            let singlePager = try #require(descendants(of: UICollectionView.self, in: singleWindow).first {
                $0.accessibilityIdentifier == "media-viewer.pager" && $0.window === singleWindow
            })
            let singlePreference = singleLibraryPreferences.updatingDensity(to: .compact)
            await singleStore.send(.collections(.gridPreferenceChanged(
                singleSession,
                destination: .library,
                preferences: singlePreference,
            )))
            .finish()
            try #require(
                singleSaveRequests.value == ["library/epoch=1/v1"],
                "The controlled Library/v1 preference write must finish with one failed request before Back",
            )
            try #require(
                singleStore.collections.gridPreferences[.library] == singlePreference
                    && singleStore.collections.pendingGridPreferencesSaveAlerts == [singleWarning]
                    && singleStore.viewer?.id == singleViewerID
                    && singleStore.viewer?.token == singleViewerToken
                    && singleStore.viewer?.currentID == singleAssets[0].id
                    && singlePager.window === singleWindow
                    && singleWindow.rootViewController?.presentedViewController == nil
                    && acknowledgementKeys.value.isEmpty,
                "Before Back, require the exact pending Library/v1 warning, retained choice, same attached Viewer and no acknowledgement",
            )
            singleTrace.record("standalone Library/v1 pending warning suppressed before Back", state: singleStore.state)
            try await waitForDisplayFrames(2) { frame in
                try #require(
                    singleStore.collections.pendingGridPreferencesSaveAlerts == [singleWarning]
                        && singleStore.collections.gridPreferences[.library] == singlePreference
                        && singleStore.viewer?.id == singleViewerID
                        && singleStore.viewer?.token == singleViewerToken
                        && singleStore.viewer?.currentID == singleAssets[0].id
                        && singlePager.window === singleWindow
                        && singleWindow.rootViewController?.presentedViewController == nil
                        && acknowledgementKeys.value.isEmpty,
                    "The single-warning suppression precondition must hold on display frame \(frame)",
                )
            }

            struct SingleWarningFrame {
                let acquiredAt: ContinuousClock.Instant
                let viewerDetached: Bool
                let gridRestored: Bool
                let warning: GridPreferencesSaveAlert?
                let pending: [GridPreferencesSaveAlert]
                let alertAttached: Bool
                let alertIdentity: ObjectIdentifier?
                let title: String?
                let message: String?
                let actionCount: Int
                let actionTitle: String?
                let actionEnabled: Bool
                let presenting: Bool
                let dismissing: Bool
                let hasTransitionCoordinator: Bool
            }
            let singleClock = ContinuousClock()
            let (singleFrames, singleEmitter) = AsyncStream<SingleWarningFrame>.makeStream(
                bufferingPolicy: .unbounded,
            )
            let singleFrameTarget = FrameTarget {
                let alert = singleWindow.rootViewController?.presentedViewController as? UIAlertController
                let detached = singleStore.viewer == nil && singlePager.window !== singleWindow
                let grid = descendants(of: MediaGridCell.self, in: singleWindow).contains {
                    $0.assetID == singleAssets[0].id && $0.window === singleWindow && !$0.isHidden && $0.alpha > 0
                }
                singleEmitter.yield(SingleWarningFrame(
                    acquiredAt: singleClock.now,
                    viewerDetached: detached,
                    gridRestored: detached && singleStore.selectedTab == .library && grid,
                    warning: singleStore.collections.presentedGridPreferencesSaveAlert,
                    pending: singleStore.collections.pendingGridPreferencesSaveAlerts,
                    alertAttached: alert?.viewIfLoaded?.window === singleWindow,
                    alertIdentity: alert.map { ObjectIdentifier($0) },
                    title: alert?.title,
                    message: alert?.message,
                    actionCount: alert?.actions.count ?? 0,
                    actionTitle: alert?.actions.first?.title,
                    actionEnabled: alert?.actions.first?.isEnabled ?? false,
                    presenting: alert?.isBeingPresented ?? false,
                    dismissing: alert?.isBeingDismissed ?? false,
                    hasTransitionCoordinator: alert?.transitionCoordinator != nil,
                ))
            }
            let singleLink = CADisplayLink(target: singleFrameTarget, selector: #selector(FrameTarget.frame))
            try #require(
                singleStore.collections.pendingGridPreferencesSaveAlerts == [singleWarning]
                    && singleStore.viewer?.id == singleViewerID
                    && singleStore.viewer?.token == singleViewerToken
                    && singleStore.viewer?.currentID == singleAssets[0].id
                    && singlePager.window === singleWindow
                    && singleWindow.rootViewController?.presentedViewController == nil
                    && acknowledgementKeys.value.isEmpty,
                "Immediately before Back, the same attached Viewer and pager must still suppress the pending Library/v1 warning",
            )
            singleLink.add(to: .main, forMode: .common)
            defer {
                singleLink.invalidate()
                singleEmitter.finish()
            }
            let singleBackStartedAt = singleClock.now
            let singleBackDeadline = singleBackStartedAt.advanced(by: .seconds(5))
            singleTrace.record(
                "single-warning Back start=\(singleBackStartedAt) deadline=\(singleBackDeadline)",
                state: singleStore.state,
            )
            let singleWindowReachedDeadline = LockIsolated(false)
            let singleTimeout = Task {
                try await singleClock.sleep(until: singleBackDeadline)
                singleWindowReachedDeadline.withValue { $0 = true }
                singleEmitter.finish()
            }
            defer { singleTimeout.cancel() }
            let singleBackEffect = singleStore.send(.viewer(singleViewerToken, .dismissed))
            let singleBackTask = Task { await singleBackEffect.finish() }
            var singleDetachedAt: ContinuousClock.Instant?
            var singleGridAt: ContinuousClock.Instant?
            var singleFirstAlertAt: ContinuousClock.Instant?
            var singleSettledAt: ContinuousClock.Instant?
            var singleStableFrames = 0
            var singlePresentationCount = 0
            var singlePreviousAlertIdentity: ObjectIdentifier?
            var singleLastFrame: SingleWarningFrame?
            for await sample in singleFrames {
                guard sample.acquiredAt < singleBackDeadline else {
                    continue
                }

                singleLastFrame = sample
                if sample.alertAttached {
                    let identity = try #require(sample.alertIdentity)
                    if identity != singlePreviousAlertIdentity {
                        singlePresentationCount += 1
                    }
                    singlePreviousAlertIdentity = identity
                } else {
                    singlePreviousAlertIdentity = nil
                }
                if sample.viewerDetached, singleDetachedAt == nil {
                    singleDetachedAt = sample.acquiredAt
                    singleTrace.recordFrame(
                        "single-warning Viewer detachment milestone",
                        sampledAt: sample.acquiredAt,
                        relativeTo: singleBackStartedAt,
                    )
                }
                if sample.gridRestored, singleGridAt == nil {
                    singleGridAt = sample.acquiredAt
                    singleTrace.recordFrame(
                        "single-warning Library grid restoration milestone",
                        sampledAt: sample.acquiredAt,
                        relativeTo: singleBackStartedAt,
                    )
                }
                #expect(sample.pending == [singleWarning])
                #expect(acknowledgementKeys.value.isEmpty)
                if sample.alertAttached {
                    if singleFirstAlertAt == nil {
                        let alertObservedAt = sample.acquiredAt
                        try #require(sample.viewerDetached, "The first alert frame must follow Viewer detachment")
                        try #require(sample.gridRestored, "The first alert frame must follow grid restoration")
                        try #require(
                            singleTrace.gridRestoreTimes.first.map {
                                singleBackStartedAt < $0 && $0 < alertObservedAt
                            } == true,
                            "The production grid-restoration callback must precede the first alert frame",
                        )
                        singleFirstAlertAt = alertObservedAt
                        singleTrace.recordFrame(
                            "single-warning first alert presentation milestone",
                            sampledAt: alertObservedAt,
                            relativeTo: singleBackStartedAt,
                        )
                    }
                    #expect(sample.viewerDetached)
                    #expect(sample.gridRestored)
                    #expect(sample.warning == singleWarning)
                    #expect(sample.title == "Couldn't Save View Preferences")
                    #expect(sample
                        .message ==
                        "Your changes are applied for now, but may not be remembered the next time you open the app.")
                    #expect(sample.actionCount == 1)
                    #expect(sample.actionTitle == "OK")
                    #expect(sample.actionEnabled)
                    #expect(!sample.dismissing)
                    singleStableFrames += sample.presenting || sample.hasTransitionCoordinator ? 0 : 1
                    if singleStableFrames >= 2, singleSettledAt == nil {
                        let decisionAt = singleClock.now
                        #expect(decisionAt < singleBackDeadline)
                        singleSettledAt = decisionAt
                        singleTrace.recordFrame(
                            "single-warning settled alert decision",
                            sampledAt: decisionAt,
                            relativeTo: singleBackStartedAt,
                        )
                    }
                } else {
                    singleStableFrames = 0
                }
            }
            try Task.checkCancellation()
            try #require(
                singleWindowReachedDeadline.value,
                "The warning observer must remain active until its original five-second Back deadline",
            )
            let singleDeadlineObservedAt = singleClock.now
            singleTrace.record(
                "single-warning observer reached deadline \(singleBackDeadline) at \(singleDeadlineObservedAt)",
                state: singleStore.state,
            )
            await singleBackTask.value
            try #require(singleDetachedAt != nil, "The Viewer must detach during the shared Back window")
            try #require(singleGridAt != nil, "The Library grid must return during the shared Back window")
            try #require(singleFirstAlertAt != nil, "The first alert presentation must be recorded in the Back window")
            try #require(
                singleFirstAlertAt.flatMap { firstAlertAt in
                    singleSettledAt.map { settledAt in
                        firstAlertAt <= settledAt && settledAt < singleBackDeadline
                    }
                } == true,
                "One warning must settle before the shared Back deadline",
            )
            try #require(
                singlePresentationCount == 1,
                "The single logical warning must present once during the full Back window",
            )
            try #require(
                singleLastFrame?.alertAttached == true
                    && singleLastFrame?.warning == singleWarning
                    && singleLastFrame?.pending == [singleWarning]
                    && singleLastFrame?.alertIdentity != nil
                    && singleLastFrame?.actionCount == 1
                    && singleLastFrame?.actionTitle == "OK"
                    && singleLastFrame?.actionEnabled == true
                    && acknowledgementKeys.value.isEmpty,
                "The same keyed warning must remain settled and unacknowledged through the full Back window",
            )
        }

        @Test
        func authenticatedAlbumRemovalRefreshesAttachedViewer() async throws {
            let assets = Self.fixtureAssets
            let member = assets[2]
            let album = Album(id: Self.requiredUUID(22), name: "Road Trip", createdAt: Self.fixtureDate)
            var contents = AlbumContents()
            contents.albums = [album]
            contents.memberships = [.init(albumID: album.id, assetID: member.id, addedAt: Self.fixtureDate)]
            contents.favoriteIDs = [assets[1].id]
            let initial = CollectionProjection(library: .init(assets: assets), contents: contents, revision: 0)
            let projection = LockIsolated(initial)
            let receipts = LockIsolated<[CommandReceipt]>([])
            let access = CollectionAccess()
            let image = Self.fixtureImage
            var client = MediaLibraryClient.testValue
            client.resourceData = { _ in image }
            client.loadAssets = { assets }
            client.collections = MediaCollectionsClient(
                beginSession: access.begin,
                endSession: access.end,
                currentSession: { access.session },
                load: { session in
                    try access.require(session)
                    return projection.value
                },
                apply: { command, session, revision in
                    receipts.withValue { $0.append(.init(command: command, session: session, revision: revision)) }
                    try access.require(session)
                    guard revision == access.revision else {
                        throw CollectionEditError.staleSelection
                    }

                    projection.withValue { Self.apply(command, to: &$0) }
                    access.didChange()
                },
                changes: access.changes,
                revision: { access.revision },
            )
            let vault = Store(initialState: VaultFeature.State(phase: .locked, configuredKind: .password)) {
                VaultFeature()
            } withDependencies: {
                $0.mediaLibrary = client
                $0.vaultCredential.verify = { _ in .succeeded }
                $0.uuid = .incrementing
            }
            let store = vault.scope(state: \.shell, action: \.shell)
            let trace = WarningTrace()
            let window = UIKitTestSupport.makeWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            defer {
                vault.send(.lock)
                window.isHidden = true
                window.rootViewController = nil
                trace.attach()
            }
            vault.send(.beginAuthentication)
            vault.send(.authenticationCredentialChanged("password"))
            vault.send(.submitAuthentication)
            let started = ContinuousClock.now
            try #require(await waitForObservation(
                "Authenticated initial read",
                startedAt: started,
                deadline: started.advanced(by: .seconds(10)),
                store: store,
                trace: trace,
            ) { store.collections.projection == initial })
            let session = try #require(store.collections.session)
            let initialRead = store.collections.readID
            store.send(.tabSelected(.collections))
            window.rootViewController = UIHostingController(rootView: VaultShellView(
                store: store,
                sessionSettings: .init(),
                viewerClient: client,
                onLock: { vault.send(.lock) },
                onEmergencyLockGesture: { _, _ in },
                onSessionSettingsChanged: { _ in },
            ))
            window.makeKeyAndVisible()

            // Enter through the shell boundary. NavigationLink activation remains a separate observation.
            let entry = MediaViewerEntry(
                destination: .album(album.id),
                session: session,
                anchor: .init(assetID: member.id, screenY: 24, orderedIDs: [member.id]),
            )
            func attached() -> Bool {
                descendants(of: MediaViewerPageCell.self, in: window).contains {
                    $0.assetID == member.id && $0.hasImage && $0.window === window
                }
            }
            let opened = ContinuousClock.now
            store.send(.viewerOpened(entry))
            try #require(await waitForObservation(
                "Album member attached",
                startedAt: opened,
                deadline: opened.advanced(by: .seconds(5)),
                store: store,
                trace: trace,
            ) { store.viewer?.currentID == member.id && attached() })
            let token = try #require(store.viewer?.token)
            store.send(.viewer(token, .panelChanged(.actions)))
            let viewer = try #require(store.viewer)
            try #require(viewer.panel == .actions)
            let callbacks = MediaViewerView.makePanelCallbacks(
                viewer: viewer,
                isCurrentPanel: { store.viewer?.accepts($0) == true && store.viewer?.panelGeneration == $1 },
                isCurrent: { store.viewer?.accepts($0) == true && !store.isViewerConcealed },
                onAction: { store.send(.viewer($0, $1)) },
            )
            let expected = CommandReceipt(
                command: .remove(albumID: album.id, assetIDs: [member.id]),
                session: session,
                revision: 0,
            )
            let removal = ContinuousClock.now
            callbacks.send(.removeFromAlbumTapped)
            try #require(await waitForObservation(
                "Removal committed and observed before Back",
                startedAt: removal,
                deadline: removal.advanced(by: .seconds(5)),
                store: store,
                trace: trace,
            ) {
                receipts.value == [expected] && !store.collections.isSaving && !store.collections.editFailed
                    && store.collections.readID == initialRead + 1 && store.collections.projection?.revision == 1
                    && store.viewer?.id == viewer.id && store.viewer?.currentID == member.id && attached()
            })
            let final = try #require(store.collections.projection)
            try #require(final.contents.albums == [album] && final.contents.memberships.isEmpty)
            try #require(final.library == initial.library && final.contents.favoriteIDs == initial.contents.favoriteIDs)
            let current = try #require(store.viewer)
            try #require(current.entry == entry && !current.accepts(token))
            store.send(.viewer(current.token, .dismissed))
            #expect(store.viewer == nil && store.viewerReturnEntry == entry)
            #expect(store.selectedTab == .collections && store.library.assets == assets)
            #expect(receipts.value == [expected])
        }

        @Test
        func `mounted Viewer controls preserve selected asset and command identity`() async throws {
            let session = CollectionSession(id: Self.requiredUUID(20))
            let assets = Self.fixtureAssets
            var contents = AlbumContents()
            let roadTrip = Album(id: Self.requiredUUID(22), name: "Road Trip", createdAt: Self.fixtureDate)
            contents.albums = [roadTrip]
            contents.favoriteIDs = [assets[1].id]
            let projection = CollectionProjection(
                library: MediaLibrarySnapshot(assets: assets),
                contents: contents,
                revision: 1,
            )
            let liveProjection = LockIsolated(projection)
            let receipts = LockIsolated<[CommandReceipt]>([])
            let mountedImageData = Self.fixtureImage
            let commandDate = Self.fixtureDate.addingTimeInterval(60)
            let addToRoadTrip = CollectionCommand.add(
                albumID: roadTrip.id,
                assetIDs: [assets[0].id],
                date: commandDate,
            )
            let favoriteOnCommand = CollectionCommand.setFavorite(assetID: assets[0].id, value: true)
            let row06Clock = ContinuousClock()
            var configuredMediaLibrary = MediaLibraryClient.testValue
            configuredMediaLibrary.resourceData = { _ in mountedImageData }
            configuredMediaLibrary.loadAssets = { assets }
            configuredMediaLibrary.collections = MediaCollectionsClient(
                beginSession: { session },
                endSession: {},
                currentSession: { session },
                load: { _ in liveProjection.value },
                apply: { command, appliedSession, revision in
                    receipts.withValue {
                        $0.append(.init(command: command, session: appliedSession, revision: revision))
                    }
                    liveProjection.withValue { current in
                        Self.apply(command, to: &current)
                    }
                },
                changes: { _ in AsyncStream { $0.finish() } },
                revision: { liveProjection.value.revision },
            )
            let favoriteOn = CommandReceipt(
                command: favoriteOnCommand,
                session: session,
                revision: 1,
            )
            let trace = WarningTrace()
            var windows: [UIWindow] = []

            func makeStore() -> StoreOf<VaultShellFeature> {
                Store(initialState: VaultShellFeature.State(
                    library: .init(assets: assets),
                    collections: MediaCollectionsFeature.State(session: session, projection: projection),
                )) {
                    VaultShellFeature()
                } withDependencies: {
                    $0.mediaLibrary = configuredMediaLibrary
                    $0.uuid = .incrementing
                }
            }

            func mount(_ store: StoreOf<VaultShellFeature>) -> UIWindow {
                let window = UIKitTestSupport.makeWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
                window.rootViewController = UIHostingController(rootView: VaultShellView(
                    store: store,
                    sessionSettings: .init(),
                    viewerClient: configuredMediaLibrary,
                    onLock: {},
                    onEmergencyLockGesture: { _, _ in },
                    onSessionSettingsChanged: { _ in },
                ).environment(\.accessibilityEnabled, true))
                window.makeKeyAndVisible()
                windows.append(window)
                trace.window = window
                return window
            }

            func activate(
                _ controlLabel: String,
                named observation: String,
                in window: UIWindow,
                store: StoreOf<VaultShellFeature>,
                timeout: Duration = .seconds(5),
                condition: () -> Bool,
            ) async throws {
                let startedAt = ContinuousClock.now
                let deadline = startedAt.advanced(by: timeout)
                if controlLabel == "library-action-item.png" {
                    try #require(activateLibraryCell(for: assets[0].id, in: window))
                } else {
                    let viewer = try #require(store.viewer)
                    let action: MediaViewerAction
                    switch controlLabel {
                    case "Add to Favorites",
                         "Remove from Favorites":
                        action = .favoriteTapped
                    case "More":
                        action = .panelChanged(.actions)
                    case "Done":
                        action = .panelChanged(nil)
                    case "Back":
                        action = .dismissed
                    default:
                        Issue.record("No production Viewer action is mapped for \(controlLabel)")
                        return
                    }
                    trace.record("\(observation) production Viewer action dispatched", state: store.state)
                    var finishAction: (() async -> Void)?
                    let callbacks = MediaViewerView.makePanelCallbacks(
                        viewer: viewer,
                        isCurrentPanel: { token, generation in
                            store.viewer?.accepts(token) == true
                                && store.viewer?.panelGeneration == generation
                        },
                        isCurrent: { store.viewer?.accepts($0) == true && !store.isViewerConcealed },
                        onAction: { token, action in
                            let actionTask = store.send(.viewer(token, action))
                            finishAction = { await actionTask.finish() }
                        },
                    )
                    callbacks.send(action)
                    try #require(await waitForObservation(
                        observation,
                        startedAt: startedAt,
                        deadline: deadline,
                        store: store,
                        trace: trace,
                        condition: condition,
                    ))
                    await finishAction?()
                    return
                }
                try #require(await waitForObservation(
                    observation,
                    startedAt: startedAt,
                    deadline: deadline,
                    store: store,
                    trace: trace,
                    condition: condition,
                ))
            }

            defer {
                for window in windows {
                    window.isHidden = true
                    window.rootViewController = nil
                }
                trace.attach()
            }

            let store = makeStore()
            let libraryStartedAt = ContinuousClock.now
            let libraryDeadline = libraryStartedAt.advanced(by: .seconds(10))
            let window = mount(store)
            trace.record("Library first asset deadline=+10s", state: store.state)
            try #require(await waitForObservation(
                "Library first asset and rendition",
                startedAt: libraryStartedAt,
                deadline: libraryDeadline,
                store: store,
                trace: trace,
            ) {
                descendants(of: MediaGridCell.self, in: window).contains {
                    $0.assetID == assets[0].id && $0.displayedImage != nil
                }
            })
            try await activate(
                "library-action-item.png",
                named: "Library Viewer attachment",
                in: window,
                store: store,
            ) {
                store.viewer?.entry.destination == .library
                    && store.viewer?.currentID == assets[0].id
                    && descendants(of: UICollectionView.self, in: window).contains {
                        $0.accessibilityIdentifier == "media-viewer.pager" && $0.window === window
                    }
            }
            let viewer = try #require(store.viewer)
            let viewerID = viewer.id
            let viewerToken = viewer.token
            #expect(viewer.currentID == assets[0].id)

            try await activate(
                "Add to Favorites",
                named: "Library Favorite command completion",
                in: window,
                store: store,
            ) {
                receipts.value == [favoriteOn]
                    && store.collections.editID == 1
                    && !store.collections.isSaving
            }
            #expect(store.viewer?.id == viewerID)
            #expect(store.viewer?.token == viewerToken)
            #expect(store.viewer?.currentID == assets[0].id)
            #expect(receipts.value == [favoriteOn])
            trace.record("apply boundary \(favoriteOn)", state: store.state)

            try await activate("More", named: "Viewer actions panel", in: window, store: store) {
                store.viewer?.panel == .actions
            }
            #expect(store.viewer?.id == viewerID)
            #expect(store.viewer?.token == viewerToken)
            #expect(store.viewer?.currentID == assets[0].id)
            #expect(receipts.value == [favoriteOn])
            trace.record("mounted actions panel retains the selected Viewer", state: store.state)

            let actionsViewer = try #require(store.viewer)
            let authority = try CollectionEditAuthority(
                session: session,
                revision: #require(store.collections.projection).revision,
                readID: store.collections.readID,
            )
            MediaViewerView.makePanelCallbacks(
                viewer: actionsViewer,
                isCurrentPanel: { token, generation in
                    store.viewer?.accepts(token) == true && store.viewer?.panelGeneration == generation
                },
                isCurrent: { store.viewer?.accepts($0) == true && !store.isViewerConcealed },
                onAction: { token, action in
                    store.send(.viewer(token, action))
                },
            )
            .send(.panelChanged(.addToAlbum))
            let addToAlbumViewer = try #require(store.viewer)
            let route = MediaViewerView.addToAlbumRoute(for: addToAlbumViewer, authority: authority)
            #expect(route.purpose == .addToAlbum([assets[0].id]))
            let editorVisit = MediaViewerView.makePanelCallbacks(
                viewer: addToAlbumViewer,
                isCurrentPanel: { token, generation in
                    store.viewer?.accepts(token) == true && store.viewer?.panelGeneration == generation
                },
                isCurrent: { store.viewer?.accepts($0) == true && !store.isViewerConcealed },
                onAction: { token, action in
                    store.send(.viewer(token, action))
                },
            )
            #expect(store.viewer?.panel == .addToAlbum)
            #expect(editorVisit.canSubmit)
            var draft = AlbumEditorDraft(purpose: route.purpose, authority: route.authority)
            #expect(draft.phase(in: store.collections) == .editing)
            let addStartedAt = ContinuousClock.now
            let addDeadline = addStartedAt.advanced(by: .seconds(5))
            draft.submitAddToAlbum(
                albumID: roadTrip.id,
                date: commandDate,
                authority: authority,
                isPanelCurrent: { editorVisit.canSubmit },
                store: store.scope(state: \.collections, action: \.collections),
            )
            try #require(await waitForObservation(
                "production revision refresh retires the stale Add panel visit",
                startedAt: addStartedAt,
                deadline: addDeadline,
                store: store,
                trace: trace,
            ) {
                store.viewer?.id == viewerID
                    && store.viewer?.token != viewerToken
                    && store.viewer?.panel == nil
                    && store.collections.projection?.revision == liveProjection.value.revision
                    && !store.collections.isSaving
            })
            #expect(draft.rejected)
            #expect(draft.phase(in: store.collections) == .review)
            #expect(!editorVisit.canSubmit)
            #expect(receipts.value.map(\.command) == [favoriteOn.command])
            #expect(store.collections.editID == 1)
            let refreshedViewer = try #require(store.viewer)
            let refreshedActionsVisit = MediaViewerView.makePanelCallbacks(
                viewer: refreshedViewer,
                isCurrentPanel: { token, generation in
                    store.viewer?.accepts(token) == true && store.viewer?.panelGeneration == generation
                },
                isCurrent: { store.viewer?.accepts($0) == true && !store.isViewerConcealed },
                onAction: { token, action in
                    store.send(.viewer(token, action))
                },
            )
            refreshedActionsVisit.send(.panelChanged(.actions))
            let currentActionsViewer = try #require(store.viewer)
            #expect(currentActionsViewer.panel == .actions)
            let addPanelTransitionVisit = MediaViewerView.makePanelCallbacks(
                viewer: currentActionsViewer,
                isCurrentPanel: { token, generation in
                    store.viewer?.accepts(token) == true && store.viewer?.panelGeneration == generation
                },
                isCurrent: { store.viewer?.accepts($0) == true && !store.isViewerConcealed },
                onAction: { token, action in
                    store.send(.viewer(token, action))
                },
            )
            addPanelTransitionVisit.send(.panelChanged(.addToAlbum))
            let currentAddViewer = try #require(store.viewer)
            let currentAddVisit = MediaViewerView.makePanelCallbacks(
                viewer: currentAddViewer,
                isCurrentPanel: { token, generation in
                    store.viewer?.accepts(token) == true && store.viewer?.panelGeneration == generation
                },
                isCurrent: { store.viewer?.accepts($0) == true && !store.isViewerConcealed },
                onAction: { token, action in
                    store.send(.viewer(token, action))
                },
            )
            #expect(currentAddVisit.canSubmit)
            let currentAuthority = try CollectionEditAuthority(
                session: session,
                revision: #require(store.collections.projection).revision,
                readID: store.collections.readID,
            )
            let currentRoute = MediaViewerView.addToAlbumRoute(for: currentAddViewer, authority: currentAuthority)
            #expect(currentRoute.purpose == .addToAlbum([assets[0].id]))
            var currentDraft = AlbumEditorDraft(purpose: currentRoute.purpose, authority: currentRoute.authority)
            #expect(currentDraft.phase(in: store.collections) == .editing)
            currentDraft.submitAddToAlbum(
                albumID: roadTrip.id,
                date: commandDate,
                authority: currentDraft.authority,
                isPanelCurrent: { currentAddVisit.canSubmit },
                store: store.scope(state: \.collections, action: \.collections),
            )
            #expect(currentDraft.submittedID == 2)
            #expect(!currentDraft.rejected)
            try #require(await waitForObservation(
                "production Add command reaches exact history prefix two",
                startedAt: addStartedAt,
                deadline: addDeadline,
                store: store,
                trace: trace,
            ) {
                receipts.value.map(\.command) == [favoriteOn.command, addToRoadTrip]
                    && store.collections.editID == 2
                    && !store.collections.isSaving
            })
            let imageReadyStartedAt = row06Clock.now
            let imageReadyDeadline = imageReadyStartedAt.advanced(by: .seconds(10))
            trace.record("exact command prefix 2 observed; loaded-image deadline=+10s", state: store.state)
            store.send(.collections(.retry(session: session)))
            try #require(await waitForObservation(
                "production Add refresh completes before editor dismissal",
                startedAt: imageReadyStartedAt,
                deadline: imageReadyDeadline,
                store: store,
                trace: trace,
            ) {
                currentDraft.phase(in: store.collections) == .saved
                    && store.collections.projection?.revision == liveProjection.value.revision
                    && store.viewer?.id == viewerID
                    && store.viewer?.token != currentAddViewer.token
                    && store.viewer?.panel == nil
                    && !store.collections.isSaving
            })
            try #require(await waitForObservation(
                "exact Add command prefix two, editor dismissal and loaded unobscured image",
                startedAt: imageReadyStartedAt,
                deadline: imageReadyDeadline,
                store: store,
                trace: trace,
            ) {
                receipts.value.map(\.command) == [favoriteOn.command, addToRoadTrip]
                    && store.viewer?.id == viewerID
                    && store.viewer?.token != currentAddViewer.token
                    && store.viewer?.panel == nil
                    && store.viewer?.currentID == assets[0].id
                    && window.rootViewController?.presentedViewController == nil
                    && descendants(of: UICollectionView.self, in: window).contains { pager in
                        pager.accessibilityIdentifier == "media-viewer.pager" && pager.window === window
                            && descendants(of: MediaViewerPageCell.self, in: pager).contains { cell in
                                cell.assetID == assets[0].id && cell.window === window && cell.hasImage
                                    && descendants(of: UIImageView.self, in: cell).contains {
                                        $0.accessibilityIdentifier == "media-viewer.image"
                                            && $0.accessibilityValue == "1 of 3"
                                    }
                            }
                    }
            })
            try await activate("Back", named: "Library Viewer returns to grid", in: window, store: store) {
                store.viewer == nil
                    && store.selectedTab == .library
                    && descendants(of: MediaGridCell.self, in: window).contains {
                        $0.assetID == assets[0].id && $0.window === window
                    }
            }
        }

        @Test
        func `mounted page identity and interrupted dismissal return to the same Viewer geometry`() async throws {
            let session = CollectionSession(id: Self.requiredUUID(40))
            let assets = Self.fixtureAssets
            let image = Self.fixtureImage
            let projection = CollectionProjection(
                library: MediaLibrarySnapshot(assets: assets),
                contents: AlbumContents(),
                revision: 1,
            )
            var client = MediaLibraryClient.testValue
            client.resourceData = { _ in image }
            client.loadAssets = { assets }
            client.collections = MediaCollectionsClient(
                beginSession: { session },
                endSession: {},
                currentSession: { session },
                load: { _ in projection },
                apply: { _, _, _ in },
                changes: { _ in AsyncStream { $0.finish() } },
                revision: { 1 },
            )
            let store = Store(initialState: VaultShellFeature.State(
                library: .init(assets: assets),
                collections: MediaCollectionsFeature.State(session: session, projection: projection),
            )) {
                VaultShellFeature()
            } withDependencies: {
                $0.mediaLibrary = client
                $0.uuid = .incrementing
            }
            let window = UIKitTestSupport.makeWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            let trace = WarningTrace()
            trace.window = window
            window.rootViewController = UIHostingController(rootView: VaultShellView(
                store: store,
                sessionSettings: .init(),
                viewerClient: client,
                onLock: {},
                onEmergencyLockGesture: { _, _ in },
                onSessionSettingsChanged: { _ in },
            ).environment(\.accessibilityEnabled, true))
            defer {
                window.isHidden = true
                window.rootViewController = nil
                trace.attach()
            }
            let mountedStartedAt = ContinuousClock.now
            let mountedDeadline = mountedStartedAt.advanced(by: .seconds(10))
            window.makeKeyAndVisible()

            try #require(await waitForObservation(
                "Library first asset and loaded image before Viewer entry",
                startedAt: mountedStartedAt,
                deadline: mountedDeadline,
                store: store,
                trace: trace,
            ) {
                store.viewer == nil
                    && descendants(of: MediaGridCell.self, in: window).contains {
                        $0.assetID == assets[0].id && $0.window === window && $0.displayedImage != nil
                    }
            })
            try #require(activateGridCell(for: assets[0].id, in: window))
            let viewerStartedAt = ContinuousClock.now
            let viewerDeadline = viewerStartedAt.advanced(by: .seconds(5))
            let viewerID = try #require(store.viewer?.id)
            let viewerToken = try #require(store.viewer?.token)
            let mounted = await waitForObservation(
                "Viewer, Back and first loaded page attached",
                startedAt: viewerStartedAt,
                deadline: viewerDeadline,
                store: store,
                trace: trace,
            ) {
                store.viewer?.id == viewerID
                    && store.viewer?.token == viewerToken
                    && store.viewer?.entry.destination == .library
                    && descendants(of: UICollectionView.self, in: window).contains {
                        $0.accessibilityIdentifier == "media-viewer.pager" && $0.window === window
                            && descendants(of: MediaViewerPageCell.self, in: $0).contains {
                                $0.assetID == assets[0].id && $0.window === window && $0.hasImage
                            }
                    }
            }
            try #require(mounted)
            let pager = try #require(descendants(of: UICollectionView.self, in: window).first {
                $0.accessibilityIdentifier == "media-viewer.pager" && $0.window === window
            })
            let controller = try #require(pager.delegate as? MediaViewerPagerController)
            let firstCell = try #require(descendants(of: MediaViewerPageCell.self, in: pager).first {
                $0.assetID == assets[0].id && $0.window === window
            })
            let firstImage = try #require(descendants(of: UIImageView.self, in: firstCell).first {
                $0.accessibilityIdentifier == "media-viewer.image"
            })
            #expect(firstCell.assetID == assets[0].id)
            #expect(firstImage.accessibilityValue == "1 of 3")

            let pageStartedAt = ContinuousClock.now
            let pageDeadline = pageStartedAt.advanced(by: .seconds(5))
            controller.scrollViewWillBeginDragging(pager)
            pager.setContentOffset(CGPoint(x: pager.bounds.width, y: 0), animated: false)
            controller.scrollViewDidEndDragging(pager, willDecelerate: false)
            let pageChanged = await waitForObservation(
                "Page two and its mounted image accessibility value",
                startedAt: pageStartedAt,
                deadline: pageDeadline,
                store: store,
                trace: trace,
            ) {
                store.viewer?.currentID == assets[1].id
                    && descendants(of: MediaViewerPageCell.self, in: pager).contains { cell in
                        cell.assetID == assets[1].id
                            && cell.window === window
                            && cell.hasImage
                            && descendants(of: UIImageView.self, in: cell).contains {
                                $0.accessibilityIdentifier == "media-viewer.image"
                                    && $0.accessibilityValue == "2 of 3"
                            }
                    }
            }
            try #require(pageChanged)

            let secondCell = try #require(descendants(of: MediaViewerPageCell.self, in: pager).first {
                $0.assetID == assets[1].id && $0.window === window
            })
            let secondImage = try #require(descendants(of: UIImageView.self, in: secondCell).first {
                $0.accessibilityIdentifier == "media-viewer.image"
            })
            #expect(secondCell.assetID == assets[1].id)
            #expect(secondImage.accessibilityValue == "2 of 3")
            let secondVisit = try #require(store.viewer?.token)

            let imageScroll = try #require(descendants(of: UIScrollView.self, in: secondCell).first)
            var priorFitPagerFrame: CGRect?
            var priorFitImageFrame: CGRect?
            var stableFitSamples = 0
            let fitStartedAt = ContinuousClock.now
            let fitDeadline = fitStartedAt.advanced(by: .seconds(5))
            try #require(await waitForObservation(
                "selected image reaches stable mounted fit geometry",
                startedAt: fitStartedAt,
                deadline: fitDeadline,
                store: store,
                trace: trace,
            ) {
                guard secondCell.window === window,
                      secondImage.window === window,
                      secondCell.isAtFit,
                      imageScroll.zoomScale == imageScroll.minimumZoomScale,
                      store.viewer?.token == secondVisit,
                      store.viewer?.currentID == assets[1].id,
                      let pagerFrame = presentationFrame(of: pager, in: window),
                      let imageFrame = presentationFrame(of: secondImage, in: window)
                else {
                    stableFitSamples = 0
                    priorFitPagerFrame = nil
                    priorFitImageFrame = nil
                    return false
                }

                if priorFitPagerFrame == pagerFrame, priorFitImageFrame == imageFrame {
                    stableFitSamples += 1
                } else {
                    stableFitSamples = 1
                }
                priorFitPagerFrame = pagerFrame
                priorFitImageFrame = imageFrame
                return stableFitSamples >= 2
            })
            let fitPagerFrame = try #require(presentationFrame(of: pager, in: window))
            let fitImageFrame = try #require(presentationFrame(of: secondImage, in: window))
            let zoomStartedAt = ContinuousClock.now
            let measuredViewerToken = secondVisit
            trace.record(
                "fit baseline sampledAt=\(fitStartedAt) zoomWindowStartedAt=\(zoomStartedAt) "
                    + "viewer-token=\(measuredViewerToken) "
                    + "pager=\(fitPagerFrame) image=\(fitImageFrame) "
                    + "viewer-id=\(viewerID) asset=\(assets[1].id)",
                state: store.state,
            )
            let zoomDeadline = zoomStartedAt.advanced(by: .seconds(5))
            secondCell.toggleCenteredZoom()
            var priorZoomedImageFrame: CGRect?
            var stableZoomedSamples = 0
            try #require(await waitForObservation(
                "selected image reaches stable zoomed geometry in its fresh epoch",
                startedAt: zoomStartedAt,
                deadline: zoomDeadline,
                store: store,
                trace: trace,
            ) {
                guard !secondCell.isAtFit,
                      imageScroll.zoomScale > imageScroll.minimumZoomScale + 0.001,
                      store.viewer?.token == secondVisit,
                      store.viewer?.currentID == assets[1].id,
                      secondCell.window === window,
                      secondImage.window === window,
                      let imageFrame = presentationFrame(of: secondImage, in: window)
                else {
                    stableZoomedSamples = 0
                    priorZoomedImageFrame = nil
                    return false
                }

                if priorZoomedImageFrame == imageFrame, imageFrame != fitImageFrame {
                    stableZoomedSamples += 1
                } else {
                    stableZoomedSamples = 1
                }
                priorZoomedImageFrame = imageFrame
                return stableZoomedSamples >= 2
            })
            let zoomedImageFrame = try #require(presentationFrame(of: secondImage, in: window))
            #expect(zoomedImageFrame != fitImageFrame)
            trace.record(
                "zoomed sampledAt=\(ContinuousClock.now) viewer-token=\(measuredViewerToken) "
                    + "image=\(zoomedImageFrame) displacement=\(zoomedImageFrame.origin.y - fitImageFrame.origin.y) "
                    + "viewer=\(secondVisit) asset=\(assets[1].id)",
                state: store.state,
            )
            #expect(secondCell.isAtFit == false)
            #expect(store.viewer?.token == secondVisit)
            #expect(store.viewer?.currentID == assets[1].id)
            #expect(!controller.canBeginDismissal(
                isDismissGesture: true,
                velocity: CGPoint(x: 0, y: 400),
            ))
            let zoomedPage = pager.contentOffset
            #expect(zoomedPage.x == pager.bounds.width)
            controller.scrollViewWillBeginDragging(pager)
            controller.scrollViewDidEndDragging(pager, willDecelerate: false)
            #expect(pager.contentOffset == zoomedPage)
            #expect(store.viewer?.currentID == assets[1].id)
            #expect(store.viewer?.token == secondVisit)

            let fitReturnedAt = ContinuousClock.now
            let fitReturnDeadline = fitReturnedAt.advanced(by: .seconds(5))
            secondCell.toggleCenteredZoom()
            var priorRecoveryPagerFrame: CGRect?
            var priorRecoveryImageFrame: CGRect?
            var stableRecoverySamples = 0
            try #require(await waitForObservation(
                "the next production double-tap recovers the same fit geometry",
                startedAt: fitReturnedAt,
                deadline: fitReturnDeadline,
                store: store,
                trace: trace,
            ) {
                guard secondCell.isAtFit,
                      imageScroll.zoomScale == imageScroll.minimumZoomScale,
                      store.viewer?.token == secondVisit,
                      store.viewer?.currentID == assets[1].id,
                      secondCell.window === window,
                      secondImage.window === window,
                      let pagerFrame = presentationFrame(of: pager, in: window),
                      let imageFrame = presentationFrame(of: secondImage, in: window)
                else {
                    stableRecoverySamples = 0
                    priorRecoveryPagerFrame = nil
                    priorRecoveryImageFrame = nil
                    return false
                }

                let exactFit = pagerFrame == fitPagerFrame && imageFrame == fitImageFrame
                if exactFit, priorRecoveryPagerFrame == pagerFrame, priorRecoveryImageFrame == imageFrame {
                    stableRecoverySamples += 1
                } else {
                    stableRecoverySamples = exactFit ? 1 : 0
                }
                priorRecoveryPagerFrame = pagerFrame
                priorRecoveryImageFrame = imageFrame
                return stableRecoverySamples >= 2
            })
            #expect(secondCell.isAtFit)
            #expect(pager.contentOffset == zoomedPage)
            trace.record(
                "fit recovery sampledAt=\(ContinuousClock.now) recoveryWindowStartedAt=\(fitReturnedAt) "
                    + "pager=\(fitPagerFrame) image=\(fitImageFrame) viewer=\(secondVisit) "
                    + "asset=\(assets[1].id)",
                state: store.state,
            )
            #expect(controller.canBeginDismissal(
                isDismissGesture: true,
                velocity: CGPoint(x: 0, y: 400),
            ))

            let startingPagerFrame = try #require(presentationFrame(of: pager, in: window))
            let startingImageFrame = try #require(presentationFrame(of: secondImage, in: window))
            let dismissalStartedAt = ContinuousClock.now
            let dismissalDeadline = dismissalStartedAt.advanced(by: .seconds(5))
            trace.record(
                "controlled production dismissal callback began sampledAt=\(dismissalStartedAt) "
                    + "viewer=\(secondVisit) asset=\(assets[1].id) "
                    + "pager=\(startingPagerFrame) image=\(startingImageFrame)",
                state: store.state,
            )
            controller.handleDismissalGesture(.began, translation: .zero, velocity: CGPoint(x: 0, y: 400))
            controller.handleDismissalGesture(
                .changed,
                translation: CGPoint(x: 0, y: 24),
                velocity: CGPoint(x: 0, y: 400),
            )
            trace.record("controlled production dismissal callback moved 24 points", state: store.state)
            let moved = await waitForObservation(
                "same-epoch pager and image presentation movement",
                startedAt: dismissalStartedAt,
                deadline: dismissalDeadline,
                store: store,
                trace: trace,
            ) {
                guard let pagerFrame = presentationFrame(of: pager, in: window),
                      let imageFrame = presentationFrame(of: secondImage, in: window)
                else {
                    return false
                }

                return pagerFrame.minY > startingPagerFrame.minY + 20
                    && imageFrame.minY > startingImageFrame.minY + 20
                    && pager.window === window
                    && secondCell.window === window
                    && secondImage.window === window
                    && store.viewer?.id == viewerID
                    && store.viewer?.token == secondVisit
                    && store.viewer?.currentID == assets[1].id
                    && secondImage.accessibilityValue == "2 of 3"
            }
            try #require(moved)
            let movedPagerFrame = try #require(presentationFrame(of: pager, in: window))
            let movedImageFrame = try #require(presentationFrame(of: secondImage, in: window))
            trace.record(
                "short drag displacement sampledAt=\(ContinuousClock.now) "
                    + "pager=\(movedPagerFrame.minY - startingPagerFrame.minY) "
                    + "image=\(movedImageFrame.minY - startingImageFrame.minY)",
                state: store.state,
            )

            trace.record("controlled production dismissal callback ended below threshold", state: store.state)
            controller.handleDismissalGesture(
                .ended,
                translation: CGPoint(x: 0, y: 24),
                velocity: .zero,
            )
            let reset = await waitForObservation(
                "exact pager and image presentation reset in the same Viewer epoch",
                startedAt: dismissalStartedAt,
                deadline: dismissalDeadline,
                store: store,
                trace: trace,
            ) {
                presentationFrame(of: pager, in: window) == startingPagerFrame
                    && presentationFrame(of: secondImage, in: window) == startingImageFrame
                    && pager.window === window
                    && secondCell.window === window
                    && secondImage.window === window
                    && store.viewer?.id == viewerID
                    && store.viewer?.token == secondVisit
                    && store.viewer?.currentID == assets[1].id
                    && secondImage.accessibilityValue == "2 of 3"
            }
            try #require(reset)
            let resetPagerFrame = try #require(presentationFrame(of: pager, in: window))
            let resetImageFrame = try #require(presentationFrame(of: secondImage, in: window))
            trace.record(
                "short drag reset sampledAt=\(ContinuousClock.now) "
                    + "pager=\(resetPagerFrame) image=\(resetImageFrame) "
                    + "viewer-id=\(viewerID) viewer-token=\(secondVisit) asset=\(assets[1].id)",
                state: store.state,
            )
            #expect(store.viewer?.token == secondVisit)
            #expect(store.viewer?.currentID == assets[1].id)

            let cancellationStartedAt = ContinuousClock.now
            trace.record(
                "controlled production cancellation callback began sampledAt=\(cancellationStartedAt) "
                    + "viewer=\(secondVisit) asset=\(assets[1].id) "
                    + "pager=\(startingPagerFrame) image=\(startingImageFrame)",
                state: store.state,
            )
            controller.handleDismissalGesture(.began, translation: .zero, velocity: CGPoint(x: 0, y: 400))
            controller.handleDismissalGesture(
                .changed,
                translation: CGPoint(x: 0, y: 24),
                velocity: CGPoint(x: 0, y: 400),
            )
            let cancellationMoved = await waitForObservation(
                "cancelled production gesture moves the mounted pager and image",
                startedAt: dismissalStartedAt,
                deadline: dismissalDeadline,
                store: store,
                trace: trace,
            ) {
                guard let pagerFrame = presentationFrame(of: pager, in: window),
                      let imageFrame = presentationFrame(of: secondImage, in: window)
                else {
                    return false
                }

                return pagerFrame.minY > startingPagerFrame.minY + 20
                    && imageFrame.minY > startingImageFrame.minY + 20
                    && pager.window === window
                    && secondCell.window === window
                    && secondImage.window === window
                    && store.viewer?.id == viewerID
                    && store.viewer?.token == secondVisit
                    && store.viewer?.currentID == assets[1].id
                    && secondImage.accessibilityValue == "2 of 3"
            }
            try #require(cancellationMoved)
            let cancellationMovedPagerFrame = try #require(presentationFrame(of: pager, in: window))
            let cancellationMovedImageFrame = try #require(presentationFrame(of: secondImage, in: window))
            trace.record(
                "cancelled gesture displacement sampledAt=\(ContinuousClock.now) "
                    + "pager=\(cancellationMovedPagerFrame.minY - startingPagerFrame.minY) "
                    + "image=\(cancellationMovedImageFrame.minY - startingImageFrame.minY)",
                state: store.state,
            )
            controller.handleDismissalGesture(.cancelled, translation: .zero, velocity: .zero)
            let cancellationReset = await waitForObservation(
                "cancelled production gesture resets exact pager and image frames in the same Viewer epoch",
                startedAt: dismissalStartedAt,
                deadline: dismissalDeadline,
                store: store,
                trace: trace,
            ) {
                presentationFrame(of: pager, in: window) == startingPagerFrame
                    && presentationFrame(of: secondImage, in: window) == startingImageFrame
                    && pager.window === window
                    && secondCell.window === window
                    && secondImage.window === window
                    && store.viewer?.id == viewerID
                    && store.viewer?.token == secondVisit
                    && store.viewer?.currentID == assets[1].id
                    && secondImage.accessibilityValue == "2 of 3"
            }
            try #require(cancellationReset)
            trace.record(
                "cancelled gesture exact reset sampledAt=\(ContinuousClock.now) "
                    + "pager=\(startingPagerFrame) image=\(startingImageFrame) "
                    + "viewer-id=\(viewerID) viewer-token=\(secondVisit) asset=\(assets[1].id)",
                state: store.state,
            )
            #expect(store.viewer?.token == secondVisit)
            #expect(store.viewer?.currentID == assets[1].id)

            let fullDismissStartedAt = ContinuousClock.now
            let fullDismissDeadline = fullDismissStartedAt.advanced(by: .seconds(5))
            let fullDismissDistance = pager.bounds.height * 0.30
            trace.record("authorized full dismissal begins after the settled short drag", state: store.state)
            controller.handleDismissalGesture(.began, translation: .zero, velocity: CGPoint(x: 0, y: 400))
            controller.handleDismissalGesture(
                .changed,
                translation: CGPoint(x: 0, y: fullDismissDistance),
                velocity: CGPoint(x: 0, y: 400),
            )
            controller.handleDismissalGesture(
                .ended,
                translation: CGPoint(x: 0, y: fullDismissDistance),
                velocity: .zero,
            )
            let gridRestored = await waitForObservation(
                "authorized dismissal detaches Viewer and restores the Library grid",
                startedAt: fullDismissStartedAt,
                deadline: fullDismissDeadline,
                store: store,
                trace: trace,
            ) {
                store.viewer == nil
                    && pager.window !== window
                    && store.selectedTab == .library
                    && descendants(of: MediaGridCell.self, in: window).contains {
                        $0.assetID == assets[0].id && $0.window === window
                    }
            }
            try #require(gridRestored)

            let reopenStartedAt = ContinuousClock.now
            let reopenDeadline = reopenStartedAt.advanced(by: .seconds(5))
            try #require(activateLibraryCell(for: assets[0].id, in: window))
            let reopenedViewer = try #require(store.viewer)
            #expect(reopenedViewer.id != viewerID)
            #expect(reopenedViewer.token != viewerToken)
            try #require(await waitForObservation(
                "restored Library can open a fresh Viewer interaction",
                startedAt: reopenStartedAt,
                deadline: reopenDeadline,
                store: store,
                trace: trace,
            ) {
                store.viewer?.id == reopenedViewer.id
                    && store.viewer?.token == reopenedViewer.token
                    && store.viewer?.currentID == assets[0].id
                    && descendants(of: UICollectionView.self, in: window).contains {
                        $0.accessibilityIdentifier == "media-viewer.pager" && $0.window === window
                    }
            })
            let continuedUsabilityStartedAt = ContinuousClock.now
            let continuedUsabilityDeadline = continuedUsabilityStartedAt.advanced(by: .seconds(5))
            let reopenToken = try #require(store.viewer?.token)
            let reopenDismissal = store.send(.viewer(reopenToken, .dismissed))
            try #require(await waitForObservation(
                "reopened Viewer Back returns to the usable Library grid",
                startedAt: continuedUsabilityStartedAt,
                deadline: continuedUsabilityDeadline,
                store: store,
                trace: trace,
            ) {
                store.viewer == nil
                    && store.selectedTab == .library
                    && descendants(of: MediaGridCell.self, in: window).contains {
                        $0.assetID == assets[0].id && $0.window === window
                    }
            })
            await reopenDismissal.finish()
        }

        /// Sends a mounted cell through the collection's production selection delegate.
        private func activateLibraryCell(for assetID: UUID, in window: UIWindow) -> Bool {
            activateGridCell(for: assetID, in: window)
        }

        private func activateGridCell(for assetID: UUID, in window: UIWindow) -> Bool {
            let matchingCells = descendants(of: MediaGridCell.self, in: window).filter {
                $0.assetID == assetID && $0.window === window
            }
            guard matchingCells.count == 1, let cell = matchingCells.first,
                  let grid = descendants(of: UICollectionView.self, in: window).first(where: {
                      $0.indexPath(for: cell) != nil
                  }),
                  let indexPath = grid.indexPath(for: cell),
                  let coordinator = grid.delegate as? MediaGridCollectionView.Coordinator
            else {
                return false
            }

            grid.selectItem(at: indexPath, animated: false, scrollPosition: [])
            coordinator.collectionView(grid, didSelectItemAt: indexPath)
            return true
        }

        private func waitForObservation(
            _ name: String,
            startedAt: ContinuousClock.Instant,
            deadline: ContinuousClock.Instant,
            store: StoreOf<VaultShellFeature>,
            trace: WarningTrace,
            condition: () -> Bool,
        ) async -> Bool {
            let clock = ContinuousClock()
            let (frames, emitter) = AsyncStream<ContinuousClock.Instant>
                .makeStream(bufferingPolicy: .bufferingNewest(1))
            let frameTarget = FrameTarget { emitter.yield(clock.now) }
            let link = CADisplayLink(target: frameTarget, selector: #selector(FrameTarget.frame))
            link.add(to: .main, forMode: .common)
            let timeout = Task {
                do {
                    try await clock.sleep(until: deadline)
                } catch {
                    return
                }
                emitter.finish()
            }
            defer {
                link.invalidate()
                emitter.finish()
                timeout.cancel()
            }

            var stableFrames = 0
            var lastObservation: (ContinuousClock.Instant, ContinuousClock.Instant, Bool)?
            for await acquiredAt in frames {
                guard acquiredAt < deadline else {
                    break
                }

                let matched = condition()
                let decidedAt = clock.now
                lastObservation = (acquiredAt, decidedAt, matched)
                guard decidedAt < deadline else {
                    break
                }

                stableFrames = matched ? stableFrames + 1 : 0
                guard stableFrames >= 2 else {
                    continue
                }

                trace.record(
                    "observation \(name) acquired=+\(startedAt.duration(to: acquiredAt)) "
                        + "decision=+\(startedAt.duration(to: decidedAt)) "
                        + "deadline=+\(startedAt.duration(to: deadline)) stableFrames=\(stableFrames) passed=true",
                    state: store.state,
                )
                return true
            }

            let decidedAt = clock.now
            if let lastObservation {
                trace.record(
                    "observation \(name) timed out acquired=+\(startedAt.duration(to: lastObservation.0)) "
                        + "decision=+\(startedAt.duration(to: lastObservation.1)) "
                        + "deadline=+\(startedAt.duration(to: deadline)) lastValue=\(lastObservation.2) "
                        + "finalDecision=+\(startedAt.duration(to: decidedAt)) passed=false",
                    state: store.state,
                )
            } else {
                trace.record(
                    "observation \(name) timed out with no sample "
                        + "deadline=+\(startedAt.duration(to: deadline)) "
                        + "finalDecision=+\(startedAt.duration(to: decidedAt)) passed=false",
                    state: store.state,
                )
            }
            return false
        }

        private func waitForDisplayFrames(
            _ count: Int,
            check: (Int) throws -> Void,
        ) async throws {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            let (frames, emitter) = AsyncStream<ContinuousClock.Instant>.makeStream(
                bufferingPolicy: .bufferingNewest(1),
            )
            let frameTarget = FrameTarget { emitter.yield(clock.now) }
            let link = CADisplayLink(target: frameTarget, selector: #selector(FrameTarget.frame))
            link.add(to: .main, forMode: .common)
            let timeout = Task {
                do {
                    try await clock.sleep(until: deadline)
                } catch {
                    return
                }
                emitter.finish()
            }
            defer {
                link.invalidate()
                emitter.finish()
                timeout.cancel()
            }
            try await ViewerDisplayFrameWait.wait(
                for: frames,
                count: count,
                deadline: deadline,
                check: check,
            )
        }

        private func presentationFrame(of view: UIView, in window: UIWindow) -> CGRect? {
            guard view.window === window,
                  let sourceLayer = view.layer.presentation(),
                  let targetLayer = window.layer.presentation()
            else {
                return nil
            }

            return sourceLayer.convert(sourceLayer.bounds, to: targetLayer)
        }

        /// Finds mounted UIKit views without relying on SwiftUI's private accessibility tree.
        private func descendants<ViewType: UIView>(of _: ViewType.Type, in root: UIView) -> [ViewType] {
            var pending = [root]
            var visited = Set<ObjectIdentifier>()
            var matches: [ViewType] = []
            while let current = pending.popLast() {
                guard visited.insert(ObjectIdentifier(current)).inserted else {
                    continue
                }

                if let match = current as? ViewType {
                    matches.append(match)
                }
                pending.append(contentsOf: current.subviews)
            }
            return matches
        }

        /// Applies a production command to the in-memory projection used by the mounted test shell.
        private nonisolated static func apply(_ command: CollectionCommand, to projection: inout CollectionProjection) {
            var contents = projection.contents
            switch command {
            case let .setFavorite(assetID, value):
                if value {
                    contents.favoriteIDs.insert(assetID)
                } else {
                    contents.favoriteIDs.remove(assetID)
                }
            case let .add(albumID, assetIDs, date):
                for assetID in assetIDs where !contents.memberships.contains(where: {
                    $0.albumID == albumID && $0.assetID == assetID
                }) {
                    contents.memberships.append(AlbumMembership(albumID: albumID, assetID: assetID, addedAt: date))
                }
            case let .remove(albumID, assetIDs):
                contents.memberships.removeAll { $0.albumID == albumID && assetIDs.contains($0.assetID) }
            case let .create(id, name, assetIDs, date):
                contents.albums.append(Album(id: id, name: name, createdAt: date))
                for assetID in assetIDs {
                    contents.memberships.append(AlbumMembership(albumID: id, assetID: assetID, addedAt: date))
                }
            case let .delete(albumID):
                contents.albums.removeAll { $0.id == albumID }
                contents.memberships.removeAll { $0.albumID == albumID }
            }
            projection = CollectionProjection(
                library: projection.library,
                contents: contents,
                revision: projection.revision + 1,
            )
        }

        private static let fixtureImage: Data = UIGraphicsImageRenderer(size: CGSize(width: 1_000, height: 700))
            .pngData { renderer in
                UIColor.systemTeal.setFill()
                renderer.fill(CGRect(x: 0, y: 0, width: 1_000, height: 700))
                UIColor.systemOrange.setFill()
                renderer.fill(CGRect(x: 270, y: 120, width: 460, height: 460))
            }

        private static var fixtureAssets: [MediaAsset] {
            let firstImportedAt = fixtureDate
            return [
                asset(id: 4, filename: "library-action-item.png", importedAt: firstImportedAt.addingTimeInterval(456)),
                asset(id: 5, filename: "favorite-action-item.png", importedAt: firstImportedAt.addingTimeInterval(123)),
                asset(id: 6, filename: "album-action-item.png", importedAt: firstImportedAt),
            ]
        }

        private static var fixtureDate: Date {
            Date(timeIntervalSince1970: 1_725_000_000)
        }

        private static func asset(id: Int, filename: String, importedAt: Date) -> MediaAsset {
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
            return MediaAsset(id: assetID, kind: .stillImage, importedAt: importedAt, resources: [resource])
        }

        private static func requiredUUID(_ suffix: Int) -> UUID {
            guard let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", suffix)) else {
                preconditionFailure("Invalid deterministic organization fixture identifier")
            }

            return id
        }
    }
}

private struct CommandReceipt: Equatable, Sendable {
    let command: CollectionCommand
    let session: CollectionSession
    let revision: UInt64
}

/// Records warning keys and mounted presentation changes on one monotonic clock.
@MainActor
private final class WarningTrace {
    weak var window: UIWindow?
    private(set) var gridRestoreTimes: [ContinuousClock.Instant] = []
    private let start = ContinuousClock.now
    private var entries: [String] = []
    nonisolated func reduction(_ phase: String, event: MediaCollectionsFeature.Action, state: VaultShellFeature.State) {
        let detail: String
        switch event {
        case let .gridPreferencesLoaded(session, loadID, epoch, result):
            detail = "gridPreferencesLoaded session=\(session.id) load=\(loadID) epoch=\(epoch) result=\(result)"
        case let .gridPreferenceChanged(session, destination, preferences):
            detail = "gridPreferenceChanged session=\(session.id) destination=\(destination) preferences=\(preferences)"
        case let .gridPreferencesSaved(session, loadID, destination, version, result):
            let outcome =
                switch result {
                case let .success(saved):
                    "success/\(saved)"
                case let .failure(error):
                    "failure/\(error)"
                }
            detail = "gridPreferencesSaved session=\(session.id) load=\(loadID) key=\(destination)/v\(version) result=\(outcome)"
        case let .gridPreferencesSaveAlertDismissed(session, destination, version):
            detail = "gridPreferencesSaveAlertDismissed session=\(session.id) key=\(destination)/v\(version)"
        default:
            return
        }

        MainActor.assumeIsolated {
            record("\(phase) \(detail)", state: state)
        }
    }

    private var presentation: String {
        let root = window?.rootViewController
        guard let alert = root?.presentedViewController as? UIAlertController else {
            return "alert=none rootHasPresentation=\(root?.presentedViewController != nil)"
        }

        let actions = alert.actions.lazy.map { "\($0.title ?? "-")/enabled=\($0.isEnabled)" }.joined(separator: ",")
        return "alert=\(ObjectIdentifier(alert)) title=\(alert.title ?? "-") message=\(alert.message ?? "-")"
            + " attached=\(alert.viewIfLoaded?.window === window) presenting=\(alert.isBeingPresented)"
            + " dismissing=\(alert.isBeingDismissed) actions=[\(actions)]"
    }

    func record(_ event: String, state: VaultShellFeature.State) {
        let elapsed = start.duration(to: .now)
        let collections = state.collections
        let session = collections.session?.id.uuidString ?? "none"
        let queue = collections.pendingGridPreferencesSaveAlerts.map { "\($0.destination)/v\($0.version)" }
        let viewer = state.viewer.map(\.id.uuidString) ?? "none"
        let line = "ViewerWarning #\(entries.count + 1) +\(elapsed) \(event) selected=\(state.selectedTab)"
            + " session=\(session) viewer=\(viewer) queue=[\(queue.joined(separator: ","))] \(presentation)"
        entries.append(line)
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    func recordFrame(
        _ diagnostic: String,
        sampledAt: ContinuousClock.Instant,
        relativeTo start: ContinuousClock.Instant,
    ) {
        let elapsed = start.duration(to: sampledAt)
        let line = "ViewerWarning frame +\(elapsed) \(diagnostic)"
        entries.append(line)
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    func recordGridRestore(_ entry: MediaViewerEntry, state: VaultShellFeature.State) {
        let restoredAt = ContinuousClock.now
        gridRestoreTimes.append(restoredAt)
        recordFrame(
            "production viewerGridRestored destination=\(entry.destination) session=\(entry.session.id)"
                + " selectedAsset=\(entry.selectedID) viewer=\(state.viewer?.id.uuidString ?? "none")",
            sampledAt: restoredAt,
            relativeTo: start,
        )
    }

    func attach() {
        Attachment.record(entries.joined(separator: "\n"), named: "Viewer warning presentation trace.txt")
    }
}

@MainActor
private final class FrameTarget: NSObject {
    let tick: () -> Void

    init(tick: @escaping () -> Void) {
        self.tick = tick
    }

    @objc
    func frame() {
        tick()
    }
}
