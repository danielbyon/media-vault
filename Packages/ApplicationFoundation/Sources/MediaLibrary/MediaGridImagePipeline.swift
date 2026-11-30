//
//  MediaGridImagePipeline.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import Foundation
import Synchronization
import UIKit

struct MediaGridRenditionKey: Hashable, Sendable {
    let resourceID: UUID
    let byteCount: Int64
    let sha256: String
    let maximumPixelSize: Int

    init(resource: MediaResource, maximumPixelSize: Int) {
        resourceID = resource.id
        byteCount = resource.byteCount
        sha256 = resource.sha256
        self.maximumPixelSize = min(max(maximumPixelSize, 1), 4_096)
    }

    init(resourceID: UUID, byteCount: Int64, sha256: String, maximumPixelSize: Int) {
        self.resourceID = resourceID
        self.byteCount = byteCount
        self.sha256 = sha256
        self.maximumPixelSize = maximumPixelSize
    }
}

struct MediaGridImage: @unchecked Sendable {
    let value: UIImage
}

/// Holds decoded thumbnails under a fixed cost budget and invalidates them at lock.
final class MediaGridImageCache: @unchecked Sendable {
    private struct Entry: Sendable {
        let image: MediaGridImage
        let cost: Int
        var lastAccess: UInt64
    }

    private struct State: Sendable {
        var generation: UInt64 = 0
        var clock: UInt64 = 0
        var totalCost = 0
        var entries: [MediaGridRenditionKey: Entry] = [:]
    }

    private let byteLimit: Int
    private let state = Mutex(State())

    init(byteLimit: Int = 64 * 1_024 * 1_024) {
        precondition(byteLimit > 0)
        self.byteLimit = byteLimit
    }

    var generation: UInt64 {
        state.withLock { $0.generation }
    }

    func image(for key: MediaGridRenditionKey) -> MediaGridImage? {
        state.withLock { state in
            guard var entry = state.entries[key] else {
                return nil
            }

            state.clock &+= 1
            entry.lastAccess = state.clock
            state.entries[key] = entry
            return entry.image
        }
    }

    @discardableResult
    func insert(
        _ image: MediaGridImage,
        for key: MediaGridRenditionKey,
        generation requestedGeneration: UInt64,
    ) -> Bool {
        let cost = decodedCost(of: image.value)
        guard cost <= byteLimit else {
            return false
        }

        return state.withLock { state in
            guard state.generation == requestedGeneration else {
                return false
            }

            if let existing = state.entries.removeValue(forKey: key) {
                state.totalCost -= existing.cost
            }
            while state.totalCost + cost > byteLimit,
                  let leastRecentlyUsed = state.entries.min(by: { $0.value.lastAccess < $1.value.lastAccess }) {
                state.totalCost -= leastRecentlyUsed.value.cost
                state.entries[leastRecentlyUsed.key] = nil
            }
            state.clock &+= 1
            state.entries[key] = Entry(image: image, cost: cost, lastAccess: state.clock)
            state.totalCost += cost
            return true
        }
    }

    func invalidate() {
        state.withLock { state in
            state.generation &+= 1
            state.clock = 0
            state.totalCost = 0
            state.entries.removeAll(keepingCapacity: false)
        }
    }

    private func decodedCost(of image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            let (cost, overflow) = cgImage.bytesPerRow.multipliedReportingOverflow(by: cgImage.height)
            return overflow ? .max : cost
        }
        let pixelCount = image.size.width * image.scale * image.size.height * image.scale
        return pixelCount >= CGFloat(Int.max / 4) ? .max : Int(pixelCount * 4)
    }
}

private actor MediaGridImageLoadGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let limit: Int
    private var running = 0
    private var waiters: [Waiter] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire() async -> Bool {
        guard !Task.isCancelled else {
            return false
        }

        if running < limit {
            running += 1
            return true
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }

                waiters.append(Waiter(id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterID) }
        }
    }

    func release() {
        if waiters.isEmpty {
            running -= 1
        } else {
            waiters.removeFirst().continuation.resume(returning: true)
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            return
        }

        waiters.remove(at: index).continuation.resume(returning: false)
    }
}

/// Downsamples verified media and shares four decode slots across all grid destinations.
actor MediaGridImagePipeline {
    typealias ThumbnailLoader = @Sendable (MediaResource, Int, UInt64) async throws -> Data?

    static let unavailable = MediaGridImagePipeline(
        cache: MediaGridImageCache(),
        currentResourceGeneration: { 0 },
    ) { _, _, _ in nil }

    private let cache: MediaGridImageCache
    private let gate = MediaGridImageLoadGate(limit: 4)
    private let currentResourceGeneration: @Sendable () -> UInt64
    private let loadThumbnail: ThumbnailLoader

    init(
        cache: MediaGridImageCache,
        currentResourceGeneration: @escaping @Sendable () -> UInt64,
        loadThumbnail: @escaping ThumbnailLoader,
    ) {
        self.cache = cache
        self.currentResourceGeneration = currentResourceGeneration
        self.loadThumbnail = loadThumbnail
    }

    nonisolated func cachedImage(
        for resource: MediaResource,
        maximumPixelSize: Int,
    ) -> MediaGridImage? {
        cache.image(for: MediaGridRenditionKey(resource: resource, maximumPixelSize: maximumPixelSize))
    }

    func image(for resource: MediaResource, maximumPixelSize: Int) async -> MediaGridImage? {
        let key = MediaGridRenditionKey(resource: resource, maximumPixelSize: maximumPixelSize)
        if let cached = cache.image(for: key) {
            return cached
        }

        let cacheGeneration = cache.generation
        let resourceGeneration = currentResourceGeneration()
        guard await gate.acquire() else {
            return nil
        }
        guard !Task.isCancelled,
              cache.generation == cacheGeneration,
              currentResourceGeneration() == resourceGeneration
        else {
            await gate.release()
            return nil
        }

        do {
            guard let data = try await loadThumbnail(resource, key.maximumPixelSize, resourceGeneration),
                  !Task.isCancelled,
                  cache.generation == cacheGeneration,
                  currentResourceGeneration() == resourceGeneration
            else {
                await gate.release()
                return nil
            }

            let image = await MainActor.run { UIImage(data: data) }.map(MediaGridImage.init(value:))
            guard let image,
                  !Task.isCancelled,
                  cache.generation == cacheGeneration,
                  currentResourceGeneration() == resourceGeneration
            else {
                await gate.release()
                return nil
            }

            cache.insert(image, for: key, generation: cacheGeneration)
            await gate.release()
            return image
        } catch {
            await gate.release()
            return nil
        }
    }
}
