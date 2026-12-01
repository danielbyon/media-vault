//
//  MediaGridProjectionTests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import Foundation
import Testing
@testable import MediaLibrary

@Suite("Media grid projection")
struct MediaGridProjectionTests {
    @Test("Minimum cell widths produce uniform columns at phone width")
    func densityColumnsFillAvailableWidth() {
        let expectedColumns: [MediaGridDensity: Int] = [
            .large: 2,
            .medium: 3,
            .small: 4,
            .compact: 6,
        ]

        for density in MediaGridDensity.allCases {
            let columns = density.columns(in: 390, spacing: 2)
            let itemWidth = density.itemWidth(in: 390, spacing: 2)
            #expect(columns == expectedColumns[density])
            #expect(itemWidth >= density.minimumCellWidth)
            #expect(itemWidth * CGFloat(columns) + CGFloat(columns - 1) * 2 == 390)
        }
    }

    @Test("Pinch density transitions have a dead band and move one step")
    func pinchDensityThresholdsAreDiscrete() {
        #expect(MediaGridDensity.medium.adjacent(forPinchScale: 1.30) == .large)
        #expect(MediaGridDensity.medium.adjacent(forPinchScale: 1.29) == nil)
        #expect(MediaGridDensity.medium.adjacent(forPinchScale: 0.77) == .small)
        #expect(MediaGridDensity.medium.adjacent(forPinchScale: 0.78) == nil)
        #expect(MediaGridDensity.large.adjacent(forPinchScale: 1.5) == nil)
        #expect(MediaGridDensity.compact.adjacent(forPinchScale: 0.5) == nil)
    }

    @Test("Date Captured uses import time only for display when capture metadata is absent")
    func missingCaptureDateUsesImportTimeForSortingAndSections() throws {
        let context = dateContext(timeZone: utc)
        let fallback = asset(
            "00000000-0000-0000-0000-000000000001",
            importedAt: date("2024-01-03T12:00:00Z"),
        )
        let captured = asset(
            "00000000-0000-0000-0000-000000000002",
            importedAt: date("2024-01-05T12:00:00Z"),
            capturedAt: date("2024-01-02T12:00:00Z"),
        )

        let sections = MediaGridProjection.make(
            assets: [captured, fallback],
            destination: .library,
            preferences: .init(density: .medium, sortField: .dateCaptured, sortDirection: .newestFirst),
            dateContext: context,
        )

        #expect(sections.flatMap(\.assets).map(\.id) == [fallback.id, captured.id])
        #expect(try sections.map(\.dayStart) == [
            context.calendar.startOfDay(for: fallback.importedAt),
            context.calendar.startOfDay(for: #require(captured.capturedAt)),
        ])
        #expect(fallback.capturedAt == nil)
    }

    @Test("Date Added directions use stable identifiers to break timestamp ties")
    func dateAddedDirectionsAreDeterministic() {
        let context = dateContext(timeZone: utc)
        let first = asset("00000000-0000-0000-0000-000000000001", importedAt: date("2024-01-03T12:00:00Z"))
        let second = asset("00000000-0000-0000-0000-000000000002", importedAt: date("2024-01-03T12:00:00Z"))
        let older = asset("00000000-0000-0000-0000-000000000003", importedAt: date("2024-01-02T12:00:00Z"))

        let newest = MediaGridProjection.make(
            assets: [second, older, first],
            destination: .favorites,
            preferences: .init(density: .medium, sortField: .dateAdded, sortDirection: .newestFirst),
            dateContext: context,
        )
        let oldest = MediaGridProjection.make(
            assets: [second, first, older],
            destination: .favorites,
            preferences: .init(density: .medium, sortField: .dateAdded, sortDirection: .oldestFirst),
            dateContext: context,
        )

        #expect(newest.flatMap(\.assets).map(\.id) == [first.id, second.id, older.id])
        #expect(oldest.flatMap(\.assets).map(\.id) == [older.id, first.id, second.id])
    }

    @Test("Local day sections cross midnight and use the daylight-saving day length")
    func sectionsRespectMidnightAndDaylightSaving() throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let context = dateContext(timeZone: zone)
        let beforeMidnight = asset(
            "00000000-0000-0000-0000-000000000001",
            importedAt: date("2024-03-10T07:59:59Z"),
        )
        let afterMidnight = asset(
            "00000000-0000-0000-0000-000000000002",
            importedAt: date("2024-03-10T08:00:00Z"),
        )
        let afterClockChange = asset(
            "00000000-0000-0000-0000-000000000003",
            importedAt: date("2024-03-10T10:00:00Z"),
        )

        let sections = MediaGridProjection.make(
            assets: [beforeMidnight, afterMidnight, afterClockChange],
            destination: .library,
            preferences: .init(density: .medium, sortField: .dateAdded, sortDirection: .newestFirst),
            dateContext: context,
        )
        let marchTenth = context.calendar.startOfDay(for: afterMidnight.importedAt)
        let nextDay = try #require(context.calendar.date(byAdding: .day, value: 1, to: marchTenth))

        #expect(sections.map(\.dayStart) == [marchTenth, context.calendar.startOfDay(for: beforeMidnight.importedAt)])
        #expect(sections[0].assets.map(\.id) == [afterClockChange.id, afterMidnight.id])
        #expect(nextDay.timeIntervalSince(marchTenth) == 23 * 60 * 60)
    }

    @Test("Localized section labels use the injected calendar")
    func sectionLabelsUseInjectedCalendar() throws {
        let zone = try #require(TimeZone(identifier: "Asia/Bangkok"))
        var calendar = Calendar(identifier: .buddhist)
        calendar.timeZone = zone
        let context = MediaGridDateContext(calendar: calendar, locale: Locale(identifier: "en_US"), timeZone: zone)
        let item = asset("00000000-0000-0000-0000-000000000001", importedAt: date("2024-04-10T00:30:00Z"))

        let sections = MediaGridProjection.make(
            assets: [item],
            destination: .library,
            preferences: .init(density: .medium, sortField: .dateAdded, sortDirection: .newestFirst),
            dateContext: context,
        )

        #expect(sections.count == 1)
        #expect(sections[0].dayStart == calendar.startOfDay(for: item.importedAt))
        #expect(sections[0].title.contains("2567"))
    }

    @Test("Album projections honor the selected sort field and direction")
    func albumProjectionRespectsSelectedSortField() {
        let context = dateContext(timeZone: utc)
        let first = asset(
            "00000000-0000-0000-0000-000000000001",
            importedAt: date("2024-01-04T12:00:00Z"),
            capturedAt: date("2024-01-03T12:00:00Z"),
        )
        let second = asset(
            "00000000-0000-0000-0000-000000000002",
            importedAt: date("2024-01-01T12:00:00Z"),
            capturedAt: date("2024-01-01T12:00:00Z"),
        )
        let albumAddedAtByAssetID = [
            first.id: date("2024-01-02T12:00:00Z"),
            second.id: date("2024-01-04T12:00:00Z"),
        ]

        let oldestCapturedFirst = MediaGridProjection.make(
            assets: [first, second],
            destination: .album(UUID()),
            preferences: .init(density: .medium, sortField: .dateCaptured, sortDirection: .oldestFirst),
            dateContext: context,
        )
        let newestCapturedFirst = MediaGridProjection.make(
            assets: [first, second],
            destination: .album(UUID()),
            preferences: .init(density: .medium, sortField: .dateCaptured, sortDirection: .newestFirst),
            dateContext: context,
        )
        let newestMembershipFirst = MediaGridProjection.make(
            assets: [first, second],
            destination: .album(UUID()),
            preferences: .init(density: .medium, sortField: .dateAddedToAlbum, sortDirection: .newestFirst),
            dateContext: context,
            albumAddedAtByAssetID: albumAddedAtByAssetID,
        )
        let oldestMembershipFirst = MediaGridProjection.make(
            assets: [first, second],
            destination: .album(UUID()),
            preferences: .init(density: .medium, sortField: .dateAddedToAlbum, sortDirection: .oldestFirst),
            dateContext: context,
            albumAddedAtByAssetID: albumAddedAtByAssetID,
        )

        #expect(oldestCapturedFirst.flatMap(\.assets).map(\.id) == [second.id, first.id])
        #expect(newestCapturedFirst.flatMap(\.assets).map(\.id) == [first.id, second.id])
        #expect(newestMembershipFirst.flatMap(\.assets).map(\.id) == [second.id, first.id])
        #expect(oldestMembershipFirst.flatMap(\.assets).map(\.id) == [first.id, second.id])
        #expect(oldestCapturedFirst.map(\.dayStart) == [nil])
        #expect(newestMembershipFirst.map(\.dayStart) == [nil])
    }

    @Test("Density minimum widths produce adaptive columns")
    func adaptiveColumnCounts() {
        #expect(MediaGridDensity.large.minimumCellWidth == 160)
        #expect(MediaGridDensity.medium.minimumCellWidth == 112)
        #expect(MediaGridDensity.small.minimumCellWidth == 80)
        #expect(MediaGridDensity.compact.minimumCellWidth == 56)
        #expect(MediaGridDensity.allCases.map { $0.columns(in: 390, spacing: 2) } == [2, 3, 4, 6])
        #expect(MediaGridDensity.compact.itemWidth(in: 390, spacing: 2) >= 56)
    }

    @Test("Destination defaults keep the approved chronology")
    func destinationDefaults() {
        #expect(MediaGridPreferences.defaults(for: .library).sortField == .dateAdded)
        #expect(MediaGridPreferences.defaults(for: .favorites).sortField == .dateAdded)
        #expect(MediaGridPreferences.defaults(for: .album(UUID())).sortField == .dateAddedToAlbum)
        #expect(MediaGridPreferences.defaults(for: .library).sortDirection == .newestFirst)
        #expect(MediaGridPreferences.defaults(for: .favorites).density == .medium)
        #expect(MediaGridPreferences.defaults(for: .album(UUID())).density == .medium)
    }
}

private let utc = requiredUTCTimeZone()

private func requiredUTCTimeZone() -> TimeZone {
    guard let timeZone = TimeZone(secondsFromGMT: 0) else {
        preconditionFailure("The zero-offset time zone must be available to date projection tests.")
    }

    return timeZone
}

private func dateContext(timeZone: TimeZone) -> MediaGridDateContext {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return MediaGridDateContext(calendar: calendar, locale: Locale(identifier: "en_US_POSIX"), timeZone: timeZone)
}

private func date(_ value: String) -> Date {
    guard let parsedDate = ISO8601DateFormatter().date(from: value) else {
        preconditionFailure("Invalid ISO 8601 date in media-grid fixture: \(value)")
    }

    return parsedDate
}

private func asset(_ id: String, importedAt: Date, capturedAt: Date? = nil) -> MediaAsset {
    guard let assetID = UUID(uuidString: id) else {
        preconditionFailure("Invalid UUID in media-grid fixture: \(id)")
    }

    return MediaAsset(
        id: assetID,
        kind: .stillImage,
        importedAt: importedAt,
        resources: [],
        capturedAt: capturedAt,
    )
}
