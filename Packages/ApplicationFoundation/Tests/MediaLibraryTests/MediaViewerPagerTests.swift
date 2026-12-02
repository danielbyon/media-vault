//
//  MediaViewerPagerTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import Dependencies
import Foundation
import Synchronization
import Testing
import UIKit
@testable import MediaLibrary

@MainActor
@Suite("Media viewer pager")
struct MediaViewerPagerTests {
    private let current = UUID(0)
    private let neighbor = UUID(1)

    @Test
    func displayedPreviewIsClearedWhenOnlyItsEligibilityChanges() throws {
        let controller = MediaViewerPagerController()
        var viewer = makeViewer()
        let resource = makeResource()
        let initial = viewer.reconcile(committed: [current, neighbor], eligible: [neighbor])
        #expect(initial)
        let token = viewer.token
        controller.apply(model(viewer, resources: [neighbor: resource]))

        let collection = try #require(controller.view as? UICollectionView)
        collection.frame = CGRect(x: 0, y: 0, width: 320, height: 400)
        collection.layoutIfNeeded()
        collection.setContentOffset(CGPoint(x: 120, y: 0), animated: false)
        collection.layoutIfNeeded()
        let cell = try #require(collection.cellForItem(at: IndexPath(item: 1, section: 0)) as? MediaViewerPageCell)
        let image = try #require(makeImage())
        cell.show(image: image, for: .init(
            token: token,
            assetID: neighbor,
            resource: resource,
            resourceGeneration: 0,
            maximumPixelSize: 32,
            rasterBytes: MediaViewerImageRequest.previewRasterBytes,
        ))
        #expect(cell.hasImage)

        let refreshed = viewer.reconcile(committed: [current, neighbor], eligible: [])
        #expect(refreshed)
        #expect(viewer.token == token)
        controller.apply(model(viewer, resources: [:]))

        #expect(!cell.hasImage)
        #expect(viewer.pageIDs == [current, neighbor])
        #expect(viewer.currentID == current)
        controller.clear()
    }

    @Test(arguments: Interruption.allCases)
    func retiringAnInteractionRejectsPagingAndDismissalCallbacks(_ interruption: Interruption) throws {
        let controller = MediaViewerPagerController(imageLoader: MediaViewerImageLoader())
        let viewer = makeViewer()
        let resource = makeResource()
        var actions: [MediaViewerAction] = []
        var finished = false
        var animation: MediaViewerDismissal?
        var cancelled = false

        let original = model(
            viewer,
            resources: [neighbor: resource],
            onAction: { actions.append($0) },
            onDismissal: { identity, event in
                switch event {
                case .moved:
                    animation = identity
                case .finished:
                    finished = true
                case .cancelled:
                    cancelled = true
                }
            },
        )
        controller.apply(original)
        let collection = try #require(controller.view as? UICollectionView)
        collection.frame = CGRect(x: 0, y: 0, width: 320, height: 400)
        collection.layoutIfNeeded()

        controller.scrollViewWillBeginDragging(collection)
        controller.scrollViewDidEndDragging(collection, willDecelerate: true)
        interrupt(interruption, controller: controller, collection: collection, original: original)
        collection.setContentOffset(CGPoint(x: 320, y: 0), animated: false)
        controller.scrollViewDidEndDecelerating(collection)
        controller.scrollViewDidEndDragging(collection, willDecelerate: false)
        #expect(actions.isEmpty)

        controller.apply(original)
        collection.layoutIfNeeded()
        controller.beginDismissal()
        controller.moveDismissal(120)
        let identity = try #require(animation)
        controller.finishDismissal(true)
        #expect(finished)
        interrupt(interruption, controller: controller, collection: collection, original: original)
        controller.finishDismissal(true)
        #expect(identity.isCancelled)
        #expect(cancelled)
        #expect(actions.isEmpty)
        controller.clear()
    }

    enum Interruption: CaseIterable {
        case tokenChanged
        case resourceWithdrawn
        case geometryChanged
        case concealedAndResumed
        case locked
    }

    @Test("A live authority change restores the selected page before the next UIKit update", arguments: [true, false])
    func stalePagingRestoresTheCurrentPage(interruptAfterAdmission: Bool) throws {
        let controller = MediaViewerPagerController(imageLoader: MediaViewerImageLoader())
        let viewer = makeViewer()
        var currentAuthority = true
        var actions: [MediaViewerAction] = []
        controller.apply(model(
            viewer,
            resources: [:],
            isInteractionCurrent: { currentAuthority },
            onAction: { actions.append($0) },
        ))
        let collection = try #require(controller.view as? UICollectionView)
        collection.frame.size = CGSize(width: 320, height: 400)
        controller.viewDidLayoutSubviews()
        if interruptAfterAdmission {
            controller.scrollViewWillBeginDragging(collection)
            controller.scrollViewDidEndDragging(collection, willDecelerate: true)
        }
        collection.setContentOffset(CGPoint(x: 320, y: 0), animated: false)

        currentAuthority = false
        if interruptAfterAdmission {
            controller.scrollViewDidEndDecelerating(collection)
        } else {
            controller.scrollViewWillBeginDragging(collection)
        }
        #expect(collection.contentOffset.x == 0)
        #expect(actions.isEmpty)
        controller.clear()
    }

    @Test("A panel opening cancels an already-finishing dismissal at the same viewer token")
    func openingAPanelRetiresFinishingDismissal() throws {
        let controller = MediaViewerPagerController(imageLoader: MediaViewerImageLoader())
        var viewer = makeViewer()
        var currentAuthority = true
        var finishing: MediaViewerDismissal?
        var cancelled: MediaViewerDismissal?
        controller.apply(model(
            viewer,
            resources: [:],
            isInteractionCurrent: { currentAuthority },
            onDismissal: { identity, event in
                switch event {
                case .moved:
                    break
                case .finished:
                    finishing = identity
                case .cancelled:
                    cancelled = identity
                }
            },
        ))
        controller.beginDismissal()
        controller.finishDismissal(true)
        let original = try #require(finishing)
        let token = viewer.token
        viewer.setPanel(.actions)
        currentAuthority = false

        controller.apply(model(viewer, resources: [:], isEditable: false))
        #expect(viewer.token == token)
        #expect(original.isCancelled)
        #expect(cancelled === original)
        controller.clear()
    }

    private func interrupt(
        _ reason: Interruption,
        controller: MediaViewerPagerController,
        collection: UICollectionView,
        original: MediaViewerPager,
    ) {
        var viewer = original.viewer
        switch reason {
        case .tokenChanged:
            viewer.settle(on: neighbor)
            controller.apply(model(viewer, resources: original.resources, onAction: original.onAction))
        case .resourceWithdrawn:
            controller.apply(model(viewer, resources: [:], onAction: original.onAction))
        case .geometryChanged:
            collection.frame.size.width += 1
            collection.setNeedsLayout()
            collection.layoutIfNeeded()
            controller.viewDidLayoutSubviews()
        case .concealedAndResumed:
            viewer.setConcealed(true)
            controller.clear()
            viewer.setConcealed(false)
            controller.apply(model(viewer, resources: original.resources, onAction: original.onAction))
        case .locked:
            controller.clear()
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: WorkerDelay.allCases, WorkerReturn.allCases)
    func oldWorkerCannotAttachPixelsAcrossPrivacyTransitions(
        _ delay: WorkerDelay,
        _ privacyReturn: WorkerReturn,
    ) async throws {
        let stale = makeBytes(color: .magenta)
        let fresh = makeBytes(color: .cyan)
        let gate = ViewerDecodeGate()
        let readCount = Mutex(0)
        let decodeCount = Mutex(0)
        let loader = MediaViewerImageLoader()
        let controller = MediaViewerPagerController(imageLoader: loader) { request, bytes in
            if delay == .decode, decodeCount.withLock({ $0 += 1
                return $0 }) == 1 {
                await gate.wait()
            }
            return request.decode(bytes)
        }
        var viewer = makeViewer()
        let resource = makeResource()
        var client = MediaLibraryClient.testValue
        client.resourceData = { _ in
            let number = readCount.withLock { $0 += 1
                return $0
            }
            if delay == .read, number == 1 {
                await gate.wait()
            }
            return number == 1 ? stale : fresh
        }
        var deliveries: [MediaResource] = []
        let collected = AsyncStream<Void>.makeStream()
        let makeModel: (MediaViewerState) -> MediaViewerPager = { state in
            model(state, resources: [current: resource], client: client, onDimensions: { delivered, _ in
                deliveries.append(delivered)
                collected.continuation.yield()
            })
        }
        controller.apply(makeModel(viewer))
        let collection = try #require(controller.view as? UICollectionView)
        collection.frame = CGRect(x: 0, y: 0, width: 320, height: 400)
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        await gate.waitForStart()

        viewer.setConcealed(true)
        controller.clear()
        #expect(gate.wasCancelled)
        if privacyReturn == .lock {
            client.advanceResourceLoadGeneration()
        }
        if privacyReturn == .resumedBeforeCompletion {
            viewer.setConcealed(false)
            controller.apply(makeModel(viewer))
            controller.viewDidLayoutSubviews()
        }
        let workerRetired = AsyncStream<Void>.makeStream()
        if privacyReturn != .resumedBeforeCompletion {
            loader.request(owner: UUID(), load: { nil }) { _ in workerRetired.continuation.yield() }
        }
        await gate.release()
        if privacyReturn != .resumedBeforeCompletion {
            var retired = workerRetired.stream.makeAsyncIterator()
            _ = await retired.next()
        }

        if privacyReturn == .lock {
            #expect(deliveries.isEmpty)
            #expect((collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? MediaViewerPageCell)?
                .hasImage != true)
            return
        }
        if privacyReturn == .concealedThroughCompletion {
            #expect(deliveries.isEmpty)
            viewer.setConcealed(false)
            controller.apply(makeModel(viewer))
            controller.viewDidLayoutSubviews()
        }
        var events = collected.stream.makeAsyncIterator()
        _ = await events.next()
        let cell = try #require(collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? MediaViewerPageCell)
        #expect(cell.displayedRequest?.token == viewer.token)
        let scroll = try #require(cell.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
        let imageView = try #require(cell.viewForZooming(in: scroll) as? UIImageView)
        let image = try #require(imageView.image?.cgImage)
        let pixel = try renderedPixel(of: image)
        #expect(pixel[0] < 24 && pixel[1] > 231 && pixel[2] > 231)
        #expect(deliveries == [resource])
        #expect(readCount.withLock { $0 } == 2)
        controller.clear()
    }

    enum WorkerDelay: CaseIterable {
        case read
        case decode
    }

    private func renderedPixel(of image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
    }

    enum WorkerReturn: CaseIterable {
        case concealedThroughCompletion
        case resumedBeforeCompletion
        case lock
    }

    private func makeViewer() -> MediaViewerState {
        .init(id: UUID(2), entry: .init(
            destination: .library,
            session: .init(id: UUID(3)),
            anchor: .init(assetID: current, screenY: 0, orderedIDs: [current, neighbor]),
        ))
    }

    private func model(
        _ viewer: MediaViewerState,
        resources: [UUID: MediaResource],
        client: MediaLibraryClient = .testValue,
        isEditable: Bool = true,
        isInteractionCurrent: @escaping () -> Bool = { true },
        onAction: @escaping (MediaViewerAction) -> Void = { _ in },
        onDismissal: @escaping (MediaViewerDismissal, MediaViewerDismissalEvent) -> Void = { _, _ in },
        onDimensions: @escaping (MediaResource, CGSize) -> Void = { _, _ in },
    ) -> MediaViewerPager {
        MediaViewerPager(
            viewer: viewer,
            client: client,
            resources: resources,
            readID: 0,
            isLoading: false,
            isEditable: isEditable,
            permits: { resources[$0.assetID] == $0.resource },
            onAction: onAction,
            isInteractionCurrent: isInteractionCurrent,
            onDismissal: onDismissal,
            onDimensions: onDimensions,
        )
    }

    private func makeBytes(color: UIColor) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).pngData {
            color.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
    }

    private func makeResource() -> MediaResource {
        .init(
            id: UUID(4),
            role: .original,
            relativePath: "preview",
            sourceFilename: "preview.png",
            sourceUTI: "public.png",
            byteCount: 1,
            sha256: "fixture",
        )
    }

    private func makeImage() -> CGImage? {
        UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32))
            .image {
                UIColor.magenta.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            }
            .cgImage
    }
}

private actor ViewerDecodeGate {
    private let starts = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let cancellation = Mutex(false)
    private var suspended: CheckedContinuation<Void, Never>?

    nonisolated var wasCancelled: Bool {
        cancellation.withLock { $0 }
    }

    func wait() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation {
                suspended = $0
                starts.continuation.yield()
            }
        } onCancel: {
            self.cancellation.withLock { $0 = true }
        }
    }

    func waitForStart() async {
        var events = starts.stream.makeAsyncIterator()
        _ = await events.next()
    }

    func release() {
        suspended?.resume()
        suspended = nil
    }
}
