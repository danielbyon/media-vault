//
//  MediaGridCollectionView.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import Foundation
import ObjectiveC
import QuartzCore
import SwiftUI
import UIKit

/// During dismissal, the backdrop can retain eligible pixels without starting new grid work.
enum MediaGridImageVisibility {
    case active
    case backdrop
    case concealed
}

struct MediaGridViewerAccess {
    let open: (MediaGridScrollAnchor) -> Void
    let returnAnchor: MediaGridScrollAnchor?
    let didRestore: () -> Void
    let images: MediaGridImageVisibility
}

struct MediaGridCollectionView: UIViewRepresentable {
    let sections: [MediaGridSection]
    let density: MediaGridDensity
    let focusedAssetID: UUID?
    let selectedAssetIDs: Set<UUID>
    let selectionEnabled: Bool
    let imagePipeline: MediaGridImagePipeline
    let isAssetEligible: @MainActor (UUID, MediaResource) -> Bool
    let onAssetTapped: (MediaAsset) -> Void
    let onDensityChanged: (MediaGridDensity) -> Void
    var viewerAccess: MediaGridViewerAccess?

    func makeCoordinator() -> Coordinator {
        Coordinator(imagePipeline: imagePipeline)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.minimumLineSpacing = 2
        layout.minimumInteritemSpacing = 2
        layout.sectionInset = UIEdgeInsets(top: 2, left: 2, bottom: 8, right: 2)
        layout.headerReferenceSize = CGSize(width: 1, height: 28)

        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.contentInsetAdjustmentBehavior = .automatic
        collectionView.register(MediaGridCell.self, forCellWithReuseIdentifier: MediaGridCell.reuseIdentifier)
        collectionView.register(
            MediaGridSectionHeader.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: MediaGridSectionHeader.reuseIdentifier,
        )
        context.coordinator.install(on: collectionView)
        context.coordinator.update(
            sections: sections,
            density: density,
            focusedAssetID: focusedAssetID,
            selectedAssetIDs: selectedAssetIDs,
            selectionEnabled: selectionEnabled,
            isAssetEligible: isAssetEligible,
            onAssetTapped: onAssetTapped,
            onDensityChanged: onDensityChanged,
            in: collectionView,
            viewerAccess: viewerAccess,
        )
        return collectionView
    }

    func updateUIView(_ collectionView: UICollectionView, context: Context) {
        context.coordinator.update(
            sections: sections,
            density: density,
            focusedAssetID: focusedAssetID,
            selectedAssetIDs: selectedAssetIDs,
            selectionEnabled: selectionEnabled,
            isAssetEligible: isAssetEligible,
            onAssetTapped: onAssetTapped,
            onDensityChanged: onDensityChanged,
            in: collectionView,
            viewerAccess: viewerAccess,
        )
    }

    static func dismantleUIView(_ collectionView: UICollectionView, coordinator: Coordinator) {
        coordinator.cancelAll(in: collectionView)
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching,
        UICollectionViewDelegateFlowLayout {
        private let imagePipeline: MediaGridImagePipeline
        private var dataSource: UICollectionViewDiffableDataSource<Int, UUID>?
        private var sections: [MediaGridSection] = []
        private var assetsByID: [UUID: MediaAsset] = [:]
        private var density: MediaGridDensity = .medium
        private var focusedAssetID: UUID?
        private var selectedAssetIDs: Set<UUID> = []
        private var selectionEnabled = false
        private var isAssetEligible: (@MainActor (UUID, MediaResource) -> Bool)?
        private var onAssetTapped: ((MediaAsset) -> Void)?
        private var onDensityChanged: ((MediaGridDensity) -> Void)?
        private var prefetchTasks: [UUID: Task<Void, Never>] = [:]
        private var pinchGesture: UIPinchGestureRecognizer?
        private var viewerAccess: MediaGridViewerAccess?
        private var images: MediaGridImageVisibility {
            viewerAccess?.images ?? .active
        }

        private var snapshotVersion: UInt64 = 0

        /// Counts each prefetch until its image request exits, including after cancellation.
        var outstandingPrefetchCount: Int {
            prefetchTasks.count
        }

        init(imagePipeline: MediaGridImagePipeline) {
            self.imagePipeline = imagePipeline
        }

        func install(on collectionView: UICollectionView) {
            collectionView.delegate = self
            collectionView.prefetchDataSource = self
            let installedDataSource = UICollectionViewDiffableDataSource<Int, UUID>(collectionView: collectionView) {
                [weak self] collectionView, indexPath, assetID in
                guard let self, let asset = assetsByID[assetID] else {
                    return nil
                }
                guard let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: MediaGridCell.reuseIdentifier,
                    for: indexPath,
                ) as? MediaGridCell else {
                    return nil
                }

                let width = itemWidth(in: collectionView)
                cell.configure(
                    asset: asset,
                    maximumPixelSize: Int((width * collectionView.traitCollection.displayScale).rounded(.up)),
                    imagePipeline: imagePipeline,
                    isFocused: assetID == focusedAssetID,
                    isSelected: selectedAssetIDs.contains(assetID),
                    selectionEnabled: selectionEnabled,
                    images: images,
                    isAssetEligible: { [weak self] requestedAssetID, resource in
                        self?.isCurrentlyEligible(assetID: requestedAssetID, resource: resource) == true
                    },
                )
                return cell
            }
            installedDataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
                guard kind == UICollectionView.elementKindSectionHeader,
                      let self,
                      sections.indices.contains(indexPath.section)
                else {
                    return nil
                }
                guard let header = collectionView.dequeueReusableSupplementaryView(
                    ofKind: kind,
                    withReuseIdentifier: MediaGridSectionHeader.reuseIdentifier,
                    for: indexPath,
                ) as? MediaGridSectionHeader else {
                    return nil
                }

                header.configure(title: sections[indexPath.section].title)
                return header
            }
            dataSource = installedDataSource

            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(didPinch(_:)))
            pinch.cancelsTouchesInView = false
            collectionView.addGestureRecognizer(pinch)
            pinchGesture = pinch
        }

        func update(
            sections: [MediaGridSection],
            density: MediaGridDensity,
            focusedAssetID: UUID?,
            selectedAssetIDs: Set<UUID>,
            selectionEnabled: Bool,
            isAssetEligible: @escaping @MainActor (UUID, MediaResource) -> Bool,
            onAssetTapped: @escaping (MediaAsset) -> Void,
            onDensityChanged: @escaping (MediaGridDensity) -> Void,
            in collectionView: UICollectionView,
            viewerAccess: MediaGridViewerAccess? = nil,
        ) {
            let anchor = captureAnchor(in: collectionView)
            let sectionsChanged = self.sections != sections
            let densityChanged = self.density != density
            self.sections = sections
            assetsByID = Dictionary(uniqueKeysWithValues: sections.flatMap(\.assets).map { ($0.id, $0) })
            self.density = density
            self.focusedAssetID = focusedAssetID
            self.selectedAssetIDs = selectedAssetIDs
            self.selectionEnabled = selectionEnabled
            self.isAssetEligible = isAssetEligible
            self.onAssetTapped = onAssetTapped
            self.onDensityChanged = onDensityChanged
            self.viewerAccess = viewerAccess
            let returnAnchor = viewerAccess?.returnAnchor
            if images != .active {
                for task in prefetchTasks.values {
                    task.cancel()
                }
            }
            cancelIneligiblePrefetches()
            refreshVisibleCells(in: collectionView)

            guard sectionsChanged || densityChanged || returnAnchor != nil else {
                return
            }

            snapshotVersion &+= 1
            let version = snapshotVersion
            let restorePosition = { [weak self, weak collectionView] in
                guard let self, let collectionView, snapshotVersion == version else {
                    return
                }

                collectionView.layoutIfNeeded()
                restore(returnAnchor ?? anchor, in: collectionView, fallBackToFirst: returnAnchor != nil)
                if returnAnchor != nil, let viewerAccess {
                    Task { @MainActor in viewerAccess.didRestore() }
                }
            }

            (collectionView.collectionViewLayout as? UICollectionViewFlowLayout)?.invalidateLayout()
            guard sectionsChanged else {
                restorePosition()
                return
            }
            guard let dataSource else {
                return
            }

            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            for (sectionIndex, section) in sections.enumerated() {
                snapshot.appendSections([sectionIndex])
                snapshot.appendItems(section.assets.map(\.id), toSection: sectionIndex)
            }
            snapshot.reconfigureItems(snapshot.itemIdentifiers)
            dataSource.apply(snapshot, animatingDifferences: false, completion: restorePosition)
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard let dataSource,
                  let assetID = dataSource.itemIdentifier(for: indexPath),
                  let asset = assetsByID[assetID]
            else {
                return
            }

            if !selectionEnabled, let viewerAccess, images == .active,
               let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame {
                viewerAccess.open(.init(
                    assetID: assetID,
                    screenY: frame.minY - collectionView.contentOffset.y,
                    orderedIDs: dataSource.snapshot().itemIdentifiers,
                ))
                return
            }
            guard images == .active else {
                return
            }

            onAssetTapped?(asset)
            refreshVisibleCells(in: collectionView)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            layout _: UICollectionViewLayout,
            sizeForItemAt _: IndexPath,
        ) -> CGSize {
            let width = itemWidth(in: collectionView)
            return CGSize(width: width, height: width)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            layout _: UICollectionViewLayout,
            referenceSizeForHeaderInSection section: Int,
        ) -> CGSize {
            guard sections.indices.contains(section), !sections[section].title.isEmpty else {
                return .zero
            }

            return CGSize(width: collectionView.bounds.width, height: 28)
        }

        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            guard images == .active else {
                return
            }
            guard let dataSource else {
                return
            }

            let movingDown = collectionView.panGestureRecognizer.translation(in: collectionView).y <= 0
            let rowHeight = itemWidth(in: collectionView) + 2
            let visibleEdge = movingDown ? collectionView.bounds.maxY : collectionView.bounds.minY
            let range = movingDown
                ? visibleEdge ... visibleEdge + rowHeight * 2
                : visibleEdge - rowHeight * 2 ... visibleEdge
            let ordered = indexPaths.compactMap { indexPath -> (UUID, CGFloat)? in
                guard let attributes = collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath),
                      let assetID = dataSource.itemIdentifier(for: indexPath),
                      range.overlaps(attributes.frame.minY ... attributes.frame.maxY)
                else {
                    return nil
                }

                let distance = movingDown
                    ? max(0, attributes.frame.minY - visibleEdge)
                    : max(0, visibleEdge - attributes.frame.maxY)
                return (assetID, distance)
            }
            .sorted { $0.1 < $1.1 }

            for (assetID, _) in ordered where prefetchTasks[assetID] == nil {
                guard prefetchTasks.count < 32,
                      let asset = assetsByID[assetID],
                      let resource = asset.resources.first
                else {
                    break
                }

                let pixelSize = Int((itemWidth(in: collectionView) * collectionView.traitCollection.displayScale)
                    .rounded(.up))
                prefetchTasks[assetID] = Task { [weak self, imagePipeline] in
                    _ = await imagePipeline.image(for: resource, maximumPixelSize: pixelSize)
                    self?.prefetchTasks[assetID] = nil
                }
            }
        }

        func collectionView(_: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            guard let dataSource else {
                return
            }

            for indexPath in indexPaths {
                guard let assetID = dataSource.itemIdentifier(for: indexPath) else {
                    continue
                }

                prefetchTasks[assetID]?.cancel()
            }
        }

        func cancelAll(in collectionView: UICollectionView) {
            for task in prefetchTasks.values {
                task.cancel()
            }
            for cell in collectionView.visibleCells.compactMap({ $0 as? MediaGridCell }) {
                cell.clearImage()
            }
        }

        @objc
        private func didPinch(_ recognizer: UIPinchGestureRecognizer) {
            handlePinch(state: recognizer.state, scale: recognizer.scale)
        }

        func handlePinch(state: UIGestureRecognizer.State, scale: CGFloat) {
            guard state == .ended, let next = density.adjacent(forPinchScale: scale) else {
                return
            }

            onDensityChanged?(next)
        }

        private func itemWidth(in collectionView: UICollectionView) -> CGFloat {
            let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout
            let inset = layout?.sectionInset ?? .zero
            let availableWidth = collectionView.bounds.width
                - collectionView.adjustedContentInset.left
                - collectionView.adjustedContentInset.right
                - inset.left
                - inset.right
            return density.itemWidth(in: availableWidth, spacing: layout?.minimumInteritemSpacing ?? 2)
        }

        private func refreshVisibleCells(in collectionView: UICollectionView) {
            for cell in collectionView.visibleCells.compactMap({ $0 as? MediaGridCell }) {
                guard let assetID = cell.assetID else {
                    continue
                }

                cell.updateFocus(
                    isFocused: assetID == focusedAssetID,
                    isSelected: selectedAssetIDs.contains(assetID),
                    selectionEnabled: selectionEnabled,
                )
                guard let asset = assetsByID[assetID] else {
                    cell.clearImage()
                    continue
                }

                cell.configure(
                    asset: asset,
                    maximumPixelSize: Int((itemWidth(in: collectionView) * collectionView.traitCollection.displayScale)
                        .rounded(.up)),
                    imagePipeline: imagePipeline,
                    isFocused: assetID == focusedAssetID,
                    isSelected: selectedAssetIDs.contains(assetID),
                    selectionEnabled: selectionEnabled,
                    images: images,
                    isAssetEligible: { [weak self] requestedAssetID, resource in
                        self?.isCurrentlyEligible(assetID: requestedAssetID, resource: resource) == true
                    },
                )
            }
        }

        private func cancelIneligiblePrefetches() {
            let ineligibleAssetIDs = prefetchTasks.keys.filter { assetID in
                guard let asset = assetsByID[assetID], let resource = asset.resources.first else {
                    return true
                }

                return !isCurrentlyEligible(assetID: assetID, resource: resource)
            }
            for assetID in ineligibleAssetIDs {
                prefetchTasks[assetID]?.cancel()
            }
        }

        private func isCurrentlyEligible(assetID: UUID, resource: MediaResource) -> Bool {
            guard let currentAsset = assetsByID[assetID],
                  currentAsset.resources.contains(where: {
                      $0.id == resource.id && $0.byteCount == resource.byteCount && $0.sha256 == resource.sha256
                  })
            else {
                return false
            }

            return isAssetEligible?(assetID, resource) == true
        }

        private func captureAnchor(in collectionView: UICollectionView) -> MediaGridScrollAnchor? {
            let topCell = collectionView.visibleCells
                .compactMap { candidate -> (UUID, CGFloat)? in
                    guard let cell = candidate as? MediaGridCell,
                          let assetID = cell.assetID
                    else {
                        return nil
                    }

                    return (assetID, cell.frame.minY - collectionView.contentOffset.y)
                }
                .min { $0.1 < $1.1 }
            guard let topCell else {
                return nil
            }

            return MediaGridScrollAnchor(
                assetID: topCell.0,
                screenY: topCell.1,
                orderedIDs: dataSource?.snapshot().itemIdentifiers ?? [],
            )
        }

        private func restore(
            _ anchor: MediaGridScrollAnchor?,
            in collectionView: UICollectionView,
            fallBackToFirst: Bool = false,
        ) {
            guard let anchor else {
                return
            }

            let available = Set(assetsByID.keys)
            let survivor = available.contains(anchor.assetID)
                ? anchor.assetID
                : nearestSurvivor(to: anchor.assetID, in: anchor.orderedIDs, available: available)
            let fallback = fallBackToFirst ? dataSource?.snapshot().itemIdentifiers.first : nil
            guard let assetID = survivor ?? fallback,
                  let dataSource,
                  let indexPath = dataSource.indexPath(for: assetID),
                  let attributes = collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath)
            else {
                return
            }

            let requestedOffset = attributes.frame.minY - anchor.screenY
            let minimumOffset = -collectionView.adjustedContentInset.top
            let maximumOffset = max(
                minimumOffset,
                collectionView.contentSize.height - collectionView.bounds.height
                    + collectionView.adjustedContentInset.bottom,
            )
            let offset = min(max(requestedOffset, minimumOffset), maximumOffset)
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: offset), animated: false)
        }

        private func nearestSurvivor(to anchorID: UUID, in previousOrder: [UUID], available: Set<UUID>) -> UUID? {
            guard let anchorIndex = previousOrder.firstIndex(of: anchorID) else {
                return previousOrder.first(where: available.contains)
            }

            for distance in 1 ... previousOrder.count {
                let before = anchorIndex - distance
                if previousOrder.indices.contains(before), available.contains(previousOrder[before]) {
                    return previousOrder[before]
                }
                let after = anchorIndex + distance
                if previousOrder.indices.contains(after), available.contains(previousOrder[after]) {
                    return previousOrder[after]
                }
            }
            return nil
        }
    }
}

@MainActor
final class MediaGridCell: UICollectionViewCell {
    static let reuseIdentifier = "MediaGridCell"

    private let imageView = UIImageView()
    private let selectionMark = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private(set) var imageTask: Task<Void, Never>?
    private var renditionKey: MediaGridRenditionKey?
    private var isAssetEligible: ((UUID, MediaResource) -> Bool)?
    private(set) var assetID: UUID?
    var displayedImage: UIImage? {
        imageView.image
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(imageView)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = .tertiarySystemFill
        imageView.image = UIImage(systemName: "photo")
        contentView.addSubview(selectionMark)
        selectionMark.translatesAutoresizingMaskIntoConstraints = false
        selectionMark.tintColor = .systemBlue
        selectionMark.backgroundColor = .systemBackground
        selectionMark.layer.cornerRadius = 12
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            selectionMark.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            selectionMark.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            selectionMark.widthAnchor.constraint(equalToConstant: 24),
            selectionMark.heightAnchor.constraint(equalToConstant: 24),
        ])
        layer.cornerRadius = 8
        layer.masksToBounds = true
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelImageRequest()
        assetID = nil
        renditionKey = nil
        isAssetEligible = nil
        imageView.image = UIImage(systemName: "photo")
        accessibilityLabel = nil
        accessibilityValue = nil
    }

    func configure(
        asset: MediaAsset,
        maximumPixelSize: Int,
        imagePipeline: MediaGridImagePipeline,
        isFocused: Bool,
        isSelected: Bool,
        selectionEnabled: Bool,
        images: MediaGridImageVisibility = .active,
        isAssetEligible: @escaping (UUID, MediaResource) -> Bool,
    ) {
        assetID = asset.id
        self.isAssetEligible = isAssetEligible
        updateFocus(isFocused: isFocused, isSelected: isSelected, selectionEnabled: selectionEnabled)
        accessibilityLabel = asset.resources.first?.sourceFilename ?? "Photo"
        accessibilityHint = selectionEnabled ? "Double-tap to select or deselect." : "Double-tap to open or focus."
        guard let resource = asset.resources.first else {
            clearImage()
            return
        }
        guard images != .concealed, isAssetEligible(asset.id, resource) else {
            clearImage()
            return
        }

        let key = MediaGridRenditionKey(resource: resource, maximumPixelSize: maximumPixelSize)
        if images == .backdrop {
            if imageTask != nil || renditionKey != key {
                clearImage()
            }
            return
        }
        guard renditionKey != key else {
            return
        }

        cancelImageRequest()
        renditionKey = key
        if let cachedImage = imagePipeline.cachedImage(for: resource, maximumPixelSize: key.maximumPixelSize) {
            imageView.image = cachedImage.value
            return
        }
        imageView.image = UIImage(systemName: "photo")
        imageTask = Task { [weak self] in
            let image = await imagePipeline.image(for: resource, maximumPixelSize: key.maximumPixelSize)
            guard !Task.isCancelled,
                  let self,
                  assetID == asset.id,
                  renditionKey == key
            else {
                return
            }
            guard self.isAssetEligible?(asset.id, resource) == true else {
                clearImage()
                return
            }

            imageView.image = image?.value ?? UIImage(systemName: "photo")
            imageTask = nil
        }
    }

    func updateFocus(isFocused: Bool, isSelected: Bool, selectionEnabled: Bool) {
        layer.borderWidth = isFocused || isSelected ? 3 : 0
        layer.borderColor = UIColor.systemBlue.cgColor
        selectionMark.image = UIImage(systemName: isSelected ? "checkmark.circle.fill" : "circle")
        selectionMark.isHidden = !selectionEnabled
        accessibilityValue = isSelected ? "Selected" : isFocused ? "Focused" : nil
        accessibilityTraits = isSelected ? [.button, .selected] : [.button]
    }

    func cancelImageRequest() {
        imageTask?.cancel()
        imageTask = nil
    }

    func clearImage() {
        cancelImageRequest()
        renditionKey = nil
        imageView.image = UIImage(systemName: "photo")
    }
}

@MainActor
private final class MediaGridSectionHeader: UICollectionReusableView {
    static let reuseIdentifier = "MediaGridSectionHeader"
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func configure(title: String) {
        label.text = title
        accessibilityLabel = title
    }
}
