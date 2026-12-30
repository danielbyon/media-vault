//
//  BrowserViewInteractionTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import Clocks
import Combine
import ComposableArchitecture
import CoreFoundation
import CoreGraphics
import Dependencies
import Foundation
import FoundationTestSupport
import ObjectiveC
import QuartzCore
import SwiftUI
import Testing
import UIKit
import UIUtilities
import WebKit
@testable import BrowserFeature

extension AppHostedUITests {
    @Suite("Browser view interaction boundaries", .serialized)
    @MainActor
    struct BrowserViewInteractionTests {
        @Test("Browsing a web tab mounts one interactive omnibox owner")
        func browsingWebTabMountsOneOmnibox() throws {
            let url = try #require(URL(string: "https://example.com"))
            let tab = BrowserTab.web(id: BrowserTabID(UUID(1)), url: url)
            let store = makeBrowserViewStore(initialState: BrowserFeature.State.readyForTesting(
                tabs: [tab],
                selectedTabID: tab.id,
            ))
            let hostingController = UIHostingController(rootView: BrowserView(store: store))
            let window = mount(hostingController, size: CGSize(width: 390, height: 844))
            defer {
                BrowserWebKitAdapter.shared.destroyContext(for: tab.id)
                window.isHidden = true
                window.rootViewController = nil
            }

            #expect(descendants(of: hostingController.view, matching: UITextField.self).count == 1)
            let textField = try #require(descendants(of: hostingController.view, matching: UITextField.self).first)
            #expect(textField.autocorrectionType == .no)
            #expect(textField.autocapitalizationType == .none)
            #expect(textField.keyboardType == .webSearch)
        }

        @Test("Mounted card surface is inside an enabled overflowing Tab Overview scroll surface")
        func mountedCardSurfaceIsInsideEnabledOverflowingTabOverviewScrollSurface() async throws {
            let tabIDs = (0 ..< 24).map { BrowserTabID(UUID(9_086_100 + $0)) }
            let selectedTabID = tabIDs[0]
            let store = makeBrowserViewStore(
                initialState: BrowserFeature.State.readyForTesting(
                    tabs: tabIDs.map { .startPage(id: $0) },
                    selectedTabID: selectedTabID,
                    presentation: .tabOverview,
                ),
            )
            let coordinator = BrowserTabTransitionUIKitCoordinator()
            let hostingController = UIHostingController(
                rootView: BrowserView(store: store, transitionCoordinator: coordinator)
                    .environment(\.horizontalSizeClass, .compact),
            )
            let window = mount(hostingController, size: CGSize(width: 390, height: 844))
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }

            let scrollView = try #require(await waitForTabOverviewScrollView(in: hostingController))
            #expect(scrollView.isScrollEnabled)
            #expect(scrollView.panGestureRecognizer.isEnabled)
            #expect(scrollView.contentSize.height > scrollView.bounds.height)
            let cardSurface = try #require(coordinator.surfaceRegistry.view(for: .card(selectedTabID)))
            #expect(cardSurface.isDescendant(of: scrollView))

            let initialOffset = scrollView.contentOffset
            let maximumVerticalOffset = scrollView.contentSize.height - scrollView.bounds.height
            let requestedVerticalOffset = min(initialOffset.y + 100, maximumVerticalOffset)
            #expect(requestedVerticalOffset > initialOffset.y)
            // Programmatic movement is a structural smoke check, not a physical-pan simulation.
            scrollView.setContentOffset(
                CGPoint(x: initialOffset.x, y: requestedVerticalOffset),
                animated: false,
            )

            #expect(scrollView.contentOffset.y == requestedVerticalOffset)
            #expect(store.state.presentation == .tabOverview)
            #expect(store.state.selectedTabID == selectedTabID)
        }

        @Test(
            "Scene deactivation commits the latest overview position and cancels its fallback",
            .timeLimit(.minutes(1)),
        )
        func sceneDeactivationCommitsLatestOverviewPosition() async throws {
            let first = BrowserTabID(UUID(9_020))
            let second = BrowserTabID(UUID(9_021))
            let third = BrowserTabID(UUID(9_022))
            var initialState = BrowserFeature.State.readyForTesting(
                tabs: [.startPage(id: first), .startPage(id: second), .startPage(id: third)],
                selectedTabID: first,
                presentation: .tabOverview,
            )
            initialState.tabOverviewScrollPosition = first
            let store = makeBrowserViewStore(initialState: initialState)
            let clock = SceneDeactivationFallbackClock()
            let adapter = withDependencies {
                $0.continuousClock = clock
            } operation: {
                BrowserTabOverviewScrollPosition(persistedPosition: first)
            }
            adapter.updateScrollPhase(.animating)
            #expect(adapter.updateLivePosition(second))

            var fallbackWasCalled = false
            adapter.scheduleStableFallback(after: .milliseconds(50)) {
                fallbackWasCalled = true
                clock.recordFallbackCompletion()
            }
            let requestedDuration = await clock.waitForRegistration()
            #expect(requestedDuration == .milliseconds(50))

            BrowserView.commitTabOverviewScrollPositionForInactiveScene(
                .active,
                store: store,
                adapter: adapter,
            )
            #expect(store.state.tabOverviewScrollPosition == first)

            BrowserView.commitTabOverviewScrollPositionForInactiveScene(
                .inactive,
                store: store,
                adapter: adapter,
            )
            let releaseWasNeeded = clock.releaseIfStillSuspended()
            #expect(!releaseWasNeeded, "The inactive-scene commit must cancel the pending fallback sleep.")
            let sleepTermination = await clock.waitForTermination()
            if releaseWasNeeded {
                await clock.waitForFallbackCompletion()
            }
            #expect(sleepTermination == .cancelled)
            #expect(store.state.tabOverviewScrollPosition == second)
            #expect(adapter.persistedPosition == second)

            BrowserView.commitTabOverviewScrollPositionForInactiveScene(
                .background,
                store: store,
                adapter: adapter,
            )
            #expect(!fallbackWasCalled)
            #expect(store.state.tabOverviewScrollPosition == second)

            adapter.prepareForOverviewTransition()
            adapter.updateScrollPhase(.idle)
            adapter.updateFullyVisibleTargetIDs([second])
            let token = 1
            #expect(adapter.requestTransitionTarget(first, transitionToken: token) == .requested)
            #expect(adapter.updateLivePosition(first))
            adapter.invalidateTransitionRequest(for: token)
            #expect(adapter.transitionDrivenPosition == nil)
            BrowserView.commitTabOverviewScrollPositionForInactiveScene(.inactive, store: store, adapter: adapter)
            #expect(store.tabOverviewScrollPosition == second)
            #expect(adapter.persistedPosition == second)

            adapter.updateScrollPhase(.tracking)
            #expect(adapter.updateLivePosition(third))
            adapter.updateScrollPhase(.interacting)
            BrowserView.commitTabOverviewScrollPositionForInactiveScene(.inactive, store: store, adapter: adapter)
            #expect(store.tabOverviewScrollPosition == third)
            #expect(adapter.persistedPosition == third)
        }

        @Test("Browsing dismissal scope contains the page surface and Browser chrome")
        func browsingDismissalScopeContainsPageAndChrome() throws {
            let url = try #require(URL(string: "https://example.com"))
            let tab = BrowserTab.web(id: BrowserTabID(UUID(1)), url: url)
            var initialState = BrowserFeature.State.readyForTesting(tabs: [tab], selectedTabID: tab.id)
            initialState.profileLifecycle = .ready
            BrowserWebKitAdapter.shared.execute(.configureProfile(
                profile: .persistentPrivate,
                retiringTabIDs: [],
            ))
            let store = makeBrowserViewStore(initialState: initialState)
            let hostingController = UIHostingController(rootView: BrowserView(store: store))
            let window = mount(hostingController, size: CGSize(width: 390, height: 844))
            defer {
                BrowserWebKitAdapter.shared.destroyContext(for: tab.id)
                window.isHidden = true
                window.rootViewController = nil
            }

            let pageSurface = try #require(allViews(in: hostingController.view).compactMap { $0 as? WKWebView }.first)
            let chromeControl = try #require(allViews(in: hostingController.view).compactMap { $0 as? UIButton }.first)
            let dismissalRecognizer = try #require(
                browserDismissalRecognizers(in: hostingController.view).first,
            )

            #expect(browserDismissalRecognizers(in: hostingController.view).count == 1)
            #expect(dismissalRecognizer.view === hostingController.view)
            #expect(dismissalRecognizer.delaysTouchesBegan == false)
            #expect(dismissalRecognizer.delaysTouchesEnded == false)
            #expect(pageSurface.scrollView.keyboardDismissMode == .interactive)
            #expect(hostingController.view.bounds.contains(center(of: pageSurface, in: hostingController.view)))
            #expect(hostingController.view.bounds.contains(center(of: chromeControl, in: hostingController.view)))
        }

        @Test("Start Page native host receives interactive keyboard dismissal")
        func startPageNativeHostReceivesInteractiveDismissal() throws {
            let store = makeBrowserViewStore(initialState: BrowserFeature.State
                .readyForTesting(initialTabID: BrowserTabID(UUID(1))))
            let hostingController = UIHostingController(rootView: BrowserView(store: store))
            let window = mount(hostingController, size: CGSize(width: 390, height: 844))
            let textField = try #require(descendants(of: hostingController.view, matching: UITextField.self).first)

            #expect(textField.autocorrectionType == .no)
            #expect(textField.autocapitalizationType == .none)
            #expect(textField.keyboardType == .webSearch)
            #expect(
                descendants(of: hostingController.view, matching: UIScrollView.self)
                    .contains(where: { $0.keyboardDismissMode == .interactive }),
            )
            #expect(
                browserDismissalRecognizers(in: hostingController.view).count == 1,
            )
            #expect(hostingController.view.bounds.contains(center(of: textField, in: hostingController.view)))

            window.isHidden = true
            window.rootViewController = nil
        }

        @Test("WebKit presentation readiness requires two stable display turns")
        func webKitPresentationReadinessRequiresTwoStableDisplayTurns() async throws {
            let tabID = BrowserTabID(UUID(9_008))
            let registry = BrowserTabTransitionSurfaceRegistry()
            var readinessEvents: [BrowserTabTransitionEvent] = []
            registry.onEvent = { readinessEvents.append($0) }
            let rootViewController = UIViewController()
            let window = mount(rootViewController, size: CGSize(width: 390, height: 700))
            let webView = WKWebView(frame: rootViewController.view.bounds)
            let adapter = BrowserWebKitAdapter(makeWebView: { _, _ in webView })
            let readinessCoordinator = BrowserWebKitReadinessCoordinator(
                adapter: adapter,
                automaticallyAdvancesDisplayTurns: false,
            )
            let coordinator = BrowserWebView.Coordinator(
                onRefresh: {},
                transitionRegistry: registry,
                readinessCoordinator: readinessCoordinator,
                adapter: adapter,
            )
            _ = adapter.ensureContext(for: tabID)
            rootViewController.view.addSubview(webView)
            rootViewController.view.layoutIfNeeded()
            defer {
                coordinator.invalidateReadinessProbe()
                adapter.destroyContext(for: tabID)
                window.isHidden = true
                window.rootViewController = nil
            }

            webView.loadHTMLString(
                webKitTestDocument(
                    text: "Stable presentation",
                    background: "#d94a5a",
                    includeVisibleText: false,
                ),
                baseURL: nil,
            )
            try await waitForWebKitDocument(in: webView, expectedText: "Stable presentation")
            registry.register(
                webView,
                for: .content(tabID),
                representation: .live,
                isReady: false,
            )

            coordinator.scheduleReadinessProbe(
                for: webView,
                tabID: tabID,
                readinessContext: .init(),
            )
            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(registry.isReady(for: .content(tabID)) == false)
            #expect(!readinessEvents.contains(.targetPresentationReady(tabID)))

            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(registry.isReady(for: .content(tabID)))
            #expect(readinessEvents.count(where: { $0 == .targetPresentationReady(tabID) }) == 1)
            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(readinessEvents.count(where: { $0 == .targetPresentationReady(tabID) }) == 1)
            #expect(!readinessEvents.contains(.targetPresentationUnavailable(tabID)))
        }

        @Test("Presentation readiness resets its stable-turn barrier when an opaque cover appears")
        func presentationReadinessResetsAfterOpaqueCover() async throws {
            let tabID = BrowserTabID(UUID(9_009))
            let registry = BrowserTabTransitionSurfaceRegistry()
            var readinessEvents: [BrowserTabTransitionEvent] = []
            registry.onEvent = { readinessEvents.append($0) }
            let rootViewController = UIViewController()
            let window = mount(rootViewController, size: CGSize(width: 390, height: 700))
            let webView = WKWebView(frame: rootViewController.view.bounds)
            let adapter = BrowserWebKitAdapter(makeWebView: { _, _ in webView })
            let readinessCoordinator = BrowserWebKitReadinessCoordinator(
                adapter: adapter,
                automaticallyAdvancesDisplayTurns: false,
            )
            let coordinator = BrowserWebView.Coordinator(
                onRefresh: {},
                transitionRegistry: registry,
                readinessCoordinator: readinessCoordinator,
                adapter: adapter,
            )
            _ = adapter.ensureContext(for: tabID)
            rootViewController.view.addSubview(webView)
            rootViewController.view.layoutIfNeeded()
            defer {
                coordinator.invalidateReadinessProbe()
                adapter.destroyContext(for: tabID)
                window.isHidden = true
                window.rootViewController = nil
            }

            webView.loadHTMLString(
                webKitTestDocument(
                    text: "Covered presentation",
                    background: "#d94a5a",
                    includeVisibleText: false,
                ),
                baseURL: nil,
            )
            try await waitForWebKitDocument(in: webView, expectedText: "Covered presentation")
            registry.register(
                webView,
                for: .content(tabID),
                representation: .live,
                isReady: false,
            )
            coordinator.scheduleReadinessProbe(
                for: webView,
                tabID: tabID,
                readinessContext: .init(),
            )

            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(registry.isReady(for: .content(tabID)) == false)

            let behindCover = UIView(frame: webView.bounds)
            behindCover.backgroundColor = .systemBlue
            behindCover.isOpaque = true
            behindCover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            webView.insertSubview(
                behindCover,
                belowSubview: webView.scrollView,
            )
            webView.layoutIfNeeded()
            #expect(BrowserWebKitPresentationGuard.hasOpaqueCover(in: webView) == false)
            behindCover.removeFromSuperview()

            let partialCover = UIView(frame: CGRect(x: 0, y: 0, width: 80, height: 80))
            partialCover.backgroundColor = .systemBlue
            partialCover.isOpaque = true
            webView.addSubview(partialCover)
            #expect(BrowserWebKitPresentationGuard.hasOpaqueCover(in: webView) == false)
            partialCover.removeFromSuperview()

            let cover = UIView(frame: webView.bounds)
            cover.backgroundColor = .systemBlue
            cover.isOpaque = true
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            webView.addSubview(cover)
            webView.layoutIfNeeded()
            #expect(BrowserWebKitPresentationGuard.hasOpaqueCover(in: webView))

            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(registry.isReady(for: .content(tabID)) == false)
            #expect(readinessEvents.count(where: { $0 == .targetPresentationBlocked(tabID) }) == 1)

            cover.removeFromSuperview()
            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(registry.isReady(for: .content(tabID)) == false)
            readinessCoordinator.advanceReadinessTurnForTesting()

            #expect(registry.isReady(for: .content(tabID)))
            #expect(readinessEvents.count(where: { $0 == .targetPresentationReady(tabID) }) == 1)
            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(readinessEvents.count(where: { $0 == .targetPresentationReady(tabID) }) == 1)
        }

        @Test("A fresh-commit requirement prevents a previously committed document from becoming ready")
        func freshCommitRequirementBlocksPreviouslyCommittedDocument() async throws {
            let tabID = BrowserTabID(UUID(9_010))
            let registry = BrowserTabTransitionSurfaceRegistry()
            var readinessEvents: [BrowserTabTransitionEvent] = []
            registry.onEvent = { readinessEvents.append($0) }
            let rootViewController = UIViewController()
            let window = mount(rootViewController, size: CGSize(width: 390, height: 700))
            let webView = WKWebView(frame: rootViewController.view.bounds)
            let adapter = BrowserWebKitAdapter(makeWebView: { _, _ in webView })
            let readinessCoordinator = BrowserWebKitReadinessCoordinator(
                adapter: adapter,
                automaticallyAdvancesDisplayTurns: false,
            )
            let coordinator = BrowserWebView.Coordinator(
                onRefresh: {},
                transitionRegistry: registry,
                readinessCoordinator: readinessCoordinator,
                adapter: adapter,
            )
            _ = adapter.ensureContext(for: tabID)
            rootViewController.view.addSubview(webView)
            rootViewController.view.layoutIfNeeded()
            defer {
                coordinator.invalidateReadinessProbe()
                adapter.destroyContext(for: tabID)
                window.isHidden = true
                window.rootViewController = nil
            }

            webView.loadHTMLString(
                webKitTestDocument(
                    text: "Fresh commit",
                    background: "#d94a5a",
                    includeVisibleText: false,
                ),
                baseURL: nil,
            )
            try await waitForWebKitDocument(in: webView, expectedText: "Fresh commit")
            registry.register(
                webView,
                for: .content(tabID),
                representation: .live,
                isReady: false,
            )
            coordinator.scheduleReadinessProbe(
                for: webView,
                tabID: tabID,
                readinessContext: .init(navigationOperationID: .init()),
            )

            for _ in 0 ..< 3 {
                readinessCoordinator.advanceReadinessTurnForTesting()
            }
            #expect(registry.isReady(for: .content(tabID)) == false)
            #expect(!readinessEvents.contains(.targetPresentationReady(tabID)))

            coordinator.scheduleReadinessProbe(
                for: webView,
                tabID: tabID,
                readinessContext: .init(),
            )
            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(registry.isReady(for: .content(tabID)) == false)
            readinessCoordinator.advanceReadinessTurnForTesting()

            #expect(registry.isReady(for: .content(tabID)))
            #expect(readinessEvents.count(where: { $0 == .targetPresentationReady(tabID) }) == 1)
            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(readinessEvents.count(where: { $0 == .targetPresentationReady(tabID) }) == 1)
        }

        @Test("A WebView with the wrong adapter identity becomes unavailable")
        func wrongAdapterIdentityBecomesUnavailable() {
            let tabID = BrowserTabID(UUID(9_011))
            let rootViewController = UIViewController()
            let window = mount(rootViewController, size: CGSize(width: 390, height: 700))
            let ownedWebView = WKWebView(frame: rootViewController.view.bounds)
            let foreignWebView = WKWebView(frame: rootViewController.view.bounds)
            let adapter = BrowserWebKitAdapter(makeWebView: { _, _ in ownedWebView })
            let readinessCoordinator = BrowserWebKitReadinessCoordinator(
                adapter: adapter,
                automaticallyAdvancesDisplayTurns: false,
            )
            var results: [BrowserWebKitReadinessResult] = []
            _ = adapter.ensureContext(for: tabID)
            rootViewController.view.addSubview(foreignWebView)
            rootViewController.view.layoutIfNeeded()
            defer {
                readinessCoordinator.invalidate()
                adapter.destroyContext(for: tabID)
                window.isHidden = true
                window.rootViewController = nil
            }

            readinessCoordinator.schedule(
                for: foreignWebView,
                tabID: tabID,
                readinessContext: .init(),
                onResult: { results.append($0) },
                onPresentationBlocked: {},
            )
            for _ in 0 ..< BrowserWebKitReadinessProbe.maximumReadinessTurns {
                readinessCoordinator.advanceReadinessTurnForTesting()
            }
            readinessCoordinator.advanceReadinessTurnForTesting()

            #expect(results.count == 1)
            if case .unavailable? = results.first {
                // Expected terminal result.
            } else {
                Issue.record("A foreign WebView must not become presentation-ready")
            }
        }

        @Test("An invalid WebKit destination becomes unavailable once")
        func invalidWebKitDestinationBecomesUnavailableOnce() async {
            let tabID = BrowserTabID(UUID(9_012))
            let rootViewController = UIViewController()
            let window = mount(rootViewController, size: CGSize(width: 390, height: 700))
            let webView = WKWebView(frame: rootViewController.view.bounds)
            let adapter = BrowserWebKitAdapter(makeWebView: { _, _ in webView })
            let readinessCoordinator = BrowserWebKitReadinessCoordinator(adapter: adapter)
            var results: [BrowserWebKitReadinessResult] = []
            _ = adapter.ensureContext(for: tabID)
            rootViewController.view.addSubview(webView)
            rootViewController.view.layoutIfNeeded()
            defer {
                readinessCoordinator.invalidate()
                adapter.destroyContext(for: tabID)
                window.isHidden = true
                window.rootViewController = nil
            }

            readinessCoordinator.schedule(
                for: webView,
                tabID: tabID,
                readinessContext: .init(),
                onResult: { results.append($0) },
                onPresentationBlocked: {},
            )
            for _ in 0 ..< 200 where results.isEmpty {
                await waitForDisplayTurn()
            }

            #expect(results.count == 1)
            if case .unavailable? = results.first {
                // Expected terminal result.
            } else {
                Issue.record("An uncommitted WebView must not become presentation-ready")
            }
        }

        @Test("Canceling presentation readiness invalidates a pending probe and permits rescheduling")
        func cancelingPresentationReadinessPermitsRescheduling() async throws {
            let tabID = BrowserTabID(UUID(9_013))
            let rootViewController = UIViewController()
            let window = mount(rootViewController, size: CGSize(width: 390, height: 700))
            let webView = WKWebView(frame: rootViewController.view.bounds)
            let adapter = BrowserWebKitAdapter(makeWebView: { _, _ in webView })
            let readinessCoordinator = BrowserWebKitReadinessCoordinator(
                adapter: adapter,
                automaticallyAdvancesDisplayTurns: false,
            )
            var results: [BrowserWebKitReadinessResult] = []
            _ = adapter.ensureContext(for: tabID)
            rootViewController.view.addSubview(webView)
            rootViewController.view.layoutIfNeeded()
            defer {
                readinessCoordinator.invalidate()
                adapter.destroyContext(for: tabID)
                window.isHidden = true
                window.rootViewController = nil
            }

            webView.loadHTMLString(
                webKitTestDocument(
                    text: "Reschedulable presentation",
                    background: "#d94a5a",
                    includeVisibleText: false,
                ),
                baseURL: nil,
            )
            try await waitForWebKitDocument(in: webView, expectedText: "Reschedulable presentation")
            readinessCoordinator.schedule(
                for: webView,
                tabID: tabID,
                readinessContext: .init(navigationOperationID: .init()),
                onResult: { results.append($0) },
                onPresentationBlocked: {},
            )
            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(results.isEmpty)
            readinessCoordinator.invalidate()
            for _ in 0 ..< 3 {
                readinessCoordinator.advanceReadinessTurnForTesting()
            }
            #expect(results.isEmpty)

            readinessCoordinator.schedule(
                for: webView,
                tabID: tabID,
                readinessContext: .init(),
                onResult: { results.append($0) },
                onPresentationBlocked: {},
            )
            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(results.isEmpty)
            readinessCoordinator.advanceReadinessTurnForTesting()

            #expect(results.count == 1)
            readinessCoordinator.advanceReadinessTurnForTesting()
            #expect(results.count == 1)
            if case .ready? = results.first {
                // Expected terminal result.
            } else {
                Issue.record("The rescheduled committed WebView must become presentation-ready")
            }
        }

        @Test("Mounted BrowserView registers its exact live WebKit page surface")
        func mountedBrowserViewRegistersExactLiveWebKitPageSurface() async throws {
            let url = try #require(URL(string: "https://example.com"))
            let tab = BrowserTab.web(id: BrowserTabID(UUID(9_001)), url: url)
            var initialState = BrowserFeature.State.readyForTesting(tabs: [tab], selectedTabID: tab.id)
            initialState.profileLifecycle = .ready
            let store = makeBrowserViewStore(initialState: initialState)
            BrowserWebKitAdapter.shared.execute(.configureProfile(
                profile: .persistentPrivate,
                retiringTabIDs: [],
            ))
            let coordinator = BrowserTabTransitionUIKitCoordinator()
            let hostingController = UIHostingController(
                rootView: BrowserView(store: store, transitionCoordinator: coordinator),
            )
            let window = mount(hostingController, size: CGSize(width: 390, height: 700))
            defer {
                BrowserWebKitAdapter.shared.destroyContext(for: tab.id)
                window.isHidden = true
                window.rootViewController = nil
            }

            hostingController.view.layoutIfNeeded()
            let webView = try #require(BrowserWebKitAdapter.shared.webView(for: tab.id))
            let registeredSurface = try #require(coordinator.surfaceRegistry.view(for: .content(tab.id)))
            #expect(registeredSurface === webView)
            #expect(webView.window === window)
            #expect(coordinator.surfaceRegistry.representation(for: .content(tab.id)) == .live)
            #expect(webView.bounds.width > 0)
            #expect(webView.bounds.height > 0)
            #expect(store.state.presentation == .browsing)
        }

        @Test("Switching two loaded WebKit tabs survives twenty display-turn cycles")
        func switchingLoadedWebKitTabsSurvivesTwentyCycles() async throws {
            let firstID = BrowserTabID(UUID(9_002))
            let secondID = BrowserTabID(UUID(9_003))
            let first = try BrowserTab.web(
                id: firstID,
                url: #require(URL(string: "https://first.example")),
            )
            let second = try BrowserTab.web(
                id: secondID,
                url: #require(URL(string: "https://second.example")),
            )
            var initialState = BrowserFeature.State.readyForTesting(
                tabs: [first, second],
                selectedTabID: firstID,
            )
            initialState.profileLifecycle = .ready
            let firstPreviewData = try solidPreviewData(red: 217, green: 74, blue: 90)
            let secondPreviewData = try solidPreviewData(red: 59, green: 130, blue: 246)
            initialState.previewState.setData(.init(
                revision: initialState.previewState.revision(for: firstID),
                pngData: firstPreviewData,
            ), for: firstID)
            initialState.previewState.setData(.init(
                revision: initialState.previewState.revision(for: secondID),
                pngData: secondPreviewData,
            ), for: secondID)
            let store = makeBrowserViewStore(initialState: initialState)
            let adapter = BrowserWebKitAdapter.shared
            adapter.execute(.configureProfile(profile: .persistentPrivate, retiringTabIDs: []))
            let firstWebView = adapter.ensureContext(for: firstID)
            let secondWebView = adapter.ensureContext(for: secondID)
            var animator: UIViewPropertyAnimator?
            var executions: [BrowserTabTransitionExecution] = []
            var transitionEvents: [BrowserTabTransitionEvent] = []
            let coordinator = BrowserTabTransitionUIKitCoordinator(
                diagnostics: .init(
                    onExecution: { executions.append($0) },
                    onAnimatorCreated: { animator = $0 },
                    onEvent: { transitionEvents.append($0) },
                ),
            )
            let hostingController = UIHostingController(
                rootView: BrowserView(
                    store: store,
                    transitionCoordinator: coordinator,
                ),
            )
            let window = mount(hostingController, size: CGSize(width: 390, height: 700))
            #expect(
                allViews(in: hostingController.view).compactMap { $0 as? WKWebView }.contains { $0 === firstWebView },
            )
            let transitionOverlay = try #require(
                allViews(in: hostingController.view).compactMap { $0 as? BrowserTabTransitionOverlayView }.first,
            )
            var attachmentEvents: [BrowserWebKitAttachmentEvent] = []
            adapter.attachmentObserver = { event in
                switch event {
                case let .attached(id) where id == firstID || id == secondID,
                     let .detached(id) where id == firstID || id == secondID:
                    attachmentEvents.append(event)
                default:
                    break
                }
            }
            defer {
                adapter.attachmentObserver = nil
                adapter.destroyContext(for: firstID)
                adapter.destroyContext(for: secondID)
                window.isHidden = true
                window.rootViewController = nil
            }

            firstWebView.loadHTMLString(
                webKitTestDocument(
                    text: "First WebKit page",
                    background: "#d94a5a",
                    includeVisibleText: false,
                ),
                baseURL: nil,
            )
            secondWebView.loadHTMLString(
                webKitTestDocument(
                    text: "Second WebKit page",
                    background: "#3b82f6",
                    includeVisibleText: false,
                ),
                baseURL: nil,
            )
            try await waitForWebKitDocument(in: firstWebView, expectedText: "First WebKit page")
            try await waitForWebKitDocument(in: secondWebView, expectedText: "Second WebKit page")
            hostingController.view.layoutIfNeeded()

            var currentID = firstID
            let expectedPagePixels = [
                firstID: RenderedPixel(red: 217, green: 74, blue: 90),
                secondID: RenderedPixel(red: 59, green: 130, blue: 246),
            ]
            for cycle in 0 ..< 20 {
                let nextID = currentID == firstID ? secondID : firstID
                let currentWebView = currentID == firstID ? firstWebView : secondWebView
                let nextWebView = nextID == firstID ? firstWebView : secondWebView
                animator = nil

                coordinator.begin(
                    token: cycle * 2 + 1,
                    direction: .toOverview,
                    tabID: currentID,
                    reduceMotion: false,
                    onPresentationChange: {
                        store.send(.showTabOverviewTapped)
                        hostingController.view.layoutIfNeeded()
                    },
                    onCompletion: {},
                )
                for _ in 0 ..< 60 where animator == nil {
                    await waitForDisplayTurn()
                    hostingController.view.layoutIfNeeded()
                }
                let overviewAnimator = try #require(animator)
                overviewAnimator.stopAnimation(false)
                overviewAnimator.finishAnimation(at: .end)
                #expect(store.state.presentation == .tabOverview)
                #expect(currentWebView.window != nil)
                for _ in 0 ..< 60 where coordinator.surfaceRegistry.frame(
                    for: .card(nextID),
                    in: transitionOverlay,
                ) == nil {
                    await waitForDisplayTurn()
                    hostingController.view.layoutIfNeeded()
                }
                #expect(
                    coordinator.surfaceRegistry.frame(
                        for: .card(nextID),
                        in: transitionOverlay,
                    ) != nil,
                )

                let expectedPagePixel = try #require(expectedPagePixels[nextID])

                animator = nil
                transitionEvents.removeAll()
                let blackSurface = UIView(frame: nextWebView.bounds)
                blackSurface.backgroundColor = .black
                blackSurface.isOpaque = true
                blackSurface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                nextWebView.addSubview(blackSurface)
                #expect(
                    BrowserWebKitPresentationGuard.hasOpaqueCover(in: nextWebView),
                    "the intentionally mounted black surface must be recognized as a covering surface",
                )
                coordinator.begin(
                    token: cycle * 2 + 2,
                    direction: .toBrowsing,
                    tabID: nextID,
                    reduceMotion: false,
                    destinationReadiness: .init(requiresReadySurface: true),
                    onPresentationChange: {
                        store.send(.tabCardSelected(nextID))
                        hostingController.view.layoutIfNeeded()
                    },
                    onCompletion: {},
                )
                for _ in 0 ..< 30 {
                    await waitForDisplayTurn()
                    hostingController.view.layoutIfNeeded()
                    #expect(animator == nil)
                    #expect(
                        !transitionEvents.contains(.geometryAnimatorCreated(nextID)),
                    )
                    #expect(
                        !transitionEvents.contains(.destinationRevealed(nextID)),
                    )
                }
                #expect(nextWebView.isLoading == false)
                let blankPixel = renderedPixel(
                    in: nextWebView,
                    at: CGPoint(x: nextWebView.bounds.midX, y: nextWebView.bounds.midY),
                )
                #expect(blankPixel?.approximatelyMatches(.init(red: 0, green: 0, blue: 0)) == true)
                #expect(coordinator.surfaceRegistry.isReady(for: .content(nextID)) == false)

                blackSurface.removeFromSuperview()
                for _ in 0 ..< 90 where animator == nil {
                    await waitForDisplayTurn()
                    hostingController.view.layoutIfNeeded()
                }
                let browsingAnimator = try #require(
                    animator,
                    "executions: \(executions), events: \(transitionEvents)",
                )
                let attachedIndex = try #require(
                    transitionEvents.firstIndex(of: .targetAttached(nextID)),
                )
                let invalidIndex = try #require(
                    transitionEvents.firstIndex(of: .targetPresentationBlocked(nextID)),
                )
                let readyIndex = try #require(
                    transitionEvents.firstIndex(of: .targetPresentationReady(nextID)),
                )
                let geometryIndex = try #require(
                    transitionEvents.firstIndex(of: .geometryAnimatorCreated(nextID)),
                    "executions: \(executions), events: \(transitionEvents)",
                )
                #expect(attachedIndex < invalidIndex)
                #expect(invalidIndex < readyIndex)
                #expect(readyIndex <= geometryIndex)
                #expect(coordinator.surfaceRegistry.view(for: .content(nextID)) === nextWebView)
                #expect(coordinator.surfaceRegistry.isReady(for: .content(nextID)))
                #expect(nextWebView.window != nil)
                #expect(currentWebView.window == nil)
                #expect(attachmentEvents.contains(.detached(currentID)))
                #expect(attachmentEvents.contains(.attached(nextID)))

                browsingAnimator.pauseAnimation()
                browsingAnimator.fractionComplete = 1
                let destinationPixel = renderedPixel(
                    in: nextWebView,
                    at: CGPoint(x: nextWebView.bounds.midX, y: nextWebView.bounds.midY),
                )
                #expect(
                    destinationPixel?.approximatelyMatches(expectedPagePixel) == true,
                    "cycle \(cycle), destination=\(String(describing: destinationPixel)), expected=\(expectedPagePixel)",
                )
                #expect(!transitionEvents.contains(.destinationRevealed(nextID)))
                #expect(!transitionEvents.contains(.cloneRemoved(nextID)))

                browsingAnimator.stopAnimation(false)
                browsingAnimator.finishAnimation(at: .end)
                #expect(store.state.presentation == .browsing)
                #expect(coordinator.isActive == false)
                #expect(nextWebView.window != nil)
                let revealIndex = try #require(
                    transitionEvents.firstIndex(of: .destinationRevealed(nextID)),
                )
                let cloneRemovalIndex = try #require(
                    transitionEvents.firstIndex(of: .cloneRemoved(nextID)),
                )
                #expect(geometryIndex < revealIndex)
                #expect(revealIndex <= cloneRemovalIndex)
                let overlays = allViews(in: hostingController.view)
                    .compactMap { $0 as? BrowserTabTransitionOverlayView }
                let overlaysAreEmpty = overlays.allSatisfy(\.subviews.isEmpty)
                #expect(overlaysAreEmpty)
                attachmentEvents.removeAll()
                currentID = nextID
            }
        }

        @Test("Real compact layout drives the normal geometry handoff in both directions")
        func realLayoutTabOverviewUsesMountedContentRatio() async throws {
            enum HandoffSignal: Sendable {
                case begin(Int)
                case execution(BrowserTabTransitionExecution)
                case geometryCreated
                case animatorCreated(Int)
                case finishRequested(Int)
                case completion(Int)
            }

            enum HandoffObservationFailure: Error {
                case unexpectedSignal
            }

            let tab = BrowserTab.startPage(id: BrowserTabID(UUID(1)))
            let store = makeBrowserViewStore(initialState: BrowserFeature.State.readyForTesting(
                tabs: [tab],
                selectedTabID: tab.id,
            ))
            var executions: [BrowserTabTransitionExecution] = []
            var animators: [UIViewPropertyAnimator] = []
            let handoffStream = AsyncStream<HandoffSignal>.makeStream(bufferingPolicy: .bufferingOldest(16))
            var completedTokens: [Int] = []
            var bufferedSignals: [HandoffSignal] = []
            var pendingSignalWaiter: CheckedContinuation<HandoffSignal?, Never>?
            var signalStreamClosed = false
            let signalConsumer = Task { @MainActor in
                for await signal in handoffStream.stream {
                    if let waiter = pendingSignalWaiter {
                        pendingSignalWaiter = nil
                        waiter.resume(returning: signal)
                    } else if bufferedSignals.count < 16 {
                        bufferedSignals.append(signal)
                    } else {
                        Issue.record("Main-actor signal delivery buffer overflowed.")
                        handoffStream.continuation.finish()
                    }
                }
                signalStreamClosed = true
                pendingSignalWaiter?.resume(returning: nil)
                pendingSignalWaiter = nil
            }
            defer {
                handoffStream.continuation.finish()
                signalConsumer.cancel()
            }
            func record(_ signal: HandoffSignal) {
                switch handoffStream.continuation.yield(signal) {
                case .enqueued:
                    break
                case let .dropped(dropped):
                    Issue.record("Handoff signal buffer overflow dropped \(dropped).")
                    handoffStream.continuation.finish()
                case .terminated:
                    Issue.record("Handoff signal stream terminated before \(signal).")
                @unknown default:
                    Issue.record("Handoff signal stream returned an unknown yield result.")
                    handoffStream.continuation.finish()
                }
            }

            func nextSignal() async throws -> HandoffSignal {
                let watchdog = Task {
                    do {
                        try await Task.sleep(for: .seconds(1))
                        handoffStream.continuation.finish()
                    } catch is CancellationError {
                        return
                    } catch {
                        handoffStream.continuation.finish()
                    }
                }
                defer { watchdog.cancel() }
                let signal = await withCheckedContinuation { (waiter: CheckedContinuation<HandoffSignal?, Never>) in
                    if !bufferedSignals.isEmpty {
                        waiter.resume(returning: bufferedSignals.removeFirst())
                    } else if signalStreamClosed {
                        waiter.resume(returning: nil)
                    } else {
                        pendingSignalWaiter = waiter
                    }
                }
                guard let signal else {
                    Issue.record("Handoff signal stream closed before the expected event.")
                    throw HandoffObservationFailure.unexpectedSignal
                }

                return signal
            }

            func geometryAnimator(for token: Int) async throws -> UIViewPropertyAnimator {
                let beginSignal = try await nextSignal()
                guard case let .begin(observedToken) = beginSignal, observedToken == token else {
                    Issue.record("Expected handoff \(token) begin signal; received \(beginSignal).")
                    throw HandoffObservationFailure.unexpectedSignal
                }

                let executionSignal = try await nextSignal()
                guard case let .execution(execution) = executionSignal, execution == .geometry else {
                    Issue.record("Handoff \(token) did not choose geometry; received \(executionSignal).")
                    throw HandoffObservationFailure.unexpectedSignal
                }

                let eventSignal = try await nextSignal()
                guard case .geometryCreated = eventSignal else {
                    Issue
                        .record(
                            "Handoff \(token) did not create geometry for the selected tab; received \(eventSignal).",
                        )
                    throw HandoffObservationFailure.unexpectedSignal
                }

                let animatorSignal = try await nextSignal()
                let animatorIndex = token - 1
                guard case let .animatorCreated(observedIndex) = animatorSignal,
                      observedIndex == animatorIndex,
                      animators.count == animatorIndex + 1
                else {
                    Issue.record("Handoff \(token) expected an animator after geometry; received \(animatorSignal).")
                    throw HandoffObservationFailure.unexpectedSignal
                }

                return animators[animatorIndex]
            }

            record(.animatorCreated(99))
            let bufferedEarlySignal = try await nextSignal()
            guard case .animatorCreated(99) = bufferedEarlySignal else {
                Issue.record("The early callback buffer returned \(bufferedEarlySignal).")
                throw HandoffObservationFailure.unexpectedSignal
            }

            let coordinator = BrowserTabTransitionUIKitCoordinator(
                diagnostics: .init(
                    onExecution: {
                        executions.append($0)
                        record(.execution($0))
                    },
                    onAnimatorCreated: {
                        animators.append($0)
                        record(.animatorCreated(animators.count - 1))
                    },
                    onEvent: { event in
                        if case let .geometryAnimatorCreated(tabID) = event, tabID == tab.id {
                            record(.geometryCreated)
                        }
                    },
                ),
            )
            let hostingController = UIHostingController(
                rootView: BrowserView(store: store, transitionCoordinator: coordinator),
            )
            let window = mount(hostingController, size: CGSize(width: 390, height: 700))
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            let rootView = try #require(hostingController.view)

            let contentSurface = try #require(coordinator.surfaceRegistry.view(for: .content(tab.id)))
            let contentFrame = contentSurface.convert(contentSurface.bounds, to: rootView)
            let contentAspectRatio = contentFrame.width / contentFrame.height
            #expect(abs(contentAspectRatio - (390.0 / 844.0)) > 0.08)

            var enteredOverview = false
            record(.begin(1))
            coordinator.begin(
                token: 1,
                direction: .toOverview,
                tabID: tab.id,
                reduceMotion: false,
                onPresentationChange: {
                    store.send(.showTabOverviewTapped)
                    hostingController.view.layoutIfNeeded()
                },
                onCompletion: {
                    completedTokens.append(1)
                    enteredOverview = true
                    record(.completion(1))
                },
            )
            let firstAnimator = try await geometryAnimator(for: 1)
            #expect(executions.contains(.geometry))
            rootView.layoutIfNeeded()

            let cardSurface = try #require(coordinator.surfaceRegistry.view(for: .card(tab.id)))
            #expect(cardSurface.window === window)
            #expect(cardSurface.bounds.width > 0)
            #expect(cardSurface.bounds.height > 0)
            let cardFrame = cardSurface.convert(cardSurface.bounds, to: rootView)
            let cardAspectRatio = cardFrame.width / cardFrame.height
            #expect(abs(cardAspectRatio - contentAspectRatio) < 0.01)

            guard firstAnimator.state == .active, coordinator.isActive, completedTokens.isEmpty else {
                Issue
                    .record(
                        "Handoff 1 reached a terminal mismatch before its controlled finish; animator state \(firstAnimator.state), coordinator active \(coordinator.isActive), completions \(completedTokens).",
                    )
                throw HandoffObservationFailure.unexpectedSignal
            }

            record(.finishRequested(1))
            firstAnimator.stopAnimation(false)
            firstAnimator.finishAnimation(at: .end)
            let firstCompletionWasImmediate = completedTokens.contains(1)
            let firstFinishSignal = try await nextSignal()
            guard case .finishRequested(1) = firstFinishSignal else {
                Issue.record("Expected handoff 1 finish request; received \(firstFinishSignal).")
                throw HandoffObservationFailure.unexpectedSignal
            }

            let firstCompletionSignal = try await nextSignal()
            guard case .completion(1) = firstCompletionSignal else {
                Issue.record("Expected token 1 completion; received \(firstCompletionSignal).")
                throw HandoffObservationFailure.unexpectedSignal
            }

            #expect(!firstCompletionWasImmediate || completedTokens == [1])
            #expect(completedTokens == [1])
            #expect(enteredOverview)
            var exitedBrowsing = false
            record(.begin(2))
            coordinator.begin(
                token: 2,
                direction: .toBrowsing,
                tabID: tab.id,
                reduceMotion: false,
                onPresentationChange: {
                    store.send(.tabCardSelected(tab.id))
                    hostingController.view.layoutIfNeeded()
                },
                onCompletion: {
                    completedTokens.append(2)
                    exitedBrowsing = true
                    record(.completion(2))
                },
            )
            let secondAnimator = try await geometryAnimator(for: 2)
            #expect(animators.count == 2)
            #expect(executions.count(where: { $0 == .geometry }) == 2)
            let returningCardSurface = try #require(coordinator.surfaceRegistry.view(for: .card(tab.id)))
            #expect(returningCardSurface.window === window)
            #expect(returningCardSurface.bounds.width > 0)
            #expect(returningCardSurface.bounds.height > 0)
            let returningCardFrame = returningCardSurface.convert(returningCardSurface.bounds, to: rootView)
            let returningCardAspectRatio = returningCardFrame.width / returningCardFrame.height
            #expect(abs(returningCardAspectRatio - contentAspectRatio) < 0.01)
            guard secondAnimator.state == .active, coordinator.isActive, completedTokens == [1] else {
                Issue
                    .record(
                        "Handoff 2 reached a terminal mismatch before its controlled finish; animator state \(secondAnimator.state), coordinator active \(coordinator.isActive), completions \(completedTokens).",
                    )
                throw HandoffObservationFailure.unexpectedSignal
            }

            record(.finishRequested(2))
            secondAnimator.stopAnimation(false)
            secondAnimator.finishAnimation(at: .end)
            let secondCompletionWasImmediate = completedTokens.contains(2)
            let secondFinishSignal = try await nextSignal()
            guard case .finishRequested(2) = secondFinishSignal else {
                Issue.record("Expected handoff 2 finish request; received \(secondFinishSignal).")
                throw HandoffObservationFailure.unexpectedSignal
            }

            let secondCompletionSignal = try await nextSignal()
            guard case .completion(2) = secondCompletionSignal else {
                Issue.record("Expected token 2 completion; received \(secondCompletionSignal).")
                throw HandoffObservationFailure.unexpectedSignal
            }

            #expect(!secondCompletionWasImmediate || completedTokens == [1, 2])
            #expect(completedTokens == [1, 2])
            #expect(store.state.presentation == .browsing)
            #expect(exitedBrowsing)
        }

        @Test("Offscreen selected cards become settled transition destinations in compact and regular layouts")
        func mountedOffscreenSelectedCardsBecomeUsableTransitionDestinations() async throws {
            let tabIDs = try (0 ..< 24).map { index in
                let uuid = try #require(
                    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 11_000 + index)),
                )
                return BrowserTabID(uuid)
            }
            let layouts: [
                (sizeClass: UserInterfaceSizeClass, width: CGFloat, height: CGFloat, selected: Int, anchor: Int)
            ] =
                [
                    (.compact, 390, 844, 8, 0),
                    (.regular, 1_194, 834, 0, 12),
                ]

            for layout in layouts {
                let selectedTabID = tabIDs[layout.selected]
                let anchor = tabIDs[layout.anchor]
                var initialState = BrowserFeature.State.readyForTesting(
                    tabs: tabIDs.map { .startPage(id: $0) },
                    selectedTabID: selectedTabID,
                )
                initialState.tabOverviewScrollPosition = anchor
                let store = makeBrowserViewStore(initialState: initialState)
                let scrollPosition = withDependencies {
                    $0.continuousClock = TestClock()
                } operation: {
                    BrowserTabOverviewScrollPosition(persistedPosition: anchor)
                }
                let visibility = BrowserTabOverviewScrollVisibility()
                let observations = OverviewTransitionObservations(selected: selectedTabID)
                let role = BrowserTabTransitionSurfaceRole.card(selectedTabID)
                weak var registry: BrowserTabTransitionSurfaceRegistry?
                let coordinator = BrowserTabTransitionUIKitCoordinator(
                    diagnostics: .init(
                        onExecution: { observations.executed($0) },
                        onAnimatorCreated: { animator in
                            observations.animatorCreated(
                                animator,
                                target: scrollPosition.transitionDrivenPosition,
                                registryReady: registry?.isReady(for: role) == true,
                            )
                        },
                        onEvent: { event in
                            if case let .destinationRevealed(tabID) = event {
                                observations.destinationRevealed(tabID, target: scrollPosition.transitionDrivenPosition)
                            }
                        },
                    ),
                )
                registry = coordinator.surfaceRegistry
                var transitionState = BrowserTabTransitionViewState()
                let bindings = BrowserTabTransitionPresentationBindings(
                    state: Binding(
                        get: { transitionState },
                        set: { transitionState = $0 },
                    ),
                )
                let hostingController = UIHostingController(
                    rootView: BrowserView(
                        store: store,
                        transitionCoordinator: coordinator,
                        scrollPosition: scrollPosition,
                        scrollVisibility: visibility,
                    )
                    .environment(\.horizontalSizeClass, layout.sizeClass),
                )
                let window = mount(hostingController, size: CGSize(width: layout.width, height: layout.height))
                defer {
                    window.isHidden = true
                    window.rootViewController = nil
                }
                defer {
                    print(
                        "Overview transition \(layout.sizeClass), selected \(layout.selected), anchor \(layout.anchor): "
                            + observations.report,
                    )
                }

                let rootView = try #require(hostingController.view)
                BrowserView.prepareTabOverviewScrollForTransition(adapter: scrollPosition, visibility: visibility)
                let revision = visibility.revision
                let transitionToken = coordinator.nextTransitionToken()
                let ownershipObservation = scrollPosition.objectWillChange.sink {
                    observations.willChange(target: scrollPosition.transitionDrivenPosition)
                }
                defer { ownershipObservation.cancel() }

                BrowserTabTransitionPresentationCoordinator.begin(
                    coordinator: coordinator,
                    selectedTabID: selectedTabID,
                    bindings: bindings,
                    direction: .toOverview,
                    tabID: selectedTabID,
                    reduceMotion: false,
                    transitionToken: transitionToken,
                    onDestinationPreparation: { [weak coordinator] in
                        let viewport = OverviewViewportSample.capture(
                            in: rootView,
                            registry: coordinator?.surfaceRegistry,
                            tabIDs: tabIDs,
                        )
                        let before = scrollPosition.transitionDrivenPosition
                        let sample = OverviewPreparationSample(
                            viewport: viewport,
                            revision: visibility.revision,
                            visibleIDs: visibility.fullyVisibleTargetIDs,
                            anchorVisible: scrollPosition.isPersistedTargetFullyVisible,
                            phase: scrollPosition.scrollPhase,
                        )
                        let result = scrollPosition.prepareTransitionTarget(
                            selectedTabID,
                            transitionToken: transitionToken,
                        )
                        observations.prepared(
                            result,
                            sample: sample,
                            expectedRevision: revision,
                            before: before,
                            after: scrollPosition.transitionDrivenPosition,
                            isUsable: scrollPosition.isDestinationUsable(selectedTabID),
                            matchesSession: coordinator?.session?.token == transitionToken
                                && coordinator?.direction == .toOverview && coordinator?.tabID == selectedTabID,
                        )
                        return result
                    },
                    onTransitionInvalidated: { [weak coordinator] token, direction in
                        observations.releasing(
                            matchesSession: token == transitionToken && direction == .toOverview
                                && coordinator?.tabID == selectedTabID,
                            target: scrollPosition.transitionDrivenPosition,
                        )
                        scrollPosition.invalidateTransitionRequest(for: token)
                        observations.didRelease(target: scrollPosition.transitionDrivenPosition)
                    },
                    onPresentationChange: {
                        store.send(.showTabOverviewTapped)
                        rootView.layoutIfNeeded()
                    },
                    onPresentationUnavailable: {
                        observations.reject("presentation unavailable")
                        store.send(.tabCardSelected(selectedTabID))
                    },
                )

                for _ in 0 ..< BrowserTabTransitionPresentationCoordinator.overviewDestinationWaitDisplayTurnBudget
                    where coordinator.isActive && observations.animator == nil {
                    rootView.layoutIfNeeded()
                    await waitForDisplayTurn()
                }
                if let animator = observations.animator, coordinator.session?.token == transitionToken,
                   coordinator.session?.animator === animator, animator.state == .active {
                    animator.stopAnimation(false)
                    animator.finishAnimation(at: .end)
                }

                let failure = observations.failure(coordinatorIsActive: coordinator.isActive)
                if let failure {
                    Issue.record(Comment(rawValue: "\(layout.sizeClass): \(failure). \(observations.report)"))
                    continue
                }
                observations.recordCompletion()
                #expect(store.presentation == .tabOverview)
                #expect(transitionState.latchedGeometry == nil)
                #expect(scrollPosition.transitionDrivenPosition == nil)
                #expect(scrollPosition.isDestinationUsable(selectedTabID))
                #expect(store.tabOverviewScrollPosition == anchor)
                #expect(coordinator.surfaceRegistry.isReady(for: role))

                let terminalViewport = OverviewViewportSample.capture(
                    in: rootView,
                    registry: coordinator.surfaceRegistry,
                    tabIDs: tabIDs,
                )
                let scrollView = try #require(terminalViewport?.scrollView)
                #expect(visibility.revision == revision)
                #expect(observations.hasContainedDestination(in: terminalViewport))
                #expect(scrollView.isScrollEnabled)
                #expect(scrollView.isUserInteractionEnabled)
                #expect(scrollPosition.commit() == nil)
            }
        }

        @Test("Mounted destination evidence accepts measured repositioning and rejects incomplete witnesses")
        func overviewDestinationWitnessControls() {
            let selected = BrowserTabID()
            let initialCard = BrowserTabID()
            let otherCard = BrowserTabID()
            let viewport = UIScrollView()
            let compactBounds = CGRect(x: 0, y: 0, width: 350, height: 681.3333333333333)
            let compactReady = compactBounds.offsetBy(dx: 0, dy: 1_455)
            let compactPreview = CGRect(x: 10, y: 1_465, width: 146, height: 272)
            let regularReady = CGRect(x: 0, y: 0, width: 1_154, height: 641.3333333333333)
            let regularBounds = regularReady.offsetBy(dx: 0, dy: 715.6666666666666)
            let regularPreview = CGRect(x: 10, y: 10, width: 255, height: 146.66666666666666)

            func sample(
                _ bounds: CGRect,
                preview: CGRect? = nil,
                scroll: UIScrollView? = nil,
                offset: CGFloat? = nil,
                revision: Int = 1,
                phase: ScrollPhase = .idle,
                selectedVisible: Bool = true,
                regular: Bool = false,
            ) -> OverviewPreparationSample {
                let previews = preview.map { [selected: $0] } ?? [initialCard: bounds.insetBy(dx: 10, dy: 10)]
                return OverviewPreparationSample(
                    viewport: OverviewViewportSample(
                        scrollView: scroll ?? viewport,
                        bounds: bounds,
                        windowFrame: bounds.offsetBy(dx: 12, dy: 18),
                        contentSize: CGSize(width: regular ? 1_154 : 350, height: regular ? 1_414 : 4_348),
                        insets: .zero,
                        offset: CGPoint(x: 0, y: offset ?? bounds.minY),
                        scale: preview == nil ? 3 : 2,
                        attachedIDs: Set(previews.keys),
                        previews: previews,
                    ),
                    revision: revision,
                    visibleIDs: preview == nil
                        ? [initialCard]
                        : (selectedVisible ? [selected, otherCard] : [otherCard]),
                    anchorVisible: preview == nil,
                    phase: phase,
                )
            }

            let start = sample(compactBounds)
            let cases: [(String, OverviewPreparationSample, String?)] = [
                ("downward, translated window and disjoint cards", sample(compactReady, preview: compactPreview), nil),
                (
                    "zero displacement",
                    sample(compactReady, preview: compactPreview, offset: 0),
                    "no measurable vertical displacement",
                ),
                (
                    "subpixel displacement",
                    sample(compactReady, preview: compactPreview, offset: 0.1),
                    "no measurable vertical displacement",
                ),
                (
                    "opposite direction",
                    sample(compactReady, preview: compactPreview, offset: -1_455),
                    "displacement not directed toward selected preview",
                ),
                (
                    "replacement",
                    sample(compactReady, preview: compactPreview, scroll: UIScrollView()),
                    "mounted viewport replaced",
                ),
                (
                    "stale revision",
                    sample(compactReady, preview: compactPreview, revision: 2),
                    "stale visibility revision",
                ),
                (
                    "empty geometry",
                    sample(compactReady, preview: .zero),
                    "invalid or empty viewport or preview geometry",
                ),
                (
                    "noncontained",
                    sample(compactReady, preview: compactPreview.offsetBy(dx: -12, dy: 0)),
                    "selected preview not contained",
                ),
                (
                    "one-point edge allowance",
                    sample(compactReady, preview: compactPreview.offsetBy(dx: -11, dy: 0)),
                    nil,
                ),
                (
                    "non-idle",
                    sample(compactReady, preview: compactPreview, phase: .animating),
                    "destination scroll phase not idle",
                ),
                (
                    "whole card not visible",
                    sample(compactReady, preview: compactPreview, selectedVisible: false),
                    "selected whole card not fully visible",
                ),
            ]
            for (name, ready, expected) in cases {
                let verdict = ready.repositioningFailure(from: start, selected: selected, expectedRevision: 1)
                #expect(verdict == expected, Comment(rawValue: name))
                print("Destination control \(name): \(verdict ?? "accepted")")
            }

            let up = sample(regularReady, preview: regularPreview, regular: true)
            let upStart = sample(regularBounds, regular: true)
            let upVerdict = up.repositioningFailure(from: upStart, selected: selected, expectedRevision: 1)
            #expect(upVerdict == nil)
            print("Destination control upward: \(upVerdict ?? "accepted")")
            #expect(up.repositioningFailure(
                from: sample(regularBounds, revision: 0, regular: true),
                selected: selected,
                expectedRevision: 1,
            ) == "stale visibility revision")
        }

        @Test("Mounted destination evidence rejects missing registry readiness and interrupted ownership")
        func overviewDestinationLifecycleControls() {
            let selected = BrowserTabID()
            let other = BrowserTabID()
            let viewport = UIScrollView()
            let start = CGRect(x: 0, y: 0, width: 200, height: 200)
            let preview = CGRect(x: 10, y: 310, width: 180, height: 100)
            func sample(offset: CGFloat, visible: Set<BrowserTabID>, previewFrames: [BrowserTabID: CGRect])
                -> OverviewPreparationSample {
                OverviewPreparationSample(
                    viewport: OverviewViewportSample(
                        scrollView: viewport,
                        bounds: start.offsetBy(dx: 0, dy: offset),
                        windowFrame: start,
                        contentSize: CGSize(width: 200, height: 600),
                        insets: .zero,
                        offset: CGPoint(x: 0, y: offset),
                        scale: 3,
                        attachedIDs: Set(previewFrames.keys),
                        previews: previewFrames,
                    ),
                    revision: 1,
                    visibleIDs: visible,
                    anchorVisible: offset == 0,
                    phase: .idle,
                )
            }

            let cases = [
                (
                    "unready registry",
                    false,
                    false,
                    false,
                    "selected preview not ready in registry at animator creation",
                ),
                ("lost ownership", true, true, false, "selected target ownership lost before release"),
                ("reacquired ownership", true, true, true, "selected target ownership lost before release"),
            ]
            for (name, registryReady, losesOwnership, reacquires, expected) in cases {
                let observations = OverviewTransitionObservations(selected: selected)
                observations.prepared(
                    .awaitingReadiness,
                    sample: sample(offset: 0, visible: [other], previewFrames: [other: start]),
                    expectedRevision: 1,
                    before: nil,
                    after: selected,
                    isUsable: false,
                    matchesSession: true,
                )
                observations.prepared(
                    .alreadyUsable,
                    sample: sample(
                        offset: 300,
                        visible: [selected],
                        previewFrames: [selected: preview],
                    ),
                    expectedRevision: 1,
                    before: selected,
                    after: selected,
                    isUsable: true,
                    matchesSession: true,
                )
                observations.executed(.geometry)
                let animator = UIViewPropertyAnimator(duration: 1, curve: .linear)
                if losesOwnership {
                    observations.willChange(target: nil)
                }
                let finalTarget = losesOwnership && !reacquires ? nil : selected
                observations.animatorCreated(animator, target: finalTarget, registryReady: registryReady)
                observations.destinationRevealed(selected, target: finalTarget)
                observations.releasing(matchesSession: true, target: finalTarget)
                observations.didRelease(target: nil)
                let verdict = observations.failure(coordinatorIsActive: false)
                #expect(verdict == expected, Comment(rawValue: observations.report))
                print("Destination lifecycle control \(name): \(String(describing: verdict))")
            }
        }

        @Test("A mounted BrowserView observes a replacement injected scroll adapter")
        func mountedBrowserViewUsesReplacementScrollPosition() async throws {
            let firstID = BrowserTabID()
            let secondID = BrowserTabID()
            var initialState = BrowserFeature.State.readyForTesting(
                tabs: [.startPage(id: firstID), .startPage(id: secondID)],
                selectedTabID: firstID,
                presentation: .tabOverview,
            )
            initialState.tabOverviewScrollPosition = firstID
            let store = makeBrowserViewStore(initialState: initialState)
            let originalScrollPosition = BrowserTabOverviewScrollPosition(persistedPosition: firstID)
            let replacementScrollPosition = BrowserTabOverviewScrollPosition()
            let coordinator = BrowserTabTransitionUIKitCoordinator()
            let hostingController = UIHostingController(
                rootView: BrowserView(
                    store: store,
                    transitionCoordinator: coordinator,
                    scrollPosition: originalScrollPosition,
                ),
            )
            let window = mount(hostingController, size: CGSize(width: 390, height: 844))
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            let rootView = try #require(hostingController.view)

            rootView.layoutIfNeeded()
            #expect(originalScrollPosition.persistedPosition == firstID)

            hostingController.rootView = BrowserView(
                store: store,
                transitionCoordinator: coordinator,
                scrollPosition: replacementScrollPosition,
            )
            rootView.layoutIfNeeded()
            store.send(.tabOverviewScrollChanged(secondID))
            rootView.layoutIfNeeded()

            #expect(store.state.tabOverviewScrollPosition == secondID)
            #expect(replacementScrollPosition.persistedPosition == secondID)
            #expect(originalScrollPosition.persistedPosition == firstID)
        }

        @Test("Canceling a mounted overview handoff releases its pending scroll target")
        func mountedOverviewCancellationReleasesPendingScrollTarget() async throws {
            let tabIDs = try (0 ..< 24).map { index in
                let uuid = try #require(
                    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 12_000 + index)),
                )
                return BrowserTabID(uuid)
            }
            let selectedTabID = tabIDs[8]
            let persistedAnchor = tabIDs[0]
            var initialState = BrowserFeature.State.readyForTesting(
                tabs: tabIDs.map { .startPage(id: $0) },
                selectedTabID: selectedTabID,
            )
            initialState.tabOverviewScrollPosition = persistedAnchor
            let store = makeBrowserViewStore(initialState: initialState)
            let scrollPosition = withDependencies {
                $0.continuousClock = TestClock()
            } operation: {
                BrowserTabOverviewScrollPosition(persistedPosition: persistedAnchor)
            }
            let coordinator = BrowserTabTransitionUIKitCoordinator()
            var transitionState = BrowserTabTransitionViewState()
            let bindings = BrowserTabTransitionPresentationBindings(
                state: Binding(
                    get: { transitionState },
                    set: { transitionState = $0 },
                ),
            )
            let hostingController = UIHostingController(
                rootView: BrowserView(
                    store: store,
                    transitionCoordinator: coordinator,
                    scrollPosition: scrollPosition,
                ).environment(\.horizontalSizeClass, .compact),
            )
            let window = mount(hostingController, size: CGSize(width: 390, height: 844))
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            let rootView = try #require(hostingController.view)
            let transitionToken = coordinator.nextTransitionToken()

            BrowserTabTransitionPresentationCoordinator.begin(
                coordinator: coordinator,
                selectedTabID: selectedTabID,
                bindings: bindings,
                direction: .toOverview,
                tabID: selectedTabID,
                reduceMotion: false,
                transitionToken: transitionToken,
                onDestinationPreparation: {
                    scrollPosition.prepareTransitionTarget(
                        selectedTabID,
                        transitionToken: transitionToken,
                    )
                },
                onTransitionInvalidated: { token, direction in
                    guard direction == .toOverview else {
                        return
                    }

                    scrollPosition.invalidateTransitionRequest(for: token)
                },
                onPresentationChange: {
                    store.send(.showTabOverviewTapped)
                },
                onPresentationUnavailable: {
                    store.send(.tabCardSelected(selectedTabID))
                },
            )

            for _ in 0 ..< BrowserTabTransitionPresentationCoordinator.overviewDestinationWaitDisplayTurnBudget
                where coordinator.isActive && scrollPosition.transitionDrivenPosition == nil {
                rootView.layoutIfNeeded()
                await waitForDisplayTurn()
            }
            #expect(scrollPosition.transitionDrivenPosition == selectedTabID)
            #expect(store.state.tabOverviewScrollPosition == persistedAnchor)
            let overviewScrollView = try #require(
                await waitForTabOverviewScrollView(in: hostingController),
            )
            rootView.layoutIfNeeded()
            await waitForDisplayTurn()
            let contentOffsetAtCancellation = overviewScrollView.contentOffset.y
            let staleBindingRevision = scrollPosition.scrollBindingRevision
            scrollPosition.updateScrollPhase(.animating)
            _ = scrollPosition.updateLivePosition(
                selectedTabID,
                bindingRevision: staleBindingRevision,
            )
            #expect(scrollPosition.scrollPositionBindingValue == selectedTabID)

            NotificationCenter.default.post(
                name: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
            )
            for _ in 0 ..< 8 {
                rootView.layoutIfNeeded()
                await waitForDisplayTurn()
            }

            #expect(!coordinator.isActive)
            #expect(scrollPosition.transitionDrivenPosition == nil)
            #expect(scrollPosition.scrollPositionBindingValue == selectedTabID)
            #expect(!scrollPosition.updateLivePosition(
                selectedTabID,
                bindingRevision: staleBindingRevision,
            ))
            #expect(!scrollPosition.updateLivePosition(
                selectedTabID,
                bindingRevision: scrollPosition.scrollBindingRevision,
            ))
            #expect(scrollPosition.scrollPositionBindingValue == selectedTabID)
            #expect(scrollPosition.commit() == nil)
            #expect(store.state.tabOverviewScrollPosition == persistedAnchor)
            #expect(abs(overviewScrollView.contentOffset.y - contentOffsetAtCancellation) < 1)
        }

        @Test("Mounted Tab Overview restores its logical anchor across transitions and layouts")
        func mountedTabOverviewRestoresLogicalAnchorAcrossTransitionsAndLayouts() async throws {
            let tabIDs = try (0 ..< 24).map { index in
                let uuid = try #require(
                    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 10_000 + index)),
                )
                return BrowserTabID(uuid)
            }
            let compactAnchor = tabIDs[20]
            var initialState = BrowserFeature.State.readyForTesting(
                tabs: tabIDs.map { .startPage(id: $0) },
                selectedTabID: tabIDs[0],
                presentation: .tabOverview,
            )
            initialState.tabOverviewScrollPosition = compactAnchor
            let store = makeBrowserViewStore(initialState: initialState)
            let compactController = UIHostingController(
                rootView: BrowserView(store: store)
                    .environment(\.horizontalSizeClass, .compact),
            )
            let compactWindow = mount(compactController, size: CGSize(width: 390, height: 844))
            defer {
                compactWindow.isHidden = true
                compactWindow.rootViewController = nil
            }

            let compactScrollView = try #require(
                await waitForTabOverviewScrollView(in: compactController),
            )
            let compactMaximumOffset = compactScrollView.contentSize.height - compactScrollView.bounds.height
            #expect(compactMaximumOffset > 0)

            for _ in 0 ..< 60 where compactScrollView.contentOffset.y <= 0 {
                compactController.view.layoutIfNeeded()
                await waitForDisplayTurn()
            }
            #expect(store.state.tabOverviewScrollPosition == compactAnchor)
            #expect(compactScrollView.contentOffset.y > 0)

            store.send(.tabCardSelected(compactAnchor))
            var compactOverviewDetached = false
            for _ in 0 ..< 60 {
                compactController.view.layoutIfNeeded()
                await waitForDisplayTurn()
                if compactScrollView.window == nil,
                   !allViews(in: compactController.view).contains(where: { $0 === compactScrollView }) {
                    compactOverviewDetached = true
                    break
                }
            }
            #expect(store.state.presentation == .browsing)
            #expect(compactOverviewDetached)
            store.send(.showTabOverviewTapped)

            let restoredCompactScrollView = try #require(
                await waitForTabOverviewScrollView(in: compactController),
            )
            #expect(restoredCompactScrollView !== compactScrollView)
            for _ in 0 ..< 60 where restoredCompactScrollView.contentOffset.y <= 0 {
                compactController.view.layoutIfNeeded()
                await waitForDisplayTurn()
            }
            #expect(store.state.tabOverviewScrollPosition == compactAnchor)
            #expect(restoredCompactScrollView.contentOffset.y > 0)

            compactWindow.isHidden = true
            compactWindow.rootViewController = nil
            let regularController = UIHostingController(
                rootView: BrowserView(store: store)
                    .environment(\.horizontalSizeClass, .regular),
            )
            let regularWindow = mount(regularController, size: CGSize(width: 1_194, height: 834))
            defer {
                regularWindow.isHidden = true
                regularWindow.rootViewController = nil
            }

            let regularScrollView = try #require(
                await waitForTabOverviewScrollView(in: regularController),
            )
            #expect(regularScrollView.contentSize.height > regularScrollView.bounds.height)
            #expect(store.state.tabOverviewScrollPosition == compactAnchor)

            store.send(.tabCardSelected(compactAnchor))
            var regularOverviewDetached = false
            for _ in 0 ..< 60 {
                regularController.view.layoutIfNeeded()
                await waitForDisplayTurn()
                if regularScrollView.window == nil,
                   !allViews(in: regularController.view).contains(where: { $0 === regularScrollView }) {
                    regularOverviewDetached = true
                    break
                }
            }
            #expect(store.state.presentation == .browsing)
            #expect(regularOverviewDetached)
            store.send(.showTabOverviewTapped)

            let restoredRegularScrollView = try #require(
                await waitForTabOverviewScrollView(in: regularController),
            )
            #expect(restoredRegularScrollView !== regularScrollView)
            for _ in 0 ..< 60 where restoredRegularScrollView.contentOffset.y <= 0 {
                regularController.view.layoutIfNeeded()
                await waitForDisplayTurn()
            }
            #expect(store.state.tabOverviewScrollPosition == compactAnchor)
            #expect(restoredRegularScrollView.contentOffset.y > 0)

            store.send(.closeTab(compactAnchor))
            #expect(!store.state.tabs.contains(where: { $0.id == compactAnchor }))
            #expect(
                store.state.tabOverviewScrollPosition.map { anchor in
                    store.state.tabs.contains(where: { $0.id == anchor })
                } ?? true,
            )
        }

        @Test("Settled Tab Overview cards follow the resizable layout probe")
        func settledOverviewResizesEveryCardFromTheCurrentProbe() {
            let firstTab = BrowserTab.startPage(id: BrowserTabID(UUID(1)))
            let secondTab = BrowserTab.startPage(id: BrowserTabID(UUID(2)))
            let store = makeBrowserViewStore(
                initialState: BrowserFeature.State.readyForTesting(
                    tabs: [firstTab, secondTab],
                    selectedTabID: firstTab.id,
                    presentation: .tabOverview,
                ),
            )
            let hostingController = UIHostingController(rootView: BrowserView(store: store))
            let window = mount(hostingController, size: CGSize(width: 390, height: 700))
            hostingController.view.setNeedsLayout()
            hostingController.view.layoutIfNeeded()
            let compactRatios = cardSurfaceControllers(in: hostingController).map(aspectRatio)
            #expect(compactRatios.count == 2)
            guard compactRatios.count == 2 else {
                window.isHidden = true
                window.rootViewController = nil
                return
            }

            #expect(abs(compactRatios[0] - compactRatios[1]) < 0.01)

            window.frame = CGRect(x: 0, y: 0, width: 1_194, height: 834)
            hostingController.view.frame = window.bounds
            hostingController.view.setNeedsLayout()
            hostingController.view.layoutIfNeeded()
            let resizedRatios = cardSurfaceControllers(in: hostingController).map(aspectRatio)
            #expect(resizedRatios.count == 2)
            guard resizedRatios.count == 2 else {
                window.isHidden = true
                window.rootViewController = nil
                return
            }

            #expect(abs(resizedRatios[0] - resizedRatios[1]) < 0.01)
            #expect(abs(resizedRatios[0] - compactRatios[0]) > 0.08)

            window.isHidden = true
            window.rootViewController = nil
        }

        private func makeBrowserViewStore(initialState: BrowserFeature.State) -> StoreOf<BrowserFeature> {
            var initialState = initialState
            initialState.settings.preserveOpenTabs = false
            return withDependencies {
                $0.uuid = .incrementing
            } operation: {
                Store(initialState: initialState) { BrowserFeature() }
            }
        }

        private func mount(_ controller: UIViewController, size: CGSize) -> UIWindow {
            let window = UIKitTestSupport.makeWindow(frame: CGRect(origin: .zero, size: size))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.view.frame = window.bounds
            controller.view.layoutIfNeeded()
            return window
        }

        private func waitForTabOverviewScrollView(in controller: UIViewController) async -> UIScrollView? {
            for _ in 0 ..< 60 {
                controller.view.layoutIfNeeded()
                let cardScrollView = tabOverviewScrollView(in: controller)
                if let cardScrollView {
                    return cardScrollView
                }

                let overflowingScrollViews = allViews(in: controller.view)
                    .compactMap { $0 as? UIScrollView }
                    .filter { $0.bounds.height > 0 && $0.contentSize.height > $0.bounds.height + 1 }
                if overflowingScrollViews.count == 1 {
                    return overflowingScrollViews.first
                }
                await waitForDisplayTurn()
            }
            return nil
        }

        private func tabOverviewScrollView(in controller: UIViewController) -> UIScrollView? {
            allViews(in: controller.view)
                .filter { $0.accessibilityLabel?.hasPrefix("Close ") == true }
                .compactMap { view -> UIScrollView? in
                    var currentAncestor = view.superview
                    while let ancestor = currentAncestor {
                        if let scrollView = ancestor as? UIScrollView {
                            return scrollView
                        }
                        currentAncestor = ancestor.superview
                    }
                    return nil
                }
                .first
        }

        private func descendants<ViewType: UIView>(
            of view: UIView,
            matching _: ViewType.Type,
        ) -> [ViewType] {
            view.subviews.flatMap { subview in
                let matches = subview as? ViewType
                return (matches.map { [$0] } ?? []) + descendants(of: subview, matching: ViewType.self)
            }
        }

        private func browserDismissalRecognizers(in view: UIView) -> [UITapGestureRecognizer] {
            allViews(in: view)
                .flatMap { $0.gestureRecognizers ?? [] }
                .compactMap { $0 as? UITapGestureRecognizer }
                .filter { recognizer in
                    !recognizer.cancelsTouchesInView
                        && String(describing: recognizer.delegate.map { type(of: $0) }).contains(
                            "BrowserPresentationTapCoordinator",
                        )
                }
        }

        private func allViews(in view: UIView) -> [UIView] {
            [view] + view.subviews.flatMap(allViews)
        }

        private func allViewControllers(in controller: UIViewController) -> [UIViewController] {
            [controller] + controller.children.flatMap(allViewControllers)
        }

        private func cardSurfaceControllers(in hostingController: UIViewController) -> [UIViewController] {
            allViewControllers(in: hostingController)
                .filter { String(describing: type(of: $0)).contains("BrowserTabTransitionSurfaceHostController") }
        }

        private func aspectRatio(_ controller: UIViewController) -> CGFloat {
            controller.view.bounds.width / controller.view.bounds.height
        }

        private func center(of view: UIView, in target: UIView) -> CGPoint {
            view.convert(
                CGPoint(x: view.bounds.midX, y: view.bounds.midY),
                to: target,
            )
        }

        private func webKitValue(_ script: String, in webView: WKWebView) async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                webView.evaluateJavaScript(script) { value, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let stringValue = value as? String {
                        continuation.resume(returning: stringValue)
                    } else {
                        continuation.resume(throwing: CocoaError(.coderValueNotFound))
                    }
                }
            }
        }

        private func waitForRenderedPixel(
            in view: UIView,
            expected: RenderedPixel,
            maximumDisplayTurns: Int = 30,
            at point: () -> CGPoint,
        ) async -> RenderedPixel? {
            var pixel: RenderedPixel?
            for _ in 0 ..< maximumDisplayTurns {
                pixel = renderedPixel(in: view, at: point())
                if pixel?.approximatelyMatches(expected) == true {
                    return pixel
                }
                await waitForDisplayTurn()
            }
            return pixel
        }

        private func renderedPixel(in view: UIView, at point: CGPoint) -> RenderedPixel? {
            guard view.bounds.width > 0,
                  view.bounds.height > 0,
                  view.bounds.contains(point)
            else {
                return nil
            }

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            var didRender = false
            let image = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { context in
                view.layer.render(in: context.cgContext)
                didRender = true
            }
            guard didRender,
                  let imageReference = image.cgImage
            else {
                return nil
            }

            let width = imageReference.width
            let height = imageReference.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            guard let context = CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ) else {
                return nil
            }

            context.draw(imageReference, in: CGRect(x: 0, y: 0, width: width, height: height))
            let x = min(max(Int(point.x.rounded()), 0), width - 1)
            let y = min(max(Int(point.y.rounded()), 0), height - 1)
            let offset = ((height - 1 - y) * width + x) * 4
            return RenderedPixel(
                red: bytes[offset],
                green: bytes[offset + 1],
                blue: bytes[offset + 2],
                alpha: bytes[offset + 3],
            )
        }

        private func webKitTestDocument(
            text: String,
            background: String,
            includeVisibleText: Bool = true,
        ) -> String {
            let bodyContent = includeVisibleText
                ? "<p>\(text)</p>"
                : "<p style=\"display: none\">\(text)</p>"
            return """
            <!doctype html>
            <html>
            <head>
                <meta name="viewport" content="width=device-width, initial-scale=1">
                <style>
                    html, body { margin: 0; width: 100%; height: 100%; background: \(background); }
                    body { color: white; font: 24px -apple-system; }
                    p { position: absolute; left: 16px; bottom: 16px; }
                </style>
            </head>
            <body>\(bodyContent)</body>
            </html>
            """
        }

        private func solidPreviewData(red: UInt8, green: UInt8, blue: UInt8) throws -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format)
                .image { context in
                    UIColor(
                        red: CGFloat(red) / 255,
                        green: CGFloat(green) / 255,
                        blue: CGFloat(blue) / 255,
                        alpha: 1,
                    ).setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
                }
            return try #require(image.pngData())
        }

        private func waitForWebKitDocument(in webView: WKWebView, expectedText: String) async throws {
            for _ in 0 ..< 240 {
                if let state = try? await webKitValue("document.readyState", in: webView),
                   state == "complete",
                   let bodyText = try? await webKitValue(
                       "String(document.body?.textContent ?? '')",
                       in: webView,
                   ),
                   bodyText.trimmingCharacters(in: .whitespacesAndNewlines) == expectedText {
                    await waitForDisplayTurn()
                    return
                }

                await waitForDisplayTurn()
            }

            throw CocoaError(.coderValueNotFound)
        }

        private func waitForDisplayTurn() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let target = DisplayLinkTarget {
                    continuation.resume()
                }
                let displayLink = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.tick))
                displayLink.add(to: .main, forMode: .common)
            }
        }
    }
}

private struct RenderedPixel: Equatable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let alpha: UInt8

    init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    func approximatelyMatches(_ expected: RenderedPixel, tolerance: UInt8 = 8) -> Bool {
        abs(Int(red) - Int(expected.red)) <= Int(tolerance)
            && abs(Int(green) - Int(expected.green)) <= Int(tolerance)
            && abs(Int(blue) - Int(expected.blue)) <= Int(tolerance)
            && alpha >= 240
    }
}

@MainActor
private final class DisplayLinkTarget: NSObject {
    private let onTick: () -> Void

    init(onTick: @escaping () -> Void) {
        self.onTick = onTick
    }

    @objc
    func tick(_ displayLink: CADisplayLink) {
        displayLink.invalidate()
        onTick()
    }
}

@MainActor
private struct OverviewViewportSample {
    let scrollView: UIScrollView
    let bounds: CGRect
    let windowFrame: CGRect
    let contentSize: CGSize
    let insets: UIEdgeInsets
    let offset: CGPoint
    let scale: CGFloat
    let attachedIDs: Set<BrowserTabID>
    let previews: [BrowserTabID: CGRect]

    static func capture(
        in rootView: UIView,
        registry: BrowserTabTransitionSurfaceRegistry?,
        tabIDs: [BrowserTabID],
    ) -> Self? {
        guard let surfaceRegistry = registry, let window = rootView.window else {
            return nil
        }

        let registered = tabIDs.compactMap { id in
            surfaceRegistry.view(for: .card(id)).map { (id, $0) }
        }
        let attached = registered.filter { $0.1.window != nil }
        let scrollViews = Set(attached.compactMap { enclosingScrollView(of: $0.1) })
        guard scrollViews.count == 1, let overviewScroll = scrollViews.first,
              overviewScroll.window === window, overviewScroll.isDescendant(of: rootView),
              isMeasured(overviewScroll.bounds)
        else {
            return nil
        }

        let previewFrames = Dictionary(uniqueKeysWithValues: attached.compactMap { id, view in
            guard view.isDescendant(of: overviewScroll), isMeasured(view.bounds) else {
                return nil as (BrowserTabID, CGRect)?
            }

            let frame = view.convert(view.bounds, to: overviewScroll)
            return isMeasured(frame) ? (id, frame) : nil
        })
        return Self(
            scrollView: overviewScroll,
            bounds: overviewScroll.bounds,
            windowFrame: overviewScroll.convert(overviewScroll.bounds, to: window),
            contentSize: overviewScroll.contentSize,
            insets: overviewScroll.adjustedContentInset,
            offset: overviewScroll.contentOffset,
            scale: window.screen.scale,
            attachedIDs: Set(attached.map(\.0)),
            previews: previewFrames,
        )
    }

    private static func enclosingScrollView(of view: UIView) -> UIScrollView? {
        var ancestor = view.superview
        while let current = ancestor {
            if let enclosingScroll = current as? UIScrollView {
                return enclosingScroll
            }
            ancestor = current.superview
        }
        return nil
    }

    static func isMeasured(_ rect: CGRect) -> Bool {
        !rect.isEmpty && [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite)
    }

    func matchesLayout(of other: Self) -> Bool {
        bounds.size == other.bounds.size && contentSize == other.contentSize && insets == other.insets
    }

    func containsPreview(_ frame: CGRect) -> Bool {
        bounds.insetBy(dx: -1, dy: -1).contains(frame)
    }

    func verticalMovementInPixels(from start: Self) -> CGFloat {
        (offset.y - start.offset.y) * start.scale
    }
}

@MainActor
private struct OverviewPreparationSample {
    let viewport: OverviewViewportSample?
    let revision: Int
    let visibleIDs: Set<BrowserTabID>
    let anchorVisible: Bool
    let phase: ScrollPhase

    func describe(selected: BrowserTabID) -> String {
        let visibility = "revision \(revision), visible tabs \(visibleIDs.count), selected visible "
            + "\(visibleIDs.contains(selected)), anchor visible \(anchorVisible), phase \(phase)"
        guard let viewport else {
            return visibility + ", viewport unresolved"
        }

        return visibility + ", viewport \(ObjectIdentifier(viewport.scrollView)), bounds \(viewport.bounds), "
            + "offset \(viewport.offset), content \(viewport.contentSize), insets \(viewport.insets), "
            + "window frame \(viewport.windowFrame), scale \(viewport.scale), "
            + "preview attached \(viewport.attachedIDs.contains(selected)), "
            + "preview \(String(describing: viewport.previews[selected]))"
    }

    func repositioningFailure(from initial: Self, selected: BrowserTabID, expectedRevision: Int) -> String? {
        guard initial.revision == expectedRevision, revision == expectedRevision else {
            return "stale visibility revision"
        }
        guard !initial.visibleIDs.subtracting([selected]).isEmpty else {
            return "missing other fully visible cards before acquisition"
        }
        guard !initial.visibleIDs.contains(selected) else {
            return "selected whole card already visible before acquisition"
        }
        guard visibleIDs.contains(selected) else {
            return "selected whole card not fully visible"
        }
        guard phase == .idle else {
            return "destination scroll phase not idle"
        }
        guard let start = initial.viewport, let destination = viewport else {
            return "missing mounted viewport"
        }

        return destinationGeometryFailure(from: start, to: destination, selected: selected)
    }

    private func destinationGeometryFailure(
        from start: OverviewViewportSample,
        to destination: OverviewViewportSample,
        selected: BrowserTabID,
    ) -> String? {
        guard destination.scrollView === start.scrollView else {
            return "mounted viewport replaced"
        }
        guard destination.matchesLayout(of: start) else {
            return "viewport dimensions, content dimensions or adjusted insets changed"
        }
        guard let finalFrame = destination.previews[selected],
              OverviewViewportSample.isMeasured(finalFrame),
              OverviewViewportSample.isMeasured(start.bounds),
              OverviewViewportSample.isMeasured(destination.bounds),
              start.scale.isFinite, start.scale > 0,
              [start.offset.x, start.offset.y, destination.offset.x, destination.offset.y].allSatisfy(\.isFinite)
        else {
            return "invalid or empty viewport or preview geometry"
        }
        guard destination.containsPreview(finalFrame) else {
            return "selected preview not contained"
        }
        guard hasOffscreenOrigin(start, selected: selected, finalFrame: finalFrame) else {
            return "selected preview's initial clipping or absence is ambiguous"
        }

        let movement = destination.verticalMovementInPixels(from: start)
        guard abs(movement) >= 1 else {
            return "no measurable vertical displacement"
        }
        guard destination.offset.x == start.offset.x,
              (movement > 0 && finalFrame.maxY > start.bounds.maxY)
              || (movement < 0 && finalFrame.minY < start.bounds.minY)
        else {
            return "displacement not directed toward selected preview"
        }

        return nil
    }

    private func hasOffscreenOrigin(
        _ start: OverviewViewportSample,
        selected: BrowserTabID,
        finalFrame: CGRect,
    ) -> Bool {
        if let startingFrame = start.previews[selected] {
            return OverviewViewportSample.isMeasured(startingFrame)
                && !start.bounds.contains(startingFrame) && startingFrame == finalFrame
        }
        return !start.attachedIDs.contains(selected) && !start.bounds.intersects(finalFrame)
    }
}

@MainActor
private final class OverviewTransitionObservations {
    let selected: BrowserTabID
    private var executions: [BrowserTabTransitionExecution] = []
    private(set) var animator: UIViewPropertyAnimator?
    private var acquisitionSample: OverviewPreparationSample?
    private var acceptedViewport: OverviewViewportSample?
    private var repositioningIssue: String?
    private var alreadyUsableWithoutRequest = false
    private var acquired = false
    private var usable = false
    private var createdAnimator = false
    private var animatorEnded = false
    private var revealed = false
    private var releasing = false
    private var released = false
    private var issue: String?
    private var events: [String] = []

    init(selected: BrowserTabID) {
        self.selected = selected
    }

    var report: String {
        ([issue].compactMap(\.self) + events + ["executions: \(executions)"]).joined(separator: " → ")
    }

    func executed(_ execution: BrowserTabTransitionExecution) {
        executions.append(execution)
        events.append("coordinator execution \(execution)")
    }

    func reject(_ reason: String) {
        if issue == nil {
            issue = reason
        }
    }

    func prepared(
        _ preparation: BrowserTabTransitionDestinationPreparation,
        sample: OverviewPreparationSample,
        expectedRevision: Int,
        before: BrowserTabID?,
        after: BrowserTabID?,
        isUsable: Bool,
        matchesSession: Bool,
    ) {
        events.append("preparation entry: \(sample.describe(selected: selected)), target \(String(describing: before))")
        events.append("preparation returned \(preparation), target \(String(describing: after))")
        if !matchesSession {
            reject("preparation belongs to an unexpected session")
        }
        willChange(target: before)
        if after == selected, !acquired {
            if before != nil {
                reject("ownership preceded recorded acquisition")
            }
            acquired = true
            acquisitionSample = sample
            events.append("acquired selected target")
        }
        willChange(target: after)
        guard preparation == .alreadyUsable, isUsable else {
            return
        }

        if !acquired {
            alreadyUsableWithoutRequest = true
        }
        usable = true
        events.append("production reports destination usable")
        observeRepositioning(to: sample, expectedRevision: expectedRevision)
    }

    private func observeRepositioning(to ready: OverviewPreparationSample, expectedRevision: Int) {
        guard let initial = acquisitionSample else {
            return
        }

        repositioningIssue = ready.repositioningFailure(
            from: initial,
            selected: selected,
            expectedRevision: expectedRevision,
        )
        acceptedViewport = repositioningIssue == nil ? ready.viewport : nil
        events
            .append(
                "repositioning: \(repositioningIssue ?? "accepted (revision, viewport, layout, readiness, containment and displacement)")",
            )
    }

    func hasContainedDestination(in terminal: OverviewViewportSample?) -> Bool {
        guard let acceptedViewport, let terminal, terminal.scrollView === acceptedViewport.scrollView,
              terminal.matchesLayout(of: acceptedViewport), let frame = terminal.previews[selected]
        else {
            return false
        }

        return terminal.containsPreview(frame)
    }

    func willChange(target: BrowserTabID?) {
        if acquired, !releasing, target != selected {
            reject("selected target ownership lost before release")
        }
    }

    func animatorCreated(
        _ currentAnimator: UIViewPropertyAnimator,
        target: BrowserTabID?,
        registryReady: Bool,
    ) {
        willChange(target: target)
        if !registryReady {
            reject("selected preview not ready in registry at animator creation")
        }
        if !usable || revealed || releasing {
            reject("animator created outside the usable destination interval")
        }
        createdAnimator = true
        animator = currentAnimator
        animatorEnded = false
        events
            .append("geometry animator created, registry ready \(registryReady), target \(String(describing: target))")
        currentAnimator.addCompletion { [weak self, weak currentAnimator] position in
            guard let self, let currentAnimator, animator === currentAnimator else {
                return
            }

            animatorEnded = position == .end
            events.append("current animator completion \(position)")
        }
    }

    func recordCompletion() {
        events.append("session inactive with ownership released")
    }

    func destinationRevealed(_ tabID: BrowserTabID, target: BrowserTabID?) {
        willChange(target: target)
        if !createdAnimator || tabID != selected || revealed || releasing {
            reject("unexpected destination reveal")
        }
        revealed = true
        events.append("selected destination revealed")
    }

    func releasing(matchesSession: Bool, target: BrowserTabID?) {
        willChange(target: target)
        if !matchesSession || !revealed || releasing {
            reject("unexpected session release")
        }
        releasing = true
        events.append("session invalidation")
    }

    func didRelease(target: BrowserTabID?) {
        if target != nil {
            reject("ownership remained after invalidation")
        }
        released = true
    }

    func failure(coordinatorIsActive: Bool) -> String? {
        if alreadyUsableWithoutRequest {
            return "destination already usable without acquisition"
        }
        if !acquired {
            return "missing transition request acquisition"
        }
        if !usable {
            return "missing usable destination after acquisition"
        }
        if acceptedViewport == nil {
            return repositioningIssue ?? "missing native repositioning evidence"
        }
        if !createdAnimator || !executions.contains(.geometry) {
            return "missing geometry animator"
        }
        if executions.contains(.missingDestination) {
            return "missing-destination execution"
        }
        if let issue {
            return issue
        }
        if !revealed {
            return "missing destination reveal"
        }
        if !released || !animatorEnded || coordinatorIsActive {
            return "missing normal session completion"
        }
        return nil
    }
}

private final class SceneDeactivationFallbackClock: Clock, @unchecked Sendable {
    typealias Duration = Swift.Duration
    typealias Instant = ContinuousClock.Instant

    private enum State {
        case idle
        case sleeping
        case cancellationRequested
        case cancelled
        case released
    }

    enum Termination: Equatable, Sendable {
        case cancelled
        case released
    }

    private let lock = NSLock()
    private let origin = ContinuousClock().now
    private var state = State.idle
    private var sleepContinuation: AsyncThrowingStream<Never, any Error>.Continuation?
    private let registration = AsyncStream<Duration>.makeStream(
        bufferingPolicy: .bufferingNewest(1))
    private let termination = AsyncStream<Termination>.makeStream(
        bufferingPolicy: .bufferingNewest(1))
    private let fallbackCompletion = AsyncStream<Void>.makeStream(
        bufferingPolicy: .bufferingNewest(1))

    var now: Instant { origin }
    var minimumResolution: Duration { .nanoseconds(1) }

    func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncThrowingStream<Never, any Error>.makeStream()

        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                lock.withLock {
                    precondition(state == .idle)
                    state = .sleeping
                    sleepContinuation = continuation
                }
                registration.continuation.yield(now.duration(to: deadline))
                for try await _ in stream {}
                try Task.checkCancellation()
                lock.withLock {
                    state = .released
                    sleepContinuation = nil
                }
                termination.continuation.yield(.released)
            } onCancel: {
                let pending = self.lock.withLock {
                    () -> AsyncThrowingStream<Never, any Error>.Continuation? in
                    guard self.state == .sleeping else { return nil }
                    self.state = .cancellationRequested
                    return self.sleepContinuation
                }
                pending?.finish(throwing: CancellationError())
            }
        } catch {
            let wasCancelled = lock.withLock { () -> Bool in
                let cancelled = state == .cancellationRequested || Task.isCancelled
                state = cancelled ? .cancelled : .released
                sleepContinuation = nil
                return cancelled
            }
            if wasCancelled { termination.continuation.yield(.cancelled) }
            throw error
        }
    }

    func waitForRegistration() async -> Duration? {
        var iterator = registration.stream.makeAsyncIterator()
        return await iterator.next()
    }

    func releaseIfStillSuspended() -> Bool {
        let pending = lock.withLock { () -> AsyncThrowingStream<Never, any Error>.Continuation? in
            guard state == .sleeping else { return nil }
            state = .released
            return sleepContinuation
        }
        pending?.finish()
        return pending != nil
    }

    func waitForTermination() async -> Termination? {
        var iterator = termination.stream.makeAsyncIterator()
        return await iterator.next()
    }

    func recordFallbackCompletion() {
        fallbackCompletion.continuation.yield(())
    }

    func waitForFallbackCompletion() async {
        var iterator = fallbackCompletion.stream.makeAsyncIterator()
        _ = await iterator.next()
    }
}
