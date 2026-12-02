//
//  MediaViewerImageLoader.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import Foundation
import ImageIO

struct MediaViewerRendition: Sendable {
    let image: CGImage
    let sourceWidth: Int
    let sourceHeight: Int
}

struct MediaViewerImageRequest: Equatable, Sendable {
    static let maximumEncodedBytes = 128 * 1_024 * 1_024
    static let currentRasterBytes = 64 * 1_024 * 1_024
    static let previewRasterBytes = 8 * 1_024 * 1_024

    let token: MediaViewerToken
    let assetID: UUID
    let resource: MediaResource
    let resourceGeneration: UInt64
    let maximumPixelSize: Int
    let rasterBytes: Int

    func load(
        using client: MediaLibraryClient,
        decodeImage: @Sendable (MediaViewerImageRequest, Data) async -> MediaViewerRendition? = { $0.decode($1) },
    ) async throws -> MediaViewerRendition? {
        try Task.checkCancellation()
        guard let data = try await client.viewerData(
            for: resource,
            generation: resourceGeneration,
            maximumBytes: Self.maximumEncodedBytes,
        ) else {
            return nil
        }

        try Task.checkCancellation()
        return await decodeImage(self, data)
    }

    func decode(_ data: Data) -> MediaViewerRendition? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              let pixelSize = Self.pixelLimit(
                  width: width,
                  height: height,
                  demand: maximumPixelSize,
                  bytes: rasterBytes,
              )
        else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldAllowFloat: false,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let (bytes, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        guard !overflow, bytes <= rasterBytes else {
            return nil
        }

        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let swapsAxes = (5 ... 8).contains(orientation)
        return MediaViewerRendition(
            image: image,
            sourceWidth: swapsAxes ? height : width,
            sourceHeight: swapsAxes ? width : height,
        )
    }

    /// Bounds both orientations before Image I/O allocates a raster.
    static func pixelLimit(width: Int, height: Int, demand: Int, bytes: Int) -> Int? {
        guard width > 0, height > 0, demand > 0, max(width, height) <= 32_768 else {
            return nil
        }

        let (area, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, area <= 256_000_000 else {
            return nil
        }

        let long = max(width, height)
        let short = min(width, height)

        var lower = 1
        var upper = min(long, demand)
        var best = 0
        // Both source edges are bounded above, so these scaled dimensions fit in Int.
        while lower <= upper {
            let edge = lower + (upper - lower) / 2
            let other = (short * edge + long - 1) / long
            let wideRows = (edge * 8 + 63) * other
            let tallRows = (other * 8 + 63) * edge
            if max(wideRows, tallRows) <= bytes {
                best = edge
                lower = edge + 1
            } else {
                upper = edge - 1
            }
        }
        return best == 0 ? nil : best
    }
}

/// Keeps the worker slot occupied until the actual read or decode returns.
@MainActor
final class MediaViewerImageLoader {
    static let shared = MediaViewerImageLoader()

    private struct Demand {
        let owner: UUID
        let canStart: () -> Bool
        let load: @Sendable () async throws -> MediaViewerRendition?
        let deliver: (MediaViewerRendition?) -> Void
    }

    private var pending: Demand?
    private var running: (owner: UUID, task: Task<Void, Never>)?

    func request(
        owner: UUID,
        canStart: @escaping () -> Bool = { true },
        load: @escaping @Sendable () async throws -> MediaViewerRendition?,
        deliver: @escaping (MediaViewerRendition?) -> Void,
    ) {
        pending = Demand(owner: owner, canStart: canStart, load: load, deliver: deliver)
        running?.task.cancel()
        startNext()
    }

    func cancel(owner: UUID) {
        if pending?.owner == owner {
            pending = nil
        }
        if running?.owner == owner {
            running?.task.cancel()
        }
    }

    private func startNext() {
        guard running == nil, let demand = pending else {
            return
        }

        pending = nil
        guard demand.canStart() else {
            return
        }

        let load = demand.load
        let task = Task {
            let worker = Task.detached(priority: .userInitiated) { try await load() }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            running = nil
            if !Task.isCancelled {
                demand.deliver(try? result.get())
            }
            startNext()
        }
        running = (demand.owner, task)
    }
}
