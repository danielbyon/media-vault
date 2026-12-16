//
//  MediaViewerPagerTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ConcurrencyExtras
import CoreFoundation
import CoreGraphics
import Dependencies
import Foundation
import Synchronization
import Testing
import UIKit
import UIUtilities
@testable import MediaLibrary

@MainActor
@Suite("Media viewer pager")
struct MediaViewerPagerTests {
    private let current = UUID(0)
    private let neighbor = UUID(1)

    @Test
    func `displayed preview is cleared when only its eligibility changes`() throws {
        let controller = MediaViewerPagerController()
        var viewer = makeViewer()
        let resource = makeResource()
        let initial = viewer.reconcile(committed: [current, neighbor], eligible: [neighbor])
        #expect(initial)
        let token = viewer.token
        controller.apply(model(viewer, resources: [neighbor: resource]))

        let collection = try #require(controller.view as? UICollectionView)
        controller.prepareForViewportTransition(to: CGSize(width: 320, height: 400))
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

    @Test(.timeLimit(.minutes(1)))
    func `favorite refresh clears pixels and restores the current viewport`() async throws {
        let fixtureSize = CGSize(width: 128, height: 64)
        let original = makeBytes(color: .magenta, size: fixtureSize)
        let refreshed = makeBytes(color: .cyan, size: fixtureSize)
        let currentImageData = Mutex(original)
        var client = MediaLibraryClient.testValue
        client.resourceData = { _ in currentImageData.withLock { $0 } }
        let controller = MediaViewerPagerController(imageLoader: MediaViewerImageLoader())
        let deliveries = AsyncStream<UInt64>.makeStream()
        var delivered = deliveries.stream.makeAsyncIterator()
        var viewer = makeViewer()
        let session = viewer.entry.session
        client.collections.currentSession = { session }
        let resource = makeResource()
        controller.apply(model(
            viewer,
            resources: [current: resource],
            client: client,
            onDeliveryReadID: { deliveries.continuation.yield($0) },
        ))
        let collection = try #require(controller.view as? UICollectionView)
        controller.prepareForViewportTransition(to: CGSize(width: 320, height: 400))
        collection.frame = CGRect(x: 0, y: 0, width: 320, height: 400)
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        var receivedInitialImage = false
        while let readID = await delivered.next() {
            if readID == 0 {
                receivedInitialImage = true
                break
            }
        }
        #expect(receivedInitialImage)
        let cell = try #require(collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? MediaViewerPageCell)
        #expect(cell.assetID == current)
        let scroll = try #require(cell.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
        let imageView = try #require(scroll.subviews.compactMap { $0 as? UIImageView }.first)
        #expect(cell.hasImage)
        let originalPixel = try renderedPixel(of: #require(imageView.image?.cgImage))
        #expect(originalPixel[0] > 231 && originalPixel[1] < 24 && originalPixel[2] > 231)
        scroll.setZoomScale(2.5, animated: false)
        scroll.setContentOffset(CGPoint(x: 180, y: 240), animated: false)
        let initialScale = scroll.zoomScale
        let initialFocalPoint = imageView.convert(
            CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY),
            from: scroll,
        )
        let initialImage = try #require(imageView.image)
        let initialNormalizedFocalPoint = normalizedImagePoint(
            initialFocalPoint,
            imageSize: initialImage.size,
            bounds: imageView.bounds,
        )
        #expect(cell.displayedRequest?.token == viewer.token)
        #expect(initialScale > 1)

        let originalToken = viewer.token
        let invalidated = viewer.reconcile(committed: [current, neighbor], eligible: [])
        #expect(invalidated)
        #expect(viewer.token != originalToken)
        controller.apply(model(viewer, resources: [:], client: client, readID: 1, isLoading: true))
        #expect(!cell.hasImage)
        #expect(cell.displayedRequest == nil)
        controller.apply(model(viewer, resources: [:], client: client, readID: 2, isLoading: true))
        controller.apply(model(viewer, resources: [:], client: client, readID: 3, isReadFailed: true))
        controller.apply(model(viewer, resources: [:], client: client, readID: 4, isLoading: true))

        controller.prepareForViewportTransition(to: CGSize(width: 640, height: 320))
        collection.frame = CGRect(x: 0, y: 0, width: 640, height: 320)
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()

        let restored = viewer.reconcile(committed: [current, neighbor], eligible: [current])
        #expect(restored)
        currentImageData.withLock { $0 = refreshed }
        controller.apply(model(
            viewer,
            resources: [current: resource],
            client: client,
            readID: 5,
            onDeliveryReadID: { deliveries.continuation.yield($0) },
        ))
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        var receivedRetryImage = false
        while let readID = await delivered.next() {
            if readID == 5 {
                receivedRetryImage = true
                break
            }
        }
        #expect(receivedRetryImage)

        #expect(cell.hasImage)
        #expect(cell.displayedRequest?.token == viewer.token)
        #expect(abs(cell.zoomScale - initialScale) < 0.01)
        let restoredFocalPoint = imageView.convert(
            CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY),
            from: scroll,
        )
        let restoredImage = try #require(imageView.image)
        let restoredNormalizedFocalPoint = normalizedImagePoint(
            restoredFocalPoint,
            imageSize: restoredImage.size,
            bounds: imageView.bounds,
        )
        #expect(abs(restoredNormalizedFocalPoint.x - initialNormalizedFocalPoint.x) < 0.02)
        #expect(abs(restoredNormalizedFocalPoint.y - initialNormalizedFocalPoint.y) < 0.02)
        let image = try #require(imageView.image?.cgImage)
        let pixel = try renderedPixel(of: image)
        #expect(pixel[0] < 24 && pixel[1] > 231 && pixel[2] > 231)
        let firstReturnedToken = viewer.token
        let secondInvalidation = viewer.reconcile(committed: [current, neighbor], eligible: [])
        #expect(secondInvalidation)
        #expect(viewer.token != firstReturnedToken)
        controller.apply(model(viewer, resources: [:], client: client, readID: 6, isLoading: true))
        #expect(!cell.hasImage)
        let secondRestoration = viewer.reconcile(committed: [current, neighbor], eligible: [current])
        #expect(secondRestoration)
        controller.apply(model(
            viewer,
            resources: [current: resource],
            client: client,
            readID: 7,
            onDeliveryReadID: { deliveries.continuation.yield($0) },
        ))
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        var receivedResizedImage = false
        while let readID = await delivered.next() {
            if readID == 7 {
                receivedResizedImage = true
                break
            }
        }
        #expect(receivedResizedImage)
        #expect(cell.hasImage)
        #expect(abs(cell.zoomScale - initialScale) < 0.01)
        let repeatedFocalPoint = imageView.convert(
            CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY),
            from: scroll,
        )
        #expect(abs(repeatedFocalPoint.x / imageView.bounds.width - initialNormalizedFocalPoint.x) < 0.02)
        #expect(abs(repeatedFocalPoint.y / imageView.bounds.height - initialNormalizedFocalPoint.y) < 0.02)
        controller.clear()
    }

    @Test(.timeLimit(.minutes(1)), arguments: ViewportInvalidation.allCases)
    func `stale viewport geometry is rejected after genuine invalidation`(
        _ invalidation: ViewportInvalidation,
    ) async throws {
        let initialViewer = makeViewer()
        var viewer = initialViewer
        let resource = makeResource()
        var client = MediaLibraryClient.testValue
        let imageBytes = makeBytes(color: .magenta)
        client.resourceData = { _ in imageBytes }
        let activeSession = LockIsolated<CollectionSession?>(initialViewer.entry.session)
        client.collections.currentSession = { activeSession.value }
        let deliveries = AsyncStream<Void>.makeStream()
        var delivered = deliveries.stream.makeAsyncIterator()
        let controller = MediaViewerPagerController(imageLoader: MediaViewerImageLoader())
        func modelWithDelivery(
            _ state: MediaViewerState,
            resources: [UUID: MediaResource],
            client: MediaLibraryClient,
            readID: UInt64 = 0,
            isLoading: Bool = false,
            isReadFailed: Bool = false,
            isEditable: Bool = true,
        ) -> MediaViewerPager {
            model(
                state,
                resources: resources,
                client: client,
                readID: readID,
                isLoading: isLoading,
                isReadFailed: isReadFailed,
                isEditable: isEditable,
                onDimensions: { _, _ in deliveries.continuation.yield() },
            )
        }
        controller.apply(modelWithDelivery(viewer, resources: [current: resource], client: client))
        let collection = try #require(controller.view as? UICollectionView)
        collection.frame = CGRect(x: 0, y: 0, width: 320, height: 400)
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        _ = await delivered.next()

        let cell = try #require(collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? MediaViewerPageCell)
        let scroll = try #require(cell.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
        #expect(cell.hasImage)
        scroll.setZoomScale(2.5, animated: false)
        scroll.setContentOffset(CGPoint(x: 180, y: 120), animated: false)

        let invalidated = viewer.reconcile(committed: [current, neighbor], eligible: [])
        #expect(invalidated)
        controller.apply(modelWithDelivery(viewer, resources: [:], client: client, readID: 1, isLoading: true))
        #expect(!cell.hasImage)
        #expect(abs(cell.zoomScale - 1) < 0.01)

        var authorizedAssetID = current
        var authorizedResource = resource
        switch invalidation {
        case .resourceWithdrawn:
            controller.apply(modelWithDelivery(viewer, resources: [:], client: client, readID: 2))
            let restored = viewer.reconcile(committed: [current, neighbor], eligible: [current])
            #expect(restored)
            controller.apply(modelWithDelivery(viewer, resources: [current: resource], client: client, readID: 3))
        case .resourceReplaced:
            authorizedResource = makeResource(resourceID: UUID(5), sha256: "replacement")
            controller.apply(modelWithDelivery(
                viewer,
                resources: [current: authorizedResource],
                client: client,
                readID: 2,
            ))
        case .pageChanged:
            viewer.settle(on: neighbor)
            authorizedAssetID = neighbor
            controller.apply(modelWithDelivery(viewer, resources: [neighbor: resource], client: client, readID: 2))
            collection.layoutIfNeeded()
            controller.viewDidLayoutSubviews()
            collection.layoutIfNeeded()
        case .canonicalRemoval:
            let retained = viewer.reconcile(committed: [neighbor], eligible: [neighbor])
            #expect(retained)
            authorizedAssetID = neighbor
            controller.apply(modelWithDelivery(viewer, resources: [neighbor: resource], client: client, readID: 2))
            collection.layoutIfNeeded()
            controller.viewDidLayoutSubviews()
            collection.layoutIfNeeded()
        case .concealed:
            viewer.setConcealed(true)
            controller.apply(modelWithDelivery(viewer, resources: [:], client: client, readID: 2, isEditable: false))
            viewer.setConcealed(false)
            controller.apply(modelWithDelivery(viewer, resources: [current: resource], client: client, readID: 3))
        case .locked:
            controller.clear()
            let lockedViewer = makeViewer(viewerID: UUID(8), sessionID: UUID(9))
            viewer = lockedViewer
            activeSession.setValue(lockedViewer.entry.session)
            controller.apply(modelWithDelivery(lockedViewer, resources: [current: resource], client: client, readID: 2))
        case .viewerReplaced:
            let replacementViewer = makeViewer(viewerID: UUID(8), sessionID: UUID(3))
            viewer = replacementViewer
            activeSession.setValue(replacementViewer.entry.session)
            controller.apply(modelWithDelivery(
                replacementViewer,
                resources: [current: resource],
                client: client,
                readID: 2,
            ))
        case .sessionReplaced:
            let replacementSessionViewer = makeViewer(viewerID: UUID(2), sessionID: UUID(9))
            viewer = replacementSessionViewer
            activeSession.setValue(replacementSessionViewer.entry.session)
            controller.apply(modelWithDelivery(
                replacementSessionViewer,
                resources: [current: resource],
                client: client,
                readID: 2,
            ))
        }

        let item = try #require(viewer.pageIDs.firstIndex(of: authorizedAssetID))
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        _ = await delivered.next()
        let destination = try #require(
            collection.cellForItem(at: IndexPath(item: item, section: 0)) as? MediaViewerPageCell,
        )

        #expect(destination.hasImage)
        #expect(abs(destination.zoomScale - 1) < 0.01)
        let destinationScroll = try #require(destination.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
        let destinationImage = try #require(destinationScroll.subviews.compactMap { $0 as? UIImageView }.first)
        let focalPoint = destinationImage.convert(
            CGPoint(x: destinationScroll.bounds.midX, y: destinationScroll.bounds.midY),
            from: destinationScroll,
        )
        #expect(abs(focalPoint.x / destinationImage.bounds.width - 0.5) < 0.02)
        #expect(abs(focalPoint.y / destinationImage.bounds.height - 0.5) < 0.02)
        controller.clear()
    }

    @Test(.timeLimit(.minutes(1)))
    func `memory warning clears displayed pixels and resets zoom`() async throws {
        let imageBytes = makeBytes(color: .magenta)
        var client = MediaLibraryClient.testValue
        client.resourceData = { _ in imageBytes }
        let deliveries = AsyncStream<Void>.makeStream()
        var delivered = deliveries.stream.makeAsyncIterator()
        let controller = MediaViewerPagerController(imageLoader: MediaViewerImageLoader())
        let viewer = makeViewer()
        client.collections.currentSession = { viewer.entry.session }
        let resource = makeResource()
        controller.apply(model(
            viewer,
            resources: [current: resource],
            client: client,
            onDimensions: { _, _ in deliveries.continuation.yield() },
        ))
        let collection = try #require(controller.view as? UICollectionView)
        collection.frame = CGRect(x: 0, y: 0, width: 320, height: 400)
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        _ = await delivered.next()

        let cell = try #require(collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? MediaViewerPageCell)
        let scroll = try #require(cell.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
        scroll.setZoomScale(2.5, animated: false)
        scroll.setContentOffset(CGPoint(x: 180, y: 120), animated: false)
        #expect(cell.hasImage)
        #expect(cell.zoomScale > 1)

        controller.didReceiveMemoryWarning()
        #expect(!cell.hasImage)
        #expect(cell.displayedRequest == nil)
        #expect(abs(cell.zoomScale - 1) < 0.01)
        controller.clear()
    }

    enum ViewportInvalidation: CaseIterable {
        case resourceWithdrawn
        case resourceReplaced
        case pageChanged
        case canonicalRemoval
        case concealed
        case locked
        case viewerReplaced
        case sessionReplaced
    }

    @Test(arguments: Interruption.allCases)
    func `retiring an interaction rejects paging and dismissal callbacks`(_ interruption: Interruption) throws {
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

    @Test(arguments: [true, false])
    func `a live authority change restores selected page before next UI kit update`(
        interruptAfterAdmission: Bool,
    ) throws {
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

    @Test
    func `a panel opening cancels an already finishing dismissal at same viewer token`() throws {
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

    @Test(.timeLimit(.minutes(1)), arguments: DismissalThresholdCase.allCases)
    func `dismissal threshold honors inclusive boundaries`(_ testCase: DismissalThresholdCase) {
        #expect(MediaViewerDismissalPolicy.shouldDismiss(
            translationY: testCase.translationY,
            viewportHeight: testCase.viewportHeight,
            verticalVelocity: testCase.verticalVelocity,
        ) == testCase.expected)

        if testCase == .belowQuarter {
            #expect(!MediaViewerDismissalPolicy.shouldDismiss(
                translationY: -1,
                viewportHeight: 400,
                verticalVelocity: 1_000,
            ))
            #expect(MediaViewerDismissalPolicy.shouldDismiss(
                translationY: 0.25,
                viewportHeight: 0,
                verticalVelocity: 0,
            ))
        }
    }

    enum DismissalThresholdCase: CaseIterable {
        case belowQuarter
        case atQuarter
        case aboveQuarter
        case belowTenthFast
        case atTenthSlow
        case atTenthBoundary
        case atTenthFast
        case aboveTenthSlow
        case aboveTenthBoundary
        case aboveTenthFast
        case atTenthUpward

        var translationY: CGFloat {
            switch self {
            case .belowQuarter:
                99.96
            case .atQuarter:
                100
            case .aboveQuarter:
                100.04
            case .belowTenthFast:
                39.96
            case .atTenthSlow,
                 .atTenthBoundary,
                 .atTenthFast,
                 .atTenthUpward:
                40
            case .aboveTenthSlow,
                 .aboveTenthBoundary,
                 .aboveTenthFast:
                40.04
            }
        }

        var viewportHeight: CGFloat {
            400
        }

        var verticalVelocity: CGFloat {
            switch self {
            case .belowQuarter,
                 .atQuarter,
                 .aboveQuarter:
                0
            case .belowTenthFast,
                 .atTenthFast,
                 .aboveTenthFast:
                700.01
            case .atTenthSlow,
                 .aboveTenthSlow:
                699.99
            case .atTenthBoundary,
                 .aboveTenthBoundary:
                700
            case .atTenthUpward:
                -700
            }
        }

        var expected: Bool {
            switch self {
            case .atQuarter,
                 .aboveQuarter,
                 .atTenthBoundary,
                 .atTenthFast,
                 .aboveTenthBoundary,
                 .aboveTenthFast:
                true
            case .belowQuarter,
                 .belowTenthFast,
                 .atTenthSlow,
                 .aboveTenthSlow,
                 .atTenthUpward:
                false
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `resource replacement retires held decode`() async throws {
        let firstBytes = makeBytes(color: .magenta, size: CGSize(width: 32, height: 32))
        let secondSize = CGSize(width: 64, height: 40)
        let secondBytes = makeBytes(color: .cyan, size: secondSize)
        let secondImage = try #require(UIImage(data: secondBytes)?.cgImage)
        let secondPixel = try renderedPixel(of: secondImage)
        let secondPixelSize = CGSize(
            width: CGFloat(secondImage.width),
            height: CGFloat(secondImage.height),
        )
        let firstGate = ViewerDecodeGate()
        let replacementGate = ViewerDecodeGate()
        let decodeCount = Mutex(0)
        let decodeOrder = Mutex<[String]>([])
        let readCount = Mutex(0)
        let loader = MediaViewerImageLoader()
        let controller = MediaViewerPagerController(imageLoader: loader) { request, bytes in
            let number = decodeCount.withLock {
                $0 += 1
                return $0
            }
            if number == 1 {
                decodeOrder.withLock { $0.append("first-started") }
                await firstGate.wait()
                let rendition = request.decode(bytes)
                decodeOrder.withLock { $0.append("first-finished") }
                return rendition
            }

            decodeOrder.withLock { $0.append("replacement-started") }
            await replacementGate.wait()
            let rendition = request.decode(bytes)
            decodeOrder.withLock { $0.append("replacement-finished") }
            return rendition
        }
        let viewer = makeViewer()
        let session = viewer.entry.session
        let firstResource = makeResource(resourceID: UUID(40), sha256: "first-resource")
        let secondResource = makeResource(resourceID: UUID(41), sha256: "second-resource")
        var client = MediaLibraryClient.testValue
        client.collections.currentSession = { session }
        client.resourceData = { _ in
            let number = readCount.withLock {
                $0 += 1
                return $0
            }
            return number == 1 ? firstBytes : secondBytes
        }
        var deliveredResources: [MediaResource] = []
        var deliveredSizes: [CGSize] = []
        let deliveries = AsyncStream<Void>.makeStream()
        let makeModel: (MediaResource) -> MediaViewerPager = { resource in
            model(viewer, resources: [current: resource], client: client, onDimensions: { delivered, size in
                deliveredResources.append(delivered)
                deliveredSizes.append(size)
                deliveries.continuation.yield()
            })
        }

        controller.apply(makeModel(firstResource))
        let collection = try #require(controller.view as? UICollectionView)
        collection.frame = CGRect(x: 0, y: 0, width: 320, height: 400)
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()
        await firstGate.waitForStart()
        let cell = try #require(collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? MediaViewerPageCell)
        #expect(!cell.hasImage)

        controller.apply(makeModel(secondResource))
        controller.viewDidLayoutSubviews()
        #expect(firstGate.wasCancelled)
        #expect(!cell.hasImage)
        #expect(cell.displayedRequest == nil)
        #expect(decodeCount.withLock { $0 } == 1)
        #expect(readCount.withLock { $0 } == 1)
        #expect(decodeOrder.withLock { $0 } == ["first-started"])

        // A must return before the loader starts B; holding B exposes the state between decode and display.
        await firstGate.release()
        await replacementGate.waitForStart()
        #expect(decodeOrder.withLock { $0 } == [
            "first-started",
            "first-finished",
            "replacement-started",
        ])
        #expect(deliveredResources.isEmpty)
        #expect(deliveredSizes.isEmpty)
        #expect(!cell.hasImage)
        #expect(cell.displayedRequest == nil)
        #expect(readCount.withLock { $0 } == 2)
        #expect(decodeCount.withLock { $0 } == 2)
        let scroll = try #require(cell.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
        let imageView = try #require(scroll.subviews.compactMap { $0 as? UIImageView }.first)
        #expect(imageView.image == nil)
        #expect(!replacementGate.wasCancelled)

        await replacementGate.release()

        var events = deliveries.stream.makeAsyncIterator()
        let delivered = await events.next()
        #expect(delivered != nil)
        #expect(deliveredResources == [secondResource])
        #expect(deliveredSizes == [secondPixelSize])
        #expect(readCount.withLock { $0 } == 2)
        #expect(decodeCount.withLock { $0 } == 2)
        #expect(decodeOrder.withLock { $0 } == [
            "first-started",
            "first-finished",
            "replacement-started",
            "replacement-finished",
        ])
        let displayedRequest = try #require(cell.displayedRequest)
        #expect(displayedRequest.token == viewer.token)
        #expect(displayedRequest.assetID == current)
        #expect(displayedRequest.resource == secondResource)
        #expect(displayedRequest.resourceGeneration == client.currentResourceLoadGeneration)
        let pixel = try renderedPixel(of: #require(imageView.image?.cgImage))
        #expect(pixel == secondPixel)
        #expect(pixel[0] < 24 && pixel[1] > 231 && pixel[2] > 231)
        deliveries.continuation.finish()
        #expect(await events.next() == nil)
        controller.clear()
    }

    @Test(.timeLimit(.minutes(1)))
    func `panel opening cancels active dismissal and rejects late controller events`() throws {
        let controller = MediaViewerPagerController(imageLoader: MediaViewerImageLoader())
        let viewer = makeViewer()
        let liveViewer = Mutex(viewer)
        let isInteractionCurrent = {
            liveViewer.withLock {
                $0.accepts(viewer.token) && $0.panelGeneration == viewer.panelGeneration
            }
        }
        var events: [(MediaViewerDismissal, MediaViewerDismissalEvent)] = []
        controller.apply(model(
            viewer,
            resources: [:],
            isEditable: true,
            isInteractionCurrent: isInteractionCurrent,
            onDismissal: { identity, event in events.append((identity, event)) },
        ))

        controller.beginDismissal()
        try #require(events.count == 1)
        let identity = events[0].0
        guard case .moved(0) = events[0].1 else {
            Issue.record("the controller must report active dismissal before panel interruption")
            return
        }

        controller.moveDismissal(24)
        try #require(events.count == 2)
        #expect(events[1].0 === identity)
        guard case .moved(24) = events[1].1 else {
            Issue.record("the controller must report nonzero movement before panel interruption")
            return
        }

        liveViewer.withLock { $0.setPanel(.actions) }
        let updatedViewer = liveViewer.withLock { $0 }
        #expect(updatedViewer.panel == .actions)
        #expect(updatedViewer.panelGeneration == viewer.panelGeneration + 1)
        #expect(updatedViewer.token == viewer.token)
        #expect(!isInteractionCurrent())

        // Reapply the original snapshot before the panel change reaches the pager.
        controller.apply(model(
            viewer,
            resources: [:],
            isEditable: true,
            isInteractionCurrent: isInteractionCurrent,
            onDismissal: { identity, event in events.append((identity, event)) },
        ))
        #expect(identity.isCancelled)
        try #require(events.count == 3)
        #expect(events.allSatisfy { $0.0 === identity })
        #expect(events[2].0 === identity)
        guard case .cancelled = events[2].1 else {
            Issue.record("opening the panel must cancel the active controller interaction")
            return
        }

        controller.moveDismissal(50)
        controller.finishDismissal(true)
        #expect(events.count == 3)
        #expect(events.allSatisfy { $0.0 === identity })
        controller.clear()
    }

    @Test(.timeLimit(.minutes(1)), arguments: WorkerDelay.allCases, WorkerReturn.allCases)
    func `old worker cannot attach pixels across privacy transitions`(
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
        let session = viewer.entry.session
        let resource = makeResource()
        var client = MediaLibraryClient.testValue
        client.collections.currentSession = { session }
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

    private func makeViewer(viewerID: UUID = UUID(2), sessionID: UUID = UUID(3)) -> MediaViewerState {
        .init(id: viewerID, entry: .init(
            destination: .library,
            session: .init(id: sessionID),
            anchor: .init(assetID: current, screenY: 0, orderedIDs: [current, neighbor]),
        ))
    }

    // swiftformat:disable:next testSuiteAccessControl
    func model(
        _ viewer: MediaViewerState,
        resources: [UUID: MediaResource],
        client: MediaLibraryClient = .testValue,
        readID: UInt64 = 0,
        isLoading: Bool = false,
        isReadFailed: Bool = false,
        isEditable: Bool = true,
        isInteractionCurrent: @escaping () -> Bool = { true },
        onAction: @escaping (MediaViewerAction) -> Void = { _ in },
        onDismissal: @escaping (MediaViewerDismissal, MediaViewerDismissalEvent) -> Void = { _, _ in },
        onDimensions: @escaping (MediaResource, CGSize) -> Void = { _, _ in },
        onDeliveryReadID: @escaping (UInt64) -> Void = { _ in },
    ) -> MediaViewerPager {
        MediaViewerPager(
            viewer: viewer,
            client: client,
            resources: resources,
            readID: readID,
            isLoading: isLoading,
            isReadFailed: isReadFailed,
            isEditable: isEditable,
            permits: {
                viewer.accepts($0.token)
                    && client.collections.currentSession() == viewer.entry.session
                    && $0.resourceGeneration == client.currentResourceLoadGeneration
                    && resources[$0.assetID] == $0.resource
            },
            onAction: onAction,
            isInteractionCurrent: isInteractionCurrent,
            onDismissal: onDismissal,
            onDimensions: { resource, size in
                onDimensions(resource, size)
                onDeliveryReadID(readID)
            },
        )
    }

    struct LoadedViewport {
        let viewer: MediaViewerState
        let controller: MediaViewerPagerController
        let collection: UICollectionView
        let cell: MediaViewerPageCell
        let scroll: UIScrollView
        let imageView: UIImageView
        let resource: MediaResource
        let client: MediaLibraryClient
        let activeSession: LockIsolated<CollectionSession?>
        let deliveryContinuation: AsyncStream<UInt64>.Continuation
        let deliveryStream: AsyncStream<UInt64>
    }

    // Shared with the focused viewport tests in the companion file.
    // swiftformat:disable:next testSuiteAccessControl
    func makeLoadedViewport(
        size: CGSize,
        imageSize: CGSize,
        fixtureBytes: Data? = nil,
        onDeliveryReadID: @escaping (UInt64) -> Void = { _ in },
    ) async throws -> LoadedViewport {
        let imageBytes = fixtureBytes ?? makeBytes(color: .magenta, size: imageSize)
        let viewer = makeViewer()
        let activeSession = LockIsolated<CollectionSession?>(viewer.entry.session)
        var client = MediaLibraryClient.testValue
        client.resourceData = { _ in imageBytes }
        client.collections.currentSession = { activeSession.value }
        let controller = MediaViewerPagerController(imageLoader: MediaViewerImageLoader())
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(origin: .zero, size: size)
        let deliveries = AsyncStream<UInt64>.makeStream()
        var delivered = deliveries.stream.makeAsyncIterator()
        let resource = makeResource()
        controller.apply(model(
            viewer,
            resources: [current: resource],
            client: client,
            onDeliveryReadID: {
                deliveries.continuation.yield($0)
                onDeliveryReadID($0)
            },
        ))
        let collection = try #require(controller.view as? UICollectionView)
        controller.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        controller.viewDidLayoutSubviews()

        var receivedImage = false
        while let readID = await delivered.next() {
            if readID == 0 {
                receivedImage = true
                break
            }
        }
        #expect(receivedImage)

        let cell = try #require(collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? MediaViewerPageCell)
        let scroll = try #require(cell.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
        let imageView = try #require(scroll.subviews.compactMap { $0 as? UIImageView }.first)
        #expect(cell.hasImage)
        #expect(collection.bounds.size == size)
        #expect(cell.bounds.size == size)

        return LoadedViewport(
            viewer: viewer,
            controller: controller,
            collection: collection,
            cell: cell,
            scroll: scroll,
            imageView: imageView,
            resource: resource,
            client: client,
            activeSession: activeSession,
            deliveryContinuation: deliveries.continuation,
            deliveryStream: deliveries.stream,
        )
    }

    // swiftformat:disable:next testSuiteAccessControl
    func resize(_ viewport: LoadedViewport, to size: CGSize) {
        viewport.controller.prepareForViewportTransition(to: size)
        viewport.collection.frame = CGRect(origin: .zero, size: size)
        viewport.controller.viewDidLayoutSubviews()
        viewport.collection.layoutIfNeeded()
        viewport.controller.viewDidLayoutSubviews()
        viewport.collection.layoutIfNeeded()
    }

    private func makeBytes(
        color: UIColor,
        size: CGSize = CGSize(width: 32, height: 32),
    ) -> Data {
        UIGraphicsImageRenderer(size: size).pngData {
            color.setFill()
            $0.fill(CGRect(origin: .zero, size: size))
        }
    }

    // swiftformat:disable:next testSuiteAccessControl
    func normalizedImagePoint(
        _ point: CGPoint,
        imageSize: CGSize,
        bounds: CGRect,
    ) -> CGPoint {
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let contentSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let contentRect = CGRect(
            x: bounds.midX - contentSize.width / 2,
            y: bounds.midY - contentSize.height / 2,
            width: contentSize.width,
            height: contentSize.height,
        )

        return CGPoint(
            x: (point.x - contentRect.minX) / contentRect.width,
            y: (point.y - contentRect.minY) / contentRect.height,
        )
    }

    private func makeResource(resourceID: UUID = UUID(4), sha256: String = "fixture") -> MediaResource {
        .init(
            id: resourceID,
            role: .original,
            relativePath: "preview",
            sourceFilename: "preview.png",
            sourceUTI: "public.png",
            byteCount: 1,
            sha256: sha256,
        )
    }

    private func makeImage() -> CGImage? {
        makeImage(color: .magenta)
    }

    private func makeImage(color: UIColor) -> CGImage? {
        UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32))
            .image {
                color.setFill()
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
