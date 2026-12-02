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
        scroll.zoomScale <= 1.001 && !scroll.isZooming
    }

    var hasImage: Bool {
        imageView.image != nil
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

    override func layoutSubviews() {
        super.layoutSubviews()
        guard scroll.frame.size != contentView.bounds.size else {
            return
        }

        scroll.frame = contentView.bounds
        scroll.setZoomScale(1, animated: false)
        imageView.frame = scroll.bounds
        scroll.contentSize = imageView.bounds.size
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
        imageView.image = nil
        imageView.layer.contents = nil
        imageView.isHidden = true
        scroll.stopScrollingAndZooming()
        scroll.setZoomScale(1, animated: false)
        scroll.contentOffset = .zero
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
        scrollView.panGestureRecognizer.isEnabled = scrollView.zoomScale > 1.001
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
        if scroll.zoomScale > 1.001 {
            scroll.setZoomScale(1, animated: animated)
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
