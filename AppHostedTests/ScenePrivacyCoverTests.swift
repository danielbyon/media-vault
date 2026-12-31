//
//  ScenePrivacyCoverTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

//
// ScenePrivacyCoverTests.swift
// MediaVault
//
// SPDX-License-Identifier: GPL-3.0-or-later
//
import AppFeature
import CalculatorFeature
import ComposableArchitecture
import ConcurrencyExtras
import CoreFoundation
import CoreGraphics
import DecoySupport
import Dependencies
import Foundation
import FoundationTestSupport
import ObjectiveC
import Observation
import QuartzCore
import Sharing
import SnapshotTesting
import SwiftUI
import Testing
import UIKit
import UIUtilities
import VaultFeature
@testable import BrowserFeature
@testable import MediaLibrary
@testable import PresentationSupport

extension AppHostedUITests {
    @Suite("Scene privacy cover", .serialized)
    @MainActor
    struct ScenePrivacyCoverTests {
        private static let scenePrivacyCoverWindowAccessibilityIdentifier =
            "MediaVault.ScenePrivacyCoverWindow"
        private static let primaryDecoyAccessibilityIdentifier =
            "MediaVault.ScenePrivacyCoverPrimaryContent"
        private static let calculatorDisplayAccessibilityIdentifier =
            "MediaVault.ScenePrivacyCoverCalculatorDisplay"
        private static let calculatorKeyAccessibilityIdentifierPrefix =
            "MediaVault.ScenePrivacyCoverCalculatorKey."
        private static let expectedCalculatorGlyphs = [
            "⌫",
            "AC",
            "%",
            "÷",
            "7",
            "8",
            "9",
            "×",
            "4",
            "5",
            "6",
            "−",
            "1",
            "2",
            "3",
            "+",
            "0",
            "±",
            ".",
            "=",
        ]

        @Test("A residual cover window prevents successful teardown")
        func teardownRejectsResidualCover() async throws {
            let host = try await makeHost(isCovered: true)
            let residual = UIWindow(windowScene: host.scene)
            residual.accessibilityIdentifier = Self.scenePrivacyCoverWindowAccessibilityIdentifier
            defer { residual.windowScene = nil }

            do {
                try await attemptTeardown(host)
                Issue.record("Teardown accepted a residual cover window")
            } catch CoverTeardownFailure.coverStillAttached {
                #expect(host.window.rootViewController === host.controller)
                #expect(privacyCoverWindows(in: host).contains { $0 === residual })
            }
            expectQuarantined(host)
        }

        @Test("A residual primary decoy prevents successful teardown")
        func teardownRejectsResidualDecoy() async throws {
            let host = try await makeHost(isCovered: false)
            let residual = UIView()
            residual.accessibilityIdentifier = Self.primaryDecoyAccessibilityIdentifier
            host.window.addSubview(residual)
            defer { residual.removeFromSuperview() }

            do {
                try await attemptTeardown(host)
                Issue.record("Teardown accepted a residual primary decoy")
            } catch CoverTeardownFailure.decoyStillAttached {
                #expect(host.window.rootViewController === host.controller)
                #expect(primaryDecoy(in: host) === residual)
            }
            expectQuarantined(host)
        }

        @Test("An exhausted disappearance stream cannot count as controller dismissal")
        func teardownRequiresControllerDisappearance() async throws {
            let host = try await makeHost(isCovered: false)
            let missingEvent = RootPrivacySnapshotViewDisappearance()
            missingEvent.continuation.finish()

            do {
                try await attemptTeardown(host, controllerDisappearance: missingEvent)
                Issue.record("Teardown accepted an absent disappearance callback")
            } catch let timeout as ScenePrivacyCallbackTimeout {
                #expect(timeout.event == "privacy cover host disappearance")
            }
            expectQuarantined(host)
        }

        private func expectQuarantined(_ host: ScenePrivacyCoverTestHost) {
            #expect(host.window.isHidden)
            #expect(RootPrivacySnapshotHostQuarantine.retainedHosts.contains { $0.window === host.window })
            #expect((host.controller as? RootPrivacySnapshotHostingController)?.onDidDisappear == nil)
        }

        @Test("A covered scene receives a transparent interaction and accessibility barrier")
        func coveredSceneInstallsSceneBoundBarrier() async throws {
            let host = try await makeHost(isCovered: false)
            var didUnmount = false
            defer { quarantineHostIfNeeded(host, didUnmount: didUnmount) }

            let coverWindow = try #require(privacyCoverWindow(in: host))
            expectPrivacyCoverWindow(coverWindow, in: host)
            let coverView = try #require(coverWindow.rootViewController?.view)

            #expect(host.scene.activationState == .foregroundActive)
            #expect(coverWindow.windowScene === host.scene)
            #expect(coverWindow.isHidden)
            #expect(coverWindow.isOpaque == false)
            #expect(coverWindow.alpha == 1)
            #expect(coverWindow.backgroundColor?.cgColor.alpha == 0)
            #expect(coverWindow.windowLevel > host.window.windowLevel)
            #expect(coverWindow.isUserInteractionEnabled)
            #expect(coverView.isUserInteractionEnabled)
            #expect(coverView.isOpaque == false)
            #expect(coverView.alpha == 1)
            #expect(coverView.backgroundColor?.cgColor.alpha == 0)
            #expect(coverView.subviews.isEmpty)
            #expect(coverView.accessibilityLabel == "Calculator")
            #expect(coverView.accessibilityViewIsModal)
            #expect(coverView.frame == coverWindow.bounds)
            #expect(coverView.bounds == coverWindow.bounds)

            let underlyingControl = UIButton(type: .system)
            underlyingControl.frame = CGRect(x: 120, y: 320, width: 120, height: 44)
            host.window.addSubview(underlyingControl)

            NotificationCenter.default.post(
                name: UIScene.willDeactivateNotification,
                object: host.scene,
            )

            #expect(coverWindow.isHidden == false)
            #expect(coverWindow.isKeyWindow)
            #expect(host.window.accessibilityElementsHidden)

            let coverPoint = underlyingControl.convert(
                CGPoint(x: underlyingControl.bounds.midX, y: underlyingControl.bounds.midY),
                to: coverWindow,
            )
            try expectCoverWindowHitTestResolvesToVisibleCover(
                at: coverPoint,
                in: coverWindow,
                primaryWindow: host.window,
            )

            let primaryDecoy = try #require(primaryDecoy(in: host))
            #expect(primaryDecoy.isHidden == false)
            #expect(primaryDecoy.alpha == 1)
            #expect(primaryDecoy.isOpaque)
            #expect(primaryDecoy.backgroundColor?.cgColor.alpha == 1)
            #expect(primaryDecoy.frame == host.window.bounds)
            #expect(primaryDecoy.bounds == host.window.bounds)
            #expect(primaryDecoy.isAccessibilityElement == false)
            #expect(primaryDecoy.accessibilityElementsHidden)
            #expect(host.window.subviews.last === primaryDecoy)

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: true, revision: 2)
            NotificationCenter.default.post(
                name: UIScene.didActivateNotification,
                object: host.scene,
            )
            #expect(coverWindow.isHidden == false)
            #expect(host.window.accessibilityElementsHidden)
            try expectCoverWindowHitTestResolvesToVisibleCover(
                at: coverPoint,
                in: coverWindow,
                primaryWindow: host.window,
            )

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: false, revision: 3)
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden)
            #expect(primaryDecoy.isHidden)
            #expect(host.window.accessibilityElementsHidden == host.initialAccessibilityElementsHidden)
            #expect(host.window.isKeyWindow == host.wasKeyWindow)
            try await unmount(host)
            didUnmount = true
        }

        @Test("The hidden cover is laid out before the first scene deactivation")
        func hiddenCoverIsLaidOutBeforeFirstDeactivation() async throws {
            let host = try await makeHost(isCovered: false)
            var didUnmount = false
            defer { quarantineHostIfNeeded(host, didUnmount: didUnmount) }

            let coverWindow = try #require(privacyCoverWindow(in: host))
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden)

            let controller = try #require(coverWindow.rootViewController)
            #expect(controller.isViewLoaded)
            let coverView = try #require(controller.viewIfLoaded)
            #expect(coverView.bounds.width > 0)
            #expect(coverView.bounds.height > 0)
            #expect(coverView.isOpaque == false)
            #expect(coverView.backgroundColor?.cgColor.alpha == 0)
            #expect(coverView.subviews.isEmpty)
            #expect(coverView.accessibilityLabel == "Calculator")

            let primaryDecoy = try #require(primaryDecoy(in: host))
            #expect(primaryDecoy.isHidden)
            #expect(primaryDecoy.isOpaque)
            #expect(primaryDecoy.bounds == host.window.bounds)
            let display = try #require(primaryDecoy.subviews.compactMap { $0 as? UILabel }.first)
            #expect(display.text == "0")
            #expect(display.isHidden == false)
            #expect(display.bounds.width > 0)
            #expect(display.bounds.height > 0)

            NotificationCenter.default.post(
                name: UIScene.willDeactivateNotification,
                object: host.scene,
            )

            #expect(coverWindow.isHidden == false)
            #expect(coverWindow.isKeyWindow)
            #expect(coverWindow.isOpaque == false)
            #expect(coverView.isOpaque == false)
            #expect(coverView.subviews.isEmpty)
            #expect(host.window.accessibilityElementsHidden)
            #expect(primaryDecoy.isHidden == false)
            #expect(primaryDecoy.alpha == 1)
            #expect(primaryDecoy.isOpaque)
            #expect(primaryDecoy.frame == host.window.bounds)
            #expect(primaryDecoy.bounds == host.window.bounds)
            #expect(display.window === host.window)
            #expect(display.text == "0")
            #expect(display.frame.width > 0)
            #expect(display.frame.height > 0)
            try await unmount(host)
            didUnmount = true
        }

        @Test("willDeactivate immediately shows a decoy over the primary Library and Browser windows")
        func sceneWillDeactivateImmediatelyShowsPrimaryDecoy() async throws {
            try await expectPrimaryWindowDecoyImmediately(
                for: .library,
                notification: UIScene.willDeactivateNotification,
            )
            try await expectPrimaryWindowDecoyImmediately(
                for: .browser,
                notification: UIScene.willDeactivateNotification,
            )
        }

        @Test("didEnterBackground immediately shows a decoy over the primary Library and Browser windows")
        func sceneDidEnterBackgroundImmediatelyShowsPrimaryDecoy() async throws {
            try await expectPrimaryWindowDecoyImmediately(
                for: .library,
                notification: UIScene.didEnterBackgroundNotification,
            )
            try await expectPrimaryWindowDecoyImmediately(
                for: .browser,
                notification: UIScene.didEnterBackgroundNotification,
            )
        }

        @Test("The calculator face fits compact phone and wide iPad layouts")
        func calculatorFaceFitsCompactPhoneAndWideIPadLayouts() async throws {
            let layouts: [(ScenePrivacyCoverTestSurface, CGSize)] = [
                (.library, CGSize(width: 320, height: 568)),
                (.browser, CGSize(width: 1_024, height: 1_366)),
            ]

            for (surface, size) in layouts {
                let host = try await makeHost(isCovered: false, surface: surface)
                var didUnmount = false
                defer { quarantineHostIfNeeded(host, didUnmount: didUnmount) }

                let decoy = try #require(primaryDecoy(in: host))
                decoy.frame = CGRect(origin: .zero, size: size)
                decoy.setNeedsLayout()
                decoy.layoutIfNeeded()

                try expectCalculatorFace(in: decoy, surface: surface)

                let labels = decoy.subviews.compactMap { $0 as? UILabel }
                let contentWidth = try #require(labels.first?.frame.width)
                #expect(contentWidth <= 520)
                #expect(abs((labels.first?.frame.midX ?? 0) - decoy.bounds.midX) < 1)
                try await unmount(host)
                didUnmount = true
            }
        }

        @Test("A validated caller update reveals only after inactive coverage is confirmed")
        func validatedCallerUpdateRevealsAfterInactiveCoverage() async throws {
            let host = try await makeHost(isCovered: false)
            var didUnmount = false
            defer { quarantineHostIfNeeded(host, didUnmount: didUnmount) }

            NotificationCenter.default.post(
                name: UIScene.willDeactivateNotification,
                object: host.scene,
            )

            let coverWindow = try #require(privacyCoverWindow(in: host))
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden == false)
            #expect(host.window.accessibilityElementsHidden)

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: true, revision: 2)
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden == false)

            NotificationCenter.default.post(
                name: UIScene.didActivateNotification,
                object: host.scene,
            )
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden == false)
            #expect(host.window.accessibilityElementsHidden)

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: false, revision: 3)

            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden)
            #expect(host.window.accessibilityElementsHidden == host.initialAccessibilityElementsHidden)
            #expect(host.window.isKeyWindow == host.wasKeyWindow)
            try await unmount(host)
            didUnmount = true
        }

        @Test("A covered caller update before willDeactivate remains acknowledged")
        func coveredCallerUpdateBeforeWillDeactivateRemainsAcknowledged() async throws {
            let host = try await makeHost(isCovered: false)
            var didUnmount = false
            defer { quarantineHostIfNeeded(host, didUnmount: didUnmount) }

            let coverWindow = try #require(privacyCoverWindow(in: host))
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden)

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: true, revision: 2)
            #expect(coverWindow.isHidden == false)

            NotificationCenter.default.post(
                name: UIScene.willDeactivateNotification,
                object: host.scene,
            )
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden == false)

            NotificationCenter.default.post(
                name: UIScene.didActivateNotification,
                object: host.scene,
            )
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden == false)

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: false, revision: 3)
            #expect(coverWindow.isHidden)
            #expect(host.window.accessibilityElementsHidden == host.initialAccessibilityElementsHidden)
            #expect(host.window.isKeyWindow == host.wasKeyWindow)
            try await unmount(host)
            didUnmount = true
        }

        @Test("A stale uncovered value cannot reveal without post-deactivation confirmation")
        func staleUncoveredUpdateDoesNotRevealAfterActivation() async throws {
            let host = try await makeHost(isCovered: false)
            var didUnmount = false
            defer { quarantineHostIfNeeded(host, didUnmount: didUnmount) }

            #expect(host.scene.activationState == .foregroundActive)
            NotificationCenter.default.post(
                name: UIScene.willDeactivateNotification,
                object: host.scene,
            )

            let coverWindow = try #require(privacyCoverWindow(in: host))
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden == false)
            #expect(host.window.accessibilityElementsHidden)

            NotificationCenter.default.post(
                name: UIScene.didActivateNotification,
                object: host.scene,
            )
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden == false)
            #expect(host.window.accessibilityElementsHidden)

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: true, revision: 2)
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden == false)

            #expect(coverWindow.isHidden == false)

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: false, revision: 4)
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden)
            #expect(host.window.accessibilityElementsHidden == host.initialAccessibilityElementsHidden)
            #expect(host.window.isKeyWindow == host.wasKeyWindow)
            try await unmount(host)
            didUnmount = true
        }

        @Test("A validated false update before activation reveals only after activation")
        func validatedCallerUpdateBeforeActivationRevealsAfterActivation() async throws {
            let host = try await makeHost(isCovered: false)
            var didUnmount = false
            defer { quarantineHostIfNeeded(host, didUnmount: didUnmount) }

            NotificationCenter.default.post(
                name: UIScene.willDeactivateNotification,
                object: host.scene,
            )

            let coverWindow = try #require(privacyCoverWindow(in: host))
            #expect(coverWindow.isHidden == false)
            #expect(host.window.accessibilityElementsHidden)

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: true, revision: 2)
            #expect(coverWindow.isHidden == false)

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: false, revision: 3)
            #expect(coverWindow.isHidden == false)
            #expect(host.window.accessibilityElementsHidden)

            NotificationCenter.default.post(
                name: UIScene.didActivateNotification,
                object: host.scene,
            )

            #expect(coverWindow.isHidden)
            #expect(host.window.accessibilityElementsHidden == host.initialAccessibilityElementsHidden)
            #expect(host.window.isKeyWindow == host.wasKeyWindow)
            try await unmount(host)
            didUnmount = true
        }

        @Test("An initially covered inactive scene waits for activation")
        func initiallyCoveredInactiveSceneWaitsForActivation() async throws {
            // UIKit exposes no public API for creating an inactive UIWindowScene in an app-hosted test.
            let host = try await makeHost(isCovered: true, initialSceneIsActiveOverride: false)
            var didUnmount = false
            defer { quarantineHostIfNeeded(host, didUnmount: didUnmount) }

            let coverWindow = try #require(privacyCoverWindow(in: host))
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden == false)
            #expect(host.window.accessibilityElementsHidden)

            try await setCoverage(of: host, coverWindow: coverWindow, isCovered: false, revision: 2)
            #expect(coverWindow.isHidden == false)
            #expect(host.window.accessibilityElementsHidden)

            NotificationCenter.default.post(
                name: UIScene.didActivateNotification,
                object: host.scene,
            )
            expectPrivacyCoverWindow(coverWindow, in: host)
            #expect(coverWindow.isHidden)
            #expect(host.window.accessibilityElementsHidden == host.initialAccessibilityElementsHidden)
            #expect(host.window.isKeyWindow == host.wasKeyWindow)
            try await unmount(host)
            didUnmount = true
        }

        @Test(
            "The real root decoy occludes private pixels when the cover window becomes key",
            arguments: RootPrivacySnapshotLayout.sentinelLayoutsForCurrentSimulator,
        )
        func rootPrivacyCoverSynchronouslyOccludesPrivateSentinel(
            _ layout: RootPrivacySnapshotLayout,
        ) async throws {
            let start = ContinuousClock.now
            let clock = LockIsolated(start)
            let (store, removeStoreDefaults) = try makeRootStore(
                phase: .authenticated,
                clock: clock,
            )
            defer { removeStoreDefaults() }
            await prepareRootSnapshotLibrary(store)
            let host = try await makeRootPrivacyHost(
                store: store,
                frame: CGRect(origin: .zero, size: layout.size),
                horizontalSizeClass: layout.horizontalSizeClass,
                scenePhase: .active,
            )
            // The host scene is active before its privacy-cover observer attaches. Posting this event
            // exercises that observer without creating a UIKit scene activation transition.
            NotificationCenter.default.post(
                name: UIScene.didActivateNotification,
                object: host.scene,
            )
            var sentinel: UIView?
            var privateControl: UIButton?

            do {
                try expectRootPrivacyCoverAttached(in: host, layout: layout)

                let bounds = host.window.bounds
                let sentinelCenters = [
                    CGPoint(x: 32, y: 32),
                    CGPoint(x: bounds.maxX - 32, y: 32),
                    CGPoint(x: 32, y: bounds.maxY - 32),
                    CGPoint(x: bounds.maxX - 32, y: bounds.maxY - 32),
                ]
                let privateSentinel = UIView(frame: bounds)
                privateSentinel.backgroundColor = .clear
                privateSentinel.isOpaque = false
                privateSentinel.isUserInteractionEnabled = false
                var sentinelPatches: [UIView] = []
                for center in sentinelCenters {
                    let patch = UIView(frame: CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28))
                    patch.backgroundColor = UIColor(red: 1, green: 0, blue: 1, alpha: 1)
                    patch.isOpaque = true
                    privateSentinel.addSubview(patch)
                    sentinelPatches.append(patch)
                }
                sentinel = privateSentinel

                let control = UIButton(type: .system)
                control.frame = CGRect(x: bounds.midX - 50, y: bounds.midY - 22, width: 100, height: 44)
                privateControl = control

                host.window.addSubview(privateSentinel)
                host.window.addSubview(control)

                try await awaitCoreAnimationCommit()
                #expect(
                    try ScenePrivacyCoverSentinelTestSupport.colorInfluencePixelCounts(
                        in: host.window,
                        patches: sentinelPatches,
                        centeredAt: sentinelCenters,
                    )
                    .allSatisfy { $0 >= 48 },
                )

                let transition = try await deactivateAndAwaitPrivacyCover(in: host)
                let coverWindow = transition.coverWindow
                let primaryDecoy = try #require(primaryDecoy(in: host))
                let primaryDecoyAtKey = transition.primaryDecoyAtKey
                #expect(host.scene.activationState == .foregroundActive)
                #expect(coverWindow.windowScene === host.scene)
                #expect(coverWindow.windowLevel > host.window.windowLevel)
                #expect(coverWindow.isHidden == false)
                #expect(coverWindow.isKeyWindow)
                #expect(primaryDecoyAtKey.isPresent)
                #expect(primaryDecoyAtKey.superviewIsHostWindow)
                #expect(primaryDecoyAtKey.isTopmostSubview)
                #expect(primaryDecoyAtKey.isHidden == false)
                #expect(primaryDecoyAtKey.alpha == 1)
                #expect(primaryDecoyAtKey.isOpaque)
                #expect(primaryDecoyAtKey.backgroundColorAlpha == 1)
                #expect(primaryDecoyAtKey.frame == bounds)
                #expect(primaryDecoyAtKey.bounds == bounds)
                #expect(host.window.accessibilityElementsHidden)

                let coverView = try #require(coverWindow.rootViewController?.view)
                #expect(coverView.accessibilityLabel == "Calculator")
                #expect(coverView.accessibilityViewIsModal)
                let hitTestControl = try #require(privateControl)
                let controlPoint = hitTestControl.convert(
                    CGPoint(x: hitTestControl.bounds.midX, y: hitTestControl.bounds.midY),
                    to: coverWindow,
                )
                try expectCoverWindowHitTestResolvesToVisibleCover(
                    at: controlPoint,
                    in: coverWindow,
                    primaryWindow: host.window,
                )

                try await awaitCoreAnimationCommit()
                #expect(
                    try ScenePrivacyCoverSentinelTestSupport.colorInfluencePixelCounts(
                        in: host.window,
                        patches: sentinelPatches,
                        centeredAt: sentinelCenters,
                    )
                    .allSatisfy { $0 == 0 },
                )

                let decoyFrame = primaryDecoy.frame
                primaryDecoy.alpha = 0.5
                try await awaitCoreAnimationCommit()
                #expect(
                    try ScenePrivacyCoverSentinelTestSupport.colorInfluencePixelCounts(
                        in: host.window,
                        patches: sentinelPatches,
                        centeredAt: sentinelCenters,
                    )
                    .allSatisfy { $0 >= 48 },
                )

                primaryDecoy.alpha = 1
                try await awaitCoreAnimationCommit()
                #expect(
                    try ScenePrivacyCoverSentinelTestSupport.colorInfluencePixelCounts(
                        in: host.window,
                        patches: sentinelPatches,
                        centeredAt: sentinelCenters,
                    )
                    .allSatisfy { $0 == 0 },
                )

                primaryDecoy.alpha = 0
                try await awaitCoreAnimationCommit()
                #expect(
                    try ScenePrivacyCoverSentinelTestSupport.colorInfluencePixelCounts(
                        in: host.window,
                        patches: sentinelPatches,
                        centeredAt: sentinelCenters,
                    )
                    .allSatisfy { $0 >= 48 },
                )

                primaryDecoy.alpha = 1
                primaryDecoy.frame = bounds.insetBy(dx: bounds.width / 4, dy: bounds.height / 4)
                primaryDecoy.setNeedsLayout()
                primaryDecoy.layoutIfNeeded()
                try await awaitCoreAnimationCommit()
                #expect(
                    try ScenePrivacyCoverSentinelTestSupport.colorInfluencePixelCounts(
                        in: host.window,
                        patches: sentinelPatches,
                        centeredAt: sentinelCenters,
                    )
                    .allSatisfy { $0 >= 48 },
                )

                primaryDecoy.frame = decoyFrame
                primaryDecoy.setNeedsLayout()
                primaryDecoy.layoutIfNeeded()
                try await awaitCoreAnimationCommit()
                #expect(
                    try ScenePrivacyCoverSentinelTestSupport.colorInfluencePixelCounts(
                        in: host.window,
                        patches: sentinelPatches,
                        centeredAt: sentinelCenters,
                    )
                    .allSatisfy { $0 == 0 },
                )

                store.send(.applicationPhaseChanged(.background))
                try await awaitCoreAnimationCommit()
                NotificationCenter.default.post(
                    name: UIScene.didEnterBackgroundNotification,
                    object: host.scene,
                )
                #expect(store.state.applicationReturnPending)
                #expect(coverWindow.isHidden == false)

                clock.withValue { $0 = start.advanced(by: .seconds(9)) }
                store.send(.applicationPhaseChanged(.active))
                try await awaitCoreAnimationCommit()
                #expect(store.state.vault.phase == .authenticated)
                #expect(store.state.applicationReturnPending == false)
                #expect(coverWindow.isHidden == false)
                #expect(
                    try ScenePrivacyCoverSentinelTestSupport.colorInfluencePixelCounts(
                        in: host.window,
                        patches: sentinelPatches,
                        centeredAt: sentinelCenters,
                    )
                    .allSatisfy { $0 == 0 },
                )

                NotificationCenter.default.post(
                    name: UIScene.didActivateNotification,
                    object: host.scene,
                )
                #expect(coverWindow.isHidden)
                #expect(host.window.isKeyWindow == host.wasKeyWindow)
                #expect(primaryDecoy.isHidden)
                #expect(
                    try ScenePrivacyCoverSentinelTestSupport.colorInfluencePixelCounts(
                        in: host.window,
                        patches: sentinelPatches,
                        centeredAt: sentinelCenters,
                    )
                    .allSatisfy { $0 >= 48 },
                )

                NotificationCenter.default.post(
                    name: UIScene.didEnterBackgroundNotification,
                    object: host.scene,
                )
                #expect(host.scene.activationState == .foregroundActive)
                #expect(coverWindow.isHidden == false)
                #expect(coverWindow.isKeyWindow)
                #expect(primaryDecoy.isHidden == false)
                #expect(host.window.accessibilityElementsHidden)
                try await awaitCoreAnimationCommit()
                #expect(
                    try ScenePrivacyCoverSentinelTestSupport.colorInfluencePixelCounts(
                        in: host.window,
                        patches: sentinelPatches,
                        centeredAt: sentinelCenters,
                    )
                    .allSatisfy { $0 == 0 },
                )

                privateSentinel.removeFromSuperview()
                control.removeFromSuperview()
                sentinel = nil
                privateControl = nil
                try await unmountRootPrivacyHost(host)
            } catch {
                sentinel?.removeFromSuperview()
                privateControl?.removeFromSuperview()
                try? await unmountRootPrivacyHost(host)
                throw error
            }
        }

        @Test(
            "An authenticated root stays protected until activation and locks before an expired return is revealed",
            arguments: RootPrivacySnapshotLayout.allCases,
        )
        func rootPrivacyReturnAndExpiryOrdering(_ layout: RootPrivacySnapshotLayout) async throws {
            let start = ContinuousClock.now
            let clock = LockIsolated(start)
            let (store, removeStoreDefaults) = try makeRootStore(
                phase: .authenticated,
                clock: clock,
            )
            defer { removeStoreDefaults() }
            await prepareRootSnapshotLibrary(store)
            let host = try await makeRootPrivacyHost(
                store: store,
                frame: CGRect(origin: .zero, size: layout.size),
                horizontalSizeClass: layout.horizontalSizeClass,
                scenePhase: .active,
            )

            do {
                try expectRootPrivacyCoverAttached(in: host, layout: layout)

                let transition = try await deactivateAndAwaitPrivacyCover(in: host)
                let coverWindow = transition.coverWindow
                try expectRootPrivacyState(
                    host,
                    phase: .authenticated,
                    returnPending: false,
                    coverVisible: true,
                    expectedCoverWindow: coverWindow,
                )

                store.send(.applicationPhaseChanged(.background))
                try await awaitCoreAnimationCommit()
                NotificationCenter.default.post(
                    name: UIScene.didEnterBackgroundNotification,
                    object: host.scene,
                )
                #expect(store.state.applicationReturnPending)
                #expect(store.state.autoLockBackgroundStartedAt == start)
                #expect(store.state.autoLockTimeoutAtBackground == .seconds(30))
                try expectRootPrivacyState(
                    host,
                    phase: .authenticated,
                    returnPending: true,
                    coverVisible: true,
                    expectedCoverWindow: coverWindow,
                )

                clock.withValue { $0 = start.advanced(by: .seconds(9)) }
                store.send(.applicationPhaseChanged(.active))
                try await awaitCoreAnimationCommit()
                #expect(store.state.vault.phase == .authenticated)
                #expect(store.state.applicationReturnPending == false)
                #expect(coverWindow.isHidden == false)
                try expectRootPrivacyState(
                    host,
                    phase: .authenticated,
                    returnPending: false,
                    coverVisible: true,
                    expectedCoverWindow: coverWindow,
                )
                try await postSceneLifecycleNotificationAndAwaitKeyWindow(
                    UIScene.didActivateNotification,
                    target: host.window,
                    in: host,
                    description: "Primary window becomes key after a validated return",
                )
                try expectRootPrivacyState(
                    host,
                    phase: .authenticated,
                    returnPending: false,
                    coverVisible: false,
                )

                let secondBackgroundStart = start.advanced(by: .seconds(10))
                clock.withValue { $0 = secondBackgroundStart }
                store.send(.applicationPhaseChanged(.background))
                #expect(store.state.applicationReturnPending)
                let secondTransition = try await deactivateAndAwaitPrivacyCover(in: host)
                let secondCoverWindow = secondTransition.coverWindow
                #expect(secondCoverWindow === coverWindow)
                NotificationCenter.default.post(
                    name: UIScene.didEnterBackgroundNotification,
                    object: host.scene,
                )
                try await awaitCoreAnimationCommit()
                #expect(store.state.autoLockBackgroundStartedAt == secondBackgroundStart)
                #expect(store.state.autoLockTimeoutAtBackground == .seconds(30))

                clock.withValue { $0 = secondBackgroundStart.advanced(by: .seconds(31)) }
                store.send(.applicationPhaseChanged(.active))
                try await awaitCoreAnimationCommit()
                #expect(store.state.vault.phase == .locked)
                #expect(store.state.applicationReturnPending == false)
                try expectRootPrivacyState(
                    host,
                    phase: .locked,
                    returnPending: false,
                    coverVisible: true,
                    expectedCoverWindow: coverWindow,
                )
                try await postSceneLifecycleNotificationAndAwaitKeyWindow(
                    UIScene.didActivateNotification,
                    target: host.window,
                    in: host,
                    description: "Primary window becomes key after auto-lock expiry",
                )
                try expectRootPrivacyState(
                    host,
                    phase: .locked,
                    returnPending: false,
                    coverVisible: false,
                )

                try await unmountRootPrivacyHost(host)
            } catch {
                try? await unmountRootPrivacyHost(host)
                throw error
            }
        }

        @Test("Deactivation occludes an authenticated collection and Lock discards its projection")
        func privateCollectionIsOccludedAndClearedOnLock() async throws {
            let session = CollectionSession(id: UUID())
            let projection = privateAlbumProjection()
            let album = try #require(projection.contents.albums.first)
            let resource = try #require(projection.library.assets.first?.resources.first)
            let (store, removeDefaults) = try makeRootStore(
                phase: .authenticated,
                clock: LockIsolated(ContinuousClock.now),
                collections: .init(session: session, projection: projection),
            )
            defer { removeDefaults() }
            let host = try await makeRootPrivacyHost(
                store: store,
                frame: CGRect(x: 0, y: 0, width: 390, height: 844),
                horizontalSizeClass: .compact,
                scenePhase: .active,
            )

            do {
                #expect(store.vault.shell.selectedTab == .collections)
                #expect(store.vault.shell.collections.projection?.contents.albums == [album])
                let transition = try await deactivateAndAwaitPrivacyCover(in: host)
                #expect(transition.primaryDecoyAtKey.isTopmostSubview)
                #expect(!transition.primaryDecoyAtKey.isHidden)
                #expect(transition.primaryDecoyAtKey.alpha == 1)
                #expect(transition.primaryDecoyAtKey.isOpaque)
                #expect(transition.primaryDecoyAtKey.frame == host.window.bounds)
                try expectRootPrivacyState(
                    host,
                    phase: .authenticated,
                    returnPending: false,
                    coverVisible: true,
                    expectedCoverWindow: transition.coverWindow,
                )
                let decoy = try #require(primaryDecoy(in: host))
                try expectCalculatorFace(
                    in: decoy,
                    surface: .collections,
                    privateText: [album.name, resource.sourceFilename, "Favorites"],
                )

                store.send(.vault(.lock))
                store.send(.vault(.shell(.collections(.loaded(session, readID: 0, .success(projection))))))
                #expect(store.vault.shell.collections.session == nil)
                #expect(store.vault.shell.collections.projection == nil)
                try expectRootPrivacyState(
                    host,
                    phase: .locked,
                    returnPending: false,
                    coverVisible: true,
                    expectedCoverWindow: transition.coverWindow,
                )
            } catch {
                try? await unmountRootPrivacyHost(host)
                throw error
            }
            try await unmountRootPrivacyHost(host)
        }

        @Test("Manual Lock dismisses each open album editor", arguments: HostedAlbumScreen.allCases)
        func presentedAlbumEditorDuringManualLock(_ screen: HostedAlbumScreen) async throws {
            try await expectPresentedEditorDismissal(screen, automatic: false)
        }

        @Test("Auto-lock expiry dismisses each open album editor", arguments: HostedAlbumScreen.allCases)
        func presentedAlbumEditorDuringAutoLock(_ screen: HostedAlbumScreen) async throws {
            try await expectPresentedEditorDismissal(screen, automatic: true)
        }

        private func expectPresentedEditorDismissal(_ screen: HostedAlbumScreen, automatic: Bool) async throws {
            let session = CollectionSession(id: UUID())
            let start = ContinuousClock.now
            let clock = LockIsolated(start)
            let projection = privateAlbumProjection()
            let album = try #require(projection.contents.albums.first)
            let appliedCommands = LockIsolated<[CollectionCommand]>([])
            var client = MediaLibraryClient.testValue
            client.collections = MediaCollectionsClient(
                beginSession: { session },
                endSession: {},
                currentSession: { session },
                load: { _ in projection },
                apply: { command, _, _ in appliedCommands.withValue { $0.append(command) } },
                changes: { _ in AsyncStream { $0.finish() } },
                revision: { projection.revision },
            )
            let purpose: AlbumEditorPurpose =
                switch screen {
                case .picker:
                    .fromSelection
                case .name:
                    .empty
                case .deletion:
                    .delete(album.id)
                }
            let editor = HostedAlbumPresentation()
            let (store, removeDefaults) = try makeRootStore(
                phase: .authenticated,
                clock: clock,
                collections: .init(session: session, projection: projection),
                viewerClient: client,
            )
            defer { removeDefaults() }
            let collectionStore = store.scope(state: \.vault.shell.collections, action: \.vault.shell.collections)
            let host = try await makeRootPrivacyHost(
                store: store,
                frame: CGRect(x: 0, y: 0, width: 390, height: 844),
                horizontalSizeClass: .compact,
                scenePhase: .active,
                editor: editor,
            )
            let route = AlbumEditorRoute(
                purpose: purpose,
                authority: .init(session: session, revision: projection.revision, readID: collectionStore.state.readID),
            )
            do {
                #expect(host.controller.presentedViewController == nil)
                editor.route = route
                host.controller.view.layoutIfNeeded()
                #expect(editor.route == route)
                var draft = AlbumEditorDraft(
                    purpose: route.purpose,
                    authority: route.authority,
                    name: "Private draft",
                    selection: screen == .picker ? Set(projection.library.assets.map(\.id)) : [],
                )
                try #require(draft.phase(in: collectionStore.state) == .editing)
                #expect(draft.submittedID == nil)
                #expect(!draft.rejected)
                let staleCommand: CollectionCommand =
                    switch screen {
                    case .picker:
                        .create(
                            id: UUID(),
                            name: draft.name,
                            assetIDs: draft.selection,
                            date: album.createdAt,
                        )
                    case .name:
                        .create(id: UUID(), name: draft.name, assetIDs: [], date: album.createdAt)
                    case .deletion:
                        .delete(albumID: album.id)
                    }

                let (routeRevoked, routeRevokedContinuation) = AsyncStream<Void>.makeStream(
                    bufferingPolicy: .bufferingNewest(1),
                )
                withObservationTracking {
                    _ = editor.route
                } onChange: {
                    routeRevokedContinuation.yield(())
                }
                defer { routeRevokedContinuation.finish() }

                if automatic {
                    store.send(.applicationPhaseChanged(.background))
                    #expect(store.vault.phase == .authenticated)
                    #expect(editor.route == route)
                    #expect(store.applicationReturnPending)
                    clock.withValue { $0 = start.advanced(by: .seconds(31)) }
                    store.send(.applicationPhaseChanged(.active))
                } else {
                    store.send(.vault(.lock))
                }
                #expect(store.vault.phase == .locked)
                #expect(store.vault.shell.collections.session == nil)
                #expect(store.vault.shell.collections.projection == nil)
                try await awaitRootPrivacyHostEvent(
                    routeRevoked,
                    continuation: routeRevokedContinuation,
                    event: "revoked album editor route",
                )
                host.controller.view.layoutIfNeeded()
                #expect(editor.route == nil)
                #expect(draft.phase(in: collectionStore.state) == .expired)

                // Exercise the production draft guard with its captured route after session revocation.
                let previousEditID = collectionStore.state.editID
                draft.submit(
                    staleCommand,
                    authority: route.authority,
                    isPanelCurrent: { true },
                    store: collectionStore,
                )
                #expect(collectionStore.state.editID == previousEditID)
                #expect(!collectionStore.state.isSaving)
                #expect(draft.submittedID == nil)
                #expect(!draft.rejected)
                #expect(appliedCommands.value.isEmpty)
                #expect(store.vault.shell.collections == .init())
            } catch {
                try? await unmountRootPrivacyHost(host)
                throw error
            }
            try await unmountRootPrivacyHost(host)
        }

        private func privateAlbumProjection() -> CollectionProjection {
            let album = Album(id: UUID(), name: "Private family album", createdAt: Date(timeIntervalSince1970: 100))
            let resource = MediaResource(
                id: UUID(),
                role: .original,
                relativePath: "original.png",
                sourceFilename: "Private coast.png",
                sourceUTI: "public.png",
                byteCount: 1,
                sha256: String(repeating: "a", count: 64),
            )
            let asset = MediaAsset(id: UUID(), kind: .stillImage, importedAt: album.createdAt, resources: [resource])
            var contents = AlbumContents()
            contents.albums = [album]
            contents.memberships = [.init(albumID: album.id, assetID: asset.id, addedAt: album.createdAt)]
            contents.favoriteIDs = [asset.id]
            return CollectionProjection(library: .init(assets: [asset]), contents: contents, revision: 7)
        }

        @Test("Root presentation content snapshots cover primary shell states", .snapshots(record: .never))
        func rootPresentationSnapshotsCoverPrimaryShellStates() async throws {
            for layout in RootPrivacySnapshotLayout.allCases {
                let lockedClock = LockIsolated(ContinuousClock.now)
                let lockedPersistenceLoad = CalculatorPersistenceLoadSignal()
                let (lockedStore, removeLockedDefaults) = try makeRootStore(
                    phase: .locked,
                    clock: lockedClock,
                    calculatorPersistenceLoad: lockedPersistenceLoad,
                )
                defer { removeLockedDefaults() }
                try await assertRootPresentationSnapshotState(
                    store: lockedStore,
                    layout: layout,
                    phase: .locked,
                    calculatorPersistenceLoad: lockedPersistenceLoad,
                )

                let (authenticatedStore, removeAuthenticatedDefaults) = try makeRootStore(
                    phase: .authenticated,
                    clock: LockIsolated(ContinuousClock.now),
                )
                defer { removeAuthenticatedDefaults() }
                try await assertRootPresentationSnapshotState(
                    store: authenticatedStore,
                    layout: layout,
                    phase: .authenticated,
                )

                let resumedStart = ContinuousClock.now
                let resumedClock = LockIsolated(resumedStart)
                let (resumedStore, removeResumedDefaults) = try makeRootStore(
                    phase: .authenticated,
                    clock: resumedClock,
                )
                defer { removeResumedDefaults() }
                await prepareRootSnapshotLibrary(resumedStore)
                resumedStore.send(.applicationPhaseChanged(.background))
                resumedClock.withValue { $0 = resumedStart.advanced(by: .seconds(9)) }
                resumedStore.send(.applicationPhaseChanged(.active))
                #expect(resumedStore.state.vault.phase == .authenticated)
                #expect(!resumedStore.state.applicationReturnPending)
                try await assertRootPresentationSnapshotState(
                    store: resumedStore,
                    layout: layout,
                    phase: .resumed,
                )

                let expiredStart = ContinuousClock.now
                let expiredClock = LockIsolated(expiredStart)
                let expiredPersistenceLoad = CalculatorPersistenceLoadSignal()
                let (expiredStore, removeExpiredDefaults) = try makeRootStore(
                    phase: .authenticated,
                    clock: expiredClock,
                    calculatorPersistenceLoad: expiredPersistenceLoad,
                )
                defer { removeExpiredDefaults() }
                await prepareRootSnapshotLibrary(expiredStore)
                expiredStore.send(.applicationPhaseChanged(.background))
                expiredClock.withValue { $0 = expiredStart.advanced(by: .seconds(31)) }
                expiredStore.send(.applicationPhaseChanged(.active))
                #expect(expiredStore.state.vault.phase == .locked)
                #expect(!expiredStore.state.applicationReturnPending)
                try await assertRootPresentationSnapshotState(
                    store: expiredStore,
                    layout: layout,
                    phase: .expired,
                    calculatorPersistenceLoad: expiredPersistenceLoad,
                )
            }
        }

        @Test(
            "Native concealment retires the viewer token without locking",
            arguments: RootPrivacySnapshotLayout.allCases,
        )
        func nativeConcealmentRetiresViewerToken(_ layout: RootPrivacySnapshotLayout) async throws {
            let id = UUID()
            let session = CollectionSession(id: UUID())
            let entry = MediaViewerEntry(
                destination: .library,
                session: session,
                anchor: .init(assetID: id, screenY: 20, orderedIDs: [id]),
            )
            let viewer = MediaViewerState(id: UUID(), entry: entry)
            let clock = LockIsolated(ContinuousClock.now)
            let (store, removeDefaults) = try makeRootStore(phase: .authenticated, clock: clock, viewer: viewer)
            defer { removeDefaults() }
            let host = try await makeRootPrivacyHost(
                store: store,
                frame: CGRect(origin: .zero, size: layout.size),
                horizontalSizeClass: layout.horizontalSizeClass,
                scenePhase: .active,
            )

            do {
                NotificationCenter.default.post(name: UIScene.didActivateNotification, object: host.scene)
                _ = try await deactivateAndAwaitPrivacyCover(in: host)
                #expect(store.vault.phase == .authenticated)
                #expect(store.vault.shell.viewer?.isConcealed == true)
                #expect(store.vault.shell.viewer?.accepts(viewer.token) == false)
                #expect(host.window.accessibilityElementsHidden)

                store.send(.applicationPhaseChanged(.inactive))
                let concealedToken = store.vault.shell.viewer?.token
                NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: host.scene)
                #expect(store.vault.shell.viewer?.token == concealedToken)

                store.send(.applicationPhaseChanged(.active))
                let resumed = try #require(store.vault.shell.viewer)
                #expect(resumed.accepts(resumed.token))
                #expect(!resumed.accepts(viewer.token))
                store.send(.vault(.shell(.viewer(viewer.token, .dismissed))))
                #expect(store.vault.shell.viewer == resumed)
                #expect(store.vault.shell.viewerReturnEntry == nil)

                store.send(.vault(.lock))
                #expect(store.vault.phase == .locked)
                #expect(store.vault.shell.viewer == nil)
                #expect(store.vault.shell.viewerReturnEntry == nil)
                try await unmountRootPrivacyHost(host)
            } catch {
                try? await unmountRootPrivacyHost(host)
                throw error
            }
        }

        @Test(
            "Native concealment occludes decoded viewer pixels",
            arguments: ViewerSurface.allCases,
            RootPrivacySnapshotLayout.sentinelLayoutsForCurrentSimulator,
        )
        func nativeConcealmentOccludesLoadedViewer(_ surface: ViewerSurface, _ layout: RootPrivacySnapshotLayout)
            async throws {
            let session = CollectionSession(id: UUID())
            let fixture = viewerFixture()
            let asset = fixture.asset
            let album = Album(id: UUID(), name: "Fixture album", createdAt: .distantPast)
            var contents = AlbumContents()
            contents.albums = [album]
            let projection = CollectionProjection(library: .init(assets: [asset]), contents: contents, revision: 1)
            var client = MediaLibraryClient.testValue
            client.resourceData = { _ in fixture.bytes }
            client.collections = MediaCollectionsClient(
                beginSession: { session },
                endSession: {},
                currentSession: { session },
                load: { _ in projection },
                apply: { _, _, _ in },
                changes: { _ in AsyncStream { $0.finish() } },
                revision: { 1 },
            )
            let viewer = MediaViewerState(id: UUID(), entry: .init(
                destination: .library,
                session: session,
                anchor: .init(assetID: asset.id, screenY: 0, orderedIDs: [asset.id]),
            ))
            let (store, cleanup) = try makeRootStore(
                phase: .authenticated,
                clock: LockIsolated(.now),
                collections: .init(session: session, projection: projection),
                viewer: viewer,
                viewerClient: client,
            )
            defer { cleanup() }

            let host = try await makeRootPrivacyHost(
                store: store,
                frame: CGRect(origin: .zero, size: layout.size),
                horizontalSizeClass: layout.horizontalSizeClass,
                scenePhase: .active,
                viewerClient: client,
            )
            do {
                NotificationCenter.default.post(name: UIScene.didActivateNotification, object: host.scene)
                let pager = try #require(findViewer(in: host.window))
                let grid = try #require(pager.view as? UICollectionView)
                grid.layoutIfNeeded()
                let cell = try #require(grid.cellForItem(at: IndexPath(item: 0, section: 0)) as? MediaViewerPageCell)
                try #require(cell.assetID == asset.id)
                try #require(cell.window === host.window)
                let image = try #require(UIImage(data: fixture.bytes)?.cgImage)
                let resource = try #require(asset.resources.first)
                let edge = max(cell.bounds.width, cell.bounds.height)
                let request = MediaViewerImageRequest(
                    token: viewer.token,
                    assetID: asset.id,
                    resource: resource,
                    resourceGeneration: client.currentResourceLoadGeneration,
                    maximumPixelSize: min(
                        32_768,
                        max(1, Int((edge * cell.traitCollection.displayScale).rounded(.up))),
                    ),
                    rasterBytes: MediaViewerImageRequest.currentRasterBytes,
                )
                cell.show(image: image, for: request)
                try #require(cell.displayedRequest == request)
                try await awaitCoreAnimationCommit()
                #expect(try ScenePrivacyCoverSentinelTestSupport.magentaPixelCount(in: host.window) > 1_000)
                let restingY = grid.convert(CGPoint.zero, to: host.window).y
                prepareViewerSurface(surface, store: store, viewer: viewer, pager: pager, cell: cell)
                try await awaitCoreAnimationCommit()
                let exposedPixels = try ScenePrivacyCoverSentinelTestSupport.magentaPixelCount(in: host.window)
                #expect(cell.hasImage)
                if surface == .albumEditor {
                    // The full-screen editor covers the attached photo before the native cover takes over.
                    #expect(exposedPixels == 0)
                } else {
                    #expect(exposedPixels > 1_000)
                }

                if [.dismissal, .finishingDismissal, .dismissalInterruptedByPanel].contains(surface) {
                    #expect(grid.convert(CGPoint.zero, to: host.window).y > restingY)
                }
                if surface == .finishingDismissal || surface == .dismissalInterruptedByPanel {
                    pager.finishDismissal(true)
                }
                if surface == .dismissalInterruptedByPanel {
                    store.send(.vault(.shell(.viewer(viewer.token, .panelChanged(.actions)))))
                    try await awaitCoreAnimationCommit()
                    #expect(store.vault.shell.viewer?.token == viewer.token)
                    #expect(store.vault.shell.viewer?.panel == .actions)
                    store.send(.vault(.shell(.viewer(viewer.token, .panelChanged(nil)))))
                    try await awaitCoreAnimationCommit()
                    grid.layoutIfNeeded()
                    host.window.layoutIfNeeded()
                    #expect(store.vault.shell.viewer?.token == viewer.token)
                    #expect(store.vault.shell.viewer?.panel == nil)
                    #expect(cell.hasImage)
                    #expect(try ScenePrivacyCoverSentinelTestSupport.magentaPixelCount(in: host.window) > 1_000)
                }
                _ = try await deactivateAndAwaitPrivacyCover(in: host) { coverWindow in
                    #expect((try? ScenePrivacyCoverSentinelTestSupport.magentaPixelCount(in: host.window)) == 0)
                    #expect((try? ScenePrivacyCoverSentinelTestSupport.magentaPixelCount(in: coverWindow)) == 0)
                }
                #expect(store.vault.shell.viewer?.isConcealed == true)
                #expect(try ScenePrivacyCoverSentinelTestSupport.magentaPixelCount(in: host.window) == 0)
                try await awaitCoreAnimationCommit()
                #expect(!cell.hasImage)
                #expect(store.vault.shell.viewer?.panel == nil)
                #expect(store.vault.shell.viewerReturnEntry == nil)
                try await unmountRootPrivacyHost(host)
            } catch {
                try? await unmountRootPrivacyHost(host)
                throw error
            }
        }

        enum ViewerSurface: CaseIterable {
            case loaded
            case zoomed
            case info
            case albumEditor
            case dismissal
            case finishingDismissal
            case dismissalInterruptedByPanel
        }

        private func viewerFixture() -> (asset: MediaAsset, bytes: Data) {
            let size = CGSize(width: 320, height: 480)
            let bytes = UIGraphicsImageRenderer(size: size).pngData { canvas in
                UIColor.magenta.setFill()
                canvas.fill(CGRect(origin: .zero, size: size))
            }
            let resource = MediaResource(
                id: UUID(),
                role: .original,
                relativePath: "fixture",
                sourceFilename: "fixture.png",
                sourceUTI: "public.png",
                byteCount: Int64(bytes.count),
                sha256: "fixture",
            )
            return (.init(id: UUID(), kind: .stillImage, importedAt: .distantPast, resources: [resource]), bytes)
        }

        private func findViewer(in view: UIView) -> MediaViewerPagerController? {
            if let controller = view.next as? MediaViewerPagerController {
                return controller
            }
            return view.subviews.lazy.compactMap { findViewer(in: $0) }.first
        }

        private func prepareViewerSurface(
            _ surface: ViewerSurface,
            store: StoreOf<RootFeature>,
            viewer: MediaViewerState,
            pager: MediaViewerPagerController,
            cell: MediaViewerPageCell,
        ) {
            switch surface {
            case .loaded:
                break
            case .zoomed:
                UIView.performWithoutAnimation { cell.toggleCenteredZoom() }
                #expect(cell.zoomScale == 2)
            case .info:
                store.send(.vault(.shell(.viewer(viewer.token, .panelChanged(.info)))))
                #expect(store.vault.shell.viewer?.panel == .info)
            case .albumEditor:
                store.send(.vault(.shell(.viewer(viewer.token, .panelChanged(.addToAlbum)))))
                #expect(store.vault.shell.viewer?.panel == .addToAlbum)
            case .dismissal,
                 .finishingDismissal,
                 .dismissalInterruptedByPanel:
                pager.beginDismissal()
                pager.moveDismissal(90)
            }
        }

        private func makeRootStore(
            phase: VaultFeaturePhase,
            clock: LockIsolated<ContinuousClock.Instant>,
            calculatorPersistenceLoad: CalculatorPersistenceLoadSignal? = nil,
            collections: MediaCollectionsFeature.State? = nil,
            viewer: MediaViewerState? = nil,
            viewerClient: MediaLibraryClient? = nil,
        ) throws -> (
            store: StoreOf<RootFeature>,
            removePersistentDomain: () -> Void,
        ) {
            var vault = VaultFeature.State(phase: phase, configuredKind: .pin)
            if let collections {
                vault.shell.selectedTab = .collections
                vault.shell.collections = collections
            }
            vault.shell.viewer = viewer
            vault.sessionSettings = VaultSessionSettings(autoLockTimeout: .seconds30)
            vault.sessionSettingsLoaded = true
            let suiteName = "ScenePrivacySnapshots.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defaults.removePersistentDomain(forName: suiteName)

            let store = withDependencies {
                $0.defaultAppStorage = defaults
                $0.uuid = .incrementing
                $0.vaultCredential.loadConfiguration = { nil }
                $0.vaultCredential.verify = { _ in .succeeded }
                $0.calculatorPersistence.load = {
                    calculatorPersistenceLoad?.loadStarted()
                    defer { calculatorPersistenceLoad?.loadReturned() }
                    return nil
                }
                $0.calculatorPersistence.save = { _ in }
                $0.vaultSessionClock.now = { clock.value }
                $0.vaultSessionSettings.load = {
                    VaultSessionSettings(autoLockTimeout: .seconds30)
                }
                $0.browserOpenTabsSession.load = { .missing }
                $0.browserSettings.load = { .init() }
                $0.browserLibrary.loadBookmarks = { [] }
                $0.browserLibrary.loadHistory = { [] }
                $0.browserClipboard.readHTTPURL = { nil }
                $0.browserWebKit = BrowserWebKitClient(
                    execute: { _ in },
                    events: { AsyncStream { $0.finish() } },
                )
                $0.mediaLibrary.loadAssets = { [] }
                $0.mediaLibrary.resourceData = { _ in Data() }
                if let viewerClient {
                    $0.mediaLibrary = viewerClient
                }
            } operation: {
                RootComposition.makeStore(vault: vault)
            }
            return (
                store: store,
                removePersistentDomain: {
                    defaults.removePersistentDomain(forName: suiteName)
                },
            )
        }

        private func expectRootPrivacyState(
            _ host: ScenePrivacyCoverTestHost,
            phase: VaultFeaturePhase,
            returnPending: Bool,
            coverVisible: Bool,
            expectedCoverWindow: UIWindow? = nil,
        ) throws {
            let store = try #require(host.model.rootStore)
            #expect(store.state.vault.phase == phase)
            #expect(store.state.applicationReturnPending == returnPending)
            if phase == .authenticated {
                #expect(store.state.vault.shell.library.isLoading == false)
            }

            if coverVisible {
                let coverWindow = try #require(privacyCoverWindow(in: host))
                let primaryDecoy = try #require(primaryDecoy(in: host))
                if let expectedCoverWindow {
                    #expect(coverWindow === expectedCoverWindow)
                }
                #expect(coverWindow.windowScene === host.scene)
                #expect(coverWindow.windowLevel > host.window.windowLevel)
                #expect(coverWindow.isHidden == false)
                #expect(coverWindow.isKeyWindow)
                #expect(coverWindow.rootViewController?.view.accessibilityLabel == "Calculator")
                #expect(primaryDecoy.superview === host.window)
                #expect(primaryDecoy.isHidden == false)
                #expect(host.window.accessibilityElementsHidden)
                #expect(host.window.isKeyWindow == false)
            } else {
                if let coverWindow = privacyCoverWindow(in: host) {
                    #expect(coverWindow.isHidden)
                    #expect(coverWindow.isKeyWindow == false)
                }
                if let primaryDecoy = primaryDecoy(in: host) {
                    #expect(primaryDecoy.isHidden)
                }
                #expect(host.window.accessibilityElementsHidden == host.initialAccessibilityElementsHidden)
                #expect(host.window.isKeyWindow == host.wasKeyWindow)
            }
        }

        private func expectRootPrivacyCoverAttached(
            in host: ScenePrivacyCoverTestHost,
            layout: RootPrivacySnapshotLayout,
        ) throws {
            #expect(host.window.rootViewController === host.controller)
            #expect(host.window.windowScene === host.scene)
            #expect(host.scene.activationState == .foregroundActive)
            #expect(host.scene.windows.contains { $0 === host.window })
            #expect(host.window.frame.size == layout.size)
            #expect(host.window.bounds.size == layout.size)
            #expect(host.model.horizontalSizeClass == layout.horizontalSizeClass)

            let coverWindow = try #require(privacyCoverWindow(in: host))
            let coverController = try #require(coverWindow.rootViewController)
            #expect(coverController.isViewLoaded)
            let coverView = try #require(coverController.viewIfLoaded)
            let primaryDecoy = try #require(primaryDecoy(in: host))
            #expect(coverWindow.windowScene === host.scene)
            #expect(coverWindow.isHidden)
            #expect(coverWindow.isKeyWindow == false)
            #expect(!coverWindow.bounds.isEmpty)
            #expect(!coverView.frame.isEmpty)
            #expect(!coverView.bounds.isEmpty)
            #expect(coverView.isUserInteractionEnabled)
            #expect(coverView.isAccessibilityElement)
            #expect(!coverView.accessibilityElementsHidden)
            #expect(coverView.accessibilityViewIsModal)
            #expect(coverView.accessibilityTraits == .staticText)
            #expect(primaryDecoy.superview === host.window)
            #expect(primaryDecoy.isHidden)
            #expect(primaryDecoy.frame == host.window.bounds)
            #expect(!primaryDecoy.frame.isEmpty)
            #expect(!primaryDecoy.bounds.isEmpty)
        }

        /// Asserts the root state and snapshots its production content at the requested layout.
        private func assertRootPresentationSnapshotState(
            store: StoreOf<RootFeature>,
            layout: RootPrivacySnapshotLayout,
            phase: RootPresentationSnapshotPhase,
            calculatorPersistenceLoad: CalculatorPersistenceLoadSignal? = nil,
        ) async throws {
            await prepareRootSnapshotLibrary(store)
            #expect(store.state.vault.phase == phase.vaultPhase)
            if phase.vaultPhase == .authenticated {
                #expect(store.state.vault.shell.selectedTab == .library)
                #expect(store.state.vault.shell.library.assets.isEmpty)
                #expect(!store.state.vault.shell.library.isLoading)
                #expect(!store.state.vault.shell.library.isImporting)
                #expect(!store.state.vault.shell.library.isPickerPresented)
                #expect(!store.state.vault.shell.library.isSessionLocked)
                #expect(store.state.vault.shell.library.error == nil)
                #expect(!store.state.vault.shell.settingsPresented)
            }

            try await awaitCoreAnimationCommit()
            let host = try await makeRootPrivacyHost(
                store: store,
                frame: CGRect(origin: .zero, size: layout.size),
                horizontalSizeClass: layout.horizontalSizeClass,
                scenePhase: .active,
            )
            do {
                if let calculatorPersistenceLoad {
                    try await awaitRootPrivacyHostEvent(
                        calculatorPersistenceLoad.started,
                        continuation: calculatorPersistenceLoad.startedContinuation,
                        event: "root snapshot calculator persistence load starts",
                    )
                    try await awaitRootPrivacyHostEvent(
                        calculatorPersistenceLoad.returned,
                        continuation: calculatorPersistenceLoad.returnedContinuation,
                        event: "root snapshot calculator persistence load returns",
                    )
                }
                try expectRootPrivacyState(
                    host,
                    phase: phase.vaultPhase,
                    returnPending: false,
                    coverVisible: false,
                )
                try await awaitCoreAnimationCommit()
                if phase.vaultPhase == .locked {
                    try assertRootPresentationContentSnapshot(
                        of: store.decoySession.rootView,
                        layout: layout,
                        phase: phase,
                    )
                } else {
                    try assertRootPresentationContentSnapshot(
                        of: MediaLibraryView(
                            store: store.scope(
                                state: \.vault.shell.library,
                                action: \.vault.shell.library,
                            ),
                        ),
                        layout: layout,
                        phase: phase,
                    )
                }
            } catch {
                try? await unmountRootPrivacyHost(host)
                throw error
            }
            try await unmountRootPrivacyHost(host)
        }

        private func assertRootPresentationContentSnapshot(
            of content: some View,
            layout: RootPrivacySnapshotLayout,
            phase: RootPresentationSnapshotPhase,
        ) throws {
            let surface = phase.vaultPhase == .locked ? "calculator" : "library"
            let name = "root-content-v1-\(surface)-\(layout.snapshotName)"
            let scale = try NativeSnapshotScale.current(capture: name, target: "AppHostedTests")
            let configuration = scale.configuration(layout.imageConfiguration)
            assertSnapshotComparison(
                of: content
                    .environment(\.scenePhase, .active)
                    .environment(\.horizontalSizeClass, layout.horizontalSizeClass)
                    .environment(\.colorScheme, .light),
                as: .image(
                    layout: .device(config: configuration),
                    traits: configuration.traits,
                ),
                named: scale.referenceName(name),
                phase: phase.rawValue,
                testName: "assertRootPresentationContentSnapshot-of-layout-name",
            )
        }

        private func prepareRootSnapshotLibrary(_ store: StoreOf<RootFeature>) async {
            guard store.state.vault.phase == .authenticated else {
                return
            }

            await store.send(.vault(.shell(.library(.task)))).finish()
        }

        @MainActor
        private struct RootPrivacyPrimaryDecoyState: Sendable {
            let isPresent: Bool
            let isHidden: Bool
            let alpha: CGFloat
            let isOpaque: Bool
            let backgroundColorAlpha: CGFloat?
            let frame: CGRect
            let bounds: CGRect
            let superviewIsHostWindow: Bool
            let isTopmostSubview: Bool

            init(decoy: UIView?, hostWindow: UIWindow) {
                guard let decoy else {
                    isPresent = false
                    isHidden = true
                    alpha = 0
                    isOpaque = false
                    backgroundColorAlpha = nil
                    frame = .zero
                    bounds = .zero
                    superviewIsHostWindow = false
                    isTopmostSubview = false
                    return
                }

                isPresent = true
                isHidden = decoy.isHidden
                alpha = decoy.alpha
                isOpaque = decoy.isOpaque
                backgroundColorAlpha = decoy.backgroundColor?.cgColor.alpha
                frame = decoy.frame
                bounds = decoy.bounds
                superviewIsHostWindow = decoy.superview === hostWindow
                isTopmostSubview = hostWindow.subviews.last === decoy
            }
        }

        private struct RootPrivacyCoverTransition {
            let coverWindow: UIWindow
            let primaryDecoyAtKey: RootPrivacyPrimaryDecoyState
        }

        /// Awaits the cover window's key event before capturing protected-state snapshots.
        private func deactivateAndAwaitPrivacyCover(
            in host: ScenePrivacyCoverTestHost,
            observeAtKey: @escaping @MainActor @Sendable (UIWindow) -> Void = { _ in },
        ) async throws -> RootPrivacyCoverTransition {
            let scene = host.scene
            let coverWindow = try #require(privacyCoverWindow(in: host))
            #expect(coverWindow.windowScene === scene)
            #expect(coverWindow.isHidden)

            let (keyWindowEvents, continuation) = AsyncStream<RootPrivacyPrimaryDecoyState>.makeStream(
                bufferingPolicy: .bufferingNewest(1),
            )
            let observer = ScenePrivacyNotificationObserver(
                token: NotificationCenter.default.addObserver(
                    forName: UIWindow.didBecomeKeyNotification,
                    object: coverWindow,
                    queue: .main,
                ) { _ in
                    let state = MainActor.assumeIsolated { () -> RootPrivacyPrimaryDecoyState? in
                        guard coverWindow.windowScene === scene,
                              !coverWindow.isHidden,
                              coverWindow.isKeyWindow
                        else {
                            return nil
                        }

                        observeAtKey(coverWindow)
                        return RootPrivacyPrimaryDecoyState(
                            decoy: primaryDecoy(in: host),
                            hostWindow: host.window,
                        )
                    }
                    if let state {
                        continuation.yield(state)
                    }
                },
            )
            continuation.onTermination = { _ in observer.remove() }
            let timeout = Task {
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    return
                }
                continuation.finish()
            }
            defer {
                timeout.cancel()
                continuation.finish()
            }

            let primaryDecoyAtKey = try await withTaskCancellationHandler {
                var iterator = keyWindowEvents.makeAsyncIterator()
                NotificationCenter.default.post(
                    name: UIScene.willDeactivateNotification,
                    object: scene,
                )
                guard let primaryDecoyAtKey = await iterator.next() else {
                    throw ScenePrivacyCallbackTimeout(
                        event: "Scene privacy cover becomes key after deactivation",
                    )
                }

                return primaryDecoyAtKey
            } onCancel: {
                continuation.finish()
            }

            #expect(coverWindow.windowScene === scene)
            #expect(coverWindow.isHidden == false)
            #expect(coverWindow.isKeyWindow)
            return RootPrivacyCoverTransition(
                coverWindow: coverWindow,
                primaryDecoyAtKey: primaryDecoyAtKey,
            )
        }

        private func postSceneLifecycleNotificationAndAwaitKeyWindow(
            _ notificationName: Notification.Name,
            target: UIWindow,
            in host: ScenePrivacyCoverTestHost,
            description: String,
        ) async throws {
            let scene = host.scene
            #expect(target.windowScene === scene)
            let (keyWindowEvents, continuation) = AsyncStream<Void>.makeStream(
                bufferingPolicy: .bufferingNewest(1),
            )
            let observer = ScenePrivacyNotificationObserver(
                token: NotificationCenter.default.addObserver(
                    forName: UIWindow.didBecomeKeyNotification,
                    object: nil,
                    queue: .main,
                ) { notification in
                    guard let window = notification.object as? UIWindow,
                          window === target,
                          window.windowScene === scene
                    else {
                        return
                    }

                    continuation.yield(())
                },
            )
            continuation.onTermination = { _ in observer.remove() }
            // Lifecycle notifications drive progress; the timer only bounds a missing callback.
            let timeout = Task {
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    return
                }
                continuation.finish()
            }
            defer {
                timeout.cancel()
                continuation.finish()
            }

            try await withTaskCancellationHandler {
                try await confirmation(
                    Comment(stringLiteral: description),
                    expectedCount: 1,
                ) { confirmed in
                    NotificationCenter.default.post(name: notificationName, object: scene)
                    var iterator = keyWindowEvents.makeAsyncIterator()
                    guard await iterator.next() != nil else {
                        throw ScenePrivacyCallbackTimeout(event: description)
                    }

                    confirmed()
                }
            } onCancel: {
                continuation.finish()
            }
        }

        private func makeHost(
            isCovered: Bool,
            surface: ScenePrivacyCoverTestSurface = .library,
            initialSceneIsActiveOverride: Bool? = nil,
            frame: CGRect = CGRect(x: 0, y: 0, width: 390, height: 844),
            horizontalSizeClass: UserInterfaceSizeClass = .compact,
        ) async throws -> ScenePrivacyCoverTestHost {
            let (appearanceEvents, appearanceContinuation) = AsyncStream<Void>.makeStream(
                bufferingPolicy: .bufferingNewest(1),
            )
            defer { appearanceContinuation.finish() }
            let host = try mountHost(
                isCovered: isCovered,
                surface: surface,
                initialSceneIsActiveOverride: initialSceneIsActiveOverride,
                frame: frame,
                rootStore: nil,
                horizontalSizeClass: horizontalSizeClass,
                onAppearance: { appearanceContinuation.yield(()) },
            )
            defer { (host.controller as? RootPrivacySnapshotHostingController)?.onDidAppear = nil }
            do {
                try await awaitRootPrivacyHostEvent(
                    appearanceEvents,
                    continuation: appearanceContinuation,
                    event: "privacy cover host appearance",
                )
                try await awaitCoverageUpdate(in: host, expected: isCovered) {
                    host.model.showsCover = true
                    host.model.revision = 1
                    host.controller.view.setNeedsLayout()
                    host.window.layoutIfNeeded()
                    host.controller.view.layoutIfNeeded()
                }
                _ = try #require(privacyCoverWindow(in: host))
                _ = try #require(primaryDecoy(in: host))
            } catch {
                let setupError = error
                do {
                    if host.model.coverDidAppear {
                        try await attemptTeardown(host)
                    } else {
                        // A requested cover may never have mounted. Withdraw the
                        // request and check for partial installation before quarantine.
                        defer { quarantineHostIfNeeded(host, didUnmount: false) }
                        host.model.showsCover = false
                        host.rootViewDisappearance?.continuation.finish()
                        try verifyRestoredWindow(in: host)
                    }
                } catch {
                    Issue.record(error, "Privacy host teardown also failed after setup failed")
                }
                throw setupError
            }
            return host
        }

        private func makeRootPrivacyHost(
            store: StoreOf<RootFeature>,
            frame: CGRect,
            horizontalSizeClass: UserInterfaceSizeClass,
            scenePhase: ScenePhase,
            editor: HostedAlbumPresentation? = nil,
            viewerClient: MediaLibraryClient? = nil,
        ) async throws -> ScenePrivacyCoverTestHost {
            let window = UIKitTestSupport.makeWindow(frame: frame)
            let scene = try #require(window.windowScene)
            let baselineWindows = existingWindows(in: scene)
            let isCovered = scenePhase != .active || store.state.applicationReturnPending
            let model = ScenePrivacyCoverTestModel(
                isCovered: isCovered,
                showsCover: true,
                surface: .library,
                initialSceneIsActiveOverride: nil,
                rootStore: store,
                horizontalSizeClass: horizontalSizeClass,
            )
            model.scenePhase = scenePhase

            let rootView =
                if let editor {
                    AnyView(HostedAlbumEditorRoot(store: store, editor: editor))
                } else {
                    withDependencies {
                        if let viewerClient {
                            $0.mediaLibrary = viewerClient
                        }
                    } operation: {
                        AnyView(RootView(store: store))
                    }
                }
            let foregroundRoot = rootView
                .environment(\.scenePhase, scenePhase)
                .environment(\.horizontalSizeClass, horizontalSizeClass)
            let rootViewDisappearance = RootPrivacySnapshotViewDisappearance()
            let instrumentedRootView = foregroundRoot.onDisappear {
                rootViewDisappearance.signal()
            }
            let (appearanceEvents, appearanceContinuation) = AsyncStream<Void>.makeStream(
                bufferingPolicy: .bufferingNewest(1),
            )
            let controller = RootPrivacySnapshotHostingController(rootView: AnyView(instrumentedRootView))
            controller.onDidAppear = { appearanceContinuation.yield(()) }
            window.rootViewController = controller
            controller.view.frame = window.bounds
            controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.makeKeyAndVisible()
            window.setNeedsLayout()
            controller.view.setNeedsLayout()
            window.layoutIfNeeded()
            controller.view.layoutIfNeeded()

            let host = ScenePrivacyCoverTestHost(
                window: window,
                controller: controller,
                model: model,
                scene: scene,
                baselineWindows: baselineWindows,
                initialAccessibilityElementsHidden: window.accessibilityElementsHidden,
                wasKeyWindow: window.isKeyWindow,
                rootViewDisappearance: rootViewDisappearance,
            )
            #expect(scene.activationState == .foregroundActive)
            do {
                try await awaitRootPrivacyHostEvent(
                    appearanceEvents,
                    continuation: appearanceContinuation,
                    event: "root snapshot host appearance",
                )
            } catch {
                try? await unmountRootPrivacyHost(host)
                throw error
            }
            controller.onDidAppear = nil
            return host
        }

        private func unmountRootPrivacyHost(_ host: ScenePrivacyCoverTestHost) async throws {
            guard let controller = host.controller as? RootPrivacySnapshotHostingController else {
                RootPrivacySnapshotHostQuarantine.retain(host)
                throw ScenePrivacyCallbackTimeout(event: "root snapshot host controller")
            }
            guard let rootViewDisappearance = host.rootViewDisappearance else {
                RootPrivacySnapshotHostQuarantine.retain(host)
                throw ScenePrivacyCallbackTimeout(event: "root snapshot SwiftUI content")
            }

            host.model.rootStore = nil
            host.model.scenePhase = .active
            host.model.isCovered = false
            host.model.revision = .max
            host.model.showsCover = false
            controller.rootView = AnyView(Color.clear)
            do {
                try await awaitRootPrivacyHostEvent(
                    rootViewDisappearance.events,
                    continuation: rootViewDisappearance.continuation,
                    event: "root snapshot SwiftUI content disappearance",
                )
                try await awaitCoreAnimationCommit()
            } catch {
                RootPrivacySnapshotHostQuarantine.retain(host)
                throw error
            }
            RootPrivacySnapshotHostQuarantine.retain(host)
            try await awaitCoreAnimationCommit()

            #expect(host.window.isKeyWindow == host.wasKeyWindow)
            #expect(privacyCoverWindows(in: host).isEmpty)
            #expect(primaryDecoy(in: host) == nil)
        }

        private func awaitRootPrivacyHostEvent(
            _ events: AsyncStream<Void>,
            continuation: AsyncStream<Void>.Continuation,
            event: String,
        ) async throws {
            let timeout = Task {
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    return
                }
                continuation.finish()
            }
            defer {
                timeout.cancel()
                continuation.finish()
            }

            try await withTaskCancellationHandler {
                var iterator = events.makeAsyncIterator()
                guard await iterator.next() != nil else {
                    throw ScenePrivacyCallbackTimeout(event: event)
                }
            } onCancel: {
                continuation.finish()
            }
        }

        private func awaitCoreAnimationCommit() async throws {
            let (events, continuation) = AsyncStream<Void>.makeStream(
                bufferingPolicy: .bufferingNewest(1),
            )
            let timeout = Task {
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    return
                }
                continuation.finish()
            }
            defer {
                timeout.cancel()
                continuation.finish()
            }

            CATransaction.begin()
            CATransaction.setCompletionBlock {
                continuation.yield(())
            }
            CATransaction.commit()

            try await withTaskCancellationHandler {
                var iterator = events.makeAsyncIterator()
                guard await iterator.next() != nil else {
                    if Task.isCancelled {
                        throw CancellationError()
                    }
                    throw ScenePrivacyCallbackTimeout(event: "Core Animation transaction completion")
                }
            } onCancel: {
                continuation.finish()
            }
        }

        private func mountHost(
            isCovered: Bool,
            surface: ScenePrivacyCoverTestSurface,
            initialSceneIsActiveOverride: Bool?,
            frame: CGRect,
            rootStore: StoreOf<RootFeature>?,
            horizontalSizeClass: UserInterfaceSizeClass,
            onAppearance: @escaping () -> Void,
        ) throws -> ScenePrivacyCoverTestHost {
            let window = UIKitTestSupport.makeWindow(
                frame: frame,
            )
            let scene = try #require(window.windowScene)
            let baselineWindows = existingWindows(in: scene)
            let model = ScenePrivacyCoverTestModel(
                isCovered: isCovered,
                showsCover: false,
                surface: surface,
                initialSceneIsActiveOverride: initialSceneIsActiveOverride,
                rootStore: rootStore,
                horizontalSizeClass: horizontalSizeClass,
            )
            let disappearance = RootPrivacySnapshotViewDisappearance()
            let controller = RootPrivacySnapshotHostingController(
                rootView: AnyView(ScenePrivacyCoverHarness(model: model, disappearance: disappearance)),
            )
            controller.onDidAppear = onAppearance
            window.rootViewController = controller
            controller.view.frame = window.bounds
            controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            controller.view.layoutIfNeeded()

            let host = ScenePrivacyCoverTestHost(
                window: window,
                controller: controller,
                model: model,
                scene: scene,
                baselineWindows: baselineWindows,
                initialAccessibilityElementsHidden: window.accessibilityElementsHidden,
                wasKeyWindow: window.isKeyWindow,
                rootViewDisappearance: disappearance,
            )

            #expect(scene.activationState == .foregroundActive)
            return host
        }

        private func attemptTeardown(
            _ host: ScenePrivacyCoverTestHost,
            controllerDisappearance: RootPrivacySnapshotViewDisappearance = .init(),
        ) async throws {
            var didUnmount = false
            defer { quarantineHostIfNeeded(host, didUnmount: didUnmount) }
            try await unmount(host, controllerDisappearance: controllerDisappearance)
            didUnmount = true
        }

        /// Observe dismantling while the primary window can still regain key status.
        /// Detaching its controller first could remove evidence of a stranded overlay.
        private func unmount(
            _ host: ScenePrivacyCoverTestHost,
            controllerDisappearance: RootPrivacySnapshotViewDisappearance = .init(),
        ) async throws {
            defer {
                host.rootViewDisappearance?.continuation.finish()
                controllerDisappearance.continuation.finish()
            }
            guard let controller = host.controller as? RootPrivacySnapshotHostingController,
                  let content = host.rootViewDisappearance
            else {
                throw CoverTeardownFailure.missingHost
            }

            host.model.rootStore = nil
            host.model.scenePhase = .active
            host.model.isCovered = false
            host.model.revision = .max
            host.model.showsCover = false
            try await awaitRootPrivacyHostEvent(
                content.events,
                continuation: content.continuation,
                event: "privacy cover content disappearance",
            )
            try await awaitCoreAnimationCommit()

            guard !host.window.isHidden, host.window.rootViewController === controller else {
                throw CoverTeardownFailure.missingHost
            }

            try verifyRestoredWindow(in: host)

            controller.onDidDisappear = { controllerDisappearance.signal() }
            defer { controller.onDidDisappear = nil }
            // The host has appeared and is still visible. Hiding the window first
            // can prevent UIKit from reporting the controller's disappearance.
            host.window.rootViewController = nil
            try await awaitRootPrivacyHostEvent(
                controllerDisappearance.events,
                continuation: controllerDisappearance.continuation,
                event: "privacy cover host disappearance",
            )
            try await awaitCoreAnimationCommit()
            guard host.window.rootViewController == nil, controller.viewIfLoaded?.window == nil else {
                throw CoverTeardownFailure.controllerStillAttached
            }

            try verifyCoverRemoval(in: host)

            host.window.isHidden = true
            try verifyCoverRemoval(in: host)
        }

        private func verifyRestoredWindow(in host: ScenePrivacyCoverTestHost) throws {
            try verifyCoverRemoval(in: host)
            guard host.window.isKeyWindow == host.wasKeyWindow else {
                throw CoverTeardownFailure.keyWindowNotRestored
            }
        }

        private func verifyCoverRemoval(in host: ScenePrivacyCoverTestHost) throws {
            guard host.window.accessibilityElementsHidden == host.initialAccessibilityElementsHidden else {
                throw CoverTeardownFailure.accessibilityNotRestored
            }
            guard privacyCoverWindows(in: host).isEmpty else {
                throw CoverTeardownFailure.coverStillAttached
            }
            guard primaryDecoy(in: host) == nil else {
                throw CoverTeardownFailure.decoyStillAttached
            }
        }

        private func quarantineHostIfNeeded(
            _ host: ScenePrivacyCoverTestHost,
            didUnmount: Bool,
        ) {
            guard !didUnmount else {
                return
            }

            host.window.isHidden = true
            RootPrivacySnapshotHostQuarantine.retain(host)
        }

        private func setCoverage(
            of host: ScenePrivacyCoverTestHost,
            coverWindow: UIWindow,
            isCovered: Bool,
            revision: Int,
        ) async throws {
            try await awaitCoverageUpdate(in: host, expected: isCovered) {
                host.model.isCovered = isCovered
                host.model.revision = revision
                host.controller.view.setNeedsLayout()
                host.window.layoutIfNeeded()
                host.controller.view.layoutIfNeeded()
            }
            expectPrivacyCoverWindow(coverWindow, in: host)
            expectLastCoverageUpdate(isCovered, from: host)
            print("ScenePrivacyCover.updateUIView Bool trace: \(host.model.receivedUpdates)")
        }

        private func awaitCoverageUpdate(
            in host: ScenePrivacyCoverTestHost,
            expected: Bool,
            operation: () -> Void,
        ) async throws {
            let (updates, continuation) = AsyncStream<Bool>.makeStream(
                bufferingPolicy: .bufferingNewest(1),
            )
            host.model.onCoverageUpdate = { continuation.yield($0) }
            defer {
                host.model.onCoverageUpdate = nil
                continuation.finish()
            }
            // A missing SwiftUI update becomes a bounded test failure, not a hang.
            let timeout = Task {
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    return
                }
                continuation.finish()
            }
            defer { timeout.cancel() }

            try await withTaskCancellationHandler {
                try await confirmation(
                    "Scene privacy coverage updates to \(expected)",
                    expectedCount: 1,
                ) { confirmed in
                    operation()
                    var iterator = updates.makeAsyncIterator()
                    while let value = await iterator.next() {
                        guard value == expected else {
                            continue
                        }

                        confirmed()
                        return
                    }
                    throw ScenePrivacyCallbackTimeout(event: "coverage update to \(expected)")
                }
            } onCancel: {
                continuation.finish()
            }
        }

        /// A window released during mounting can leave its address to the next cover.
        /// Exclude only the original windows that are still alive.
        private func existingWindows(in scene: UIWindowScene) -> NSHashTable<UIWindow> {
            let windows = NSHashTable<UIWindow>(options: [.weakMemory, .objectPointerPersonality])
            for window in scene.windows {
                windows.add(window)
            }
            return windows
        }

        private func privacyCoverWindows(in host: ScenePrivacyCoverTestHost) -> [UIWindow] {
            host.scene.windows.filter {
                $0.accessibilityIdentifier == Self.scenePrivacyCoverWindowAccessibilityIdentifier
                    && !host.baselineWindows.contains($0)
            }
        }

        private func privacyCoverWindow(in host: ScenePrivacyCoverTestHost) -> UIWindow? {
            privacyCoverWindows(in: host).first
        }

        private func primaryDecoy(in host: ScenePrivacyCoverTestHost) -> UIView? {
            host.window.subviews.first {
                $0.accessibilityIdentifier == Self.primaryDecoyAccessibilityIdentifier
            }
        }

        private func expectPrimaryWindowDecoyImmediately(
            for surface: ScenePrivacyCoverTestSurface,
            notification: Notification.Name,
        ) async throws {
            let host = try await makeHost(isCovered: false, surface: surface)
            var didUnmount = false
            defer { quarantineHostIfNeeded(host, didUnmount: didUnmount) }

            let coverWindow = try #require(privacyCoverWindow(in: host))
            let primaryDecoy = try #require(primaryDecoy(in: host))
            try expectCalculatorFace(in: primaryDecoy, surface: surface)

            #expect(host.model.surface == surface)
            #expect(primaryDecoy.superview === host.window)
            #expect(primaryDecoy.isHidden)
            #expect(primaryDecoy.isUserInteractionEnabled == false)
            #expect(coverWindow.isHidden)

            let underlyingControl = UIButton(type: .system)
            underlyingControl.frame = CGRect(
                x: host.window.bounds.midX - 24,
                y: host.window.bounds.midY - 24,
                width: 48,
                height: 48,
            )
            host.window.addSubview(underlyingControl)

            NotificationCenter.default.post(name: notification, object: host.scene)

            try expectCalculatorFace(in: primaryDecoy, surface: surface)
            #expect(primaryDecoy.isHidden == false)
            #expect(primaryDecoy.window === host.window)
            #expect(primaryDecoy.frame == host.window.bounds)
            #expect(primaryDecoy.alpha == 1)
            #expect(primaryDecoy.backgroundColor?.cgColor.alpha == 1)
            #expect(host.window.subviews.last === primaryDecoy)
            #expect(coverWindow.isHidden == false)
            #expect(coverWindow.isKeyWindow)
            #expect(host.window.accessibilityElementsHidden)
            #expect(coverWindow.isOpaque == false)
            #expect(coverWindow.isUserInteractionEnabled)
            #expect(coverWindow.backgroundColor?.cgColor.alpha == 0)
            let coverView = try #require(coverWindow.rootViewController?.view)
            #expect(coverView.isOpaque == false)
            #expect(coverView.isUserInteractionEnabled)
            #expect(coverView.backgroundColor?.cgColor.alpha == 0)
            #expect(coverView.subviews.isEmpty)
            #expect(coverView.accessibilityLabel == "Calculator")
            #expect(coverView.isAccessibilityElement)
            #expect(coverView.accessibilityElementsHidden == false)
            #expect(coverView.accessibilityViewIsModal)

            let coverPoint = underlyingControl.convert(
                CGPoint(x: underlyingControl.bounds.midX, y: underlyingControl.bounds.midY),
                to: coverWindow,
            )
            try expectCoverWindowHitTestResolvesToVisibleCover(
                at: coverPoint,
                in: coverWindow,
                primaryWindow: host.window,
            )
            try await unmount(host)
            didUnmount = true
        }

        private func expectCalculatorFace(
            in decoy: UIView,
            surface: ScenePrivacyCoverTestSurface,
            privateText: [String] = [],
        ) throws {
            let labels = decoy.subviews.compactMap { $0 as? UILabel }
            let display = try #require(
                labels.first {
                    $0.accessibilityIdentifier == Self.calculatorDisplayAccessibilityIdentifier
                },
            )
            let keys = labels
                .filter {
                    $0.accessibilityIdentifier?.hasPrefix(
                        Self.calculatorKeyAccessibilityIdentifierPrefix,
                    ) == true
                }
                .sorted { ($0.accessibilityIdentifier ?? "") < ($1.accessibilityIdentifier ?? "") }

            #expect(display.text == "0")
            #expect(keys.compactMap(\.text) == Self.expectedCalculatorGlyphs)
            #expect(keys.count == 20)
            #expect(decoy.isOpaque)
            #expect(decoy.backgroundColor?.cgColor.alpha == 1)
            #expect(decoy.isUserInteractionEnabled == false)
            #expect(decoy.isAccessibilityElement == false)
            #expect(decoy.accessibilityElementsHidden)

            for label in [display] + keys {
                #expect(label.isHidden == false)
                #expect(label.bounds.width > 0)
                #expect(label.bounds.height >= 44)
                #expect(label.isAccessibilityElement == false)
                #expect(decoy.bounds.contains(label.frame))
                #expect(decoy.safeAreaLayoutGuide.layoutFrame.contains(label.frame))
            }

            let orangeKeyIndices: Set = [3, 7, 11, 15, 19]
            for (index, key) in keys.enumerated() {
                #expect(key.backgroundColor == (orangeKeyIndices.contains(index)
                        ? .systemOrange
                        : .secondarySystemBackground))
            }

            let faceText = [
                decoy.accessibilityLabel,
                decoy.accessibilityValue,
                decoy.accessibilityHint,
            ] + ([display] + keys).flatMap { label in
                [label.text, label.accessibilityLabel, label.accessibilityValue, label.accessibilityHint]
            }
            for fixtureText in [surface.heading, surface.detail] + privateText {
                #expect(
                    faceText
                        .compactMap(\.self)
                        .allSatisfy { !$0.localizedCaseInsensitiveContains(fixtureText) },
                )
            }
        }

        private func expectPrivacyCoverWindow(
            _ coverWindow: UIWindow,
            in host: ScenePrivacyCoverTestHost,
        ) {
            let matchingWindows = privacyCoverWindows(in: host)
            #expect(matchingWindows.count == 1)
            #expect(matchingWindows.first === coverWindow)
        }

        private func expectCoverWindowHitTestResolvesToVisibleCover(
            at coverPoint: CGPoint,
            in coverWindow: UIWindow,
            primaryWindow: UIWindow,
        ) throws {
            let coverView = try #require(coverWindow.rootViewController?.view)
            let windowScene = try #require(coverWindow.windowScene)
            #expect(windowScene.windows.contains { $0 === coverWindow })
            #expect(primaryWindow.windowScene === windowScene)
            #expect(!coverWindow.isHidden)
            #expect(coverWindow.isKeyWindow)
            #expect(coverWindow.alpha > 0)
            #expect(coverWindow.isUserInteractionEnabled)
            #expect(coverWindow.bounds.contains(coverPoint))
            #expect(coverWindow.point(inside: coverPoint, with: nil))
            #expect(coverView.window === coverWindow)
            #expect(coverView.isUserInteractionEnabled)
            #expect(coverView.isAccessibilityElement)
            #expect(!coverView.accessibilityElementsHidden)
            #expect(coverView.accessibilityViewIsModal)
            #expect(coverWindow.windowLevel > primaryWindow.windowLevel)
            let coverViewPoint = coverView.convert(coverPoint, from: coverWindow)
            #expect(coverView.point(inside: coverViewPoint, with: nil))

            let hitView = try #require(coverWindow.hitTest(coverPoint, with: nil))
            #expect(hitView === coverView || hitView.isDescendant(of: coverView))
            #expect(hasVisibleInteractiveAncestry(from: hitView, through: coverView))
            #expect(hitView.window === coverWindow)
            let hitViewPoint = hitView.convert(coverPoint, from: coverWindow)
            #expect(hitView.point(inside: hitViewPoint, with: nil))
        }

        private func hasVisibleInteractiveAncestry(
            from view: UIView,
            through ancestor: UIView,
        ) -> Bool {
            var currentView: UIView? = view
            var effectiveAlpha: CGFloat = 1
            while let currentAncestor = currentView {
                guard !currentAncestor.isHidden, currentAncestor.isUserInteractionEnabled else {
                    return false
                }

                effectiveAlpha *= currentAncestor.alpha
                if currentAncestor === ancestor {
                    return effectiveAlpha > 0.01
                }
                currentView = currentAncestor.superview
            }
            return false
        }

        private func expectLastCoverageUpdate(_ expected: Bool, from host: ScenePrivacyCoverTestHost) {
            #expect(host.model.receivedUpdates.last == expected)
        }
    }
}

enum HostedAlbumScreen: CaseIterable, Sendable {
    case picker
    case name
    case deletion
}

@MainActor
@Observable
private final class HostedAlbumPresentation {
    var route: AlbumEditorRoute?
}

/// Drives the production sheet binding from the test and keeps its presenter mounted through Lock.
private struct HostedAlbumEditorRoot: View {
    let store: StoreOf<RootFeature>
    @Bindable
    var editor: HostedAlbumPresentation

    var body: some View {
        RootView(store: store)
            .albumEditor(
                $editor.route,
                store: store.scope(state: \.vault.shell.collections, action: \.vault.shell.collections),
            ) {
                store.send(.vault(.lock))
            }
    }
}

private enum CoverTeardownFailure: Error {
    case missingHost
    case controllerStillAttached
    case keyWindowNotRestored
    case accessibilityNotRestored
    case coverStillAttached
    case decoyStillAttached
}

private struct ScenePrivacyCallbackTimeout: Error, CustomStringConvertible {
    let event: String

    var description: String {
        "Timed out waiting for the test event: \(event)."
    }
}

/// Holds a notification token so its stream can remove the observer when it ends.
private final class ScenePrivacyNotificationObserver: @unchecked Sendable {
    private let token: NSObjectProtocol

    init(token: NSObjectProtocol) {
        self.token = token
    }

    func remove() {
        NotificationCenter.default.removeObserver(token)
    }
}

@MainActor
@Observable
private final class ScenePrivacyCoverTestModel {
    var isCovered: Bool
    var revision: Int
    var showsCover: Bool
    var scenePhase: ScenePhase
    var rootStore: StoreOf<RootFeature>?
    let surface: ScenePrivacyCoverTestSurface
    let initialSceneIsActiveOverride: Bool?
    let horizontalSizeClass: UserInterfaceSizeClass
    @ObservationIgnored
    var coverDidAppear = false
    @ObservationIgnored
    var receivedUpdates: [Bool] = []
    @ObservationIgnored
    var onCoverageUpdate: (@MainActor (Bool) -> Void)?

    init(
        isCovered: Bool,
        showsCover: Bool,
        surface: ScenePrivacyCoverTestSurface,
        initialSceneIsActiveOverride: Bool?,
        rootStore: StoreOf<RootFeature>?,
        horizontalSizeClass: UserInterfaceSizeClass,
    ) {
        self.isCovered = isCovered
        revision = 0
        self.showsCover = showsCover
        scenePhase = .active
        self.rootStore = rootStore
        self.surface = surface
        self.initialSceneIsActiveOverride = initialSceneIsActiveOverride
        self.horizontalSizeClass = horizontalSizeClass
    }

    func recordCoverageUpdate(_ isCovered: Bool) {
        receivedUpdates.append(isCovered)
        onCoverageUpdate?(isCovered)
    }
}

/// Identifies the lifecycle transition that produced each hosted content comparison.
private enum RootPresentationSnapshotPhase: String {
    case locked
    case authenticated
    case resumed
    case expired

    var vaultPhase: VaultFeaturePhase {
        switch self {
        case .locked,
             .expired:
            .locked
        case .authenticated,
             .resumed:
            .authenticated
        }
    }
}

/// Provides fixed dimensions and traits for phone and iPad privacy snapshots.
enum RootPrivacySnapshotLayout: CaseIterable, Sendable {
    case compactIPhone
    case regularWidthIPad

    /// Chooses sentinel geometries that fit the current simulator display.
    static var sentinelLayoutsForCurrentSimulator: [Self] {
        let modelIdentifier = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        return modelIdentifier.hasPrefix("iPad") ? allCases : [.compactIPhone]
    }

    var size: CGSize {
        switch self {
        case .compactIPhone:
            CGSize(width: 320, height: 568)
        case .regularWidthIPad:
            CGSize(width: 1_024, height: 1_366)
        }
    }

    var horizontalSizeClass: UserInterfaceSizeClass {
        switch self {
        case .compactIPhone:
            .compact
        case .regularWidthIPad:
            .regular
        }
    }

    var imageConfiguration: ViewImageConfig {
        switch self {
        case .compactIPhone:
            DeterministicTestSupport.compactPhone
        case .regularWidthIPad:
            DeterministicTestSupport.regularWidthIPad
        }
    }

    var snapshotName: String {
        switch self {
        case .compactIPhone:
            "compact-iphone"
        case .regularWidthIPad:
            "regular-ipad"
        }
    }
}

private enum ScenePrivacyCoverTestSurface: Equatable {
    case collections
    case library
    case browser

    var heading: String {
        switch self {
        case .collections:
            "Collections"
        case .library:
            "Library"
        case .browser:
            "Start Page"
        }
    }

    var detail: String {
        switch self {
        case .collections:
            "New Album"
        case .library:
            "Sample media"
        case .browser:
            "example.com"
        }
    }
}

@MainActor
private struct ScenePrivacyCoverHarness: View {
    @Bindable
    var model: ScenePrivacyCoverTestModel
    let disappearance: RootPrivacySnapshotViewDisappearance

    var body: some View {
        if model.showsCover {
            ZStack(alignment: .topLeading) {
                if let rootStore = model.rootStore, rootStore.state.vault.phase == .locked {
                    rootStore.state.decoySession.rootView
                } else {
                    VStack(alignment: .leading) {
                        Text(model.surface.heading)
                        Text(model.surface.detail)
                    }
                }
                ScenePrivacyCover(
                    isCovered: model.isCovered,
                    initialSceneIsActiveOverride: model.initialSceneIsActiveOverride,
                    onCoverageUpdate: { model.recordCoverageUpdate($0) },
                )
                .frame(width: 1, height: 1)
                Text(String(model.revision))
                    .hidden()
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.colorScheme, .light)
            .environment(\.horizontalSizeClass, model.horizontalSizeClass)
            .onAppear { model.coverDidAppear = true }
            .onDisappear { disappearance.signal() }
        } else {
            Color.clear
        }
    }
}

@MainActor
private final class RootPrivacySnapshotHostingController: UIHostingController<AnyView> {
    var onDidAppear: (() -> Void)?
    var onDidDisappear: (() -> Void)?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onDidAppear?()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onDidDisappear?()
    }
}

private final class CalculatorPersistenceLoadSignal: Sendable {
    let started: AsyncStream<Void>
    let startedContinuation: AsyncStream<Void>.Continuation
    let returned: AsyncStream<Void>
    let returnedContinuation: AsyncStream<Void>.Continuation

    init() {
        (started, startedContinuation) = AsyncStream<Void>.makeStream(
            bufferingPolicy: .bufferingNewest(1),
        )
        (returned, returnedContinuation) = AsyncStream<Void>.makeStream(
            bufferingPolicy: .bufferingNewest(1),
        )
    }

    func loadStarted() {
        startedContinuation.yield(())
    }

    func loadReturned() {
        returnedContinuation.yield(())
    }
}

@MainActor
private final class RootPrivacySnapshotViewDisappearance {
    let events: AsyncStream<Void>
    let continuation: AsyncStream<Void>.Continuation

    init() {
        (events, continuation) = AsyncStream<Void>.makeStream(
            bufferingPolicy: .bufferingNewest(1),
        )
    }

    func signal() {
        continuation.yield(())
    }
}

@MainActor
private struct ScenePrivacyCoverTestHost {
    let window: UIWindow
    let controller: UIViewController
    let model: ScenePrivacyCoverTestModel
    let scene: UIWindowScene
    let baselineWindows: NSHashTable<UIWindow>
    let initialAccessibilityElementsHidden: Bool
    let wasKeyWindow: Bool
    let rootViewDisappearance: RootPrivacySnapshotViewDisappearance?
}

@MainActor
private enum RootPrivacySnapshotHostQuarantine {
    private(set) static var retainedHosts: [ScenePrivacyCoverTestHost] = []

    static func retain(_ host: ScenePrivacyCoverTestHost) {
        guard !retainedHosts.contains(where: { $0.window === host.window }) else {
            return
        }

        retainedHosts.append(host)
    }
}
