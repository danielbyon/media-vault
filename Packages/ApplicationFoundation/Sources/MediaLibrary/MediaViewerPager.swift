//
//  MediaViewerPager.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import Foundation
import SwiftUI
import UIKit

struct MediaViewerPager: UIViewControllerRepresentable {
    let viewer: MediaViewerState
    let client: MediaLibraryClient
    let resources: [UUID: MediaResource]
    let readID: UInt64
    let isLoading: Bool
    let isReadFailed: Bool
    let isEditable: Bool
    let permits: (MediaViewerImageRequest) -> Bool
    let onAction: (MediaViewerAction) -> Void
    let isInteractionCurrent: () -> Bool
    let onDismissal: (MediaViewerDismissal, MediaViewerDismissalEvent) -> Void
    let onDimensions: (MediaResource, CGSize) -> Void

    func makeUIViewController(context _: Context) -> MediaViewerPagerController {
        let controller = MediaViewerPagerController()
        controller.apply(self)
        return controller
    }

    func updateUIViewController(_ controller: MediaViewerPagerController, context _: Context) {
        controller.apply(self)
    }

    static func dismantleUIViewController(_ controller: MediaViewerPagerController, coordinator _: ()) {
        controller.clear()
    }
}

/// Lets an invalidated UIKit interaction cancel an already-started SwiftUI animation.
@MainActor
final class MediaViewerDismissal {
    var isCancelled = false
}

enum MediaViewerDismissalEvent {
    case moved(CGFloat)
    case finished
    case cancelled
}

/// Defines when a viewer gesture may begin and complete dismissal.
enum MediaViewerDismissalPolicy {
    static func shouldBegin(
        isDismissGesture: @autoclosure () -> Bool,
        isEditable: @autoclosure () -> Bool,
        isAtFit: @autoclosure () -> Bool,
        hasCurrentAuthority: @autoclosure () -> Bool,
        isDecelerating: @autoclosure () -> Bool,
        awaitsPageUpdate: @autoclosure () -> Bool,
        velocity: @autoclosure () -> CGPoint,
    ) -> Bool {
        guard isDismissGesture() else {
            return false
        }
        guard isEditable() else {
            return false
        }
        guard isAtFit() else {
            return false
        }
        guard hasCurrentAuthority() else {
            return false
        }
        guard !isDecelerating() else {
            return false
        }
        guard !awaitsPageUpdate() else {
            return false
        }

        let sampledVelocity = velocity()
        return sampledVelocity.y > abs(sampledVelocity.x)
    }

    static func shouldDismiss(
        translationY: CGFloat,
        viewportHeight: CGFloat,
        verticalVelocity: CGFloat,
    ) -> Bool {
        let distance = max(0, translationY)
        let fraction = distance / max(viewportHeight, 1)
        return fraction >= 0.25 || (fraction >= 0.10 && verticalVelocity >= 700)
    }
}

/// Applies the Viewer-owned paging gates before UIKit arbitrates the pan gesture.
enum MediaViewerPagingPolicy {
    static func shouldBegin(
        allowsHorizontalPaging: Bool,
        canBeginPaging: @autoclosure () -> Bool,
        velocity: CGPoint,
    ) -> Bool {
        allowsHorizontalPaging && canBeginPaging() && abs(velocity.x) >= abs(velocity.y)
    }
}

/// Keeps UIKit's paging and zoom state local to the visible presentation.
final class MediaViewerPagerController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate,
    UIGestureRecognizerDelegate {
    private let owner = UUID()
    private let imageLoader: MediaViewerImageLoader
    private let decodeImage: @Sendable (MediaViewerImageRequest, Data) async -> MediaViewerRendition?
    private let layout = UICollectionViewFlowLayout()
    private lazy var pager = MediaViewerCollectionView(frame: .zero, collectionViewLayout: layout)
    private lazy var dismissPan = UIPanGestureRecognizer(target: self, action: #selector(didDrag(_:)))
    private var model: MediaViewerPager?
    private var ids: [UUID] = []
    private var request: MediaViewerImageRequest?
    private var requestID: UUID?
    private var failed: MediaViewerImageRequest?
    private var paging: Paging?
    private var dismissal: Dismissal?
    private var displayedCells: Set<MediaViewerPageCell> = []

    private struct Paging {
        let currentID: UUID
        let isCurrent: () -> Bool
        let onAction: (MediaViewerAction) -> Void
        var isDecelerating = false
    }

    private struct Dismissal {
        let interaction: MediaViewerDismissal
        let isCurrent: () -> Bool
        let onEvent: (MediaViewerDismissal, MediaViewerDismissalEvent) -> Void
        var isFinishing = false
    }

    /// Holds one image's zoom and focal point during a refresh or cell replacement.
    private struct ViewportSnapshot {
        let viewerID: UUID
        let session: CollectionSession
        let assetID: UUID
        let resource: MediaResource
        let geometry: MediaViewerViewportGeometry
    }

    private var awaitsPageUpdate = false
    private var previousSize: CGSize = .zero
    private var needsPosition = true
    private var memoryWarning = false
    private var viewportSnapshot: ViewportSnapshot?

    init(
        imageLoader: MediaViewerImageLoader = .shared,
        decodeImage: @escaping @Sendable (MediaViewerImageRequest, Data) async -> MediaViewerRendition? = {
            $0.decode($1)
        },
    ) {
        self.imageLoader = imageLoader
        self.decodeImage = decodeImage
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func loadView() {
        view = pager
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        pager.backgroundColor = .clear
        pager.contentInsetAdjustmentBehavior = .never
        pager.isPagingEnabled = true
        pager.showsHorizontalScrollIndicator = false
        pager.isPrefetchingEnabled = false
        pager.alwaysBounceHorizontal = false
        pager.accessibilityIdentifier = "media-viewer.pager"
        pager.dataSource = self
        pager.delegate = self
        pager.register(MediaViewerPageCell.self, forCellWithReuseIdentifier: MediaViewerPageCell.identifier)
        pager.canBeginPaging = { [weak self] in self?.canBeginPaging == true }
        dismissPan.delegate = self
        dismissPan.maximumNumberOfTouches = 1
        pager.addGestureRecognizer(dismissPan)
        pager.panGestureRecognizer.require(toFail: dismissPan)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard pager.bounds.width > 0, pager.bounds.height > 0 else {
            return
        }

        if previousSize != pager.bounds.size {
            captureViewportSnapshotBeforeResize()
            previousSize = pager.bounds.size
            // The saved focal point is image-relative, so a bounds change alone does not invalidate it.
            invalidateInteractions()
            needsPosition = true
        }
        if layout.itemSize != pager.bounds.size {
            layout.itemSize = pager.bounds.size
            layout.invalidateLayout()
            needsPosition = true
        }
        guard needsPosition else {
            return
        }

        needsPosition = false
        pager.layoutIfNeeded()
        positionCurrentPage()
        if let model,
           let cell = currentCell,
           let currentRequest = cell.displayedRequest,
           restoreViewportSnapshot(on: cell, for: currentRequest, model: model) {
            updatePaging()
        }
        requestImage()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        if size != pager.bounds.size {
            prepareForViewportTransition(to: size)
        }
        super.viewWillTransition(to: size, with: coordinator)
    }

    /// Keeps the current image position while UIKit changes the collection size.
    func prepareForViewportTransition(to size: CGSize) {
        guard size.width > 0, size.height > 0 else {
            return
        }

        captureViewportSnapshotBeforeResize()
        invalidateInteractions()
        layout.itemSize = size
        layout.invalidateLayout()
        needsPosition = true
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        memoryWarning = true
        model?.client.gridImageCache?.invalidate()
        invalidateInteractions()
        viewportSnapshot = nil
        clearImages()
        currentCell?.showPlaceholder(loading: false)
    }

    func apply(_ model: MediaViewerPager) {
        let previous = self.model
        let tokenChanged = previous?.viewer.token != model.viewer.token
        let pagesChanged = ids != model.viewer.pageIDs
        let eligibilityChanged = previous?.resources != model.resources || previous?.readID != model.readID
            || previous?.isLoading != model.isLoading || previous?.isReadFailed != model.isReadFailed
        reconcileViewportSnapshot(from: previous, to: model, pagesChanged: pagesChanged)
        self.model = model
        loadViewIfNeeded()
        if previous == nil {
            dismissPan.isEnabled = true
            pager.panGestureRecognizer.isEnabled = true
        }
        if tokenChanged || pagesChanged || eligibilityChanged || (!model.isEditable && paging != nil) {
            awaitsPageUpdate = false
            invalidateInteractions()
        }
        if let transition = dismissal,
           transition.interaction.isCancelled || !transition
           .isCurrent() || (!model.isEditable && !transition.isFinishing) {
            cancelDismissal()
        }
        pager.isUserInteractionEnabled = model.isEditable

        if tokenChanged {
            memoryWarning = false
            clearImages()
            needsPosition = true
        } else {
            reconcileImages(with: model)
        }
        if pagesChanged {
            ids = model.viewer.pageIDs
            pager.reloadData()
            needsPosition = true
        }

        if let cell = currentCell, !cell.hasImage {
            cell.showPlaceholder(loading: !memoryWarning && failed == nil
                && (model.isLoading || model.resources[model.viewer.currentID] != nil))
        }
        if needsPosition {
            view.setNeedsLayout()
        } else {
            requestImage()
        }
        updatePaging()
    }

    func clear() {
        invalidateInteractions()
        model = nil
        viewportSnapshot = nil
        clearImages()
        displayedCells.removeAll()
        dismissPan.isEnabled = false
        pager.panGestureRecognizer.isEnabled = false
    }

    private func cancelRequest() {
        imageLoader.cancel(owner: owner)
        request = nil
        requestID = nil
    }

    private var visibleCells: Set<MediaViewerPageCell> {
        displayedCells.union(pager.visibleCells.compactMap { $0 as? MediaViewerPageCell })
    }

    private func clearImages() {
        cancelRequest()
        failed = nil
        for cell in visibleCells {
            cell.clear()
        }
    }

    private func reconcileViewportSnapshot(
        from previous: MediaViewerPager?,
        to next: MediaViewerPager,
        pagesChanged: Bool,
    ) {
        guard let previous,
              !previous.viewer.isConcealed, !next.viewer.isConcealed,
              previous.viewer.id == next.viewer.id,
              previous.viewer.entry.session == next.viewer.entry.session,
              previous.viewer.currentID == next.viewer.currentID,
              !pagesChanged
        else {
            viewportSnapshot = nil
            return
        }

        let assetID = next.viewer.currentID
        if next.isLoading || next.isReadFailed {
            if let snapshot = viewportSnapshot {
                guard snapshot.viewerID == next.viewer.id,
                      snapshot.session == next.viewer.entry.session,
                      next.client.collections.currentSession() == snapshot.session,
                      snapshot.assetID == assetID,
                      next.resources[assetID] == nil
                else {
                    viewportSnapshot = nil
                    return
                }

                return
            }

            guard !previous.isLoading, !previous.isReadFailed,
                  next.resources[assetID] == nil,
                  let cell = currentCell,
                  cell.assetID == assetID,
                  let snapshot = makeRefreshViewportSnapshot(from: cell, previous: previous, next: next)
            else {
                viewportSnapshot = nil
                return
            }

            viewportSnapshot = snapshot
            return
        }

        guard let snapshot = viewportSnapshot else {
            return
        }
        guard snapshot.viewerID == next.viewer.id,
              snapshot.session == next.viewer.entry.session,
              snapshot.assetID == assetID,
              next.resources[assetID] == snapshot.resource
        else {
            viewportSnapshot = nil
            return
        }
    }

    /// Captures geometry only when the displayed request is currently authorized.
    private func makeViewportSnapshot(
        from cell: MediaViewerPageCell,
        model: MediaViewerPager,
    ) -> ViewportSnapshot? {
        let assetID = model.viewer.currentID
        guard let resource = model.resources[assetID],
              let displayed = cell.displayedRequest,
              displayed.assetID == model.viewer.currentID,
              displayed.token == model.viewer.token,
              displayed.resource == resource,
              displayed.resourceGeneration == model.client.currentResourceLoadGeneration,
              model.permits(displayed)
        else {
            return nil
        }

        return makeViewportSnapshot(from: cell, viewer: model.viewer, resource: resource)
    }

    /// Preserves geometry from the displayed rendition across a same-session refresh.
    private func makeRefreshViewportSnapshot(
        from cell: MediaViewerPageCell,
        previous: MediaViewerPager,
        next: MediaViewerPager,
    ) -> ViewportSnapshot? {
        let assetID = previous.viewer.currentID
        guard !previous.viewer.isConcealed, !next.viewer.isConcealed,
              previous.viewer.id == next.viewer.id,
              previous.viewer.entry.session == next.viewer.entry.session,
              previous.viewer.currentID == next.viewer.currentID,
              next.client.collections.currentSession() == next.viewer.entry.session,
              let resource = previous.resources[assetID],
              let displayed = cell.displayedRequest,
              displayed.assetID == assetID,
              displayed.token == previous.viewer.token,
              displayed.resource == resource,
              displayed.resourceGeneration == previous.client.currentResourceLoadGeneration
        else {
            return nil
        }

        return makeViewportSnapshot(from: cell, viewer: previous.viewer, resource: resource)
    }

    private func makeViewportSnapshot(
        from cell: MediaViewerPageCell,
        viewer: MediaViewerState,
        resource: MediaResource,
    ) -> ViewportSnapshot? {
        guard !viewer.isConcealed,
              cell.hasImage,
              cell.assetID == viewer.currentID,
              let geometry = cell.captureViewportGeometry()
        else {
            return nil
        }

        return ViewportSnapshot(
            viewerID: viewer.id,
            session: viewer.entry.session,
            assetID: viewer.currentID,
            resource: resource,
            geometry: geometry,
        )
    }

    /// Saves the current page geometry before a resize can retire or reset its cell.
    private func captureViewportSnapshotBeforeResize() {
        guard viewportSnapshot == nil,
              let model,
              let cell = currentCell,
              let snapshot = makeViewportSnapshot(from: cell, model: model)
        else {
            return
        }

        viewportSnapshot = snapshot
    }

    private func restoreViewportSnapshot(
        on cell: MediaViewerPageCell,
        for request: MediaViewerImageRequest,
        model: MediaViewerPager,
    ) -> Bool {
        guard let snapshot = viewportSnapshot else {
            return false
        }
        guard snapshot.viewerID == model.viewer.id,
              snapshot.session == model.viewer.entry.session,
              snapshot.assetID == request.assetID,
              snapshot.resource == request.resource,
              model.resources[request.assetID] == request.resource,
              request.assetID == model.viewer.currentID,
              request.token == model.viewer.token,
              request.resourceGeneration == model.client.currentResourceLoadGeneration,
              model.permits(request),
              cell.assetID == request.assetID,
              !model.viewer.isConcealed
        else {
            viewportSnapshot = nil
            return false
        }
        guard cell.hasImage else {
            return false
        }

        cell.restoreViewportGeometry(snapshot.geometry)
        viewportSnapshot = nil
        return true
    }

    private func reconcileImages(with model: MediaViewerPager) {
        func isEligible(_ demand: MediaViewerImageRequest) -> Bool {
            model.resources[demand.assetID] == demand.resource && model.permits(demand)
        }
        if let request, !isEligible(request) {
            cancelRequest()
        }
        if let failed, !isEligible(failed) {
            self.failed = nil
        }
        for cell in visibleCells {
            guard let displayed = cell.displayedRequest, !isEligible(displayed) else {
                continue
            }

            cell.clear()
            cell.showPlaceholder(loading: model.isLoading || model.resources[displayed.assetID] != nil)
        }
    }

    private func positionCurrentPage() {
        guard let id = model?.viewer.currentID, let index = ids.firstIndex(of: id) else {
            return
        }

        pager.setContentOffset(CGPoint(x: CGFloat(index) * pager.bounds.width, y: 0), animated: false)
    }

    private var currentCell: MediaViewerPageCell? {
        guard let id = model?.viewer.currentID, let index = ids.firstIndex(of: id) else {
            return nil
        }

        return pager.cellForItem(at: IndexPath(item: index, section: 0)) as? MediaViewerPageCell
    }

    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int {
        ids.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath,
    ) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: MediaViewerPageCell.identifier,
            for: indexPath,
        ) as? MediaViewerPageCell else {
            preconditionFailure("Viewer page registration is missing")
        }

        let id = ids[indexPath.item]
        cell.configure(
            id: id,
            position: "\(indexPath.item + 1) of \(ids.count)",
            loading: model?.isLoading == true || model?.resources[id] != nil,
        )
        cell.onZoomChanged = { [weak self] in self?.updatePaging() }
        cell.onZoomSettled = { [weak self] in self?.requestImage() }
        cell.onRetry = { [weak self] in self?.retry() }
        return cell
    }

    func collectionView(_: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt _: IndexPath) {
        if let page = cell as? MediaViewerPageCell {
            displayedCells.insert(page)
        }
        Task { @MainActor [weak self] in self?.requestImage() }
    }

    func collectionView(_: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt _: IndexPath) {
        guard let page = cell as? MediaViewerPageCell else {
            return
        }

        let currentPageCell = currentCell
        if viewportSnapshot == nil,
           currentPageCell == nil || currentPageCell === page,
           let model,
           page.assetID == model.viewer.currentID,
           let snapshot = makeViewportSnapshot(from: page, model: model) {
            viewportSnapshot = snapshot
        }
        displayedCells.remove(page)
        page.clear()
    }

    func scrollViewWillBeginDragging(_: UIScrollView) {
        guard let model, canBeginPaging else {
            stopPaging()
            return
        }

        paging = Paging(
            currentID: model.viewer.currentID,
            isCurrent: model.isInteractionCurrent,
            onAction: model.onAction,
        )
    }

    private var canBeginPaging: Bool {
        model?.isEditable == true && model?.isInteractionCurrent() == true && dismissal == nil && !awaitsPageUpdate
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard paging?.isCurrent() == true,
              !needsPosition, scrollView.isTracking || scrollView.isDecelerating
        else {
            return
        }

        requestImage()
    }

    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
        guard paging?.isDecelerating == false else {
            return
        }

        if decelerate {
            paging?.isDecelerating = true
        } else {
            settle()
        }
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) {
        guard paging?.isDecelerating == true else {
            return
        }

        settle()
    }

    private func settle() {
        guard let interaction = paging else {
            return
        }

        paging = nil
        guard interaction.isCurrent(), pager.bounds.width > 0 else {
            positionCurrentPage()
            return
        }

        let index = Int((pager.contentOffset.x / pager.bounds.width).rounded())
        guard ids.indices.contains(index) else {
            return
        }

        let candidate = ids[index]
        if candidate != interaction.currentID {
            awaitsPageUpdate = true
            interaction.onAction(.pageSettled(candidate))
        } else {
            releasePreviews()
            requestImage()
        }
    }

    private func releasePreviews() {
        let currentID = model?.viewer.currentID
        for cell in visibleCells where cell.assetID != currentID {
            cell.clear()
            let hasResource = cell.assetID.flatMap { model?.resources[$0] } != nil
            cell.showPlaceholder(loading: model?.isLoading == true || hasResource)
        }
    }

    private func requestImage() {
        guard let model, !awaitsPageUpdate, !needsPosition, !memoryWarning,
              let cell = currentCell,
              cell.assetID == model.viewer.currentID
        else {
            return
        }

        if let resource = model.resources[model.viewer.currentID] {
            let next = makeRequest(
                id: model.viewer.currentID,
                resource: resource,
                cell: cell,
                preview: false,
                model: model,
            )
            if next != cell.displayedRequest, next != failed {
                releasePreviews()
                begin(next)
                return
            }
        }
        guard request == nil, paging?.isCurrent() == true,
              pager.isTracking || pager.isDecelerating
        else {
            return
        }

        let neighbor = pager.indexPathsForVisibleItems.sorted().first { path in
            ids.indices.contains(path.item) && ids[path.item] != model.viewer.currentID
        }
        guard let neighbor, let preview = pager.cellForItem(at: neighbor) as? MediaViewerPageCell,
              let id = preview.assetID, let resource = model.resources[id], !preview.hasImage
        else {
            return
        }

        let next = makeRequest(id: id, resource: resource, cell: preview, preview: true, model: model)
        if next != failed {
            begin(next)
        }
    }

    private func makeRequest(
        id: UUID,
        resource: MediaResource,
        cell: MediaViewerPageCell,
        preview: Bool,
        model: MediaViewerPager,
    ) -> MediaViewerImageRequest {
        let edge = max(cell.bounds.width, cell.bounds.height)
        let zoom = preview ? 1 : cell.zoomScale
        let pixels = min(32_768, max(1, Int((edge * cell.traitCollection.displayScale * zoom).rounded(.up))))
        return MediaViewerImageRequest(
            token: model.viewer.token,
            assetID: id,
            resource: resource,
            resourceGeneration: model.client.currentResourceLoadGeneration,
            maximumPixelSize: pixels,
            rasterBytes: preview
                ? MediaViewerImageRequest.previewRasterBytes
                : MediaViewerImageRequest.currentRasterBytes,
        )
    }

    private func begin(_ next: MediaViewerImageRequest) {
        guard next != request, let model, model.permits(next) else {
            return
        }

        let id = UUID()
        requestID = id
        request = next
        let client = model.client
        let decode = decodeImage
        imageLoader.request(owner: owner, canStart: { [weak self] in
            guard let self, requestID == id else {
                return false
            }
            guard self.model?.permits(next) == true else {
                request = nil
                requestID = nil
                return false
            }

            return true
        }) {
            try await next.load(using: client, decodeImage: decode)
        } deliver: { [weak self] rendition in
            self?.deliver(rendition, request: next, id: id)
        }
    }

    private func deliver(_ rendition: MediaViewerRendition?, request next: MediaViewerImageRequest, id: UUID) {
        guard requestID == id else {
            return
        }

        request = nil
        requestID = nil
        attach(rendition, for: next)
    }

    /// Attaches a rendition only while the current viewer authorizes its request.
    private func attach(_ rendition: MediaViewerRendition?, for next: MediaViewerImageRequest) {
        guard let model,
              model.resources[next.assetID] == next.resource, model.permits(next),
              let index = ids.firstIndex(of: next.assetID),
              let cell = pager.cellForItem(at: IndexPath(item: index, section: 0)) as? MediaViewerPageCell,
              cell.assetID == next.assetID
        else {
            return
        }

        if let rendition {
            cell.show(image: rendition.image, for: next)
            if model.viewer.currentID == next.assetID,
               restoreViewportSnapshot(on: cell, for: next, model: model) {
                updatePaging()
                requestImage()
            }
            if model.viewer.currentID == next.assetID {
                model.onDimensions(next.resource, CGSize(width: rendition.sourceWidth, height: rendition.sourceHeight))
            }
        } else {
            failed = next
            if !cell.hasImage {
                cell.showPlaceholder(loading: false)
            }
        }
    }

    private func retry() {
        failed = nil
        memoryWarning = false
        guard let model else {
            return
        }

        if model.resources[model.viewer.currentID] != nil {
            requestImage()
        } else {
            model.onAction(.retryTapped)
        }
    }

    private func updatePaging() {
        pager.allowsHorizontalPaging = currentCell?.isAtFit != false
        if !pager.allowsHorizontalPaging {
            cancelDismissal()
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        canBeginDismissal(
            isDismissGesture: gestureRecognizer === dismissPan,
            velocity: dismissPan.velocity(in: pager),
        )
    }

    /// Checks dismissal admission against the mounted Viewer state and one velocity sample.
    func canBeginDismissal(isDismissGesture: Bool, velocity: CGPoint) -> Bool {
        MediaViewerDismissalPolicy.shouldBegin(
            isDismissGesture: isDismissGesture,
            isEditable: model?.isEditable == true,
            isAtFit: currentCell?.isAtFit == true,
            hasCurrentAuthority: model?.isInteractionCurrent() == true,
            isDecelerating: pager.isDecelerating,
            awaitsPageUpdate: awaitsPageUpdate,
            velocity: velocity,
        )
    }

    /// Forwards the installed pan recognizer's sample to the shared transition handler.
    @objc
    func didDrag(_ gesture: UIPanGestureRecognizer) {
        handleDismissalGesture(
            gesture.state,
            translation: gesture.translation(in: pager),
            velocity: gesture.velocity(in: pager),
        )
    }

    /// Applies one admitted pan sample to the mounted Viewer.
    ///
    /// The recognizer and hosted test share this path. The test supplies controlled samples instead of
    /// injecting UIKit touch events.
    func handleDismissalGesture(_ state: UIGestureRecognizer.State, translation: CGPoint, velocity: CGPoint) {
        let distance = max(0, translation.y)
        switch state {
        case .began:
            beginDismissal()
        case .changed:
            moveDismissal(distance)
        case .ended:
            finishDismissal(MediaViewerDismissalPolicy.shouldDismiss(
                translationY: distance,
                viewportHeight: pager.bounds.height,
                verticalVelocity: velocity.y,
            ))
        default:
            cancelDismissal()
        }
    }

    func beginDismissal() {
        guard let model, model.isEditable, model.isInteractionCurrent(), paging == nil, dismissal == nil else {
            return
        }

        let transition = Dismissal(
            interaction: MediaViewerDismissal(),
            isCurrent: model.isInteractionCurrent,
            onEvent: model.onDismissal,
        )
        dismissal = transition
        transition.onEvent(transition.interaction, .moved(0))
    }

    func moveDismissal(_ distance: CGFloat) {
        guard let dismissal, !dismissal.isFinishing, dismissal.isCurrent() else {
            return
        }

        dismissal.onEvent(dismissal.interaction, .moved(distance))
    }

    func finishDismissal(_ shouldDismiss: Bool) {
        guard let dismissal, !dismissal.isFinishing else {
            return
        }
        guard shouldDismiss, dismissal.isCurrent() else {
            cancelDismissal()
            return
        }

        self.dismissal?.isFinishing = true
        dismissal.onEvent(dismissal.interaction, .finished)
    }

    private func cancelDismissal() {
        guard let dismissal else {
            return
        }

        self.dismissal = nil
        dismissal.interaction.isCancelled = true
        dismissal.onEvent(dismissal.interaction, .cancelled)
        dismissPan.isEnabled = false
        dismissPan.isEnabled = true
    }

    /// Clears the originating callbacks before UIKit emits any cancellation callbacks.
    private func invalidateInteractions() {
        cancelDismissal()
        guard paging != nil else {
            return
        }

        stopPaging()
    }

    private func stopPaging() {
        paging = nil
        pager.panGestureRecognizer.isEnabled = false
        pager.stopScrollingAndZooming()
        positionCurrentPage()
        pager.panGestureRecognizer.isEnabled = true
    }
}

private final class MediaViewerCollectionView: UICollectionView {
    var allowsHorizontalPaging = true
    var canBeginPaging: () -> Bool = { false }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }

        let velocity = panGestureRecognizer.velocity(in: self)
        return MediaViewerPagingPolicy.shouldBegin(
            allowsHorizontalPaging: allowsHorizontalPaging,
            canBeginPaging: canBeginPaging(),
            velocity: velocity,
        )
            && super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}
