//
//  RootTestDecoyProbe.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import AppFeature
import ComposableArchitecture
import DecoySupport
import SwiftUI
import VaultFeature
@testable import MediaLibrary

@MainActor
final class RootTestDecoyProbe {
    private(set) var attempts: [DecoyHiddenEntryAttempt] = []
    private(set) var configurations: [DecoyHiddenEntryTriggerConfiguration] = []
    private(set) var completions: [DecoyHiddenEntryCompletion] = []
    private(set) var sessionFactoryCount = 0
    private var context: DecoySessionContext?
    private var completionObserver: (@MainActor (DecoyHiddenEntryCompletion) -> Void)?

    func sessionCreated(context: DecoySessionContext) {
        sessionFactoryCount += 1
        self.context = context
    }

    func observeCompletions(_ observer: @escaping @MainActor (DecoyHiddenEntryCompletion) -> Void) {
        completionObserver = observer
    }

    func submit(_ attempt: DecoyHiddenEntryAttempt) async {
        guard let context else {
            return
        }

        await context.submitAttempt(attempt)
    }

    func receive(_ attempt: DecoyHiddenEntryAttempt) {
        attempts.append(attempt)
    }

    func update(_ configuration: DecoyHiddenEntryTriggerConfiguration) {
        configurations.append(configuration)
    }

    func complete(_ completion: DecoyHiddenEntryCompletion) {
        completions.append(completion)
        completionObserver?(completion)
    }
}

@MainActor
struct RootTestDecoyFixture {
    let definition: DecoyDefinition
    let session: AnyDecoySession
    let probe: RootTestDecoyProbe
    let authenticationTrigger: DecoyHiddenEntryTriggerDescriptor
    let credentialTrigger: DecoyHiddenEntryTriggerDescriptor
}

@MainActor
func makeRootTestDecoy() -> RootTestDecoyFixture {
    let authenticationTrigger = DecoyHiddenEntryTriggerDescriptor(
        id: DecoyHiddenEntryTriggerID(rawValue: "test.authentication"),
        intentKind: .authenticationRequest,
    )
    let credentialTrigger = DecoyHiddenEntryTriggerDescriptor(
        id: DecoyHiddenEntryTriggerID(rawValue: "test.credential"),
        intentKind: .credentialCandidate,
    )
    let declaredTriggers: Set<DecoyHiddenEntryTriggerDescriptor> = [
        authenticationTrigger,
        credentialTrigger,
    ]
    let probe = RootTestDecoyProbe()
    let initialConfiguration = DecoyHiddenEntryTriggerConfiguration(
        declaredTriggers: declaredTriggers,
        enabledTriggerIDs: [],
    )
    let context = DecoySessionContext(
        triggerConfiguration: initialConfiguration,
        attemptSink: { probe.receive($0) },
    )
    let definition = DecoyDefinition(
        id: "test-decoy",
        displayName: "Test Decoy",
        declaredTriggers: declaredTriggers,
    ) { context in
        probe.sessionCreated(context: context)
        return AnyDecoySession(
            rootView: EmptyView(),
            updateTriggerConfiguration: { probe.update($0) },
            deliverCompletion: { probe.complete($0) },
        )
    }
    let session = definition.makeSession(context)
    return RootTestDecoyFixture(
        definition: definition,
        session: session,
        probe: probe,
        authenticationTrigger: authenticationTrigger,
        credentialTrigger: credentialTrigger,
    )
}

func makeAppFeatureTestGridPreferencesClient(
    epoch: UInt64,
    endSession: @escaping @Sendable (UInt64) async -> Void = { _ in },
    load: @escaping @Sendable (UInt64) async throws -> [MediaGridDestination: MediaGridPreferences]? = { _ in [:] },
) -> MediaGridPreferencesClient {
    MediaGridPreferencesClient(
        isEnabled: true,
        beginSession: { epoch },
        endSession: endSession,
        load: load,
        save: { _, _, _, _ in true },
        prune: { _, _, _ in true },
        clearAll: {},
    )
}

private let rootTestClockOrigin = ContinuousClock.now

@MainActor
func makeRootStore(
    vault: VaultFeature.State,
    decoy: RootTestDecoyFixture? = nil,
    verify: @escaping @Sendable (String) async -> VaultCredentialVerificationResult = { _ in .unavailable },
    loadConfiguration: @escaping @Sendable () async throws -> VaultCredentialConfiguration? = { nil },
    now: @escaping @Sendable () -> ContinuousClock.Instant? = { rootTestClockOrigin },
    applicationReturnPending: Bool = false,
    mediaLibrary: MediaLibraryClient? = nil,
) -> TestStoreOf<RootFeature> {
    let fixture = decoy ?? makeRootTestDecoy()
    var initialState = RootFeature.State(decoySession: fixture.session, vault: vault)
    initialState.applicationReturnPending = applicationReturnPending
    let store = TestStore(
        initialState: initialState,
    ) {
        RootFeature(definition: fixture.definition)
    } withDependencies: {
        $0.vaultCredential.verify = verify
        $0.vaultCredential.loadConfiguration = loadConfiguration
        $0.vaultSessionClock.now = now
        $0.vaultSessionSettings.load = { .init() }
        $0.vaultSessionSettings.save = { _ in }
        if let mediaLibrary {
            $0.mediaLibrary = mediaLibrary
        }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    return store
}
