//
//  SnapshotComparison.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import Foundation
import SnapshotTesting
import Testing

/// Compares a snapshot and attaches the reference path to the current test on success.
/// Give each additional capture in a method a name. Supply a phase when lifecycle states share a reference.
@MainActor
public func assertSnapshotComparison<Value>(
    of value: @autoclosure () throws -> Value,
    as strategy: Snapshotting<Value, some Any>,
    named name: String? = nil,
    phase: String = "comparison",
    fileID: StaticString = #fileID,
    file: StaticString = #filePath,
    testName: String = #function,
    line: UInt = #line,
    column: UInt = #column,
) {
    let location = SourceLocation(
        fileID: fileID.description,
        filePath: file.description,
        line: Int(line),
        column: Int(column),
    )
    let environment = ProcessInfo.processInfo.environment
    let stem = snapshotPathComponent(testName)
    // The existing unnamed references use SnapshotTesting's first-capture suffix.
    let identifier = snapshotPathComponent(name ?? "1")
    let failure = try verifySnapshot(
        of: value(),
        as: strategy,
        named: identifier,
        record: environment["SNAPSHOT_TESTING_RECORD"] == "never" ? .never : nil,
        fileID: fileID,
        file: file,
        testName: stem,
        line: line,
        column: column,
    )
    if let failure {
        Issue.record(Comment(rawValue: failure), sourceLocation: location)
        return
    }

    let filename = [stem, identifier, strategy.pathExtension].compactMap(\.self).joined(separator: ".")
    let receipt = SnapshotComparison(file: file, filename: filename, phase: phase, environment: environment)
    do {
        try Attachment.record(
            JSONEncoder().encode(receipt),
            named: "snapshot-comparison.json",
            sourceLocation: location,
        )
    } catch {
        Issue.record(error, sourceLocation: location)
    }
}

private struct SnapshotComparison: Encodable {
    let schemaVersion: Int
    let target: String
    let phase: String
    let reference: String
    let candidate: String?
    let command: String?
    let result: String?
    let runID: String?
    let destination: String?
    let runtime: String?
    let recordMode: String?
    let scale: Double

    @MainActor
    init(file: StaticString, filename: String, phase: String, environment: [String: String]) {
        schemaVersion = 1
        let source = URL(fileURLWithPath: file.description)
        let directory = source.deletingLastPathComponent()
        // Package targets are under Packages/ApplicationFoundation/Tests. App test targets are at the repository root.
        let isPackage = directory.deletingLastPathComponent().lastPathComponent == "Tests"
        let targetPath = directory.pathComponents.suffix(isPackage ? 4 : 1)
        let referencePath = ["__Snapshots__", source.deletingPathExtension().lastPathComponent, filename]
        reference = (Array(targetPath) + referencePath).joined(separator: "/")
        target = directory.lastPathComponent
        self.phase = phase
        candidate = environment["SNAPSHOT_EVIDENCE_CANDIDATE"]
        command = environment["SNAPSHOT_EVIDENCE_COMMAND"]
        result = environment["SNAPSHOT_EVIDENCE_RESULT"]
        runID = environment["SNAPSHOT_EVIDENCE_RUN_ID"]
        destination = environment["SNAPSHOT_EVIDENCE_DESTINATION"]
        runtime = environment["SNAPSHOT_EVIDENCE_RUNTIME"]
        recordMode = environment["SNAPSHOT_TESTING_RECORD"]
        scale = Double(NativeSnapshotScale.destinationScale)
    }
}

/// Preserves SnapshotTesting's existing reference names, including names derived from helper signatures.
private func snapshotPathComponent(_ name: String) -> String {
    name
        .replacingOccurrences(of: #"\W+"#, with: "-", options: .regularExpression)
        .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
}
