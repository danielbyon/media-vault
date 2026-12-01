//
//  MediaGridImagePipelineTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ConcurrencyExtras
import CoreFoundation
import CoreGraphics
import Foundation
import ObjectiveC
import Testing
import UIKit
@testable import MediaLibrary

private let pipelineImageData: Data = {
    guard let imageData = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
    ) else {
        preconditionFailure("The media-grid PNG fixture must be valid base64.")
    }

    return imageData
}()

@MainActor
@Suite("Media grid image pipeline")
struct MediaGridImagePipelineTests {
    @Test("Rendition size participates in the cache key")
    func renditionSizesLoadAndCacheIndependently() async {
        let resource = Self.resource(id: UUID())
        let cache = MediaGridImageCache()
        let loads = LoadCounter()
        let pipeline = MediaGridImagePipeline(cache: cache, currentResourceGeneration: { 0 }) { _, _, _ in
            await loads.increment()
            return pipelineImageData
        }

        let small = await pipeline.image(for: resource, maximumPixelSize: 64)
        let large = await pipeline.image(for: resource, maximumPixelSize: 128)
        let cachedLarge = await pipeline.image(for: resource, maximumPixelSize: 128)

        #expect(small != nil)
        #expect(large != nil)
        #expect(cachedLarge != nil)
        #expect(await loads.count == 2)
    }

    @Test("Cache cost evicts least recently used entries and rejects oversized images")
    func cacheEnforcesItsDecodedByteBudget() throws {
        let image = try #require(UIImage(data: Self.coloredPNG(red: true)))
        let cache = MediaGridImageCache(byteLimit: 128)
        let first = Self.key(resourceID: UUID())
        let second = Self.key(resourceID: UUID())
        let third = Self.key(resourceID: UUID())
        let firstGeneration = cache.generation

        #expect(cache.insert(.init(value: image), for: first, generation: firstGeneration) == .inserted)
        #expect(cache.insert(.init(value: image), for: second, generation: firstGeneration) == .inserted)
        #expect(cache.image(for: first) != nil)
        #expect(cache.insert(.init(value: image), for: third, generation: firstGeneration) == .inserted)
        #expect(cache.image(for: first) != nil)
        #expect(cache.image(for: second) == nil)
        #expect(cache.image(for: third) != nil)

        let undersizedCache = MediaGridImageCache(byteLimit: 32)
        #expect(undersizedCache.insert(
            .init(value: image),
            for: Self.key(resourceID: UUID()),
            generation: undersizedCache.generation,
        ) == .tooLargeToCache)
    }

    @Test("An eligible rendition larger than the cache budget remains available to its cell")
    func overBudgetRenditionIsReturnedWithoutCaching() async {
        let resource = Self.resource(id: UUID())
        let cache = MediaGridImageCache(byteLimit: 1)
        let pipeline = MediaGridImagePipeline(cache: cache, currentResourceGeneration: { 0 }) { _, _, _ in
            pipelineImageData
        }
        let rendition = await pipeline.image(for: resource, maximumPixelSize: 32)

        #expect(rendition != nil)
        #expect(cache.image(for: Self.key(resourceID: resource.id)) == nil)
    }

    @Test("Lock invalidation rejects a rendition that finishes late")
    func invalidationDiscardsLateRendition() async {
        let resource = Self.resource(id: UUID())
        let cache = MediaGridImageCache()
        let loader = ControlledThumbnailLoader(data: pipelineImageData)
        let pipeline = MediaGridImagePipeline(cache: cache, currentResourceGeneration: { 0 }) { resource, _, _ in
            await loader.load(resource.id)
        }

        let request = Task { await pipeline.image(for: resource, maximumPixelSize: 64) }
        await loader.waitUntilStarted(resource.id)
        cache.invalidate()
        await loader.resume(resource.id)

        #expect(await request.value == nil)
        #expect(cache.image(for: Self.key(resourceID: resource.id)) == nil)
    }

    @Test("Cancelled work keeps a shared pipeline slot until the loader exits")
    func sharedPipelineCapsRunningLoadsAtFour() async throws {
        let resources = (0 ..< 9).map { _ in Self.resource(id: UUID()) }
        let loader = ControlledThumbnailLoader(data: pipelineImageData)
        let pipeline = MediaGridImagePipeline(cache: MediaGridImageCache(), currentResourceGeneration: { 0 }) {
            resource, _, _ in
            await loader.load(resource.id)
        }
        let requests = resources.map { resource in
            Task { await pipeline.image(for: resource, maximumPixelSize: 64) }
        }

        await loader.waitUntilStarted(4)
        #expect(await loader.maximumActiveCount == 4)
        let cancelledID = await loader.startedIDs[0]
        try requests[#require(resources.firstIndex(where: { $0.id == cancelledID }))].cancel()
        #expect(await loader.activeCount == 4)

        await loader.resume(cancelledID)
        await loader.waitUntilStarted(5)
        #expect(await loader.maximumActiveCount == 4)

        var released: Set<UUID> = [cancelledID]
        while released.count < resources.count {
            let pendingIDs = await loader.pendingIDs
            if let next = pendingIDs.first(where: { !released.contains($0) }) {
                await loader.resume(next)
                released.insert(next)
                let startedCount = await loader.startedIDs.count
                if startedCount < resources.count {
                    await loader.waitUntilStarted(startedCount + 1)
                }
            } else {
                let startedCount = await loader.startedIDs.count
                guard startedCount < resources.count else {
                    break
                }

                await loader.waitUntilStarted(startedCount + 1)
            }
        }
        for request in requests {
            _ = await request.value
        }

        #expect(await loader.maximumActiveCount == 4)
        #expect(await loader.activeCount == 0)
    }

    @Test("A request captured before Lock cannot start a thumbnail read afterward")
    func staleResourceGenerationDoesNotStartThumbnailRead() async {
        let resource = Self.resource(id: UUID())
        let resourceFence = MediaLibraryResourceLoadFence()
        let reads = LockIsolated(0)
        let pipeline = MediaGridImagePipeline(
            cache: MediaGridImageCache(),
            currentResourceGeneration: {
                let requestedGeneration = resourceFence.currentGeneration
                resourceFence.advance()
                return requestedGeneration
            },
        ) { _, _, requestedGeneration in
            guard resourceFence.claimRead(generation: requestedGeneration) else {
                return nil
            }

            reads.withValue { $0 += 1 }
            return pipelineImageData
        }

        #expect(await pipeline.image(for: resource, maximumPixelSize: 64) == nil)
        #expect(reads.value == 0)
    }

    @Test("Canceled prefetches remain inside the outstanding task limit")
    func cancelledPrefetchesRemainWithinOutstandingTaskLimit() async {
        let assets = (0 ..< 90).map { _ in
            Self.asset(id: UUID(), resource: Self.resource(id: UUID()))
        }
        let loader = ControlledThumbnailLoader(data: pipelineImageData)
        let pipeline = MediaGridImagePipeline(
            cache: MediaGridImageCache(),
            currentResourceGeneration: { 0 },
        ) { resource, _, _ in
            await loader.load(resource.id)
        }
        let collectionView = UICollectionView(
            frame: CGRect(x: 0, y: 0, width: 1_024, height: 120),
            collectionViewLayout: UICollectionViewFlowLayout(),
        )
        collectionView.register(MediaGridCell.self, forCellWithReuseIdentifier: MediaGridCell.reuseIdentifier)
        let coordinator = MediaGridCollectionView.Coordinator(imagePipeline: pipeline)
        coordinator.install(on: collectionView)
        coordinator.update(
            sections: [.init(dayStart: nil, title: "", assets: assets)],
            density: .compact,
            focusedAssetID: nil,
            selectedAssetIDs: [],
            selectionEnabled: false,
            isAssetEligible: { _, _ in true },
            onAssetTapped: { _ in },
            onDensityChanged: { _ in },
            in: collectionView,
        )
        collectionView.layoutIfNeeded()

        for _ in 0 ..< 100 where collectionView.numberOfItems(inSection: 0) != assets.count {
            await Task.yield()
        }
        #expect(collectionView.numberOfItems(inSection: 0) == assets.count)

        let indexPaths = assets.indices.map { IndexPath(item: $0, section: 0) }
        coordinator.collectionView(collectionView, prefetchItemsAt: indexPaths)
        await loader.waitUntilStarted(4)
        #expect(coordinator.outstandingPrefetchCount == 32)

        coordinator.collectionView(collectionView, cancelPrefetchingForItemsAt: indexPaths)
        #expect(coordinator.outstandingPrefetchCount == 32)

        collectionView.contentOffset.y = 300
        collectionView.layoutIfNeeded()
        coordinator.collectionView(collectionView, prefetchItemsAt: indexPaths)
        #expect(coordinator.outstandingPrefetchCount == 32)

        for id in await loader.startedIDs {
            await loader.resume(id)
        }
    }

    @Test("A reused cell does not show an ineligible or previous asset rendition")
    func cellReuseRejectsLateAndIneligibleResults() async throws {
        let firstData = try Self.coloredPNG(red: true)
        let secondData = try Self.coloredPNG(red: false)
        let firstResource = Self.resource(id: UUID(), filename: "first.png")
        let secondResource = Self.resource(id: UUID(), filename: "second.png")
        let loader = ControlledThumbnailLoader(dataByID: [
            firstResource.id: firstData,
            secondResource.id: secondData,
        ])
        let pipeline = MediaGridImagePipeline(cache: MediaGridImageCache(), currentResourceGeneration: { 0 }) {
            resource, _, _ in
            await loader.load(resource.id)
        }
        let cell = MediaGridCell(frame: .zero)

        cell.configure(
            asset: Self.asset(id: UUID(), resource: firstResource),
            maximumPixelSize: 32,
            imagePipeline: pipeline,
            isFocused: false,
            isSelected: false,
            selectionEnabled: false,
            isAssetEligible: { _, _ in true },
        )
        await loader.waitUntilStarted(firstResource.id)
        let firstRequest = try #require(cell.imageTask)

        cell.prepareForReuse()
        let secondAsset = Self.asset(id: UUID(), resource: secondResource)
        cell.configure(
            asset: secondAsset,
            maximumPixelSize: 32,
            imagePipeline: pipeline,
            isFocused: false,
            isSelected: false,
            selectionEnabled: false,
            isAssetEligible: { _, _ in true },
        )
        await loader.waitUntilStarted(secondResource.id)
        let secondRequest = try #require(cell.imageTask)

        await loader.resume(firstResource.id)
        await firstRequest.value
        #expect(cell.accessibilityLabel == "second.png")
        #expect(Self.isBlue(cell.displayedImage) == false)

        await loader.resume(secondResource.id)
        await secondRequest.value
        #expect(Self.isBlue(cell.displayedImage) == true)

        let ineligibleResource = Self.resource(id: UUID(), filename: "revoked.png")
        let ineligibleLoader = ControlledThumbnailLoader(data: firstData)
        let ineligiblePipeline = MediaGridImagePipeline(
            cache: MediaGridImageCache(),
            currentResourceGeneration: { 0 },
        ) { resource, _, _ in
            await ineligibleLoader.load(resource.id)
        }
        let eligible = LockIsolated(true)
        cell.configure(
            asset: Self.asset(id: UUID(), resource: ineligibleResource),
            maximumPixelSize: 32,
            imagePipeline: ineligiblePipeline,
            isFocused: false,
            isSelected: false,
            selectionEnabled: false,
            isAssetEligible: { _, _ in eligible.value },
        )
        await ineligibleLoader.waitUntilStarted(ineligibleResource.id)
        let revokedRequest = try #require(cell.imageTask)
        eligible.setValue(false)
        await ineligibleLoader.resume(ineligibleResource.id)
        await revokedRequest.value
        #expect(Self.isRed(cell.displayedImage) == false)
    }
}

private actor ControlledThumbnailLoader {
    private let dataByID: [UUID: Data]
    private var continuations: [UUID: CheckedContinuation<Data?, Never>] = [:]
    private var startWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var countWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private(set) var startedIDs: [UUID] = []
    private(set) var pendingIDs: [UUID] = []
    private(set) var activeCount = 0
    private(set) var maximumActiveCount = 0

    init(data: Data) {
        dataByID = [:]
        fallbackData = data
    }

    init(dataByID: [UUID: Data]) {
        self.dataByID = dataByID
        fallbackData = Data()
    }

    private let fallbackData: Data

    func load(_ id: UUID) async -> Data? {
        activeCount += 1
        maximumActiveCount = max(maximumActiveCount, activeCount)
        startedIDs.append(id)
        return await withCheckedContinuation { continuation in
            continuations[id] = continuation
            pendingIDs.append(id)
            startWaiters.removeValue(forKey: id)?.forEach { $0.resume() }
            let ready = countWaiters.filter { startedIDs.count >= $0.0 }
            countWaiters.removeAll { startedIDs.count >= $0.0 }
            ready.forEach { $0.1.resume() }
        }
    }

    func waitUntilStarted(_ id: UUID) async {
        guard !pendingIDs.contains(id) else {
            return
        }

        await withCheckedContinuation { startWaiters[id, default: []].append($0) }
    }

    func waitUntilStarted(_ count: Int) async {
        guard startedIDs.count < count else {
            return
        }

        await withCheckedContinuation { countWaiters.append((count, $0)) }
    }

    func resume(_ id: UUID) {
        guard let continuation = continuations.removeValue(forKey: id) else {
            return
        }

        pendingIDs.removeAll { $0 == id }
        activeCount -= 1
        continuation.resume(returning: dataByID[id] ?? fallbackData)
    }
}

private actor LoadCounter {
    private(set) var count = 0

    func increment() {
        count += 1
    }
}

extension MediaGridImagePipelineTests {
    fileprivate static func resource(id: UUID, filename: String = "grid.png") -> MediaResource {
        MediaResource(
            id: id,
            role: .original,
            relativePath: "grid/\(id.uuidString).png",
            sourceFilename: filename,
            sourceUTI: "public.png",
            byteCount: Int64(pipelineImageData.count),
            sha256: String(repeating: "a", count: 64),
        )
    }

    fileprivate static func key(resourceID: UUID) -> MediaGridRenditionKey {
        MediaGridRenditionKey(
            resourceID: resourceID,
            byteCount: Int64(pipelineImageData.count),
            sha256: String(repeating: "a", count: 64),
            maximumPixelSize: 64,
        )
    }

    fileprivate static func asset(id: UUID, resource: MediaResource) -> MediaAsset {
        MediaAsset(
            id: id,
            kind: .stillImage,
            importedAt: .distantPast,
            resources: [resource],
        )
    }

    fileprivate static func coloredPNG(red: Bool) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4), format: format)
        let color = red ? UIColor.red : UIColor.blue
        return try #require(renderer.image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        .pngData())
    }

    fileprivate static func isRed(_ image: UIImage?) -> Bool? {
        guard let channels = pixelChannels(image) else {
            return nil
        }

        return channels.red > channels.blue
    }

    fileprivate static func isBlue(_ image: UIImage?) -> Bool? {
        guard let channels = pixelChannels(image) else {
            return nil
        }

        return channels.blue > channels.red
    }

    private static func pixelChannels(_ image: UIImage?) -> (red: UInt8, blue: UInt8)? {
        guard let cgImage = image?.cgImage else {
            return nil
        }

        var pixels = [UInt8](repeating: 0, count: 4)
        pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ) else {
                return
            }

            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return (pixels[0], pixels[2])
    }
}
