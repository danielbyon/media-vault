//
//  MediaViewerStateTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import CryptoKit
import Dependencies
import Foundation
import GRDB
import ObjectiveC
import PersistenceSupport
import Testing
import UIKit
@_spi(Testing)
@testable import MediaLibrary

@Suite("Media viewer state")
struct MediaViewerStateTests {
    private let first = UUID(0)
    private let second = UUID(1)
    private let third = UUID(2)

    @Test
    func temporaryIneligibilityPreservesOrderAndCurrentItem() {
        var viewer = makeViewer()
        let token = viewer.token
        let reconciled1 = viewer.reconcile(committed: [first, second, third], eligible: [first, third])
        #expect(reconciled1)
        #expect(viewer.currentID == second)
        #expect(viewer.pageIDs == [first, second, third])
        #expect(viewer.token != token)
    }

    @Test
    func canonicalRemovalAdvancesThenFallsBackThenDismisses() {
        var viewer = makeViewer()
        let reconciled2 = viewer.reconcile(committed: [first, third], eligible: [first, third])
        #expect(reconciled2)
        #expect(viewer.currentID == third)
        let reconciled3 = viewer.reconcile(committed: [first], eligible: [first])
        #expect(reconciled3)
        #expect(viewer.currentID == first)
        let reconciled4 = viewer.reconcile(committed: [], eligible: [])
        #expect(!reconciled4)
        #expect(viewer.entry.orderedIDs == [first, second, third])
    }

    @Test
    func unknownPresenceDoesNotRemovePages() {
        var viewer = makeViewer()
        let reconciled5 = viewer.reconcile(committed: nil, eligible: [])
        #expect(reconciled5)
        #expect(viewer.currentID == second)
        #expect(viewer.pageIDs == [first, second, third])
    }

    @Test
    func concealmentInvalidatesActionsAcrossAnAuthorizedReturn() {
        var viewer = makeViewer()
        let oldToken = viewer.token
        viewer.setConcealed(true)
        let concealedToken = viewer.token
        viewer.setConcealed(true)
        #expect(viewer.token == concealedToken)
        #expect(!viewer.accepts(concealedToken))
        viewer.setConcealed(false)
        #expect(!viewer.accepts(oldToken))
        #expect(viewer.accepts(viewer.token))
        #expect(viewer.currentID == second)
    }

    private func makeViewer() -> MediaViewerState {
        MediaViewerState(id: UUID(3), entry: .init(
            destination: .favorites,
            session: .init(id: UUID(4)),
            anchor: .init(assetID: second, screenY: 120, orderedIDs: [first, second, third]),
        ))
    }
}

@MainActor
@Suite("Media viewer decoding")
struct MediaViewerDecodeTests {
    @Test
    func rejectsInvalidAndOversizedDimensionsBeforeDecode() {
        #expect(MediaViewerImageRequest.pixelLimit(width: 0, height: 1, demand: 1, bytes: 1_024) == nil)
        #expect(MediaViewerImageRequest.pixelLimit(width: .max, height: 1, demand: .max, bytes: .max) == nil)
        #expect(MediaViewerImageRequest.pixelLimit(width: 20_000, height: 20_000, demand: 500, bytes: .max) == nil)
        #expect(MediaViewerImageRequest.pixelLimit(width: 600, height: 300, demand: 600, bytes: 1) == nil)
        #expect(MediaViewerImageRequest.pixelLimit(width: 300, height: 600, demand: 600, bytes: 3_000_000) == 600)
    }

    @Test
    func decodingPreservesSourceDimensionsAndBoundsTheRaster() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 150), format: format)
            .pngData { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 300, height: 150))
            }
        let id = UUID(0)
        let request = MediaViewerImageRequest(
            token: .init(viewerID: id, session: .init(id: id), presentationGeneration: 0),
            assetID: id,
            resource: .init(
                id: id,
                role: .original,
                relativePath: id.uuidString.lowercased(),
                sourceFilename: "test.png",
                sourceUTI: "public.png",
                byteCount: Int64(data.count),
                sha256: "",
            ),
            resourceGeneration: 0,
            maximumPixelSize: 120,
            rasterBytes: MediaViewerImageRequest.previewRasterBytes,
        )
        let rendition = try #require(request.decode(data))
        #expect(rendition.sourceWidth == 300)
        #expect(rendition.sourceHeight == 150)
        #expect(rendition.image.width == 120)
        #expect(rendition.image.height == 60)
        #expect(request.decode(Data([1, 2, 3])) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func canonicalViewerReadChecksBoundsIntegrityAndGeneration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try PersistenceStore.makePersistent(at: root.appendingPathComponent("library.sqlite"))
        defer { try? database.close() }
        let resourceRoot = root.appendingPathComponent("resources", isDirectory: true)
        let client = try MediaLibraryClient.forCollectionsTesting(database: database, resourceRoot: resourceRoot)
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).pngData { canvas in
            UIColor.cyan.setFill()
            canvas.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let id = UUID()
        let resource = MediaResource(
            id: id,
            role: .original,
            relativePath: id.uuidString.lowercased(),
            sourceFilename: "test.png",
            sourceUTI: "public.png",
            byteCount: Int64(bytes.count),
            sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
        )
        let url = resourceRoot.appendingPathComponent(resource.relativePath)
        try bytes.write(to: url)
        let generation = client.currentResourceLoadGeneration
        #expect(try await client.viewerData(for: resource, generation: generation, maximumBytes: bytes.count) == bytes)
        await #expect(throws: MediaLibraryStoreError.unavailable) {
            try await client.viewerData(for: resource, generation: generation, maximumBytes: bytes.count - 1)
        }

        client.advanceResourceLoadGeneration()
        #expect(try await client.viewerData(for: resource, generation: generation, maximumBytes: bytes.count) == nil)
        let current = client.currentResourceLoadGeneration
        #expect(try await client.viewerData(for: resource, generation: current, maximumBytes: bytes.count) == bytes)

        try (bytes + Data([0])).write(to: url)
        await #expect(throws: MediaLibraryStoreError.corrupt) {
            try await client.viewerData(for: resource, generation: current, maximumBytes: bytes.count)
        }
        var alteredBytes = bytes
        alteredBytes[alteredBytes.startIndex] ^= 0xff
        try alteredBytes.write(to: url)
        await #expect(throws: MediaLibraryStoreError.corrupt) {
            try await client.viewerData(for: resource, generation: current, maximumBytes: bytes.count)
        }
        try FileManager.default.removeItem(at: url)
        await #expect(throws: MediaLibraryStoreError.unavailable) {
            try await client.viewerData(for: resource, generation: current, maximumBytes: bytes.count)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelledWorkerKeepsItsSlotAndOnlyLatestDemandRuns() async {
        let loader = MediaViewerImageLoader()
        let hold = ViewerWorkerHold()
        let start = AsyncStream<Void>.makeStream()
        let completed = AsyncStream<Int>.makeStream()
        let first = UUID(0)
        let last = UUID(1)

        loader.request(owner: first) {
            await hold.wait(started: start.continuation)
            return nil
        } deliver: { _ in
            completed.continuation.yield(0)
        }

        var started = start.stream.makeAsyncIterator()
        _ = await started.next()
        loader.cancel(owner: first)
        loader.request(owner: last) {
            Issue.record("A superseded request entered the worker")
            return nil
        } deliver: { _ in
            completed.continuation.yield(1)
        }
        loader.request(owner: last) {
            #expect(await hold.hasExited)
            return nil
        } deliver: { _ in
            completed.continuation.yield(2)
        }
        await hold.release()

        var results = completed.stream.makeAsyncIterator()
        #expect(await results.next() == 2)
    }
}

private actor ViewerWorkerHold {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var hasExited = false

    func wait(started: AsyncStream<Void>.Continuation) async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            started.yield()
        }
        hasExited = true
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}
