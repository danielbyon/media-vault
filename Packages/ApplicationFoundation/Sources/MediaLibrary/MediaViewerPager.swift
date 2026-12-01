//
//  MediaViewerPager.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import Foundation
import ObjectiveC
import SwiftUI
import UIKit

struct MediaViewerPager: UIViewControllerRepresentable {
    let viewer: MediaViewerState
    let client: MediaLibraryClient
    let resources: [UUID: MediaResource]
    let isLoading: Bool
    let isEditable: Bool
    let permits: (MediaViewerImageRequest) -> Bool
    let onAction: (MediaViewerAction) -> Void
    let onDrag: (CGFloat) -> Void
    let onDragCompleted: (Bool) -> Void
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

/// Keeps UIKit's paging and zoom state local to the visible presentation.
final class MediaViewerPagerController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate,
    UIGestureRecognizerDelegate {
    private let owner = UUID()
    private let layout = UICollectionViewFlowLayout()
    private lazy var pager = MediaViewerCollectionView(frame: .zero, collectionViewLayout: layout)
    private lazy var dismissPan = UIPanGestureRecognizer(target: self, action: #selector(didDrag(_:)))
    private var model: MediaViewerPager?
    private var ids: [UUID] = []
    private var request: MediaViewerImageRequest?
    private var requestID: UUID?
    private var failed: MediaViewerImageRequest?
    private var currentRaster: MediaViewerImageRequest?
    private var isDraggingToDismiss = false
    private var awaitsPageUpdate = false
    private var previousSize: CGSize = .zero
    private var needsPosition = true
    private var memoryWarning = false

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
            previousSize = pager.bounds.size
            layout.itemSize = previousSize
            layout.invalidateLayout()
            cancelDismissal()
            needsPosition = true
        }
        guard needsPosition else {
            return
        }

        needsPosition = false
        pager.layoutIfNeeded()
        positionCurrentPage()
        requestImage()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        memoryWarning = true
        model?.client.gridImageCache?.invalidate()
        clearImages()
        currentCell?.showPlaceholder(loading: false)
    }

    func apply(_ model: MediaViewerPager) {
        let previous = self.model
        self.model = model
        loadViewIfNeeded()
        pager.isUserInteractionEnabled = model.isEditable
        if !model.isEditable {
            cancelDismissal()
        }

        if previous?.viewer.token != model.viewer.token {
            memoryWarning = false
            awaitsPageUpdate = false
            clearImages()
            needsPosition = true
        } else if previous?.resources[model.viewer.currentID] != model.resources[model.viewer.currentID] {
            clearImages()
        }

        if ids != model.viewer.pageIDs {
            ids = model.viewer.pageIDs
            pager.reloadData()
            needsPosition = true
        }

        if let cell = currentCell, currentRaster == nil {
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
        model = nil
        clearImages()
        dismissPan.isEnabled = false
        pager.panGestureRecognizer.isEnabled = false
    }

    private func clearImages() {
        MediaViewerImageLoader.shared.cancel(owner: owner)
        request = nil
        requestID = nil
        currentRaster = nil
        failed = nil
        for cell in pager.visibleCells.compactMap({ $0 as? MediaViewerPageCell }) {
            cell.clear()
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

    func collectionView(_: UICollectionView, willDisplay _: UICollectionViewCell, forItemAt _: IndexPath) {
        Task { @MainActor [weak self] in self?.requestImage() }
    }

    func collectionView(_: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt _: IndexPath) {
        (cell as? MediaViewerPageCell)?.clear()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !needsPosition, scrollView.isTracking || scrollView.isDecelerating else {
            return
        }

        requestImage()
    }

    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            settle()
        }
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) {
        settle()
    }

    private func settle() {
        guard let model, pager.bounds.width > 0 else {
            return
        }

        let index = Int((pager.contentOffset.x / pager.bounds.width).rounded())
        guard ids.indices.contains(index) else {
            return
        }

        let candidate = ids[index]
        if candidate != model.viewer.currentID {
            awaitsPageUpdate = true
            model.onAction(.pageSettled(candidate))
        } else {
            releasePreviews()
            requestImage()
        }
    }

    private func releasePreviews() {
        let currentID = model?.viewer.currentID
        for case let cell as MediaViewerPageCell in pager.visibleCells where cell.assetID != currentID {
            cell.clear()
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
            if next != currentRaster, next != failed {
                releasePreviews()
                begin(next)
                return
            }
        }
        guard request == nil, pager.isTracking || pager.isDecelerating else {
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
        MediaViewerImageLoader.shared.request(owner: owner, canStart: { [weak self] in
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
            try await next.load(using: client)
        } deliver: { [weak self] rendition in
            self?.deliver(rendition, request: next, id: id)
        }
    }

    private func deliver(_ rendition: MediaViewerRendition?, request next: MediaViewerImageRequest, id: UUID) {
        guard requestID == id, let model else {
            return
        }

        request = nil
        requestID = nil
        guard model.permits(next), let index = ids.firstIndex(of: next.assetID),
              let cell = pager.cellForItem(at: IndexPath(item: index, section: 0)) as? MediaViewerPageCell,
              cell.assetID == next.assetID
        else {
            return
        }

        if let rendition {
            cell.show(image: rendition.image)
            if model.viewer.currentID == next.assetID {
                currentRaster = next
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
        guard gestureRecognizer === dismissPan, model?.isEditable == true, currentCell?.isAtFit == true,
              !pager.isDecelerating, !awaitsPageUpdate
        else {
            return false
        }

        let velocity = dismissPan.velocity(in: pager)
        return velocity.y > abs(velocity.x)
    }

    @objc
    private func didDrag(_ gesture: UIPanGestureRecognizer) {
        guard let model else {
            return
        }

        let distance = max(0, gesture.translation(in: pager).y)
        switch gesture.state {
        case .began:
            isDraggingToDismiss = true
        case .changed:
            if isDraggingToDismiss {
                model.onDrag(distance)
            }
        case .ended:
            guard isDraggingToDismiss else {
                return
            }

            let fraction = distance / max(pager.bounds.height, 1)
            let velocity = gesture.velocity(in: pager).y
            isDraggingToDismiss = false
            model.onDragCompleted(fraction >= 0.25 || (fraction >= 0.10 && velocity >= 700))
        default:
            cancelDismissal()
        }
    }

    private func cancelDismissal() {
        guard isDraggingToDismiss else {
            return
        }

        isDraggingToDismiss = false
        model?.onDragCompleted(false)
    }
}

private final class MediaViewerCollectionView: UICollectionView {
    var allowsHorizontalPaging = true

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }

        let velocity = panGestureRecognizer.velocity(in: self)
        return allowsHorizontalPaging && abs(velocity.x) >= abs(velocity.y)
            && super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}
