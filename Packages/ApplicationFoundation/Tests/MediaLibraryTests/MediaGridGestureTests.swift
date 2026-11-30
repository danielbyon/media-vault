//
//  MediaGridGestureTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import Foundation
import ObjectiveC
import Testing
import UIKit
@testable import MediaLibrary

@MainActor
@Suite("Media grid native pinch gesture")
struct MediaGridGestureTests {
    @Test("Changing density keeps a scrolled asset near its previous screen position")
    func densityChangePreservesScrollAnchor() async throws {
        let frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        let window = UIWindow(frame: frame)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = frame

        let collectionView = UICollectionView(
            frame: controller.view.bounds,
            collectionViewLayout: UICollectionViewFlowLayout(),
        )
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.register(MediaGridCell.self, forCellWithReuseIdentifier: MediaGridCell.reuseIdentifier)
        controller.view.addSubview(collectionView)

        let coordinator = MediaGridCollectionView.Coordinator(imagePipeline: .unavailable)
        coordinator.install(on: collectionView)
        defer {
            coordinator.cancelAll(in: collectionView)
            window.isHidden = true
            window.rootViewController = nil
        }
        let assets = (0 ..< 120).map { index in
            let assetID = UUID()
            let resource = MediaResource(
                id: UUID(),
                role: .original,
                relativePath: "\(assetID.uuidString).jpg",
                sourceFilename: "asset-\(index).jpg",
                sourceUTI: "public.jpeg",
                byteCount: 1,
                sha256: String(repeating: "0", count: 64),
            )
            return MediaAsset(
                id: assetID,
                kind: .stillImage,
                importedAt: Date(timeIntervalSince1970: TimeInterval(index)),
                resources: [resource],
            )
        }
        let sections = [MediaGridSection(dayStart: nil, title: "", assets: assets)]

        coordinator.update(
            sections: sections,
            density: .large,
            focusedAssetID: nil,
            selectedAssetIDs: [],
            selectionEnabled: false,
            isAssetEligible: { _, _ in true },
            onAssetTapped: { _ in },
            onDensityChanged: { _ in },
            in: collectionView,
        )
        controller.view.layoutIfNeeded()
        for _ in 0 ..< 25 where collectionView.numberOfItems(inSection: 0) != assets.count {
            try await Task.sleep(for: .milliseconds(10))
            controller.view.layoutIfNeeded()
        }
        #expect(collectionView.numberOfItems(inSection: 0) == assets.count)

        collectionView.setContentOffset(CGPoint(x: 0, y: 600), animated: false)
        collectionView.layoutIfNeeded()
        let anchor = try #require(
            collectionView.visibleCells
                .compactMap { candidate -> (UUID, CGFloat)? in
                    guard let cell = candidate as? MediaGridCell,
                          let assetID = cell.assetID
                    else {
                        return nil
                    }

                    return (assetID, cell.frame.minY - collectionView.contentOffset.y)
                }
                .min { $0.1 < $1.1 },
        )

        collectionView.layoutIfNeeded()
        let anchorIndex = try #require(assets.firstIndex { $0.id == anchor.0 })
        coordinator.update(
            sections: sections,
            density: .compact,
            focusedAssetID: nil,
            selectedAssetIDs: [],
            selectionEnabled: false,
            isAssetEligible: { _, _ in true },
            onAssetTapped: { _ in },
            onDensityChanged: { _ in },
            in: collectionView,
        )
        collectionView.layoutIfNeeded()

        let restoredAttributes = try #require(
            collectionView.collectionViewLayout.layoutAttributesForItem(
                at: IndexPath(item: anchorIndex, section: 0),
            ),
        )
        let restoredScreenY = restoredAttributes.frame.minY - collectionView.contentOffset.y
        #expect(abs(restoredScreenY - anchor.1) <= 1)
    }

    @Test("Pinch changes one density only when native gesture ends")
    func pinchDispatchesOneDensityTransition() {
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        collectionView.register(MediaGridCell.self, forCellWithReuseIdentifier: MediaGridCell.reuseIdentifier)
        let coordinator = MediaGridCollectionView.Coordinator(imagePipeline: .unavailable)
        coordinator.install(on: collectionView)
        var changes: [MediaGridDensity] = []
        var preferences = MediaGridPreferences(
            density: .medium,
            sortField: .dateCaptured,
            sortDirection: .oldestFirst,
        )
        var preferenceChanges: [MediaGridPreferences] = []
        let onDensityChanged: (MediaGridDensity) -> Void = { density in
            changes.append(density)
            preferences = preferences.updatingDensity(to: density)
            preferenceChanges.append(preferences)
        }
        coordinator.update(
            sections: [],
            density: .medium,
            focusedAssetID: nil,
            selectedAssetIDs: [],
            selectionEnabled: false,
            isAssetEligible: { _, _ in true },
            onAssetTapped: { _ in },
            onDensityChanged: onDensityChanged,
            in: collectionView,
        )

        coordinator.handlePinch(state: .changed, scale: 1.4)
        coordinator.handlePinch(state: .ended, scale: 1.29)
        #expect(changes.isEmpty)

        coordinator.handlePinch(state: .ended, scale: 1.4)
        #expect(changes == [.large])
        #expect(preferenceChanges == [
            .init(density: .large, sortField: .dateCaptured, sortDirection: .oldestFirst),
        ])

        coordinator.update(
            sections: [],
            density: .large,
            focusedAssetID: nil,
            selectedAssetIDs: [],
            selectionEnabled: false,
            isAssetEligible: { _, _ in true },
            onAssetTapped: { _ in },
            onDensityChanged: onDensityChanged,
            in: collectionView,
        )

        coordinator.handlePinch(state: .ended, scale: 0.7)
        #expect(changes == [.large, .medium])
        #expect(preferenceChanges == [
            .init(density: .large, sortField: .dateCaptured, sortDirection: .oldestFirst),
            .init(density: .medium, sortField: .dateCaptured, sortDirection: .oldestFirst),
        ])
        #expect(preferenceChanges.map { $0.density.columns(in: 390, spacing: 2) } == [2, 3])
    }
}
