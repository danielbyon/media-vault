//
//  MediaGridPreferencesProtectionTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
import UIKit
@testable import MediaLibrary

extension AppHostedUITests {
    @Suite("Grid preference storage protection")
    struct MediaGridPreferencesProtectionTests {
        @Test("Atomic preference replacements retain vault protection attributes")
        @MainActor
        func atomicPublicationPreservesVaultProtection() async throws {
            let directory = FileManager.default
                .temporaryDirectory
                .appendingPathComponent("MediaGridPreferencesProtection-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let store = MediaGridPreferencesStore(directoryURL: directory)
            let epoch = try #require(await store.beginSession())
            #expect(try await store.load(epoch: epoch) == [:])
            let archiveURL = directory.appendingPathComponent("grid-preferences.plist", isDirectory: false)
            var evidence = [
                "test=AppHostedUITests/MediaGridPreferencesProtectionTests/atomicPublicationPreservesVaultProtection()",
                "deviceName=\(UIDevice.current.name)",
                "deviceModel=\(UIDevice.current.model)",
                "systemVersion=\(UIDevice.current.systemVersion)",
            ]

            func verifyPublishedArchive(_ publication: String, saveSucceeded: Bool) throws -> Data {
                let attributes = try FileManager.default.attributesOfItem(atPath: archiveURL.path)
                let protection = attributes[.protectionKey] as? FileProtectionType
                let backupExcluded = try archiveURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
                    .isExcludedFromBackup

                #if targetEnvironment(simulator)
                #expect(protection == nil || protection == .complete)
                #else
                #expect(protection == .complete)
                #endif
                #expect(backupExcluded == true)

                evidence.append(
                    "publication=\(publication) saveSucceeded=\(saveSucceeded) "
                        + "protection=\(String(describing: protection)) "
                        + "backupExcluded=\(String(describing: backupExcluded))",
                )
                return try Data(contentsOf: archiveURL)
            }

            let initialPreferences = MediaGridPreferences(
                density: .compact,
                sortField: .dateCaptured,
                sortDirection: .oldestFirst,
            )
            let didSaveInitialPreferences = try await store.save(
                initialPreferences,
                for: .library,
                epoch: epoch,
                version: 1,
            )
            evidence.append("initialSaveSucceeded=\(didSaveInitialPreferences)")
            try #require(didSaveInitialPreferences)
            let initialArchive = try verifyPublishedArchive(
                "initial",
                saveSucceeded: didSaveInitialPreferences,
            )
            evidence.append("initialArchiveByteCount=\(initialArchive.count)")

            let replacementPreferences = MediaGridPreferences(
                density: .large,
                sortField: .dateCaptured,
                sortDirection: .oldestFirst,
            )
            let didSaveReplacementPreferences = try await store.save(
                replacementPreferences,
                for: .library,
                epoch: epoch,
                version: 2,
            )
            evidence.append("replacementSaveSucceeded=\(didSaveReplacementPreferences)")
            try #require(didSaveReplacementPreferences)
            let replacementArchive = try verifyPublishedArchive(
                "replacement",
                saveSucceeded: didSaveReplacementPreferences,
            )
            evidence.append("replacementArchiveByteCount=\(replacementArchive.count)")
            try #require(initialArchive != replacementArchive)
            evidence.append("replacementArchiveDiffersFromInitial=true")

            let loadedPreferences = try #require(await store.load(epoch: epoch))
            #expect(loadedPreferences[.library] == replacementPreferences)
            evidence.append("replacementPreferencesReloaded=true")
            Attachment.record(evidence.joined(separator: "\n"), named: "Media grid preference protection evidence.txt")
        }
    }
}
