//
//  MediaGridOptionsMenu.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import Combine
import Foundation
import SwiftUI
import UIKit

struct MediaGridOptionsMenu: View {
    let preferences: MediaGridPreferences
    let sortFields: [MediaGridSortField]
    let onChange: (MediaGridPreferences) -> Void

    var body: some View {
        Menu {
            if !sortFields.isEmpty {
                Section("Sort By") {
                    ForEach(sortFields, id: \.self) { field in
                        Button {
                            var updated = preferences
                            updated.sortField = field
                            onChange(updated)
                        } label: {
                            optionLabel(field.title, isSelected: preferences.sortField == field)
                        }
                        .accessibilityAddTraits(
                            preferences.sortField == field ? .isSelected : [],
                        )
                        .accessibilityHint(
                            field == .dateCaptured
                                ? "Uses Date Added when a capture date is unavailable."
                                : "",
                        )
                    }
                }

                Menu("Sort Direction") {
                    ForEach(MediaGridSortDirection.allCases, id: \.self) { direction in
                        Button {
                            var updated = preferences
                            updated.sortDirection = direction
                            onChange(updated)
                        } label: {
                            optionLabel(direction.title, isSelected: preferences.sortDirection == direction)
                        }
                        .accessibilityAddTraits(
                            preferences.sortDirection == direction ? .isSelected : [],
                        )
                    }
                }

                if sortFields.contains(.dateCaptured) {
                    Text("Date Captured uses Date Added when no capture date is available.")
                }
            }

            Section("Grid Density") {
                ForEach(MediaGridDensity.allCases, id: \.self) { density in
                    Button {
                        onChange(preferences.updatingDensity(to: density))
                    } label: {
                        optionLabel(density.title, isSelected: preferences.density == density)
                    }
                    .accessibilityAddTraits(
                        preferences.density == density ? .isSelected : [],
                    )
                }
            }
        } label: {
            Label("Display options", systemImage: "slider.horizontal.3")
        }
        .accessibilityLabel("Display options")
        .accessibilityHint("Change how media is sorted and arranged.")
    }

    private func optionLabel(_ title: String, isSelected: Bool) -> some View {
        HStack {
            Text(title)
                .accessibilityLabel(accessibleOptionLabel(title, isSelected: isSelected))
            if isSelected {
                Image(systemName: "checkmark")
                    .accessibilityHidden(true)
            }
        }
    }

    private func accessibleOptionLabel(_ title: String, isSelected: Bool) -> String {
        isSelected ? "\(title), Selected" : title
    }
}

enum MediaGridSystemDateChanges {
    static var publisher: AnyPublisher<Void, Never> {
        NotificationCenter.default
            // Foundation exposes this system notification on NSLocale.
            // swiftlint:disable:next legacy_objc_type
            .publisher(for: NSLocale.currentLocaleDidChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .merge(with: NotificationCenter.default.publisher(for: .NSCalendarDayChanged))
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification))
            .map { _ in () }
            .eraseToAnyPublisher()
    }
}

extension MediaGridDensity {
    fileprivate var title: String {
        switch self {
        case .large:
            "Large"
        case .medium:
            "Medium"
        case .small:
            "Small"
        case .compact:
            "Compact"
        }
    }
}

extension MediaGridSortField {
    fileprivate var title: String {
        switch self {
        case .dateAdded:
            "Date Added"
        case .dateCaptured:
            "Date Captured"
        case .dateAddedToAlbum:
            "Date Added to Album"
        }
    }
}

extension MediaGridSortDirection {
    fileprivate var title: String {
        switch self {
        case .newestFirst:
            "Newest First"
        case .oldestFirst:
            "Oldest First"
        }
    }
}
