//
//  MediaViewerState.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import Foundation
import SwiftUI

/// The tapped cell's position in the grid's applied snapshot.
public struct MediaGridScrollAnchor: Equatable, Sendable {
    let assetID: UUID
    let screenY: CGFloat
    let orderedIDs: [UUID]
}

/// The information captured from the originating grid when the viewer opens.
public struct MediaViewerEntry: Equatable, Sendable {
    /// The grid from which the viewer opened.
    public let destination: MediaGridDestination
    /// The collection session that owns this value.
    public let session: CollectionSession
    let anchor: MediaGridScrollAnchor

    /// The asset tapped in the grid.
    public var selectedID: UUID {
        anchor.assetID
    }

    /// Asset IDs in the order visible at entry.
    public var orderedIDs: [UUID] {
        anchor.orderedIDs
    }
}

/// Identifies callbacks authorized by the currently visible viewer.
public struct MediaViewerToken: Equatable, Sendable {
    /// The viewer instance that issued the callback.
    public let viewerID: UUID
    /// The collection session that owns this value.
    public let session: CollectionSession
    /// The generation captured when the callback was created.
    public let presentationGeneration: UInt64
}

/// The child panels that can cover the pager.
public enum MediaViewerPanel: Equatable, Sendable {
    /// The viewer's overflow actions.
    case actions
    /// Metadata for the current photo.
    case info
    /// The existing album picker and editor.
    case addToAlbum
}

/// The viewer's session-scoped route. The originating order survives collection edits.
public struct MediaViewerState: Equatable, Sendable {
    /// The identity of this viewer instance.
    public let id: UUID
    /// The original grid position and captured order.
    public let entry: MediaViewerEntry
    /// The selected logical asset.
    public private(set) var currentID: UUID
    /// Whether the viewer is covered by the privacy lifecycle.
    public private(set) var isConcealed = false
    /// The currently visible child panel.
    public private(set) var panel: MediaViewerPanel?
    /// Distinguishes successive visits to a child panel.
    public private(set) var panelGeneration: UInt64 = 0
    private var presentationGeneration: UInt64 = 0
    private var removedIDs: Set<UUID> = []
    private var eligibleIDs: Set<UUID>

    /// Opens on the asset selected in the originating grid.
    public init(id: UUID, entry: MediaViewerEntry) {
        self.id = id
        self.entry = entry
        currentID = entry.selectedID
        eligibleIDs = Set(entry.orderedIDs)
    }

    /// Returns the token new viewer callbacks must capture.
    public var token: MediaViewerToken {
        MediaViewerToken(
            viewerID: id,
            session: entry.session,
            presentationGeneration: presentationGeneration,
        )
    }

    /// Returns captured IDs whose canonical removal has not been confirmed.
    public var pageIDs: [UUID] {
        entry.orderedIDs.filter { !removedIDs.contains($0) }
    }

    /// Checks that the callback belongs to the visible presentation.
    public func accepts(_ token: MediaViewerToken) -> Bool {
        !isConcealed && self.token == token
    }

    /// Concealment retires all callbacks even when the collection session survives.
    public mutating func setConcealed(_ concealed: Bool) {
        guard isConcealed != concealed else {
            return
        }

        isConcealed = concealed
        if concealed {
            invalidatePresentation()
        }
    }

    /// Changes the child panel and retires callbacks from the previous panel.
    public mutating func setPanel(_ panel: MediaViewerPanel?) {
        guard self.panel != panel else {
            return
        }

        self.panel = panel
        panelGeneration &+= 1
    }

    /// Updates the selected asset when a page transition settles.
    public mutating func settle(on id: UUID) {
        guard pageIDs.contains(id), currentID != id else {
            return
        }

        currentID = id
        invalidatePresentation()
    }

    /// Returns false when the canonical removal of the current item leaves no eligible neighbor.
    public mutating func reconcile(committed: Set<UUID>?, eligible: Set<UUID>) -> Bool {
        let wasEligible = eligibleIDs.contains(currentID)
        eligibleIDs = eligible
        if let committed {
            removedIDs.formUnion(entry.orderedIDs.filter { !committed.contains($0) })
        }

        guard removedIDs.contains(currentID) else {
            if wasEligible, !eligible.contains(currentID) {
                invalidatePresentation()
            }
            return true
        }
        guard let index = entry.orderedIDs.firstIndex(of: currentID) else {
            return false
        }

        let before = entry.orderedIDs[..<index].reversed()
        let after = entry.orderedIDs.dropFirst(index + 1)
        guard let next = (after.first { eligible.contains($0) && !removedIDs.contains($0) })
            ?? before.first(where: { eligible.contains($0) && !removedIDs.contains($0) })
        else {
            return false
        }

        currentID = next
        invalidatePresentation()
        return true
    }

    private mutating func invalidatePresentation() {
        presentationGeneration &+= 1
        setPanel(nil)
    }
}

/// Actions delivered by the viewer to the authenticated shell.
public enum MediaViewerAction: Equatable, Sendable {
    /// Commits the destination of a completed page transition.
    case pageSettled(UUID)
    /// Closes the viewer and restores the originating grid.
    case dismissed
    /// Changes the active child panel.
    case panelChanged(MediaViewerPanel?)
    /// Toggles the current asset's global Favorite state.
    case favoriteTapped
    /// Removes the current asset from the originating album.
    case removeFromAlbumTapped
    /// Refreshes Library eligibility after a failed read.
    case retryTapped
}

/// Connects the mounted navigation tree to the shell-owned viewer and return anchor.
@MainActor
public struct MediaGridViewerContext {
    /// Whether the shell currently owns a viewer route.
    public let isPresented: Bool
    /// Whether the grid must withhold its thumbnails.
    public let isConcealed: Bool
    /// A pending position to restore to the originating grid.
    public let returnEntry: MediaViewerEntry?
    /// Opens the shell-owned viewer from a grid tap.
    public let open: (MediaViewerEntry) -> Void
    /// Acknowledges that the grid consumed the return position.
    public let didRestore: (MediaViewerEntry) -> Void
    /// Checks whether a grid alert or editor may present now.
    public let allowsUnderlyingPresentation: () -> Bool

    /// Connects the grid to the authenticated shell.
    public init(
        isPresented: Bool,
        isConcealed: Bool,
        returnEntry: MediaViewerEntry?,
        open: @escaping (MediaViewerEntry) -> Void,
        didRestore: @escaping (MediaViewerEntry) -> Void,
        allowsUnderlyingPresentation: @escaping () -> Bool,
    ) {
        self.isPresented = isPresented
        self.isConcealed = isConcealed
        self.returnEntry = returnEntry
        self.open = open
        self.didRestore = didRestore
        self.allowsUnderlyingPresentation = allowsUnderlyingPresentation
    }

    func gridAccess(in destination: MediaGridDestination, session: CollectionSession?) -> MediaGridViewerAccess? {
        guard let session else {
            return nil
        }

        let anchor = returnEntry.flatMap { entry in
            entry.destination == destination && entry.session == session ? entry.anchor : nil
        }
        let images: MediaGridImageVisibility = isConcealed ? .concealed : isPresented ? .backdrop : .active
        return MediaGridViewerAccess(
            open: { anchor in open(.init(destination: destination, session: session, anchor: anchor)) },
            returnAnchor: anchor,
            didRestore: { restore(in: destination, session: session) },
            images: images,
        )
    }

    func restore(in destination: MediaGridDestination, session: CollectionSession?) {
        guard let returnEntry, returnEntry.destination == destination, returnEntry.session == session else {
            return
        }

        didRestore(returnEntry)
    }
}

extension EnvironmentValues {
    /// The viewer controls supplied to grids by the authenticated shell.
    @Entry
    public var mediaGridViewer: MediaGridViewerContext?
}
