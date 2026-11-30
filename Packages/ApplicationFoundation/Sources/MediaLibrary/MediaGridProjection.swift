//
//  MediaGridProjection.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import Foundation
import ObjectiveC

/// Identifies a Library destination with independent grid preferences.
public enum MediaGridDestination: Codable, Hashable, Sendable {
    /// The main Library grid.
    case library

    /// The Favorites grid.
    case favorites

    /// A grid for one album, identified by its ID.
    case album(UUID)
}

/// Stores a user's target minimum width for grid cells.
public enum MediaGridDensity: String, CaseIterable, Codable, Sendable {
    /// Cells target a minimum width of 160 points.
    case large

    /// Cells target a minimum width of 112 points.
    case medium

    /// Cells target a minimum width of 80 points.
    case small

    /// Cells target a minimum width of 56 points.
    case compact

    var minimumCellWidth: CGFloat {
        switch self {
        case .large:
            160
        case .medium:
            112
        case .small:
            80
        case .compact:
            56
        }
    }

    func columns(in availableWidth: CGFloat, spacing: CGFloat) -> Int {
        let denominator = minimumCellWidth + spacing
        guard availableWidth > 0, denominator > 0 else {
            return 1
        }

        return max(1, Int(((availableWidth + spacing) / denominator).rounded(.down)))
    }

    func itemWidth(in availableWidth: CGFloat, spacing: CGFloat) -> CGFloat {
        let columnCount = columns(in: availableWidth, spacing: spacing)
        return max(0, (availableWidth - CGFloat(columnCount - 1) * spacing) / CGFloat(columnCount))
    }

    func adjacent(forPinchScale scale: CGFloat) -> Self? {
        let step: Int
        if scale >= 1.30 {
            step = -1
        } else if scale <= 0.77 {
            step = 1
        } else {
            return nil
        }

        guard let index = Self.allCases.firstIndex(of: self) else {
            return nil
        }

        let nextIndex = index + step
        guard Self.allCases.indices.contains(nextIndex) else {
            return nil
        }

        return Self.allCases[nextIndex]
    }
}

/// Selects the timestamp used to order a destination.
public enum MediaGridSortField: String, Codable, Sendable {
    /// Sorts by the time the asset was added to the Library.
    case dateAdded

    /// Sorts by capture time and uses Date Added when capture time is missing.
    case dateCaptured

    /// Sorts by the time the asset was added to an album.
    case dateAddedToAlbum
}

/// Controls the direction of a chronological sort.
public enum MediaGridSortDirection: String, CaseIterable, Codable, Sendable {
    /// Places later dates first.
    case newestFirst

    /// Places earlier dates first.
    case oldestFirst
}

/// Holds the independently persisted settings for one destination.
public struct MediaGridPreferences: Codable, Equatable, Sendable {
    /// The target minimum width for grid cells.
    public var density: MediaGridDensity

    /// The timestamp used to order assets.
    public var sortField: MediaGridSortField

    /// The direction used to order timestamps.
    public var sortDirection: MediaGridSortDirection

    /// Creates presentation preferences for one grid destination.
    ///
    /// - Parameters:
    ///   - density: The target minimum width for grid cells.
    ///   - sortField: The timestamp used to order assets.
    ///   - sortDirection: The direction used to order timestamps.
    public init(density: MediaGridDensity, sortField: MediaGridSortField, sortDirection: MediaGridSortDirection) {
        self.density = density
        self.sortField = sortField
        self.sortDirection = sortDirection
    }

    /// Returns a copy with a new density and the same sorting settings.
    func updatingDensity(to density: MediaGridDensity) -> Self {
        Self(density: density, sortField: sortField, sortDirection: sortDirection)
    }

    /// Returns the approved defaults for a Library, Favorites, or album grid.
    ///
    /// - Parameter destination: The grid that will use the preferences.
    /// - Returns: Medium density and newest-first ordering for that destination.
    public static func defaults(for destination: MediaGridDestination) -> Self {
        let defaultSortField: MediaGridSortField =
            switch destination {
            case .library,
                 .favorites:
                .dateAdded
            case .album:
                .dateAddedToAlbum
            }
        return Self(density: .medium, sortField: defaultSortField, sortDirection: .newestFirst)
    }
}

/// Captures the system's date conventions for one projection pass.
struct MediaGridDateContext: Equatable, Sendable {
    let calendar: Calendar
    let locale: Locale
    let timeZone: TimeZone

    init(calendar sourceCalendar: Calendar, locale: Locale, timeZone: TimeZone) {
        var configuredCalendar = sourceCalendar
        configuredCalendar.locale = locale
        configuredCalendar.timeZone = timeZone
        calendar = configuredCalendar
        self.locale = locale
        self.timeZone = timeZone
    }

    static var current: Self {
        Self(calendar: .current, locale: .current, timeZone: .current)
    }
}

/// Holds the assets and localized heading for one grid section.
struct MediaGridSection: Equatable, Sendable {
    let dayStart: Date?
    let title: String
    let assets: [MediaAsset]
}

/// Sorts Library and Favorites by their selected timestamp and local calendar day.
enum MediaGridProjection {
    /// Builds grid sections from saved preferences and destination-specific dates.
    /// Album addition dates come from membership records because they belong to an asset's relationship with one album.
    static func make(
        assets: [MediaAsset],
        destination: MediaGridDestination,
        preferences: MediaGridPreferences,
        dateContext: MediaGridDateContext,
        albumAddedAtByAssetID: [UUID: Date] = [:],
    ) -> [MediaGridSection] {
        guard !assets.isEmpty else {
            return []
        }
        guard destination != .library, destination != .favorites else {
            return daySections(
                sorted(
                    assets,
                    by: preferences.sortField,
                    direction: preferences.sortDirection,
                ),
                field: preferences.sortField,
                dateContext: dateContext,
            )
        }

        return [MediaGridSection(
            dayStart: nil,
            title: "",
            assets: sorted(
                assets,
                by: preferences.sortField,
                direction: preferences.sortDirection,
                albumAddedAtByAssetID: albumAddedAtByAssetID,
            ),
        )]
    }

    private static func sorted(
        _ assets: [MediaAsset],
        by field: MediaGridSortField,
        direction: MediaGridSortDirection,
        albumAddedAtByAssetID: [UUID: Date]? = nil,
    ) -> [MediaAsset] {
        assets.sorted { left, right in
            let leftDate = sortDate(for: left, field: field, albumAddedAtByAssetID: albumAddedAtByAssetID)
            let rightDate = sortDate(for: right, field: field, albumAddedAtByAssetID: albumAddedAtByAssetID)
            if leftDate != rightDate {
                return direction == .newestFirst ? leftDate > rightDate : leftDate < rightDate
            }
            return left.id.uuidString < right.id.uuidString
        }
    }

    private static func sortDate(
        for asset: MediaAsset,
        field: MediaGridSortField,
        albumAddedAtByAssetID: [UUID: Date]? = nil,
    ) -> Date {
        switch field {
        case .dateAdded:
            asset.importedAt
        case .dateAddedToAlbum:
            albumAddedAtByAssetID?[asset.id] ?? asset.importedAt
        case .dateCaptured:
            asset.capturedAt ?? asset.importedAt
        }
    }

    private static func daySections(
        _ assets: [MediaAsset],
        field: MediaGridSortField,
        dateContext: MediaGridDateContext,
    ) -> [MediaGridSection] {
        let formatter = DateFormatter()
        formatter.calendar = dateContext.calendar
        formatter.locale = dateContext.locale
        formatter.timeZone = dateContext.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none

        var sections: [MediaGridSection] = []
        var currentDayStart: Date?
        var currentTitle: String?
        var currentAssets: [MediaAsset] = []
        for asset in assets {
            let dayStart = dateContext.calendar.startOfDay(for: sortDate(for: asset, field: field))
            if currentDayStart != dayStart {
                if let currentDayStart, let currentTitle {
                    sections.append(MediaGridSection(
                        dayStart: currentDayStart,
                        title: currentTitle,
                        assets: currentAssets,
                    ))
                }

                currentDayStart = dayStart
                currentTitle = formatter.string(from: dayStart)
                currentAssets = []
            }

            currentAssets.append(asset)
        }

        if let currentDayStart, let currentTitle {
            sections.append(MediaGridSection(
                dayStart: currentDayStart,
                title: currentTitle,
                assets: currentAssets,
            ))
        }

        return sections
    }
}
