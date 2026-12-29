//
//  MediaViewerPagerTests+Viewport.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import ConcurrencyExtras
import CoreFoundation
import CoreGraphics
import Foundation
import Testing
import UIKit
import UIUtilities
@testable import MediaLibrary

extension MediaViewerPagerTests {
    @Test(.timeLimit(.minutes(1)))
    func `horizontal paging admission follows fit state`() {
        let horizontalSample = CGPoint(x: 140, y: 12)
        #expect(MediaViewerPagingPolicy.shouldBegin(
            allowsHorizontalPaging: true,
            canBeginPaging: true,
            velocity: horizontalSample,
        ))
        #expect(!MediaViewerPagingPolicy.shouldBegin(
            allowsHorizontalPaging: false,
            canBeginPaging: true,
            velocity: horizontalSample,
        ))
        #expect(!MediaViewerPagingPolicy.shouldBegin(
            allowsHorizontalPaging: true,
            canBeginPaging: false,
            velocity: horizontalSample,
        ))
        #expect(!MediaViewerPagingPolicy.shouldBegin(
            allowsHorizontalPaging: true,
            canBeginPaging: true,
            velocity: CGPoint(x: 12, y: 140),
        ))

        var pagingEligibilityWasRead = false
        let admittedWhilePagingDisabled = MediaViewerPagingPolicy.shouldBegin(
            allowsHorizontalPaging: false,
            canBeginPaging: {
                pagingEligibilityWasRead = true
                return true
            }(),
            velocity: horizontalSample,
        )
        #expect(!admittedWhilePagingDisabled)
        #expect(!pagingEligibilityWasRead)
    }

    @Test(.timeLimit(.minutes(1)), arguments: DismissalAdmissionCase.allCases)
    func `gesture admission uses strict downward dominance`(_ testCase: DismissalAdmissionCase) {
        let input = testCase.input
        let admitted = MediaViewerDismissalPolicy.shouldBegin(
            isDismissGesture: true,
            isEditable: input.isEditable,
            isAtFit: input.isAtFit,
            hasCurrentAuthority: input.hasCurrentAuthority,
            isDecelerating: false,
            awaitsPageUpdate: false,
            velocity: CGPoint(x: input.velocityX, y: input.velocityY),
        )
        #expect(admitted == (testCase == .downwardDominant))

        if testCase == .downwardDominant {
            #expect(!MediaViewerDismissalPolicy.shouldBegin(
                isDismissGesture: false,
                isEditable: true,
                isAtFit: true,
                hasCurrentAuthority: true,
                isDecelerating: false,
                awaitsPageUpdate: false,
                velocity: CGPoint(x: 80, y: 81),
            ))
            #expect(!MediaViewerDismissalPolicy.shouldBegin(
                isDismissGesture: true,
                isEditable: true,
                isAtFit: true,
                hasCurrentAuthority: true,
                isDecelerating: true,
                awaitsPageUpdate: false,
                velocity: CGPoint(x: 80, y: 81),
            ))
            #expect(!MediaViewerDismissalPolicy.shouldBegin(
                isDismissGesture: true,
                isEditable: true,
                isAtFit: true,
                hasCurrentAuthority: true,
                isDecelerating: false,
                awaitsPageUpdate: true,
                velocity: CGPoint(x: 80, y: 81),
            ))
        }

        if testCase == .downwardDominant {
            func tracedAdmission(
                isDismissGesture: Bool = true,
                isEditable: Bool = true,
                isAtFit: Bool = true,
                hasCurrentAuthority: Bool = true,
                isDecelerating: Bool = false,
                awaitsPageUpdate: Bool = false,
                velocity: CGPoint = CGPoint(x: 80, y: 81),
            ) -> (admitted: Bool, steps: [String], velocityReads: Int) {
                var steps: [String] = []
                var velocityReads = 0

                func record(_ name: String, _ value: Bool) -> Bool {
                    steps.append(name)
                    return value
                }

                func sampleVelocity() -> CGPoint {
                    steps.append("velocity")
                    velocityReads += 1
                    return velocity
                }

                let traceAdmitted = MediaViewerDismissalPolicy.shouldBegin(
                    isDismissGesture: record("recognizer", isDismissGesture),
                    isEditable: record("editable", isEditable),
                    isAtFit: record("fit", isAtFit),
                    hasCurrentAuthority: record("authority", hasCurrentAuthority),
                    isDecelerating: record("deceleration", isDecelerating),
                    awaitsPageUpdate: record("page-update", awaitsPageUpdate),
                    velocity: sampleVelocity(),
                )
                return (traceAdmitted, steps, velocityReads)
            }

            let rejectedGuards: [(
                name: String,
                isDismissGesture: Bool,
                isEditable: Bool,
                isAtFit: Bool,
                hasCurrentAuthority: Bool,
                isDecelerating: Bool,
                awaitsPageUpdate: Bool,
                expectedSteps: [String],
            )] = [
                (
                    "recognizer",
                    false,
                    true,
                    true,
                    true,
                    false,
                    false,
                    ["recognizer"],
                ),
                (
                    "editable",
                    true,
                    false,
                    true,
                    true,
                    false,
                    false,
                    ["recognizer", "editable"],
                ),
                (
                    "fit",
                    true,
                    true,
                    false,
                    true,
                    false,
                    false,
                    ["recognizer", "editable", "fit"],
                ),
                (
                    "authority",
                    true,
                    true,
                    true,
                    false,
                    false,
                    false,
                    ["recognizer", "editable", "fit", "authority"],
                ),
                (
                    "deceleration",
                    true,
                    true,
                    true,
                    true,
                    true,
                    false,
                    ["recognizer", "editable", "fit", "authority", "deceleration"],
                ),
                (
                    "page-update",
                    true,
                    true,
                    true,
                    true,
                    false,
                    true,
                    ["recognizer", "editable", "fit", "authority", "deceleration", "page-update"],
                ),
            ]

            for rejectedGuard in rejectedGuards {
                let result = tracedAdmission(
                    isDismissGesture: rejectedGuard.isDismissGesture,
                    isEditable: rejectedGuard.isEditable,
                    isAtFit: rejectedGuard.isAtFit,
                    hasCurrentAuthority: rejectedGuard.hasCurrentAuthority,
                    isDecelerating: rejectedGuard.isDecelerating,
                    awaitsPageUpdate: rejectedGuard.awaitsPageUpdate,
                )
                #expect(!result.admitted, "guard rejects: \(rejectedGuard.name)")
                #expect(result.steps == rejectedGuard.expectedSteps, "guard order: \(rejectedGuard.name)")
                #expect(result.velocityReads == 0, "velocity remains unread: \(rejectedGuard.name)")
            }

            let acceptedDirection = tracedAdmission(velocity: CGPoint(x: 80, y: 81))
            let rejectedDirection = tracedAdmission(velocity: CGPoint(x: 100, y: 100))
            let completePath = [
                "recognizer",
                "editable",
                "fit",
                "authority",
                "deceleration",
                "page-update",
                "velocity",
            ]
            #expect(acceptedDirection.admitted)
            #expect(acceptedDirection.steps == completePath)
            #expect(acceptedDirection.velocityReads == 1)
            #expect(!rejectedDirection.admitted)
            #expect(rejectedDirection.steps == completePath)
            #expect(rejectedDirection.velocityReads == 1)
        }
    }

    enum DismissalAdmissionCase: CaseIterable {
        case downwardDominant
        case diagonalTie
        case horizontalDominant
        case upward
        case zoomed
        case noneditableWithCurrentAuthority
        case editableWithRevokedAuthority

        var input: (
            isEditable: Bool,
            isAtFit: Bool,
            hasCurrentAuthority: Bool,
            velocityX: CGFloat,
            velocityY: CGFloat,
        ) {
            switch self {
            case .downwardDominant:
                (true, true, true, 80, 81)
            case .diagonalTie:
                (true, true, true, 100, 100)
            case .horizontalDominant:
                (true, true, true, 101, 100)
            case .upward:
                (true, true, true, 0, -100)
            case .zoomed:
                (true, false, true, 0, 100)
            case .noneditableWithCurrentAuthority:
                (false, true, true, 0, 100)
            case .editableWithRevokedAuthority:
                (true, true, false, 0, 100)
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `viewport resizing keeps fit and image focal point through repeated layouts`() async throws {
        let viewport = try await makeLoadedViewport(
            size: CGSize(width: 568, height: 320),
            imageSize: CGSize(width: 640, height: 480),
        )
        let pageOrder = viewport.viewer.pageIDs
        let pager = viewport.collection

        #expect(viewport.cell.isAtFit)
        #expect(abs(viewport.scroll.zoomScale - 1) < 0.01)
        #expect(pager.isPagingEnabled)
        #expect(!viewport.scroll.panGestureRecognizer.isEnabled)

        resize(viewport, to: CGSize(width: 320, height: 568))
        #expect(viewport.cell.isAtFit)
        #expect(abs(viewport.scroll.zoomScale - 1) < 0.01)
        #expect(pager.isPagingEnabled)
        #expect(pager.panGestureRecognizer.isEnabled)

        viewport.scroll.setZoomScale(2.6, animated: false)
        viewport.scroll.setContentOffset(CGPoint(x: 420, y: 360), animated: false)
        #expect(abs(viewport.scroll.zoomScale / viewport.scroll.minimumZoomScale - 2.6) < 0.01)
        let image = try #require(viewport.imageView.image)
        let startingFocalPoint = viewport.imageView.convert(
            CGPoint(x: viewport.scroll.bounds.midX, y: viewport.scroll.bounds.midY),
            from: viewport.scroll,
        )
        let normalizedFocalPoint = normalizedImagePoint(
            startingFocalPoint,
            imageSize: image.size,
            bounds: viewport.imageView.bounds,
        )
        #expect(
            normalizedFocalPoint.x > 0.6 && normalizedFocalPoint.x < 1,
            "starting focal point: \(normalizedFocalPoint)",
        )
        #expect(normalizedFocalPoint.y > 0.05 && normalizedFocalPoint.y < 0.5)
        #expect(pager.panGestureRecognizer.isEnabled)
        #expect(viewport.scroll.panGestureRecognizer.isEnabled)
        #expect(viewport.scroll.pinchGestureRecognizer?.isEnabled == true)
        let tapRecognizers = viewport.scroll.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }
        let doubleTapEnabled = tapRecognizers?.contains { $0.numberOfTapsRequired == 2 && $0.isEnabled }
        #expect(doubleTapEnabled == true)

        let panRecognizers = pager.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }
        let dismissalPan = try #require(panRecognizers?.first { $0 !== pager.panGestureRecognizer })
        #expect(!viewport.controller.gestureRecognizerShouldBegin(dismissalPan))

        let viewportSizes = [
            CGSize(width: 568, height: 320),
            CGSize(width: 320, height: 568),
            CGSize(width: 834, height: 1_194),
            CGSize(width: 1_024, height: 768),
            CGSize(width: 834, height: 1_194),
            CGSize(width: 568, height: 320),
            CGSize(width: 320, height: 568),
        ]
        for size in viewportSizes {
            resize(viewport, to: size)
            let currentImage = try #require(viewport.imageView.image)
            let focalPoint = viewport.imageView.convert(
                CGPoint(x: viewport.scroll.bounds.midX, y: viewport.scroll.bounds.midY),
                from: viewport.scroll,
            )
            let restoredFocalPoint = normalizedImagePoint(
                focalPoint,
                imageSize: currentImage.size,
                bounds: viewport.imageView.bounds,
            )

            #expect(viewport.cell.assetID == pageOrder[0])
            #expect(abs(viewport.scroll.zoomScale / viewport.scroll.minimumZoomScale - 2.6) < 0.01)
            #expect(abs(restoredFocalPoint.x - normalizedFocalPoint.x) < 0.01)
            #expect(abs(restoredFocalPoint.y - normalizedFocalPoint.y) < 0.01)
            #expect(!viewport.cell.isAtFit)
            #expect(viewport.scroll.panGestureRecognizer.isEnabled)
            #expect(pager.panGestureRecognizer.isEnabled)
        }

        #expect(viewport.viewer.currentID == pageOrder[0])
        #expect(viewport.viewer.pageIDs == pageOrder)
        viewport.controller.clear()
    }

    @Test(.timeLimit(.minutes(1)))
    func `viewport resizing clamps a focal point at scroll limits`() async throws {
        let viewport = try await makeLoadedViewport(
            size: CGSize(width: 568, height: 320),
            imageSize: CGSize(width: 640, height: 480),
        )
        viewport.scroll.setZoomScale(3.5, animated: false)
        viewport.scroll.setContentOffset(CGPoint(x: 0, y: 100), animated: false)
        #expect(abs(viewport.scroll.zoomScale / viewport.scroll.minimumZoomScale - 3.5) < 0.01)

        let image = try #require(viewport.imageView.image)
        let startingFocalPoint = viewport.imageView.convert(
            CGPoint(x: viewport.scroll.bounds.midX, y: viewport.scroll.bounds.midY),
            from: viewport.scroll,
        )
        let startingNormalizedPoint = normalizedImagePoint(
            startingFocalPoint,
            imageSize: image.size,
            bounds: viewport.imageView.bounds,
        )
        #expect(startingNormalizedPoint.x > 0 && startingNormalizedPoint.x < 0.05)
        #expect(startingNormalizedPoint.y > 0.2 && startingNormalizedPoint.y < 0.3)

        resize(viewport, to: CGSize(width: 320, height: 568))

        let restoredImage = try #require(viewport.imageView.image)
        let restoredFocalPoint = viewport.imageView.convert(
            CGPoint(x: viewport.scroll.bounds.midX, y: viewport.scroll.bounds.midY),
            from: viewport.scroll,
        )
        let restoredNormalizedPoint = normalizedImagePoint(
            restoredFocalPoint,
            imageSize: restoredImage.size,
            bounds: viewport.imageView.bounds,
        )
        let minimumOffsetX = -viewport.scroll.adjustedContentInset.left
        let maximumOffsetX = max(
            minimumOffsetX,
            viewport.scroll.contentSize.width - viewport.scroll.bounds.width
                + viewport.scroll.adjustedContentInset.right,
        )

        #expect(abs(viewport.scroll.zoomScale - 3.5) < 0.01)
        #expect(viewport.scroll.contentOffset.x >= minimumOffsetX)
        #expect(viewport.scroll.contentOffset.x <= maximumOffsetX)
        #expect(abs(viewport.scroll.contentOffset.x - minimumOffsetX) < 0.01)
        #expect(abs(restoredNormalizedPoint.x - 1.0 / 7.0) < 0.02)
        #expect(abs(restoredNormalizedPoint.y - startingNormalizedPoint.y) < 0.01)
        viewport.controller.clear()
    }

    @Test(.timeLimit(.minutes(1)))
    func `portrait rotation clamps a vertical focal point at the content edge`() async throws {
        let viewport = try await makeLoadedViewport(
            size: CGSize(width: 320, height: 568),
            imageSize: CGSize(width: 640, height: 1_280),
        )
        let pageOrder = viewport.viewer.pageIDs
        viewport.scroll.setZoomScale(3.5, animated: false)
        let initialMinimumOffsetY = -viewport.scroll.adjustedContentInset.top
        let initialMaximumOffsetY = max(
            initialMinimumOffsetY,
            viewport.scroll.contentSize.height - viewport.scroll.bounds.height
                + viewport.scroll.adjustedContentInset.bottom,
        )
        viewport.scroll.setContentOffset(CGPoint(x: 0, y: initialMaximumOffsetY), animated: false)
        #expect(abs(viewport.scroll.zoomScale / viewport.scroll.minimumZoomScale - 3.5) < 0.01)

        let image = try #require(viewport.imageView.image)
        let startingFocalPoint = viewport.imageView.convert(
            CGPoint(x: viewport.scroll.bounds.midX, y: viewport.scroll.bounds.midY),
            from: viewport.scroll,
        )
        let startingNormalizedPoint = normalizedImagePoint(
            startingFocalPoint,
            imageSize: image.size,
            bounds: viewport.imageView.bounds,
        )
        #expect(startingNormalizedPoint.y > 0.8 && startingNormalizedPoint.y < 1)

        resize(viewport, to: CGSize(width: 568, height: 320))

        let restoredImage = try #require(viewport.imageView.image)
        let restoredFocalPoint = viewport.imageView.convert(
            CGPoint(x: viewport.scroll.bounds.midX, y: viewport.scroll.bounds.midY),
            from: viewport.scroll,
        )
        let restoredNormalizedPoint = normalizedImagePoint(
            restoredFocalPoint,
            imageSize: restoredImage.size,
            bounds: viewport.imageView.bounds,
        )
        let minimumOffsetY = -viewport.scroll.adjustedContentInset.top
        let maximumOffsetY = max(
            minimumOffsetY,
            viewport.scroll.contentSize.height - viewport.scroll.bounds.height
                + viewport.scroll.adjustedContentInset.bottom,
        )
        #expect(viewport.cell.assetID == pageOrder[0])
        #expect(viewport.cell.hasImage)
        #expect(abs(viewport.scroll.zoomScale / viewport.scroll.minimumZoomScale - 3.5) < 0.01)
        #expect(viewport.scroll.contentOffset.y >= minimumOffsetY)
        #expect(viewport.scroll.contentOffset.y <= maximumOffsetY)
        #expect(abs(viewport.scroll.contentOffset.y - maximumOffsetY) < 0.01)
        #expect(restoredNormalizedPoint.y > 0.8 && restoredNormalizedPoint.y < 1)
        #expect(viewport.collection.isPagingEnabled)
        #expect(viewport.scroll.panGestureRecognizer.isEnabled)
        #expect(viewport.viewer.currentID == pageOrder[0])
        #expect(viewport.viewer.pageIDs == pageOrder)
        viewport.controller.clear()
    }

    @Test(.timeLimit(.minutes(1)))
    func `portrait viewport survives current page reconfiguration during rotation`() async throws {
        let deliveries = AsyncStream<UInt64>.makeStream()
        var delivered = deliveries.stream.makeAsyncIterator()
        let viewport = try await makeLoadedViewport(
            size: CGSize(width: 568, height: 320),
            imageSize: CGSize(width: 640, height: 1_280),
            onDeliveryReadID: { deliveries.continuation.yield($0) },
        )
        #expect(await delivered.next() == 0)
        let pageOrder = viewport.viewer.pageIDs
        var cell = viewport.cell
        var scroll = viewport.scroll
        var imageView = viewport.imageView

        scroll.setZoomScale(3, animated: false)
        scroll.setContentOffset(CGPoint(x: 0, y: 500), animated: false)
        let image = try #require(imageView.image)
        let startingFocalPoint = imageView.convert(
            CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY),
            from: scroll,
        )
        let expectedFocalPoint = normalizedImagePoint(
            startingFocalPoint,
            imageSize: image.size,
            bounds: imageView.bounds,
        )
        #expect(expectedFocalPoint.y > 0.6 && expectedFocalPoint.y < 0.8)

        let rotationSizes = [
            CGSize(width: 320, height: 568),
            CGSize(width: 568, height: 320),
            CGSize(width: 320, height: 568),
            CGSize(width: 568, height: 320),
        ]
        for size in rotationSizes {
            resize(viewport, to: size)
            viewport.collection.reloadItems(at: [IndexPath(item: 0, section: 0)])
            viewport.controller.viewDidLayoutSubviews()
            viewport.collection.layoutIfNeeded()
            let deliveredReadID = await delivered.next()
            #expect(deliveredReadID == 0)

            cell = try #require(
                viewport.collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? MediaViewerPageCell,
            )
            scroll = try #require(cell.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
            imageView = try #require(scroll.subviews.compactMap { $0 as? UIImageView }.first)
            let restoredImage = try #require(imageView.image)
            let restoredFocalPoint = imageView.convert(
                CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY),
                from: scroll,
            )
            let normalizedRestoredPoint = normalizedImagePoint(
                restoredFocalPoint,
                imageSize: restoredImage.size,
                bounds: imageView.bounds,
            )

            #expect(cell.assetID == pageOrder[0])
            #expect(cell.hasImage)
            #expect(abs(scroll.zoomScale / scroll.minimumZoomScale - 3) < 0.01)
            #expect(abs(normalizedRestoredPoint.y - expectedFocalPoint.y) < 0.01)
            #expect(viewport.collection.isPagingEnabled)
            #expect(scroll.panGestureRecognizer.isEnabled)
            #expect(scroll.pinchGestureRecognizer?.isEnabled == true)
            #expect(viewport.viewer.currentID == pageOrder[0])
            #expect(viewport.viewer.pageIDs == pageOrder)
        }
        viewport.controller.clear()
    }

    @Test(.timeLimit(.minutes(1)))
    func `portrait rotation keeps zoom and focal point after the current page is reloaded`() async throws {
        let imageSize = CGSize(width: 640, height: 960)
        let viewport = try await makeLoadedViewport(
            size: CGSize(width: 568, height: 320),
            imageSize: imageSize,
            fixtureBytes: makeFocalPatternBytes(size: imageSize),
        )
        let assetID = viewport.viewer.currentID
        let image = try #require(viewport.imageView.image)
        viewport.scroll.setZoomScale(viewport.scroll.minimumZoomScale * 4, animated: false)
        viewport.scroll.layoutIfNeeded()
        viewport.scroll.setContentOffset(CGPoint(x: 1_000, y: 360), animated: false)
        viewport.scroll.layoutIfNeeded()
        let focalPoint = viewport.imageView.convert(
            CGPoint(x: viewport.scroll.bounds.midX, y: viewport.scroll.bounds.midY),
            from: viewport.scroll,
        )
        let normalizedFocalPoint = normalizedImagePoint(
            focalPoint,
            imageSize: image.size,
            bounds: viewport.imageView.bounds,
        )
        #expect(
            normalizedFocalPoint.x > 0.6 && normalizedFocalPoint.x < 1,
            "starting focal point: \(normalizedFocalPoint)",
        )
        #expect(normalizedFocalPoint.y > 0.05 && normalizedFocalPoint.y < 0.8)

        var delivered = viewport.deliveryStream.makeAsyncIterator()
        for (index, size) in [
            CGSize(width: 320, height: 568),
            CGSize(width: 568, height: 320),
            CGSize(width: 320, height: 568),
        ].enumerated() {
            let readID = UInt64(index + 1)
            viewport.controller.apply(model(
                viewport.viewer,
                resources: [assetID: viewport.resource],
                client: viewport.client,
                readID: readID,
                onDeliveryReadID: { viewport.deliveryContinuation.yield($0) },
            ))
            resize(viewport, to: size)

            let indexPath = IndexPath(item: 0, section: 0)
            viewport.collection.reloadItems(at: [indexPath])
            viewport.collection.layoutIfNeeded()
            var receivedRendition = false
            while let deliveredReadID = await delivered.next() {
                if deliveredReadID == readID {
                    receivedRendition = true
                    break
                }
            }
            #expect(receivedRendition)

            let page = try #require(
                viewport.collection.cellForItem(at: indexPath) as? MediaViewerPageCell,
            )
            let scroll = try #require(page.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
            let imageView = try #require(scroll.subviews.compactMap { $0 as? UIImageView }.first)
            let currentImage = try #require(imageView.image)
            let restoredFocalPoint = imageView.convert(
                CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY),
                from: scroll,
            )
            let restoredNormalizedFocalPoint = normalizedImagePoint(
                restoredFocalPoint,
                imageSize: currentImage.size,
                bounds: imageView.bounds,
            )

            #expect(page.assetID == assetID)
            #expect(page.hasImage)
            #expect(abs(scroll.zoomScale / scroll.minimumZoomScale - 4) < 0.01)
            #expect(
                abs(restoredNormalizedFocalPoint.x - normalizedFocalPoint.x) < 0.01,
                "size \(size), expected \(normalizedFocalPoint), got \(restoredNormalizedFocalPoint)",
            )
            #expect(
                abs(restoredNormalizedFocalPoint.y - normalizedFocalPoint.y) < 0.01,
                "size \(size), expected \(normalizedFocalPoint), got \(restoredNormalizedFocalPoint)",
            )
            #expect(scroll.panGestureRecognizer.isEnabled)
            #expect(scroll.pinchGestureRecognizer?.isEnabled == true)
        }
        viewport.controller.clear()
    }

    @Test(.timeLimit(.minutes(1)))
    func `refresh drops viewport geometry when the live session changes after capture`() async throws {
        let deliveries = AsyncStream<UInt64>.makeStream()
        var delivered = deliveries.stream.makeAsyncIterator()
        let viewport = try await makeLoadedViewport(
            size: CGSize(width: 568, height: 320),
            imageSize: CGSize(width: 640, height: 480),
            onDeliveryReadID: { deliveries.continuation.yield($0) },
        )
        let assetID = viewport.viewer.currentID
        let session = viewport.viewer.entry.session
        viewport.scroll.setZoomScale(viewport.scroll.minimumZoomScale * 2.5, animated: false)
        viewport.scroll.setContentOffset(CGPoint(x: 220, y: 140), animated: false)
        #expect(abs(viewport.scroll.zoomScale / viewport.scroll.minimumZoomScale - 2.5) < 0.01)

        var loadingViewer = viewport.viewer
        let didInvalidatePresentation = loadingViewer.reconcile(committed: nil, eligible: [])
        #expect(didInvalidatePresentation)

        viewport.controller.apply(model(
            loadingViewer,
            resources: [:],
            client: viewport.client,
            readID: 1,
            isLoading: true,
        ))
        #expect(!viewport.cell.hasImage)

        let replacementSession = CollectionSession(id: UUID())
        viewport.activeSession.setValue(replacementSession)
        #expect(viewport.activeSession.value == replacementSession)
        viewport.controller.apply(model(
            loadingViewer,
            resources: [:],
            client: viewport.client,
            readID: 1,
            isLoading: true,
        ))
        #expect(!viewport.cell.hasImage)

        viewport.activeSession.setValue(session)
        var readyViewer = loadingViewer
        let didRestoreEligibility = readyViewer.reconcile(
            committed: nil,
            eligible: Set(readyViewer.pageIDs),
        )
        #expect(didRestoreEligibility)
        let readID: UInt64 = 2
        viewport.controller.apply(model(
            readyViewer,
            resources: [assetID: viewport.resource],
            client: viewport.client,
            readID: readID,
            onDeliveryReadID: { deliveries.continuation.yield($0) },
        ))
        viewport.collection.layoutIfNeeded()
        viewport.controller.viewDidLayoutSubviews()
        viewport.collection.layoutIfNeeded()
        var receivedRendition = false
        while let deliveredReadID = await delivered.next() {
            if deliveredReadID == readID {
                receivedRendition = true
                break
            }
        }
        #expect(receivedRendition)
        #expect(viewport.cell.hasImage)
        #expect(abs(viewport.scroll.zoomScale / viewport.scroll.minimumZoomScale - 1) < 0.01)
        viewport.controller.clear()
    }

    private func makeFocalPatternBytes(size: CGSize) -> Data {
        UIGraphicsImageRenderer(size: size).pngData { rendererContext in
            let context = rendererContext.cgContext
            let halfWidth = size.width / 2
            let halfHeight = size.height / 2
            let regions: [(UIColor, CGRect)] = [
                (.red, CGRect(x: 0, y: 0, width: halfWidth, height: halfHeight)),
                (.green, CGRect(x: halfWidth, y: 0, width: halfWidth, height: halfHeight)),
                (.blue, CGRect(x: 0, y: halfHeight, width: halfWidth, height: halfHeight)),
                (.yellow, CGRect(x: halfWidth, y: halfHeight, width: halfWidth, height: halfHeight)),
            ]
            for (color, rect) in regions {
                context.setFillColor(color.cgColor)
                context.fill(rect)
            }
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(
                x: size.width * 0.72,
                y: size.height * 0.24,
                width: size.width * 0.08,
                height: size.height * 0.08,
            ))
        }
    }
}
