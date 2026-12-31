//
//  AppHostedRootFeatureTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CalculatorFeature
import Combine
import ComposableArchitecture
import ConcurrencyExtras
import CoreFoundation
import CoreGraphics
import Dependencies
import Foundation
import MediaLibrary
import Sharing
import SwiftUI
import Testing
import UIKit
import VaultFeature
@testable import AppFeature
@testable import BrowserFeature

extension AppHostedUITests {
    @Suite("Root feature window mount (app hosted)")
    @MainActor
    struct AppHostedRootFeatureTests {
        @Test("The Browser surface is mounted only after authentication and Browser entry")
        @MainActor
        func browserSurfaceRespectsTheVaultCompositionBoundary() async throws {
            let suiteName = "RootFeatureTests.BrowserBoundary.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defaults.removePersistentDomain(forName: suiteName)
            defaults.set(true, forKey: "browser.preserveOpenTabs")
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let savedURL = try #require(URL(string: "https://restored-after-authentication.example"))
            let savedData = try BrowserOpenTabsSession(
                selectedPosition: 0,
                entries: [.init(position: 0, kind: .web(savedURL))],
            ).encoded()
            let loadCount = LockIsolated(0)
            let webKitCommands = LockIsolated<[BrowserWebKitCommand]>([])
            let sessionLoad: @Sendable ()
                async -> BrowserOpenTabsSessionLoadOutcome = {
                    loadCount.withValue { $0 += 1 }
                    return .loaded(savedData)
                }
            let webKitExecute: @Sendable (BrowserWebKitCommand) -> Void = { command in
                webKitCommands.withValue { $0.append(command) }
            }

            let (configurationResponse, configurationResponseContinuation) = AsyncStream.makeStream(
                of: VaultCredentialConfiguration?.self,
                bufferingPolicy: .bufferingNewest(1),
            )
            let loadingStore = compositionStore(
                vault: VaultFeature.State(phase: .loading),
                defaults: defaults,
                sessionLoad: sessionLoad,
                webKitExecute: webKitExecute,
                loadConfiguration: {
                    var responseIterator = configurationResponse.makeAsyncIterator()
                    return await responseIterator.next() ?? nil
                },
            )
            do {
                let loadingTask = loadingStore.send(.task)
                defer {
                    configurationResponseContinuation.finish()
                }
                #expect(loadingStore.state.vault.isWorking)

                let (controller, window) = mountRootView(loadingStore)
                defer {
                    window.isHidden = true
                    window.rootViewController = nil
                }
                controller.view.layoutIfNeeded()

                #expect(loadingStore.state.vault.phase == .loading)
                #expect(loadingStore.state.vault.shell.browser.openTabsEntryLifecycle == .notEntered)
                #expect(!hasBrowserOmnibox(in: controller.view))
                #expect(loadCount.value == 0)
                #expect(navigatedURLs(in: webKitCommands.value).isEmpty)

                configurationResponseContinuation.yield(VaultCredentialConfiguration?.none)
                await loadingTask.finish()
                #expect(loadingStore.state.vault.phase == .unconfigured)
            }

            let gatedPhases = [
                VaultFeature.State(phase: .unconfigured),
                VaultFeature.State(phase: .locked, configuredKind: .password),
                VaultFeature.State(phase: .setup),
                VaultFeature.State(phase: .authentication, configuredKind: .password),
            ]
            for vault in gatedPhases {
                let store = compositionStore(
                    vault: vault,
                    defaults: defaults,
                    sessionLoad: sessionLoad,
                    webKitExecute: webKitExecute,
                )
                await store.send(.task).finish()
                #expect(store.state.vault.shell.browser.openTabsEntryLifecycle == .notEntered)
                let (controller, window) = mountRootView(store)
                controller.view.layoutIfNeeded()

                #expect(!hasBrowserOmnibox(in: controller.view))
                #expect(loadCount.value == 0)
                #expect(navigatedURLs(in: webKitCommands.value).isEmpty)

                window.isHidden = true
                window.rootViewController = nil
            }

            var authenticatedShell = VaultFeature.State(phase: .authenticated)
            authenticatedShell.shell.selectedTab = .collections
            let beforeBrowserEntry = compositionStore(
                vault: authenticatedShell,
                defaults: defaults,
                sessionLoad: sessionLoad,
                webKitExecute: webKitExecute,
            )
            await beforeBrowserEntry.send(.task).finish()
            #expect(beforeBrowserEntry.state.vault.shell.browser.openTabsEntryLifecycle == .notEntered)
            let (shellController, shellWindow) = mountRootView(beforeBrowserEntry)
            shellController.view.layoutIfNeeded()
            #expect(!hasBrowserOmnibox(in: shellController.view))
            #expect(loadCount.value == 0)
            #expect(navigatedURLs(in: webKitCommands.value).isEmpty)
            shellWindow.isHidden = true
            shellWindow.rootViewController = nil

            authenticatedShell.shell.selectedTab = .browser
            let browserEntry = compositionStore(
                vault: authenticatedShell,
                defaults: defaults,
                sessionLoad: sessionLoad,
                webKitExecute: webKitExecute,
            )
            let browserEntryUpdates = AsyncStream.makeStream(of: RootFeature.State.self)
            let browserEntryObservation = browserEntry.publisher.sink { state in
                browserEntryUpdates.continuation.yield(state)
            }
            defer {
                browserEntryObservation.cancel()
                browserEntryUpdates.continuation.finish()
            }
            let (browserController, browserWindow) = mountRootView(browserEntry)
            defer {
                browserWindow.isHidden = true
                browserWindow.rootViewController = nil
            }
            _ = try await waitForStreamValue(
                browserEntryUpdates.stream,
                description: "completed Browser entry",
                timeout: .seconds(10),
                matching: { $0.vault.shell.browser.openTabsEntryLifecycle == .completed },
            )
            browserController.view.layoutIfNeeded()
            #expect(hasBrowserOmnibox(in: browserController.view))
            #expect(browserEntry.state.vault.shell.browser.profileLifecycle == .ready)
            #expect(browserEntry.state.vault.shell.browser.openTabsEntryLifecycle == .completed)
            #expect(loadCount.value == 1)
        }

        @Test("The Library reloads assets after authentication without reading originals")
        @MainActor
        func libraryAssetsReloadAfterAuthenticationRemount() async throws {
            let suiteName = "RootFeatureTests.LibraryUnlock.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defaults.removePersistentDomain(forName: suiteName)
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let resource = MediaResource(
                id: UUID(),
                role: .original,
                relativePath: "library/original.jpg",
                sourceFilename: "original.jpg",
                sourceUTI: "public.jpeg",
                byteCount: 1,
                sha256: String(repeating: "a", count: 64),
            )
            let asset = MediaAsset(
                id: UUID(),
                kind: .stillImage,
                importedAt: Date(timeIntervalSince1970: 1),
                resources: [resource],
            )
            let loadCount = LockIsolated(0)
            let resourceReadCount = LockIsolated(0)
            let (libraryTaskStarted, libraryTaskStartedContinuation) = AsyncStream.makeStream(of: Int.self)
            var vault = VaultFeature.State(phase: .authenticated, configuredKind: .password)
            vault.shell.library = MediaLibraryFeature.State()

            let store = compositionStore(
                vault: vault,
                defaults: defaults,
                libraryLoadAssets: {
                    let loadNumber = loadCount.withValue { count in
                        count += 1
                        return count
                    }
                    libraryTaskStartedContinuation.yield(loadNumber)
                    return [asset]
                },
                libraryResourceData: { _ in
                    let readNumber = resourceReadCount.withValue { count in
                        count += 1
                        return count
                    }
                    return Data([readNumber == 1 ? 0x42 : 0x43])
                },
                credentialVerify: { _ in .succeeded },
            )
            let (_, window) = mountRootView(store)
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }

            _ = try await waitForStreamValue(
                libraryTaskStarted,
                description: "initial Library view task",
                timeout: .seconds(10),
                matching: { $0 == 1 },
            )
            try await waitForLibraryAssets(
                store,
                assetID: asset.id,
                timeout: .seconds(10),
            )
            #expect(resourceReadCount.value == 0)
            store.send(.vault(.lock))
            #expect(store.state.vault.phase == .locked)
            #expect(store.state.vault.shell.library.isSessionLocked)
            #expect(resourceReadCount.value == 0)

            store.send(.vault(.beginAuthentication))
            store.send(.vault(.authenticationCredentialChanged("valid credential")))
            store.send(.vault(.submitAuthentication))
            _ = try await waitForStreamValue(
                libraryTaskStarted,
                description: "remounted Library view task",
                timeout: .seconds(10),
                matching: { $0 == 2 },
            )
            try await waitForLibraryAssets(
                store,
                assetID: asset.id,
                timeout: .seconds(10),
            )
            #expect(store.state.vault.phase == .authenticated)
            #expect(store.state.vault.shell.library.assets.map(\.id) == [asset.id])
            #expect(loadCount.value == 2)
            #expect(resourceReadCount.value == 0)
        }
    }
}

@MainActor
private func compositionStore(
    vault: VaultFeature.State,
    defaults: UserDefaults,
    sessionLoad: @escaping @Sendable () async -> BrowserOpenTabsSessionLoadOutcome = { .missing },
    webKitExecute: @escaping @Sendable (BrowserWebKitCommand) -> Void = { _ in },
    loadConfiguration: @escaping @Sendable () async throws -> VaultCredentialConfiguration? = { nil },
    libraryLoadAssets: @escaping @Sendable () async throws -> [MediaAsset] = { [] },
    libraryResourceData: @escaping @Sendable (MediaResource) async throws -> Data = { _ in Data() },
    credentialVerify: @escaping @Sendable (String) async -> VaultCredentialVerificationResult = { _ in
        .succeeded
    },
) -> StoreOf<RootFeature> {
    withDependencies {
        $0.defaultAppStorage = defaults
        $0.uuid = .incrementing
        $0.vaultCredential.loadConfiguration = loadConfiguration
        $0.vaultCredential.verify = credentialVerify
        $0.calculatorPersistence.load = { nil }
        $0.calculatorPersistence.save = { _ in }
        $0.browserOpenTabsSession.load = sessionLoad
        $0.browserSettings.load = { .init() }
        $0.browserLibrary.loadBookmarks = { [] }
        $0.browserLibrary.loadHistory = { [] }
        $0.browserClipboard.readHTTPURL = { nil }
        $0.mediaLibrary.loadAssets = libraryLoadAssets
        $0.mediaLibrary.resourceData = libraryResourceData
        $0.browserWebKit = BrowserWebKitClient(
            execute: { command in webKitExecute(command) },
            events: { AsyncStream { $0.finish() } },
        )
    } operation: {
        RootComposition.makeStore(vault: vault)
    }
}

@MainActor
private func mountRootView(
    _ store: StoreOf<RootFeature>,
    frame: CGRect = CGRect(x: 0, y: 0, width: 390, height: 844),
    horizontalSizeClass: UIUserInterfaceSizeClass = .compact,
    verticalSizeClass: UIUserInterfaceSizeClass = .regular,
) -> (UIHostingController<AnyView>, UIWindow) {
    // A directly created test window has no scene lifecycle to mark it foreground.
    _ = store.send(.applicationPhaseChanged(.active))
    let rootView = RootView(store: store)
    let foregroundRootView = rootView.environment(\.scenePhase, ScenePhase.active)
    let controller = UIHostingController(rootView: AnyView(foregroundRootView))
    controller.traitOverrides.horizontalSizeClass = horizontalSizeClass
    controller.traitOverrides.verticalSizeClass = verticalSizeClass
    let window = UIKitTestSupport.makeWindow(frame: frame)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    controller.view.frame = window.bounds
    controller.view.layoutIfNeeded()
    return (controller, window)
}

private enum StreamWaitOutcome<Value: Sendable>: Sendable {
    case value(Value)
    case timedOut
    case cancelled
    case streamEnded
    case timerFailed
}

private struct HostedTestSynchronizationError: Error, Sendable, CustomStringConvertible {
    let description: String
}

private func waitForStreamValue<Value: Sendable>(
    _ stream: AsyncStream<Value>,
    description: String,
    timeout: Duration,
    matching predicate: @escaping @Sendable (Value) -> Bool,
) async throws -> Value {
    try Task.checkCancellation()
    let outcome = await withTaskGroup(of: StreamWaitOutcome<Value>.self) { group in
        group.addTask {
            for await value in stream {
                guard !Task.isCancelled else {
                    return .cancelled
                }

                if predicate(value) {
                    return .value(value)
                }
            }
            return Task.isCancelled ? .cancelled : .streamEnded
        }
        group.addTask {
            do {
                try await Task.sleep(for: timeout)
                return .timedOut
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .timerFailed
            }
        }

        let winner = await group.next() ?? .streamEnded
        let wasCancelled = Task.isCancelled
        group.cancelAll()
        return wasCancelled ? .cancelled : winner
    }

    try Task.checkCancellation()
    switch outcome {
    case let .value(value):
        return value
    case .timedOut:
        throw HostedTestSynchronizationError(description: "Timed out waiting for \(description)")
    case .cancelled:
        throw CancellationError()
    case .streamEnded:
        throw HostedTestSynchronizationError(description: "Event stream ended before \(description)")
    case .timerFailed:
        throw HostedTestSynchronizationError(description: "Timeout timer failed while waiting for \(description)")
    }
}

@MainActor
private func waitForLibraryAssets(
    _ store: StoreOf<RootFeature>,
    assetID: UUID,
    timeout: Duration,
) async throws {
    let updates = AsyncStream.makeStream(of: RootFeature.State.self)
    let observation = store.publisher.sink { state in
        updates.continuation.yield(state)
    }
    defer {
        observation.cancel()
        updates.continuation.finish()
    }

    try Task.checkCancellation()
    guard !store.state.vault.shell.library.assets.contains(where: { $0.id == assetID }) else {
        return
    }

    _ = try await waitForStreamValue(
        updates.stream,
        description: "Library asset reload state",
        timeout: timeout,
        matching: { $0.vault.shell.library.assets.contains(where: { $0.id == assetID }) },
    )
}

@MainActor
private func hasBrowserOmnibox(in root: UIView) -> Bool {
    allViews(in: root)
        .compactMap { $0 as? UITextField }
        .contains { $0.placeholder == "Search or enter website" }
}

@MainActor
private func allViews(in root: UIView) -> [UIView] {
    root.subviews.flatMap { [$0] + allViews(in: $0) }
}

private func navigatedURLs(in commands: [BrowserWebKitCommand]) -> [URL] {
    commands.compactMap { command in
        if case let .load(_, url, _) = command {
            return url
        }
        return nil
    }
}
