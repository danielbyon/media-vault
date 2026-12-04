//
//  MediaViewerPageCell.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import UIKit
import UIUtilities

/// Stores fit-relative magnification and normalized image coordinates without retaining image pixels.
struct MediaViewerViewportGeometry: Equatable {
    /// Zoom relative to the cell's minimum fit scale.
    let zoomMultiplier: CGFloat

    /// Image position at the viewport center, normalized to visible image content.
    let normalizedFocalPoint: CGPoint
}

/// Owns the single decoded image displayed by a reusable pager cell.
final class MediaViewerPageCell: UICollectionViewCell, UIScrollViewDelegate {
    static let identifier = "MediaViewerPageCell"

    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let placeholder = UIStackView()
    private let status = UILabel()
    private let retry = UIButton(type: .system)
    private(set) var assetID: UUID?
    private(set) var displayedRequest: MediaViewerImageRequest?
    var onZoomChanged: (() -> Void)?
    var onZoomSettled: (() -> Void)?
    var onRetry: (() -> Void)?

    var zoomScale: CGFloat {
        scroll.zoomScale
    }

    var isAtFit: Bool {
        scroll.zoomScale <= scroll.minimumZoomScale + 0.001 && !scroll.isZooming
    }

    var hasImage: Bool {
        imageView.image != nil
    }

    /// Captures fit-relative magnification and the image point under the viewport center.
    func captureViewportGeometry() -> MediaViewerViewportGeometry? {
        guard hasImage, scroll.bounds.width > 0, scroll.bounds.height > 0,
              imageView.bounds.width > 0, imageView.bounds.height > 0,
              scroll.minimumZoomScale.isFinite,
              scroll.minimumZoomScale > 0,
              scroll.zoomScale.isFinite,
              scroll.zoomScale >= scroll.minimumZoomScale,
              scroll.zoomScale <= scroll.maximumZoomScale
        else {
            return nil
        }

        let focalPoint = imageView.convert(
            CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY),
            from: scroll,
        )
        guard let imageContentRect = aspectFitImageContentRect() else {
            return nil
        }

        let normalizedX = (focalPoint.x - imageContentRect.minX) / imageContentRect.width
        let normalizedY = (focalPoint.y - imageContentRect.minY) / imageContentRect.height
        guard normalizedX.isFinite, normalizedY.isFinite else {
            return nil
        }

        let zoomMultiplier = scroll.zoomScale / scroll.minimumZoomScale
        guard zoomMultiplier.isFinite else {
            return nil
        }

        return MediaViewerViewportGeometry(
            zoomMultiplier: zoomMultiplier,
            normalizedFocalPoint: CGPoint(
                x: min(max(normalizedX, 0), 1),
                y: min(max(normalizedY, 0), 1),
            ),
        )
    }

    /// Restores captured geometry when an authorized image is available.
    func restoreViewportGeometry(_ geometry: MediaViewerViewportGeometry) {
        guard hasImage, scroll.bounds.width > 0, scroll.bounds.height > 0,
              imageView.bounds.width > 0, imageView.bounds.height > 0,
              geometry.zoomMultiplier.isFinite,
              geometry.normalizedFocalPoint.x.isFinite,
              geometry.normalizedFocalPoint.y.isFinite
        else {
            return
        }

        let minimumZoomScale = scroll.minimumZoomScale
        let maximumZoomScale = scroll.maximumZoomScale
        guard minimumZoomScale.isFinite, minimumZoomScale > 0,
              maximumZoomScale.isFinite, maximumZoomScale >= minimumZoomScale
        else {
            return
        }
        guard let imageContentRect = aspectFitImageContentRect() else {
            return
        }

        let maximumZoomMultiplier = maximumZoomScale / minimumZoomScale
        let restoredZoomMultiplier = min(max(geometry.zoomMultiplier, 1), maximumZoomMultiplier)
        let restoredZoomScale = restoredZoomMultiplier * minimumZoomScale
        let focalPoint = CGPoint(
            x: imageContentRect.minX
                + min(max(geometry.normalizedFocalPoint.x, 0), 1) * imageContentRect.width,
            y: imageContentRect.minY
                + min(max(geometry.normalizedFocalPoint.y, 0), 1) * imageContentRect.height,
        )
        scroll.setZoomScale(restoredZoomScale, animated: false)
        let viewportPoint = imageView.convert(focalPoint, to: scroll)
        let currentOffset = scroll.contentOffset
        let insets = scroll.adjustedContentInset
        let minimumOffsetX = -insets.left
        let minimumOffsetY = -insets.top
        let maximumOffsetX = max(
            minimumOffsetX,
            scroll.contentSize.width - scroll.bounds.width + insets.right,
        )
        let maximumOffsetY = max(
            minimumOffsetY,
            scroll.contentSize.height - scroll.bounds.height + insets.bottom,
        )
        let requestedOffsetX = currentOffset.x + viewportPoint.x - scroll.bounds.midX
        let requestedOffsetY = currentOffset.y + viewportPoint.y - scroll.bounds.midY
        scroll.setContentOffset(CGPoint(
            x: min(max(requestedOffsetX, minimumOffsetX), maximumOffsetX),
            y: min(max(requestedOffsetY, minimumOffsetY), maximumOffsetY),
        ), animated: false)
        scroll.panGestureRecognizer.isEnabled = scroll.zoomScale > minimumZoomScale + 0.001
        onZoomChanged?()
    }

    /// Returns the visible image rectangle after `.scaleAspectFit` letterboxing.
    ///
    /// Focal points use this rectangle so a resize preserves the same image location.
    private func aspectFitImageContentRect() -> CGRect? {
        guard let image = imageView.image else {
            return nil
        }

        let bounds = imageView.bounds
        let imageSize = image.size
        guard bounds.width.isFinite, bounds.height.isFinite,
              imageSize.width.isFinite, imageSize.height.isFinite,
              bounds.width > 0, bounds.height > 0,
              imageSize.width > 0, imageSize.height > 0
        else {
            return nil
        }

        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let contentSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        guard contentSize.width.isFinite, contentSize.height.isFinite,
              contentSize.width > 0, contentSize.height > 0
        else {
            return nil
        }

        return CGRect(
            x: bounds.midX - contentSize.width / 2,
            y: bounds.midY - contentSize.height / 2,
            width: contentSize.width,
            height: contentSize.height,
        )
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.panGestureRecognizer.isEnabled = false
        imageView.contentMode = .scaleAspectFit
        imageView.accessibilityIdentifier = "media-viewer.image"
        imageView.accessibilityLabel = "Photo"
        imageView.isAccessibilityElement = true
        scroll.addSubview(imageView)
        contentView.addSubview(scroll)

        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        tap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(tap)
        imageView.accessibilityCustomActions = [UIAccessibilityCustomAction(
            name: "Toggle Zoom",
            actionHandler: { [weak self] _ in
                guard let self, hasImage else {
                    return false
                }

                toggleCenteredZoom()
                return true
            },
        )]

        placeholder.axis = .vertical
        placeholder.alignment = .center
        placeholder.spacing = 10
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        status.textColor = .white
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        retry.setTitle("Retry", for: .normal)
        retry.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        placeholder.addArrangedSubview(status)
        placeholder.addArrangedSubview(retry)
        contentView.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    /// Recomputes fit geometry while preserving magnification and the visible image point.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard scroll.frame.size != contentView.bounds.size else {
            return
        }

        let viewportGeometry = isAtFit ? nil : captureViewportGeometry()
        scroll.setZoomScale(scroll.minimumZoomScale, animated: false)
        scroll.frame = contentView.bounds
        imageView.frame = scroll.bounds
        scroll.contentSize = imageView.bounds.size
        if let viewportGeometry {
            restoreViewportGeometry(viewportGeometry)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clear()
        assetID = nil
        onZoomChanged = nil
        onZoomSettled = nil
        onRetry = nil
    }

    func configure(id: UUID, position: String, loading: Bool) {
        assetID = id
        imageView.accessibilityValue = position
        clear()
        showPlaceholder(loading: loading)
    }

    func showPlaceholder(loading: Bool) {
        placeholder.isHidden = false
        status.text = loading ? "Loading photo…" : "Photo unavailable"
        retry.isHidden = loading
    }

    func show(image: CGImage, for request: MediaViewerImageRequest) {
        guard assetID == request.assetID else {
            return
        }

        displayedRequest = request
        imageView.image = UIImage(cgImage: image)
        imageView.isHidden = false
        placeholder.isHidden = true
        scroll.pinchGestureRecognizer?.isEnabled = true
    }

    func clear() {
        displayedRequest = nil
        scroll.stopScrollingAndZooming()
        scroll.setZoomScale(1, animated: false)
        scroll.contentOffset = .zero
        imageView.image = nil
        imageView.layer.contents = nil
        imageView.isHidden = true
        scroll.pinchGestureRecognizer?.isEnabled = false
        showPlaceholder(loading: true)
    }

    /// Toggles between fit and 2× around the center of the image.
    func toggleCenteredZoom() {
        guard hasImage else {
            return
        }

        toggleZoom(at: CGPoint(x: imageView.bounds.midX, y: imageView.bounds.midY))
    }

    func viewForZooming(in _: UIScrollView) -> UIView? {
        hasImage ? imageView : nil
    }

    func scrollViewWillBeginZooming(_: UIScrollView, with _: UIView?) {
        onZoomChanged?()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        scrollView.panGestureRecognizer.isEnabled = scrollView.zoomScale > scrollView.minimumZoomScale + 0.001
        onZoomChanged?()
    }

    func scrollViewDidEndZooming(_: UIScrollView, with _: UIView?, atScale _: CGFloat) {
        onZoomChanged?()
        if hasImage {
            onZoomSettled?()
        }
    }

    @objc
    private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        if hasImage {
            toggleZoom(at: recognizer.location(in: imageView))
        }
    }

    private func toggleZoom(at point: CGPoint) {
        let animated = !UIAccessibility.isReduceMotionEnabled
        if scroll.zoomScale > scroll.minimumZoomScale + 0.001 {
            scroll.setZoomScale(scroll.minimumZoomScale, animated: animated)
        } else {
            let size = CGSize(width: scroll.bounds.width / 2, height: scroll.bounds.height / 2)
            scroll.zoom(to: CGRect(
                x: point.x - size.width / 2,
                y: point.y - size.height / 2,
                width: size.width,
                height: size.height,
            ), animated: animated)
        }
        if !animated {
            onZoomSettled?()
        }
    }

    @objc
    private func retryTapped() {
        onRetry?()
    }
}
