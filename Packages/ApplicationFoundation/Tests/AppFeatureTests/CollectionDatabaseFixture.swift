//
//  CollectionDatabaseFixture.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import Foundation
import GRDB
@_spi(Testing) import MediaLibrary
import Testing
import UIKit

/// Each case gets a WAL database so another connection can read while the writer is inside SQLite's commit hook.
final class CollectionDatabaseFixture: Sendable {
    let database: DatabaseQueue
    let client: MediaLibraryClient
    private let root: URL

    init(makeClient: (DatabaseQueue, URL) throws -> MediaLibraryClient) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            let path = root.appendingPathComponent("library.sqlite").path
            var writerConfiguration = Configuration()
            writerConfiguration.journalMode = .wal
            database = try DatabaseQueue(path: path, configuration: writerConfiguration)
            client = try makeClient(database, root.appendingPathComponent("resources", isDirectory: true))
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    deinit {
        try? database.close()
        try? FileManager.default.removeItem(at: root)
    }

    @MainActor
    func importImage(_ color: UIColor) async throws -> MediaAsset {
        let source = root.appendingPathComponent(UUID().uuidString + ".png")
        let size = CGSize(width: 2, height: 2)
        let bytes = UIGraphicsImageRenderer(size: size).pngData { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        try bytes.write(to: source)
        let generation = client.currentResourceLoadGeneration
        let asset = try await client.importFileIfCurrent(source, generation: generation)
        let resource = try #require(asset.resources.first)
        #expect(try await client.resourceDataIfCurrent(resource, generation: generation) == bytes)
        return asset
    }

    /// Opens a fresh read-only connection for each check so it sees the latest committed rows.
    func readPersisted<Value: Sendable>(
        _ read: @escaping @Sendable (Database) throws -> Value,
    ) async throws -> Value {
        var configuration = Configuration()
        configuration.readonly = true
        let reader = try DatabaseQueue(path: database.path, configuration: configuration)
        return try await reader.read(read)
    }

    func albumExists(_ id: UUID) async throws -> Bool {
        try await readPersisted { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM albums WHERE id = ?)",
                arguments: [id.uuidString],
            ) == true
        }
    }

    /// A revoked observer on the shared writer could reject the import's first journal write.
    @MainActor
    func verifyWriterReuse(session: CollectionSession, authorizationCount: @Sendable () -> Int) async throws {
        let count = authorizationCount()
        let imported = try await importImage(.blue)
        #expect(authorizationCount() == count)
        let collections = client.collections
        let ready = try await collections.load(session)
        #expect(ready.library.assets.contains(imported))

        let id = UUID()
        let date = Date(timeIntervalSince1970: 10)
        try await collections.apply(
            .create(id: id, name: "After reauthentication", assetIDs: [imported.id], date: date),
            session,
            ready.revision,
        )
        #expect(authorizationCount() == count + 1)
        let result = try await collections.load(session)
        #expect(result.contents.albums.contains { $0.id == id })
        #expect(result.contents.memberships.contains { $0.albumID == id && $0.assetID == imported.id })
    }
}

/// A one-shot signal that can arrive before its waiter starts.
final class CollectionTestSignal: Sendable {
    private let channel = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func signal() {
        channel.continuation.yield(())
        channel.continuation.finish()
    }

    func wait() async throws {
        var events = channel.stream.makeAsyncIterator()
        guard await events.next() != nil else {
            throw CancellationError()
        }
        try Task.checkCancellation()
    }

    func finish() {
        channel.continuation.finish()
    }
}
