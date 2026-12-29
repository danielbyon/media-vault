//
//  CalculatorDatabaseSnapshotTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CalculatorFeature
import Foundation
import GRDB
import GRDBSnapshotTesting
import PersistenceSupport
import SnapshotTesting
import Testing

@Suite("Calculator database")
struct CalculatorDatabaseSnapshotTests {
    @Test("Loading a fresh calculator creates the schema without inserting a default row")
    func freshCalculatorSchema() async throws {
        let database = try PersistenceStore.makeInMemory()
        let client = CalculatorPersistenceClient.forDatabase(database)
        #expect(try await client.load() == nil)

        // The functional test runner can inherit a recording mode from the launching shell.
        let mode = ProcessInfo.processInfo.environment["SNAPSHOT_TESTING_RECORD"]
        try #require(mode == nil || mode == "never", "Calculator comparisons require recording to be disabled")
        let queue = try #require(database as? DatabaseQueue)
        assertSnapshot(of: queue, as: .dumpContent(), record: .never)
    }

    @Test("A new connection restores the latest saved result and its history")
    func calculatorSnapshotSurvivesClosedDatabase() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("calculator.sqlite")
        let latest = try CalculatorSnapshot(
            display: "42",
            expression: "42",
            memory: "6",
            history: [
                CalculatorHistoryEntry(
                    id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000042")),
                    expression: "6×7",
                    result: "42",
                    date: Date(timeIntervalSince1970: 1_725_000_000),
                ),
            ],
            isShowingResult: true,
        )

        let database = try PersistenceStore.makePersistent(at: url)
        let client = CalculatorPersistenceClient.forDatabase(database)
        let previous = CalculatorSnapshot(display: "6", expression: "6")
        try await client.save(previous)
        #expect(try await client.load() == previous)
        try await client.save(latest)
        try database.close()

        let reopened = try PersistenceStore.makePersistent(at: url)
        defer { try? reopened.close() }
        let restored = CalculatorPersistenceClient.forDatabase(reopened)
        #expect(try await restored.load() == latest)
    }

    enum MalformedPayload: CaseIterable, Sendable {
        case invalidBase64
        case invalidJSON
    }

    @Test("An unreadable calculator payload survives a failed load", arguments: MalformedPayload.allCases)
    func malformedCalculatorPayloadRemainsIntact(_ input: MalformedPayload) async throws {
        let database = try PersistenceStore.makeInMemory()
        let client = CalculatorPersistenceClient.forDatabase(database)
        try await client.save(CalculatorSnapshot())
        let payload =
            switch input {
            case .invalidBase64:
                "!"
            case .invalidJSON:
                Data("{".utf8).base64EncodedString()
            }
        try await database.write { db in
            try db.execute(sql: "UPDATE calculator_state SET payload = ? WHERE id = 1", arguments: [payload])
        }

        await #expect(throws: CalculatorPersistenceError.unavailable) {
            try await client.load()
        }
        let stored = try await database.read { db in
            try String.fetchOne(db, sql: "SELECT payload FROM calculator_state WHERE id = 1")
        }
        #expect(stored == payload)
    }

    @Test("The calculator rejects a second state row and preserves the saved result")
    func calculatorDatabaseRejectsAdditionalRows() async throws {
        let database = try PersistenceStore.makeInMemory()
        let client = CalculatorPersistenceClient.forDatabase(database)
        let saved = CalculatorSnapshot(display: "9", expression: "9")
        try await client.save(saved)

        do {
            try await database.write { db in
                try db.execute(sql: "INSERT INTO calculator_state SELECT 2, payload FROM calculator_state WHERE id = 1")
            }
            Issue.record("The calculator accepted a second state row")
        } catch let error as DatabaseError {
            #expect(error.extendedResultCode == .SQLITE_CONSTRAINT_CHECK)
        }
        #expect(try await client.load() == saved)
    }
}
