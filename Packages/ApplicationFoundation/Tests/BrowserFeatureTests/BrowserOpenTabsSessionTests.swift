//
//  BrowserOpenTabsSessionTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

// swiftformat:options --test-case-name-format standard-identifiers

import ConcurrencyExtras
import Dispatch
import Foundation
import ObjectiveC
import Testing
@testable import BrowserFeature

@Suite("Browser open-tabs session projection and persistence")
struct BrowserOpenTabsSessionTests {
    @Test("Projection prefers committed provenance and omits non-web content")
    func projectionUsesCommittedURLBeforeRecoveryURL() throws {
        let committed = try #require(URL(string: "https://committed.example/path"))
        let requested = try #require(URL(string: "https://requested.example"))
        let pendingRequested = try #require(URL(string: "https://pending-request.example/article"))
        let pendingCommitted = try #require(URL(string: "https://pending-committed.example/article"))
        let terminated = try #require(URL(string: "https://terminated.example"))
        let failed = try #require(URL(string: "https://failed.example"))
        let invalid = try #require(URL(string: "file:///private/page"))
        let startID = BrowserTabID()
        let committedID = BrowserTabID()
        let terminatedID = BrowserTabID()
        let failedID = BrowserTabID()
        let pendingID = BrowserTabID()
        let invalidID = BrowserTabID()
        let tabs = [
            .startPage(id: startID),
            BrowserTab(
                id: committedID,
                content: .error(.pageCouldNotLoad(failed)),
                metadata: .init(committedURL: committed),
            ),
            BrowserTab(
                id: terminatedID,
                content: .terminated(lastCommittedURL: terminated),
            ),
            BrowserTab(id: failedID, content: .error(.connectionFailed(failed))),
            BrowserTab(
                id: pendingID,
                content: .web(requestedURL: pendingRequested),
                metadata: .init(committedURL: pendingCommitted),
            ),
            BrowserTab(id: invalidID, content: .web(requestedURL: invalid)),
        ]

        let session = BrowserOpenTabsSession.project(from: tabs, selectedTabID: committedID)

        #expect(session.entries.map(\.position) == [0, 1, 2, 3, 4])
        #expect(session.entries[0].kind == .startPage)
        #expect(session.entries[1].kind == .web(committed))
        #expect(session.entries[2].kind == .web(terminated))
        #expect(session.entries[3].kind == .web(failed))
        #expect(session.entries[4].kind == .web(pendingCommitted))
        #expect(!session.entries.contains(where: { $0.kind == .web(pendingRequested) }))
        #expect(session.selectedEntryPosition == 1)
        #expect(!session.entries.contains(where: { $0.kind == .web(requested) }))
    }

    @Test("Decoder salvages each valid entry and selects the earlier nearest survivor")
    func decoderSalvagesMalformedEntries() throws {
        let data = Data(
            #"""
            {"version":1,"selectedPosition":2,"entries":[{"position":0,"kind":"startPage"},{"position":1,"kind":"future"},{"position":4,"kind":"web","url":"https://four.example"},{"position":8,"kind":"web","url":"file:///private/page"}]}
            """#.utf8,
        )

        let session: BrowserOpenTabsSession
        guard case let .decoded(decoded) = BrowserOpenTabsSession.decode(data) else {
            Issue.record("The current-version envelope should salvage its valid entries.")
            return
        }

        session = decoded

        #expect(session.entries.map(\.position) == [0, 4])
        #expect(session.selectedEntryPosition == 0)
        #expect(try session.entries[1].kind == .web(#require(URL(string: "https://four.example"))))
    }

    @Test("Decoder distinguishes unsupported versions from malformed current envelopes")
    func decoderDistinguishesUnsupportedVersion() {
        let unsupported = Data(
            "{\"version\":\(BrowserOpenTabsSession.currentVersion + 1),\"futureWorkspace\":[]}".utf8,
        )
        let malformedCurrent = Data(
            "{\"version\":\(BrowserOpenTabsSession.currentVersion),\"selectedPosition\":0,\"entries\":[]}".utf8,
        )

        // A double that only rounds up to 2^63 must be rejected instead of trapping in `Int(_:)`.
        let unrepresentablePosition = Data(
            """
            {"version":\(BrowserOpenTabsSession.currentVersion),"selectedPosition":9223372036854775808.0,"entries":[{"position":0,"kind":"startPage"}]}
            """.utf8,
        )

        #expect(BrowserOpenTabsSession.decode(unsupported) == .unsupportedVersion)
        #expect(BrowserOpenTabsSession.decode(malformedCurrent) == .invalid)
        #expect(BrowserOpenTabsSession.decode(unrepresentablePosition) == .invalid)
    }

    @Test("Restoration creates fresh ordinary tabs and tracks background web URLs")
    func restorationCreatesFreshIDsAndLazyBackgroundEntries() throws {
        let firstURL = try #require(URL(string: "https://first.example"))
        let lastURL = try #require(URL(string: "https://last.example"))
        let session = BrowserOpenTabsSession(
            selectedPosition: 2,
            entries: [
                .init(position: 0, kind: .web(firstURL)),
                .init(position: 1, kind: .startPage),
                .init(position: 2, kind: .web(lastURL)),
            ],
        )

        let restored = session.restore(uuid: UUID.init)
        let allIDs = restored.tabs.map(\.id)

        #expect(restored.tabs.count == 3)
        #expect(Set(allIDs).count == 3)
        #expect(restored.tabs.allSatisfy { $0.openerID == nil && !$0.isScriptCreated })
        #expect(restored.selectedTabID == restored.tabs[2].id)
        #expect(restored.selectedURL == lastURL)
        #expect(restored.lazyWebTabURLs == [restored.tabs[0].id: firstURL])
        #expect(restored.tabs[1].isStartPage)
    }

    @Test("Completed worker events remain observable after their deadline")
    func completedWorkerEventRemainsObservableAfterDeadline() async {
        let now = LockIsolated(DispatchTime(uptimeNanoseconds: 1_000_000_000))
        let events = WorkerEventRecorder(now: { now.value })
        events.record(.reservationCompleted)
        let observerDeadline = DispatchTime(uptimeNanoseconds: 2_000_000_000)
        now.setValue(DispatchTime(uptimeNanoseconds: 3_000_000_000))
        let delayedObserverResult = await events.wait(for: .reservationCompleted, until: observerDeadline)

        #expect(delayedObserverResult == .completed)
    }

    @Test("Timed-out event waits release their registrations")
    func timedOutEventWaitsReleaseRegistrations() async {
        let events = WorkerEventRecorder(scheduleDeadline: { _, work in work.perform() })
        let deadline = DispatchTime(uptimeNanoseconds: 2_000_000_000)

        for _ in 0 ..< 3 {
            let outcome = await events.wait(for: .reservationCompleted, until: deadline)
            #expect(outcome == .timedOut)
            #expect(events.activeWaiterCount == 0)
        }

        let outcome = await events.waitForAll(
            [.mutationReleased, .reservationWorkerCompleted],
            until: deadline,
        )
        #expect(outcome == .timedOut)
        #expect(events.activeWaiterCount == 0)
    }

    @Test("Cancellation recorded after its deadline does not override timeout")
    func cancellationRecordedAfterDeadlineDoesNotOverrideTimeout() async {
        let events = WorkerEventRecorder(now: { DispatchTime(uptimeNanoseconds: 2_000_000_000) })
        events.record(.coordinationCancelled)
        let expiredDeadline = DispatchTime(uptimeNanoseconds: 1_000_000_000)

        let outcome = await events.wait(
            for: .reservationCompleted,
            until: expiredDeadline,
            stopOnCancellation: true,
        )

        #expect(outcome == .timedOut)
        #expect(events.activeWaiterCount == 0)
    }

    @Test("Cancellation wakes and unregisters an event waiter")
    func cancellationWakesAndUnregistersEventWaiter() async throws {
        let events = WorkerEventRecorder()
        let synchronization = WorkerSynchronizationBudget()

        func waitForCancellationAwareResult() async -> WorkerWaitOutcome {
            let outcome = await events.wait(
                for: .reservationCompleted,
                until: synchronization.workerSafety,
                stopOnCancellation: true,
                onWaiterRegistered: { events.record(.eventWaiterRegistered) },
            )
            events.record(.eventWaiterResolved)
            return outcome
        }
        async let waiterResult = waitForCancellationAwareResult()

        let registrationResult = await withTaskCancellationHandler {
            await events.wait(
                for: .eventWaiterRegistered,
                until: synchronization.operation,
                stopOnCancellation: true,
            )
        } onCancel: {
            events.record(.coordinationCancelled)
        }

        events.record(.coordinationCancelled)
        let cleanupResolution = await events.wait(
            for: .eventWaiterResolved,
            until: synchronization.cleanupDeadline,
        )
        var waiterResolution = cleanupResolution
        if cleanupResolution != .completed {
            waiterResolution = await events.wait(
                for: .eventWaiterResolved,
                until: synchronization.workerTermination,
            )
        }

        // The event bounds result observation. Awaiting the child below joins it.
        let joinedWaiterOutcome = await waiterResult
        let remainingWaiters = events.activeWaiterCount

        try #require(
            registrationResult == .completed,
            "The worker must register its waiter before cancellation begins.",
        )
        #expect(waiterResolution == .completed)
        #expect(joinedWaiterOutcome == .cancelled)
        #expect(remainingWaiters == 0)
    }

    @Test("Revision reservations complete while a storage mutation is active")
    func revisionReservationDoesNotWaitForMutation() async throws {
        let observation = await observeRevisionReservation(using: BrowserPersistenceRevisionGate())
        try #require(!observation.wasCancelled)

        #expect(observation.mutationEntered == .completed)
        #expect(observation.reservationAttemptStarted == .completed)
        #expect(observation.reservationCompletion == .completed)
        #expect(observation.reservationCompletedBeforeMutationRelease)
        #expect(observation.mutationWasAccepted)
        #expect(observation.mutationWasReleased)
        #expect(observation.reservation?.revision == 2)
        #expect(observation.reservation?.occurredDuringMutation == true)
        #expect(observation.workerCleanup == .completed)
        #expect(observation.satisfiesReservationContract)
    }

    @Test("Mutation-serialized reservations fail the concurrency contract")
    func mutationSerializedGateFailsReservationContract() async throws {
        let observation = await observeRevisionReservation(using: MutationSerializedRevisionGate())
        try #require(!observation.wasCancelled)

        #expect(observation.mutationEntered == .completed)
        #expect(observation.reservationAttemptStarted == .completed)
        #expect(observation.reservationCompletion == .timedOut)
        #expect(observation.reservationObservedActiveMutation == true)
        #expect(!observation.reservationCompletedBeforeMutationRelease)
        #expect(observation.mutationWasReleased)
        #expect(observation.reservation?.revision == 2)
        #expect(observation.reservation?.occurredDuringMutation == false)
        #expect(observation.workerCleanup == .completed)
        #expect(!observation.satisfiesReservationContract)
    }

    @Test("Cancellation releases revision reservation and mutation workers")
    func cancellationReleasesRevisionReservationWorkers() async {
        let deadline = WorkerSynchronizationBudget()
        let gate = MutationSerializedRevisionGate()
        let events = WorkerEventRecorder()
        let mutationQueue = DispatchQueue(
            label: "BrowserOpenTabsSessionTests.mutation-worker",
            qos: .default,
        )
        let reservationQueue = DispatchQueue(
            label: "BrowserOpenTabsSessionTests.reservation-worker",
            qos: .default,
        )
        let releaseMutation = DispatchSemaphore(value: 0)
        let cancellationHandlerRan = LockIsolated(false)
        let cancellationWait = OneShotCheckedContinuation()
        let cleanupWaitResult = LockIsolated<WorkerWaitOutcome?>(nil)

        let coordinatingTask = Task {
            await withTaskCancellationHandler {
                mutationQueue.async {
                    _ = gate.perform(revision: 1) {
                        events.record(.mutationEntered)
                        reservationQueue.async {
                            defer { events.record(.reservationWorkerCompleted) }
                            events.record(.reservationWorkerEntered)
                            events.record(.reservationAttemptStarted)
                            _ = gate.reserve(after: 1)
                            events.record(.reservationCompleted)
                        }
                        releaseMutation.wait()
                        events.record(.mutationReleased)
                    }
                    events.record(.mutationWorkerCompleted)
                }

                await withCheckedContinuation { continuation in
                    cancellationWait.install(continuation)
                    events.record(.cancellationWaitInstalled)
                }

                let result = await events.waitForAll(
                    [
                        .reservationAttemptStarted,
                        .reservationCompleted,
                        .mutationReleased,
                        .mutationWorkerCompleted,
                        .reservationWorkerCompleted,
                    ],
                    until: deadline.cleanupDeadline,
                )
                cleanupWaitResult.setValue(result)
            } onCancel: {
                cancellationHandlerRan.setValue(true)
                events.record(.coordinationCancelled)
                releaseMutation.signal()
                cancellationWait.resume()
            }
        }
        defer { coordinatingTask.cancel() }

        let (
            cancellationWaitResult,
            reservationEntryResult,
            mutationEntryResult,
            reservationAttemptResult,
            reservationObservedMutation,
        ) = await withTaskCancellationHandler {
            let cancellationWaitResult = await events.wait(
                for: .cancellationWaitInstalled,
                until: deadline.operation,
            )
            let reservationEntryResult = await events.wait(
                for: .reservationWorkerEntered,
                until: deadline.operation,
            )
            let mutationEntryResult = await events.wait(
                for: .mutationEntered,
                until: deadline.operation,
            )
            let reservationAttemptResult = await events.wait(
                for: .reservationAttemptStarted,
                until: deadline.operation,
            )
            let reservationObservedMutation = await gate.waitForReservationToObserveActiveMutation(
                until: deadline.operation,
            )
            coordinatingTask.cancel()
            await coordinatingTask.value
            return (
                cancellationWaitResult,
                reservationEntryResult,
                mutationEntryResult,
                reservationAttemptResult,
                reservationObservedMutation,
            )
        } onCancel: {
            coordinatingTask.cancel()
        }

        #expect(cancellationWaitResult == .completed)
        #expect(reservationEntryResult == .completed)
        #expect(mutationEntryResult == .completed)
        #expect(reservationAttemptResult == .completed)
        #expect(reservationObservedMutation)
        #expect(cancellationHandlerRan.value)
        #expect(cleanupWaitResult.value == .completed)
    }

    @Test("Newer save and purge revisions reject older asynchronous work")
    func persistenceRejectsStaleRevisions() async throws {
        let directory = FileManager.default
            .temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = makeStorage(directory: directory)
        let firstURL = try #require(URL(string: "https://first.example"))
        let committedBeforePurge = BrowserOpenTabsSession(
            selectedPosition: 0,
            entries: [.init(position: 0, kind: .web(firstURL))],
        )
        let stale = BrowserOpenTabsSession(
            selectedPosition: 0,
            entries: [.init(position: 0, kind: .startPage)],
        )

        await storage.save(committedBeforePurge, revision: 4)
        await storage.purge(revision: 5)
        await storage.save(stale, revision: 4)

        #expect(await storage.load() == .missing)

        let newer = try BrowserOpenTabsSession(
            selectedPosition: 0,
            entries: [.init(position: 0, kind: .web(#require(URL(string: "https://newer.example"))))],
        )
        await storage.save(newer, revision: 6)
        await storage.save(stale, revision: 5)
        await storage.purge(revision: 5)

        let savedData = try #require(await readLoadedSessionData(from: storage))
        #expect(decodedSession(savedData) == newer)
    }

    @Test("A committed current session wins over stale transaction artifacts")
    func committedCurrentWinsAndCleansStaleTransactionFiles() async throws {
        let directory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transactionID = "00000000-0000-0000-0000-000000000001"
        let committed = try session("https://committed.example")
        let stale = try session("https://stale.example")
        try write(committed, to: directory.appendingPathComponent("open-tabs.json"))
        try write(stale, to: transactionArtifact("pending", id: transactionID, in: directory))
        try write(stale, to: transactionArtifact("previous", id: transactionID, in: directory))
        try Data().write(to: transactionArtifact("recovery", id: transactionID, in: directory))

        let storage = makeStorage(directory: directory)
        let loadedData = try #require(await readLoadedSessionData(from: storage))

        #expect(decodedSession(loadedData) == committed)
        #expect(try Set(fileNames(in: directory)) == ["open-tabs.json"])
    }

    @Test("An interrupted promotion recovers the last committed session")
    func interruptedPromotionRecoversPreviousSession() async throws {
        let directory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transactionID = "00000000-0000-0000-0000-000000000002"
        let committed = try session("https://committed-before-promotion.example")
        let uncommitted = try session("https://interrupted-candidate.example")
        try write(uncommitted, to: directory.appendingPathComponent("open-tabs.json"))
        try write(uncommitted, to: transactionArtifact("pending", id: transactionID, in: directory))
        try write(committed, to: transactionArtifact("previous", id: transactionID, in: directory))
        try Data("promoting".utf8).write(
            to: transactionArtifact("transaction", id: transactionID, in: directory),
        )

        let storage = makeStorage(directory: directory)
        let loadedData = try #require(await readLoadedSessionData(from: storage))

        #expect(decodedSession(loadedData) == committed)
        #expect(try Set(fileNames(in: directory)) == ["open-tabs.json"])
    }

    @Test("An uncommitted first candidate is discarded when no previous session exists")
    func interruptedFirstSaveNeverPromotesPendingCandidate() async throws {
        let directory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transactionID = "00000000-0000-0000-0000-000000000006"
        let uncommitted = try session("https://never-committed.example")
        try write(uncommitted, to: directory.appendingPathComponent("open-tabs.json"))
        try write(uncommitted, to: transactionArtifact("pending", id: transactionID, in: directory))
        try Data("promoting".utf8).write(
            to: transactionArtifact("transaction", id: transactionID, in: directory),
        )

        let storage = makeStorage(directory: directory)

        #expect(await storage.load() == .missing)
        #expect(try fileNames(in: directory).isEmpty)
    }

    @Test("Purge removes the committed session and every recognized transaction file")
    func purgeRemovesCommittedAndTransactionFiles() async throws {
        let directory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transactionID = "00000000-0000-0000-0000-000000000003"
        let saved = try session("https://purged.example")
        try write(saved, to: directory.appendingPathComponent("open-tabs.json"))
        try write(saved, to: transactionArtifact("pending", id: transactionID, in: directory))
        try write(saved, to: transactionArtifact("previous", id: transactionID, in: directory))
        try Data().write(to: transactionArtifact("transaction", id: transactionID, in: directory))
        try Data().write(to: transactionArtifact("recovery", id: transactionID, in: directory))

        let storage = makeStorage(directory: directory)
        await storage.purge(revision: 1)

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("Purge after an interrupted save leaves no old URL-session files")
    func purgeAfterInterruptedPromotionLeavesNoSessionFiles() async throws {
        let directory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transactionID = "00000000-0000-0000-0000-000000000004"
        let committed = try session("https://old-committed.example")
        let interrupted = try session("https://old-interrupted.example")
        try write(interrupted, to: directory.appendingPathComponent("open-tabs.json"))
        try write(interrupted, to: transactionArtifact("pending", id: transactionID, in: directory))
        try write(committed, to: transactionArtifact("previous", id: transactionID, in: directory))
        try Data().write(
            to: transactionArtifact("transaction", id: transactionID, in: directory),
        )

        let storage = makeStorage(directory: directory)
        await storage.purge(revision: 2)

        let remainingNames = FileManager.default.fileExists(atPath: directory.path)
            ? try fileNames(in: directory)
            : []
        #expect(remainingNames.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("Live storage uses a dedicated OpenTabsSession directory")
    func liveStorageUsesDedicatedSessionDirectory() throws {
        let storage = try #require(BrowserOpenTabsSessionStorage.live)

        #expect(storage.fileURL.deletingLastPathComponent().lastPathComponent == "OpenTabsSession")
        #expect(storage.fileURL.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Browser")
    }

    @Test("Legacy session bytes remain until a dedicated replacement commits")
    func legacySessionRemainsRecoverableUntilDedicatedSaveCommits() async throws {
        let browserDirectory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: browserDirectory) }
        let sessionDirectory = browserDirectory.appendingPathComponent("OpenTabsSession", isDirectory: true)
        let legacySessionURL = browserDirectory.appendingPathComponent("open-tabs.json", isDirectory: false)
        let oldSession = try session("https://legacy-session.example")
        let newSession = try session("https://dedicated-session.example")
        try write(oldSession, to: legacySessionURL)
        let storage = makeStorage(directory: sessionDirectory, legacyDirectoryURL: browserDirectory)

        let loadedData = try #require(await readLoadedSessionData(from: storage))
        #expect(decodedSession(loadedData) == oldSession)
        #expect(FileManager.default.fileExists(atPath: legacySessionURL.path))

        await storage.save(newSession, revision: 1)

        let savedData = try #require(await readLoadedSessionData(from: storage))
        #expect(decodedSession(savedData) == newSession)
        #expect(!FileManager.default.fileExists(atPath: legacySessionURL.path))
    }

    @Test("Purge removes legacy session files without deleting the generic Browser directory")
    func purgeRemovesLegacySessionFilesAndKeepsBrowserDirectory() async throws {
        let browserDirectory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: browserDirectory) }
        let transactionID = "00000000-0000-0000-0000-000000000005"
        let sessionDirectory = browserDirectory.appendingPathComponent("OpenTabsSession", isDirectory: true)
        let legacySessionURL = browserDirectory.appendingPathComponent("open-tabs.json", isDirectory: false)
        let unrelatedFileURL = browserDirectory.appendingPathComponent("unrelated-browser-data", isDirectory: false)
        let saved = try session("https://legacy-purge.example")
        try write(saved, to: legacySessionURL)
        try write(saved, to: transactionArtifact("pending", id: transactionID, in: browserDirectory))
        try write(saved, to: transactionArtifact("previous", id: transactionID, in: browserDirectory))
        try Data().write(to: transactionArtifact("transaction", id: transactionID, in: browserDirectory))
        try Data("keep".utf8).write(to: unrelatedFileURL)
        let storage = makeStorage(directory: sessionDirectory, legacyDirectoryURL: browserDirectory)

        await storage.purge(revision: 1)

        #expect(!FileManager.default.fileExists(atPath: sessionDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: legacySessionURL.path))
        #expect(!FileManager.default.fileExists(atPath: transactionArtifact(
            "pending",
            id: transactionID,
            in: browserDirectory,
        ).path))
        #expect(!FileManager.default.fileExists(atPath: transactionArtifact(
            "previous",
            id: transactionID,
            in: browserDirectory,
        ).path))
        #expect(!FileManager.default.fileExists(atPath: transactionArtifact(
            "transaction",
            id: transactionID,
            in: browserDirectory,
        ).path))
        #expect(FileManager.default.fileExists(atPath: browserDirectory.path))
        #expect(try Data(contentsOf: unrelatedFileURL) == Data("keep".utf8))
    }

    @Test("A failed newer write preserves the last committed session")
    func failedNewerPersistencePreservesCommittedSession() async throws {
        let directory = FileManager.default
            .temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shouldFailPendingProtection = LockIsolated(false)
        let storage = makeStorage(directory: directory) { url in
            if shouldFailPendingProtection.value, url.lastPathComponent.hasSuffix(".pending") {
                return false
            }
            return try Self.applyTestStorageProtection(url)
        }
        let firstURL = try #require(URL(string: "https://committed.example"))
        let replacementURL = try #require(URL(string: "https://replacement.example"))
        let committed = BrowserOpenTabsSession(
            selectedPosition: 0,
            entries: [.init(position: 0, kind: .web(firstURL))],
        )
        let replacement = BrowserOpenTabsSession(
            selectedPosition: 0,
            entries: [.init(position: 0, kind: .web(replacementURL))],
        )

        await storage.save(committed, revision: 1)
        shouldFailPendingProtection.withValue { $0 = true }
        await storage.save(replacement, revision: 2)
        shouldFailPendingProtection.withValue { $0 = false }

        let savedData = try #require(await readLoadedSessionData(from: storage))
        #expect(decodedSession(savedData) == committed)
        #expect(try Set(fileNames(in: directory)) == ["open-tabs.json"])
    }

    @Test("Synchronous revision reservation rejects effects launched with older state")
    func revisionReservationPrecedesPersistenceEffects() {
        let gate = BrowserPersistenceRevisionGate()
        let firstRevision = gate.reserve(after: 0)
        let secondRevision = gate.reserve(after: firstRevision)
        let staleOperation = LockIsolated(false)

        let didRun = gate.perform(revision: firstRevision) {
            staleOperation.withValue { $0 = true }
        }

        #expect(secondRevision > firstRevision)
        #expect(!didRun)
        #expect(!staleOperation.value)
    }

    @Test("Successful atomic writes protect their directory and file and stay excluded from backups")
    func sessionFileIsExcludedFromBackup() async throws {
        let directory = FileManager.default
            .temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let protectedNames = LockIsolated<Set<String>>([])
        let storage = makeStorage(directory: directory) { url in
            protectedNames.withValue { names in
                _ = names.insert(url.lastPathComponent)
            }
            return try Self.applyTestStorageProtection(url)
        }
        let url = try #require(URL(string: "https://private.example"))
        let session = BrowserOpenTabsSession(
            selectedPosition: 0,
            entries: [.init(position: 0, kind: .web(url))],
        )

        await storage.save(session, revision: 1)

        let fileValues = try storage.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        let directoryValues = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(fileValues.isExcludedFromBackup == true)
        #expect(directoryValues.isExcludedFromBackup == true)
        #expect(protectedNames.value.contains(directory.lastPathComponent))
        #expect(protectedNames.value.contains("open-tabs.json"))
    }

    @Test("Session reads distinguish confirmed absence from an unsafe storage boundary")
    func loadDistinguishesMissingFromProtectionFailure() async throws {
        let directory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let missingStorage = makeStorage(directory: directory)
        #expect(await missingStorage.load() == .missing)

        let persisted = try session("https://protected.example")
        try write(persisted, to: missingStorage.fileURL)
        let unreadableStorage = makeStorage(directory: directory) { _ in false }

        #expect(await unreadableStorage.load() == .failed)
        #expect(FileManager.default.fileExists(atPath: missingStorage.fileURL.path))
    }

    @Test("Every URL-bearing transaction artifact is protected before recovery")
    func protectsTransactionArtifactsBeforeRecovery() async throws {
        let directory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let protectedNames = LockIsolated<Set<String>>([])
        let storage = makeStorage(directory: directory) { url in
            protectedNames.withValue { names in
                _ = names.insert(url.lastPathComponent)
            }
            return try Self.applyTestStorageProtection(url)
        }
        let committed = try session("https://last-committed.example")
        let initial = try session("https://initial.example")
        await storage.save(initial, revision: 1)
        await storage.save(committed, revision: 2)

        let transactionID = "00000000-0000-0000-0000-000000000009"
        let uncommitted = try session("https://uncommitted.example")
        try write(uncommitted, to: storage.fileURL)
        try write(uncommitted, to: transactionArtifact("pending", id: transactionID, in: directory))
        try write(committed, to: transactionArtifact("previous", id: transactionID, in: directory))
        try Data("promoting".utf8).write(
            to: transactionArtifact("transaction", id: transactionID, in: directory),
        )

        let result = await storage.load()

        switch result {
        case let .loaded(data):
            #expect(decodedSession(data) == committed)
        case .missing:
            Issue.record("Transaction recovery reported no session despite a committed previous snapshot.")
        case .failed:
            Issue.record("Transaction recovery could not safely read the committed previous snapshot.")
        }
        #expect(protectedNames.value.contains(directory.lastPathComponent))
        #expect(protectedNames.value.contains("open-tabs.json"))
        #expect(protectedNames.value.contains(where: { $0.hasSuffix(".pending") }))
        #expect(protectedNames.value.contains(where: { $0.hasSuffix(".previous") }))
        #expect(protectedNames.value.contains(where: { $0.hasSuffix(".transaction") }))
        #expect(protectedNames.value.contains(where: { $0.hasSuffix(".recovery") }))
    }

    @Test("A failed protection read leaves the durable session intact for a later safe read")
    func failedProtectionAttemptIsNonDestructive() async throws {
        let directory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let failCurrentProtection = LockIsolated(false)
        let storage = makeStorage(directory: directory) { url in
            if failCurrentProtection.value, url.lastPathComponent == "open-tabs.json" {
                return false
            }
            return try Self.applyTestStorageProtection(url)
        }
        let committed = try session("https://recoverable.example")
        await storage.save(committed, revision: 1)
        failCurrentProtection.withValue { $0 = true }

        #expect(await storage.load() == .failed)
        #expect(FileManager.default.fileExists(atPath: storage.fileURL.path))

        failCurrentProtection.withValue { $0 = false }
        let retryOutcome = await storage.load()
        switch retryOutcome {
        case let .loaded(data):
            #expect(decodedSession(data) == committed)
        case .missing:
            Issue.record("A protection failure discarded the committed session before the later safe read.")
        case .failed:
            Issue.record("The later safe read failed after the protection adapter recovered.")
        }
    }

    @Test("A missing or failed storage read does not reinterpret a present recovery snapshot as absent")
    func failedRecoveryInspectionIsNotMissing() async throws {
        let directory = try temporarySessionDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transactionID = "00000000-0000-0000-0000-000000000010"
        let committed = try session("https://recovery.example")
        try write(committed, to: transactionArtifact("previous", id: transactionID, in: directory))
        try Data("promoting".utf8).write(
            to: transactionArtifact("transaction", id: transactionID, in: directory),
        )
        let storage = makeStorage(directory: directory) { url in
            if url.lastPathComponent.hasSuffix(".previous") {
                return false
            }
            return try Self.applyTestStorageProtection(url)
        }

        #expect(await storage.load() == .failed)
    }

    private func temporarySessionDirectory() throws -> URL {
        let directory = FileManager.default
            .temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
        )
        return directory
    }

    private func session(_ urlString: String) throws -> BrowserOpenTabsSession {
        let url = try #require(URL(string: urlString))
        return BrowserOpenTabsSession(
            selectedPosition: 0,
            entries: [.init(position: 0, kind: .web(url))],
        )
    }

    private func decodedSession(_ data: Data) -> BrowserOpenTabsSession? {
        guard case let .decoded(session) = BrowserOpenTabsSession.decode(data) else {
            return nil
        }

        return session
    }

    private func write(_ session: BrowserOpenTabsSession, to url: URL) throws {
        try session.encoded().write(to: url)
    }

    private func transactionArtifact(_ suffix: String, id: String, in directory: URL) -> URL {
        directory.appendingPathComponent(".open-tabs-\(id).\(suffix)")
    }

    private func fileNames(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private func readLoadedSessionData(from storage: BrowserOpenTabsSessionStorage) async -> Data? {
        guard case let .loaded(data) = await storage.load() else {
            return nil
        }

        return data
    }

    private func makeStorage(
        directory: URL,
        legacyDirectoryURL: URL? = nil,
        applyAndVerifyStorageProtection: @escaping @Sendable (URL) throws -> Bool = {
            try Self.applyTestStorageProtection($0)
        },
    ) -> BrowserOpenTabsSessionStorage {
        BrowserOpenTabsSessionStorage(
            directoryURL: directory,
            legacyDirectoryURL: legacyDirectoryURL,
            applyAndVerifyStorageProtection: applyAndVerifyStorageProtection,
        )
    }

    /// Applies the real backup flag while modeling complete protection at the injected storage boundary.
    ///
    /// Simulator filesystems may not expose the protection attribute after setting it, so tests use this
    /// deterministic adapter to exercise storage ordering and verify that every URL-bearing path is covered.
    private nonisolated static func applyTestStorageProtection(_ url: URL) throws -> Bool {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try mutableURL.setResourceValues(values)
        return try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }
}

private final class OneShotCheckedContinuation: @unchecked Sendable {
    private typealias State = (
        continuation: CheckedContinuation<Void, Never>?,
        cancellationRequested: Bool,
    )

    private let state = LockIsolated<State>((continuation: nil, cancellationRequested: false))

    func install(_ continuation: CheckedContinuation<Void, Never>) {
        let resumeImmediately = state.withValue { state -> Bool in
            guard !state.cancellationRequested else {
                return true
            }

            state.continuation = continuation
            return false
        }
        if resumeImmediately {
            continuation.resume()
        }
    }

    func resume() {
        let continuation = state.withValue { state -> CheckedContinuation<Void, Never>? in
            guard !state.cancellationRequested else {
                return nil
            }

            state.cancellationRequested = true
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume()
    }
}

private enum WorkerSynchronizationEvent: Hashable, CaseIterable {
    case mutationEntered
    case mutationReleased
    case mutationWorkerCompleted
    case reservationWorkerEntered
    case reservationAttemptStarted
    case reservationObservedActiveMutation
    case reservationCompleted
    case reservationWorkerCompleted
    case eventWaiterRegistered
    case eventWaiterResolved
    case cancellationWaitInstalled
    case coordinationCancelled
}

private struct WorkerEventRecord {
    let sequence: UInt64
    let uptimeNanoseconds: UInt64
}

private enum WorkerWaitOutcome: Equatable {
    case completed
    case completedAfterDeadline
    case timedOut
    case cancelled
}

/// Holds one suspended observer until its events arrive or its deadline expires.
private struct WorkerEventWaitRegistration {
    let events: Set<WorkerSynchronizationEvent>
    let observesCancellation: Bool
    let deadline: DispatchTime
    let continuation: CheckedContinuation<WorkerWaitOutcome, Never>
    let timeout: DispatchWorkItem

    func includes(_ event: WorkerSynchronizationEvent) -> Bool {
        events.contains(event) || (observesCancellation && event == .coordinationCancelled)
    }
}

/// Latches worker events and resumes suspended observers when their event conditions are met.
private final class WorkerEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private static let deadlineQueue = DispatchQueue(
        label: "BrowserOpenTabsSessionTests.event-wait-deadlines",
        qos: .default,
    )
    private let now: () -> DispatchTime
    private let scheduleDeadline: (DispatchTime, DispatchWorkItem) -> Void
    private var records: [WorkerSynchronizationEvent: WorkerEventRecord] = [:]
    private var nextSequence: UInt64 = 0
    private var waiters: [UUID: WorkerEventWaitRegistration] = [:]

    init(
        now: @escaping () -> DispatchTime = { .now() },
        scheduleDeadline: @escaping (DispatchTime, DispatchWorkItem) -> Void = { deadline, work in
            WorkerEventRecorder.deadlineQueue.asyncAfter(deadline: deadline, execute: work)
        },
    ) {
        self.now = now
        self.scheduleDeadline = scheduleDeadline
    }

    var activeWaiterCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiters.count
    }

    func record(_ event: WorkerSynchronizationEvent) {
        lock.lock()
        guard records[event] == nil else {
            lock.unlock()
            return
        }

        nextSequence += 1
        records[event] = WorkerEventRecord(
            sequence: nextSequence,
            uptimeNanoseconds: now().uptimeNanoseconds,
        )
        let readyWaiters = waiters.compactMap { waiterID, registration -> (UUID, WorkerWaitOutcome)? in
            guard registration.includes(event),
                  let outcome = recordedOutcome(
                      for: registration.events,
                      until: registration.deadline,
                      stopOnCancellation: registration.observesCancellation,
                  )
            else {
                return nil
            }

            return (waiterID, outcome)
        }
        var completedWaiters: [(DispatchWorkItem, CheckedContinuation<WorkerWaitOutcome, Never>, WorkerWaitOutcome)] =
            []
        for (waiterID, outcome) in readyWaiters {
            guard let registration = waiters.removeValue(forKey: waiterID) else {
                continue
            }

            completedWaiters.append((registration.timeout, registration.continuation, outcome))
        }
        lock.unlock()

        for completedWaiter in completedWaiters {
            completedWaiter.0.cancel()
            completedWaiter.1.resume(returning: completedWaiter.2)
        }
    }

    func wait(
        for event: WorkerSynchronizationEvent,
        until deadline: DispatchTime,
        stopOnCancellation: Bool = false,
        onWaiterRegistered: (() -> Void)? = nil,
    ) async -> WorkerWaitOutcome {
        await waitForEvents(
            [event],
            until: deadline,
            stopOnCancellation: stopOnCancellation,
            onWaiterRegistered: onWaiterRegistered,
        )
    }

    func waitForAll(
        _ events: Set<WorkerSynchronizationEvent>,
        until deadline: DispatchTime,
    ) async -> WorkerWaitOutcome {
        await waitForEvents(events, until: deadline, stopOnCancellation: false, onWaiterRegistered: nil)
    }

    func precedes(
        _ first: WorkerSynchronizationEvent,
        _ second: WorkerSynchronizationEvent,
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let firstRecord = records[first], let secondRecord = records[second] else {
            return false
        }

        return firstRecord.sequence < secondRecord.sequence
    }

    private func waitForEvents(
        _ events: Set<WorkerSynchronizationEvent>,
        until deadline: DispatchTime,
        stopOnCancellation: Bool,
        onWaiterRegistered: (() -> Void)?,
    ) async -> WorkerWaitOutcome {
        let waiterID = UUID()
        return await withCheckedContinuation { continuation in
            let timeout = DispatchWorkItem { [weak self] in
                self?.finishWaiter(waiterID, with: .timedOut)
            }
            lock.lock()
            if let outcome = recordedOutcome(
                for: events,
                until: deadline,
                stopOnCancellation: stopOnCancellation,
            ) {
                lock.unlock()
                continuation.resume(returning: outcome)
                return
            }
            waiters[waiterID] = WorkerEventWaitRegistration(
                events: events,
                observesCancellation: stopOnCancellation,
                deadline: deadline,
                continuation: continuation,
                timeout: timeout,
            )
            lock.unlock()

            onWaiterRegistered?()
            scheduleDeadline(deadline, timeout)
        }
    }

    private func finishWaiter(_ waiterID: UUID, with fallback: WorkerWaitOutcome) {
        lock.lock()
        guard let registration = waiters.removeValue(forKey: waiterID) else {
            lock.unlock()
            return
        }

        let outcome = recordedOutcome(
            for: registration.events,
            until: registration.deadline,
            stopOnCancellation: registration.observesCancellation,
        ) ?? fallback
        lock.unlock()
        registration.timeout.cancel()
        registration.continuation.resume(returning: outcome)
    }

    private func recordedOutcome(
        for events: Set<WorkerSynchronizationEvent>,
        until deadline: DispatchTime,
        stopOnCancellation: Bool,
    ) -> WorkerWaitOutcome? {
        if events.allSatisfy({ records[$0] != nil }) {
            let allFinishedWithinDeadline = events.allSatisfy { event in
                guard let record = records[event] else {
                    return false
                }

                return record.uptimeNanoseconds <= deadline.uptimeNanoseconds
            }
            return allFinishedWithinDeadline ? .completed : .completedAfterDeadline
        }
        if stopOnCancellation, let cancellation = records[.coordinationCancelled] {
            return cancellation.uptimeNanoseconds <= deadline.uptimeNanoseconds ? .cancelled : .timedOut
        }
        return nil
    }
}

/// Keeps operation detection bounded and starts a fresh bounded window when cleanup begins.
private struct WorkerSynchronizationBudget {
    let operation: DispatchTime
    let workerSafety: DispatchTime
    let workerTermination: DispatchTime

    var cleanupDeadline: DispatchTime {
        .now() + .seconds(5)
    }

    init() {
        let operationDeadline = DispatchTime.now() + .seconds(10)
        operation = operationDeadline
        let workerSafetyDeadline = operationDeadline + .seconds(10)
        workerSafety = workerSafetyDeadline
        workerTermination = workerSafetyDeadline + .seconds(5)
    }
}

private protocol RevisionReservationGate: Sendable {
    func reserve(after revision: UInt64) -> UInt64
    func perform(revision: UInt64, _ operation: () -> Void) -> Bool
}

private protocol ReservationMutationObserver: Sendable {
    func waitForReservationToObserveActiveMutation(until deadline: DispatchTime) async -> Bool
}

extension BrowserPersistenceRevisionGate: RevisionReservationGate {}

/// Models a gate that holds reservations until its active mutation finishes.
private final class MutationSerializedRevisionGate:
    RevisionReservationGate,
    ReservationMutationObserver,
    @unchecked Sendable {
    private let mutationLock = NSLock()
    private let condition = NSCondition()
    private let events = WorkerEventRecorder()
    private var newestRevision: UInt64 = 0
    private var mutationActive = false

    func reserve(after revision: UInt64) -> UInt64 {
        condition.lock()
        if mutationActive {
            events.record(.reservationObservedActiveMutation)
            while mutationActive {
                condition.wait()
            }
        }
        let nextRevision = max(newestRevision, revision) + 1
        newestRevision = nextRevision
        condition.unlock()
        return nextRevision
    }

    func perform(revision: UInt64, _ operation: () -> Void) -> Bool {
        mutationLock.lock()
        condition.lock()
        guard revision >= newestRevision else {
            condition.unlock()
            mutationLock.unlock()
            return false
        }

        newestRevision = revision
        mutationActive = true
        condition.unlock()

        operation()

        condition.lock()
        mutationActive = false
        condition.broadcast()
        condition.unlock()
        mutationLock.unlock()
        return true
    }

    func waitForReservationToObserveActiveMutation(until deadline: DispatchTime) async -> Bool {
        await events.wait(for: .reservationObservedActiveMutation, until: deadline) == .completed
    }
}

private struct ReservationCompletion {
    let revision: UInt64
    let occurredDuringMutation: Bool
}

private struct ReservationObservation {
    let mutationEntered: WorkerWaitOutcome?
    let reservationAttemptStarted: WorkerWaitOutcome?
    let reservationCompletion: WorkerWaitOutcome?
    let reservationObservedActiveMutation: Bool?
    let reservationCompletedBeforeMutationRelease: Bool
    let workerCleanup: WorkerWaitOutcome?
    let mutationWasAccepted: Bool
    let mutationWasReleased: Bool
    let reservation: ReservationCompletion?
    let wasCancelled: Bool

    var satisfiesReservationContract: Bool {
        mutationEntered == .completed
            && reservationAttemptStarted == .completed
            && reservationCompletion == .completed
            && reservationCompletedBeforeMutationRelease
            && workerCleanup == .completed
            && mutationWasAccepted
            && mutationWasReleased
            && reservation?.revision == 2
            && reservation?.occurredDuringMutation == true
    }
}

private func observeRevisionReservation(using gate: any RevisionReservationGate) async -> ReservationObservation {
    let deadline = WorkerSynchronizationBudget()
    let events = WorkerEventRecorder()
    let mutationQueue = DispatchQueue(label: "RevisionReservationTests.mutation", qos: .default)
    let reservationQueue = DispatchQueue(label: "RevisionReservationTests.reservation", qos: .default)
    let releaseMutation = DispatchSemaphore(value: 0)
    let mutationIsActive = LockIsolated(false)
    let mutationWasAccepted = LockIsolated(false)
    let mutationReleaseSucceeded = LockIsolated(false)
    let reservation = LockIsolated<ReservationCompletion?>(nil)
    var mutationEntryResult: WorkerWaitOutcome?
    var reservationAttemptResult: WorkerWaitOutcome?
    var reservationCompletionResult: WorkerWaitOutcome?
    var reservationObservedActiveMutation: Bool?
    var workerCleanupResult: WorkerWaitOutcome?
    var reservationWasScheduled = false

    defer { releaseMutation.signal() }
    await withTaskCancellationHandler {
        mutationQueue.async {
            mutationWasAccepted.setValue(gate.perform(revision: 1) {
                mutationIsActive.setValue(true)
                events.record(.mutationEntered)
                releaseMutation.wait()
                mutationReleaseSucceeded.setValue(true)
                mutationIsActive.setValue(false)
                events.record(.mutationReleased)
            })
            events.record(.mutationWorkerCompleted)
        }
        mutationEntryResult = await events.wait(
            for: .mutationEntered,
            until: deadline.operation,
            stopOnCancellation: true,
        )

        if mutationEntryResult == .completed, !Task.isCancelled {
            reservationQueue.async {
                defer { events.record(.reservationWorkerCompleted) }
                events.record(.reservationWorkerEntered)
                events.record(.reservationAttemptStarted)
                let revision = gate.reserve(after: 1)
                reservation.setValue(
                    ReservationCompletion(revision: revision, occurredDuringMutation: mutationIsActive.value),
                )
                events.record(.reservationCompleted)
            }
            reservationWasScheduled = true
            reservationAttemptResult = await events.wait(
                for: .reservationAttemptStarted,
                until: deadline.operation,
                stopOnCancellation: true,
            )
            if reservationAttemptResult == .completed {
                if let mutationObserver = gate as? any ReservationMutationObserver {
                    reservationObservedActiveMutation = await mutationObserver
                        .waitForReservationToObserveActiveMutation(
                            until: deadline.operation,
                        )
                }
                if reservationObservedActiveMutation != false {
                    reservationCompletionResult = await events.wait(
                        for: .reservationCompleted,
                        until: deadline.operation,
                        stopOnCancellation: true,
                    )
                }
            }
        }

        releaseMutation.signal()
        var cleanupEvents: Set<WorkerSynchronizationEvent> = [.mutationReleased, .mutationWorkerCompleted]
        if reservationWasScheduled {
            cleanupEvents.formUnion([.reservationCompleted, .reservationWorkerCompleted])
        }
        workerCleanupResult = await events.waitForAll(cleanupEvents, until: deadline.cleanupDeadline)
    } onCancel: {
        events.record(.coordinationCancelled)
        // Releasing the mutation also unblocks a reservation waiting on the gate lock.
        releaseMutation.signal()
    }

    return ReservationObservation(
        mutationEntered: mutationEntryResult,
        reservationAttemptStarted: reservationAttemptResult,
        reservationCompletion: reservationCompletionResult,
        reservationObservedActiveMutation: reservationObservedActiveMutation,
        reservationCompletedBeforeMutationRelease: events.precedes(.reservationCompleted, .mutationReleased),
        workerCleanup: workerCleanupResult,
        mutationWasAccepted: mutationWasAccepted.value,
        mutationWasReleased: mutationReleaseSucceeded.value,
        reservation: reservation.value,
        wasCancelled: Task.isCancelled,
    )
}
