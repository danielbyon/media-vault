//
//  MediaGridImageRecoveryTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ComposableArchitecture
import CoreFoundation
import CoreGraphics
import Dependencies
import Foundation
import ObjectiveC
import Testing
import UIKit
@testable import MediaLibrary

@MainActor
@Suite("Recovery-filtered image renditions")
struct MediaGridImageRecoveryTests {
    @Test("A rendition rejected at cache insertion is not returned")
    func rejectedCacheInsertionDoesNotReturnDecodedImage() async throws {
        let withheld = resource()
        let imageData = try #require(makeImageData())
        let cache = MediaGridImageCache()
        let pipeline = MediaGridImagePipeline(
            cache: cache,
            currentResourceGeneration: { 0 },
            beforeCacheInsert: {
                cache.updateRecoveryWithheldResourceIDs([withheld.id])
            },
        ) { _, _, _ in imageData }

        let result = await pipeline.image(for: withheld, maximumPixelSize: 32)

        #expect(result == nil)
        #expect(cache.image(for: MediaGridRenditionKey(resource: withheld, maximumPixelSize: 32)) == nil)
        #expect(cache.beginResourceLoad(for: withheld.id) == nil)
    }

    @Test("Recovery invalidation evicts only withheld resources and rejects in-flight work")
    func recoveryInvalidationIsScopedToWithheldResources() async throws {
        let withheld = resource()
        let retained = resource()
        let later = resource()
        let imageData = try #require(makeImageData())
        let image = try #require(UIImage(data: imageData))
        let cgImage = try #require(image.cgImage)
        let cost = cgImage.bytesPerRow * cgImage.height
        let cache = MediaGridImageCache(byteLimit: cost * 3)
        let withheldSmallKey = MediaGridRenditionKey(resource: withheld, maximumPixelSize: 32)
        let withheldLargeKey = MediaGridRenditionKey(resource: withheld, maximumPixelSize: 64)
        let retainedKey = MediaGridRenditionKey(resource: retained, maximumPixelSize: 64)
        let generation = cache.generation

        #expect(cache.insert(.init(value: image), for: withheldSmallKey, generation: generation) == .inserted)
        #expect(cache.insert(.init(value: image), for: withheldLargeKey, generation: generation) == .inserted)
        #expect(cache.insert(.init(value: image), for: retainedKey, generation: generation) == .inserted)

        let loader = RecoveryThumbnailLoader(data: imageData)
        let pipeline = MediaGridImagePipeline(cache: cache, currentResourceGeneration: { 0 }) {
            _, _, _ in await loader.load()
        }
        let request = Task { await pipeline.image(for: withheld, maximumPixelSize: 128) }
        await loader.waitUntilStarted()

        var mediaLibrary = MediaLibraryClient.testValue
        mediaLibrary.gridImageCache = cache
        let featureStore = withDependencies {
            $0.mediaLibrary = mediaLibrary
        } operation: {
            Store(initialState: MediaLibraryFeature.State()) {
                MediaLibraryFeature()
            }
        }
        let snapshot = MediaLibrarySnapshot(
            assets: [MediaAsset(
                id: UUID(),
                kind: .stillImage,
                importedAt: .distantPast,
                resources: [retained],
            )],
            pendingDuplicateDecisions: [],
            recoveredIngestionIDs: [],
            recoveryWithheldResourceIDs: [withheld.id],
        )
        await featureStore.send(.librarySnapshotLoadCompleted(
            generation: mediaLibrary.currentResourceLoadGeneration,
            result: .success(snapshot),
        ))
        .finish()
        #expect(await pipeline.image(for: withheld, maximumPixelSize: 64) == nil)
        await loader.resume()

        #expect(await request.value == nil)
        #expect(cache.image(for: withheldSmallKey) == nil)
        #expect(cache.image(for: withheldLargeKey) == nil)
        #expect(cache.image(for: retainedKey) != nil)
        #expect(cache.generation == generation)

        let laterKey = MediaGridRenditionKey(resource: later, maximumPixelSize: 64)
        #expect(cache.insert(.init(value: image), for: laterKey, generation: generation) == .inserted)
        #expect(cache.image(for: retainedKey) != nil)
    }

    private func resource() -> MediaResource {
        let id = UUID()
        return MediaResource(
            id: id,
            role: .original,
            relativePath: "\(id.uuidString).png",
            sourceFilename: "recovery.png",
            sourceUTI: "public.png",
            byteCount: 1,
            sha256: String(repeating: "a", count: 64),
        )
    }

    private func makeImageData() -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4), format: format)
            .image { context in
                UIColor.systemBlue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            }
            .pngData()
    }
}

private actor RecoveryThumbnailLoader {
    private let data: Data
    private var continuation: CheckedContinuation<Data?, Never>?
    private var hasStarted = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    init(data: Data) {
        self.data = data
    }

    func load() async -> Data? {
        hasStarted = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilStarted() async {
        guard !hasStarted else {
            return
        }

        await withCheckedContinuation { startWaiters.append($0) }
    }

    func resume() {
        continuation?.resume(returning: data)
        continuation = nil
    }
}
