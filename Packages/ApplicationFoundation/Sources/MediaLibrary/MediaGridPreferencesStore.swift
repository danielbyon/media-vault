//
//  MediaGridPreferencesStore.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import Darwin
import Foundation

/// Provides session-scoped access to presentation preferences.
public struct MediaGridPreferencesClient: Sendable {
    var isEnabled: Bool
    var beginSession: @Sendable () async -> UInt64?
    var endSession: @Sendable (UInt64) async -> Void
    var load: @Sendable (UInt64) async throws -> [MediaGridDestination: MediaGridPreferences]?
    var save: @Sendable (
        MediaGridPreferences,
        MediaGridDestination,
        UInt64,
        UInt64,
    ) async throws -> Bool
    var prune: @Sendable (UUID, UInt64, UInt64) async throws -> Bool
    var clearAll: @Sendable () async throws -> Void

    /// A client that does not read or write persistent preferences.
    public static let noOp = Self(
        isEnabled: false,
        beginSession: { 0 },
        endSession: { _ in },
        load: { _ in [:] },
        save: { _, _, _, _ in true },
        prune: { _, _, _ in true },
        clearAll: {},
    )

    static func fileBacked(directoryURL: URL) -> Self {
        let store = MediaGridPreferencesStore(directoryURL: directoryURL)
        return Self(
            isEnabled: true,
            beginSession: { await store.beginSession() },
            endSession: { epoch in await store.endSession(epoch: epoch) },
            load: { epoch in try await store.load(epoch: epoch) },
            save: { preferences, destination, epoch, version in
                try await store.save(
                    preferences,
                    for: destination,
                    epoch: epoch,
                    version: version,
                )
            },
            prune: { albumID, epoch, version in
                try await store.prune(albumID: albumID, epoch: epoch, version: version)
            },
            clearAll: { try await store.clearAll() },
        )
    }
}

/// Reports recoverable failures while reading or writing grid preferences.
public enum MediaGridPreferencesError: Error, Equatable, Sendable {
    /// The saved archive is malformed or uses an unsupported format.
    case malformed

    /// Protected preference storage could not be accessed.
    case unavailable

    /// A preference archive could not be written atomically.
    case writeFailed
}

/// Stores presentation preferences separately from canonical Library data.
actor MediaGridPreferencesStore {
    private struct Entry: Codable {
        let destination: MediaGridDestination
        let preferences: MediaGridPreferences
    }

    private struct Archive: Codable {
        let formatVersion: Int
        let entries: [Entry]
    }

    private let directoryURL: URL
    private let fileURL: URL
    private let fileManager = FileManager.default
    /// Replaces the archive atomically and throws only when the destination stays unchanged.
    private let replaceFile: @Sendable (URL, URL) throws -> Void
    private var epoch: UInt64 = 0
    private var entries: [MediaGridDestination: MediaGridPreferences] = [:]
    private var revisions: [MediaGridDestination: UInt64] = [:]
    private var admittedVersions: [MediaGridDestination: UInt64] = [:]
    private var deletedAlbums: Set<UUID> = []
    private var lastClearVersion: UInt64 = 0
    private var hasLoaded = false
    private var lastLoadError: MediaGridPreferencesError?

    init(
        directoryURL: URL,
        replaceFile: @escaping @Sendable (URL, URL) throws -> Void = { source, destination in
            let result = source.path.withCString { sourcePath in
                destination.path.withCString { destinationPath in
                    Darwin.rename(sourcePath, destinationPath)
                }
            }
            guard result == 0 else {
                throw MediaGridPreferencesError.writeFailed
            }
        },
    ) {
        self.directoryURL = directoryURL
        fileURL = directoryURL.appendingPathComponent("grid-preferences.plist", isDirectory: false)
        self.replaceFile = replaceFile
    }

    /// Starts a preference session and invalidates writes from older sessions.
    /// Returns `nil` if the calling task has already been canceled.
    func beginSession() -> UInt64? {
        guard !Task.isCancelled else {
            return nil
        }

        epoch &+= 1
        revisions.removeAll()
        admittedVersions.removeAll()
        deletedAlbums.removeAll()
        lastClearVersion = 0
        hasLoaded = false
        lastLoadError = nil
        return epoch
    }

    /// Ends a session only while its epoch remains current.
    func endSession(epoch requestedEpoch: UInt64) {
        guard requestedEpoch == epoch else {
            return
        }

        epoch &+= 1
        revisions.removeAll()
        admittedVersions.removeAll()
        deletedAlbums.removeAll()
        lastClearVersion = 0
        hasLoaded = false
        lastLoadError = nil
    }

    /// Reads preferences only while the requested session epoch remains current.
    func load(epoch requestedEpoch: UInt64) throws -> [MediaGridDestination: MediaGridPreferences]? {
        guard requestedEpoch == epoch, !Task.isCancelled else {
            return nil
        }

        do {
            try prepareDirectory()
            guard fileManager.fileExists(atPath: fileURL.path) else {
                entries = [:]
                hasLoaded = true
                lastLoadError = nil
                return entries
            }

            try applyAndVerifyProtection(at: fileURL)
            let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
            let archive: Archive
            do {
                archive = try PropertyListDecoder().decode(Archive.self, from: data)
            } catch {
                throw MediaGridPreferencesError.malformed
            }
            guard archive.formatVersion == 1 else {
                throw MediaGridPreferencesError.malformed
            }

            var loaded: [MediaGridDestination: MediaGridPreferences] = [:]
            for entry in archive.entries {
                guard loaded[entry.destination] == nil else {
                    throw MediaGridPreferencesError.malformed
                }

                loaded[entry.destination] = entry.preferences
            }
            entries = loaded
            hasLoaded = true
            lastLoadError = nil
            return loaded
        } catch let error as MediaGridPreferencesError {
            lastLoadError = error
            hasLoaded = false
            throw error
        } catch {
            lastLoadError = .unavailable
            hasLoaded = false
            throw MediaGridPreferencesError.unavailable
        }
    }

    /// Applies a preference only when its session and destination revision are current.
    @discardableResult
    func save(
        _ preferences: MediaGridPreferences,
        for destination: MediaGridDestination,
        epoch requestedEpoch: UInt64,
        version: UInt64,
    ) throws -> Bool {
        guard requestedEpoch == epoch else {
            return false
        }

        try requireWritableState()
        guard version > lastClearVersion,
              version > revisions[destination, default: 0],
              version >= admittedVersions[destination, default: 0]
        else {
            return false
        }

        if case let .album(albumID) = destination, deletedAlbums.contains(albumID) {
            return false
        }

        admittedVersions[destination] = version
        var updated = entries
        updated[destination] = preferences
        try write(updated)
        entries = updated
        revisions[destination] = version
        lastLoadError = nil
        hasLoaded = true
        return true
    }

    /// Removes an album record after a successful deletion and a fresh collection read.
    @discardableResult
    func prune(albumID: UUID, epoch requestedEpoch: UInt64, version: UInt64) throws -> Bool {
        guard requestedEpoch == epoch else {
            return false
        }

        try requireWritableState()
        let destination = MediaGridDestination.album(albumID)
        guard version > lastClearVersion,
              version > revisions[destination, default: 0],
              version >= admittedVersions[destination, default: 0]
        else {
            return false
        }

        admittedVersions[destination] = version
        deletedAlbums.insert(albumID)
        var updated = entries
        updated[destination] = nil
        if updated.isEmpty {
            try removePreferencesFileIfPresent()
        } else if updated != entries {
            try write(updated)
        }
        entries = updated
        revisions[destination] = version
        return true
    }

    /// Clears this preference file and rejects writes from earlier vault sessions.
    func clearAll() throws {
        epoch &+= 1
        hasLoaded = false
        lastLoadError = nil
        do {
            if fileManager.fileExists(atPath: directoryURL.path) {
                try prepareDirectory()
                try removePreferencesFileIfPresent()
            }
            entries.removeAll()
            revisions.removeAll()
            admittedVersions.removeAll()
            deletedAlbums.removeAll()
            hasLoaded = true
        } catch let error as MediaGridPreferencesError {
            lastLoadError = error
            throw error
        } catch {
            lastLoadError = .writeFailed
            throw MediaGridPreferencesError.writeFailed
        }
    }

    private func requireWritableState() throws {
        if lastLoadError == .unavailable || (!hasLoaded && lastLoadError != .malformed) {
            throw MediaGridPreferencesError.unavailable
        }
    }

    private func prepareDirectory() throws {
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try applyAndVerifyProtection(at: directoryURL)
        } catch let error as MediaGridPreferencesError {
            throw error
        } catch {
            throw MediaGridPreferencesError.unavailable
        }
    }

    private func applyAndVerifyProtection(at url: URL) throws {
        do {
            try fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var protectedURL = url
            try protectedURL.setResourceValues(values)

            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            let isExcluded = try protectedURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
            #if targetEnvironment(simulator)
            let protection = attributes[.protectionKey] as? FileProtectionType
            let protectionIsValid = protection == nil || protection == .complete
            #else
            let protectionIsValid = (attributes[.protectionKey] as? FileProtectionType) == .complete
            #endif
            guard protectionIsValid, isExcluded == true else {
                throw MediaGridPreferencesError.unavailable
            }
        } catch let error as MediaGridPreferencesError {
            throw error
        } catch {
            throw MediaGridPreferencesError.unavailable
        }
    }

    private func write(_ values: [MediaGridDestination: MediaGridPreferences]) throws {
        try prepareDirectory()
        let orderedEntries = values.map { Entry(destination: $0.key, preferences: $0.value) }
            .sorted { destinationKey($0.destination) < destinationKey($1.destination) }
        let archive = Archive(formatVersion: 1, entries: orderedEntries)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary

        let temporaryURL = directoryURL.appendingPathComponent(".grid-preferences-\(UUID().uuidString).tmp")
        guard fileManager.createFile(
            atPath: temporaryURL.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.complete],
        ) else {
            throw MediaGridPreferencesError.writeFailed
        }

        defer { try? fileManager.removeItem(at: temporaryURL) }

        do {
            try applyAndVerifyProtection(at: temporaryURL)
            let data = try encoder.encode(archive)
            let handle = try FileHandle(forWritingTo: temporaryURL)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            try applyAndVerifyProtection(at: temporaryURL)

            try replaceFile(temporaryURL, fileURL)
        } catch let error as MediaGridPreferencesError {
            throw error
        } catch {
            throw MediaGridPreferencesError.writeFailed
        }
    }

    private func removePreferencesFileIfPresent() throws {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return
        }

        do {
            try fileManager.removeItem(at: fileURL)
        } catch {
            throw MediaGridPreferencesError.writeFailed
        }
    }

    private func destinationKey(_ destination: MediaGridDestination) -> String {
        switch destination {
        case .library:
            "library"
        case .favorites:
            "favorites"
        case let .album(id):
            "album:\(id.uuidString.lowercased())"
        }
    }
}
