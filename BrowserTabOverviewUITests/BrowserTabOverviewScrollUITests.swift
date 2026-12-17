//
//  BrowserTabOverviewScrollUITests.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import CoreFoundation
import CoreGraphics
import Foundation
import XCTest
import XCUIAutomation

@MainActor
final class BrowserTabOverviewScrollUITests: XCTestCase {
    func testLibraryGridOptionsAreAccessibleAndChangePreferences() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-quota-review"]
        app.launch()

        let options = app.buttons["Display options"]
        XCTAssertTrue(options.waitForExistence(timeout: 10), app.debugDescription)
        options.tap()
        let grid = app.collectionViews.firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 10), app.debugDescription)
        let expectedColumns = ["Large": 2, "Medium": 3, "Small": 4, "Compact": 6]

        for density in ["Large", "Medium", "Small", "Compact"] {
            let choice = menuOption(density, in: app)
            XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(choice.isHittable, "\(density) must be available to assistive interaction")
        }
        XCTAssertTrue(menuOption("Medium", in: app).label.contains("Selected"))
        XCTAssertFalse(menuOption("Large", in: app).label.contains("Selected"))
        XCTAssertFalse(menuOption("Small", in: app).label.contains("Selected"))
        XCTAssertFalse(menuOption("Compact", in: app).label.contains("Selected"))

        for density in ["Large", "Medium", "Small", "Compact"] {
            let choice = menuOption(density, in: app)
            choice.tap()
            XCTAssertEqual(visibleGridColumnCount(in: grid), expectedColumns[density])

            options.tap()
            XCTAssertTrue(menuOption(density, in: app).label.contains("Selected"))
            for otherDensity in ["Large", "Medium", "Small", "Compact"] where otherDensity != density {
                XCTAssertFalse(
                    menuOption(otherDensity, in: app).label.contains("Selected"),
                    "Only one density can be selected",
                )
            }
        }

        menuOption("Date Captured", in: app).tap()
        options.tap()
        XCTAssertTrue(menuOption("Date Captured", in: app).label.contains("Selected"))
        XCTAssertTrue(
            app.buttons["Date Captured uses Date Added when no capture date is available."].exists,
            app.debugDescription,
        )

        app.buttons["Sort Direction"].tap()
        menuOption("Oldest First", in: app).tap()
        options.tap()
        app.buttons["Sort Direction"].tap()
        XCTAssertTrue(menuOption("Oldest First", in: app).label.contains("Selected"))
    }

    func testFailedPreferenceSaveShowsAlertAndKeepsSessionChoice() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-organization", "--grid-preference-save-failure"]
        app.launch()

        let options = app.buttons["Display options"]
        XCTAssertTrue(options.waitForExistence(timeout: 10), app.debugDescription)
        options.tap()
        menuOption("Compact", in: app).tap()

        let alert = app.alerts["Couldn't Save View Preferences"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(
            alert.staticTexts[
                "Your changes are applied for now, but may not be remembered the next time you open the app.",
            ].exists,
            app.debugDescription,
        )
        alert.buttons["OK"].tap()

        options.tap()
        XCTAssertTrue(menuOption("Compact", in: app).label.contains("Selected"))
    }

    func testUnavailablePreferenceLoadShowsAlertAndKeepsSessionChoice() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-organization", "--grid-preference-load-failure"]
        app.launch()

        let options = app.buttons["Display options"]
        XCTAssertTrue(options.waitForExistence(timeout: 10), app.debugDescription)
        options.tap()
        menuOption("Compact", in: app).tap()

        let alert = app.alerts["Couldn't Save View Preferences"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(
            alert.staticTexts[
                "Your changes are applied for now, but may not be remembered the next time you open the app.",
            ].exists,
            app.debugDescription,
        )
        alert.buttons["OK"].tap()

        options.tap()
        XCTAssertTrue(menuOption("Compact", in: app).label.contains("Selected"))
    }

    func testDismissingOnePreferenceAlertShowsTheNextQueuedAlert() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-organization", "--grid-preference-queued-alerts"]
        app.launch()

        let alert = app.alerts["Couldn't Save View Preferences"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10), app.debugDescription)
        alert.buttons["OK"].tap()

        XCTAssertTrue(alert.waitForExistence(timeout: 5), app.debugDescription)
        alert.buttons["OK"].tap()

        let alertDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: alert,
        )
        XCTAssertEqual(XCTWaiter.wait(for: [alertDismissed], timeout: 5), .completed, app.debugDescription)
    }

    func testCompactLibraryFavoritesAndAlbumActionsRemainAvailable() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-organization"]
        app.launch()

        let commandLog = app.staticTexts.matching(identifier: "organization-command-log").firstMatch
        XCTAssertTrue(commandLog.waitForExistence(timeout: 10), app.debugDescription)

        selectCompactDensity(in: app)
        let libraryItem = app.cells["library-action-item.png"]
        XCTAssertTrue(libraryItem.waitForExistence(timeout: 10), app.debugDescription)
        libraryItem.tap()
        let addLibraryFavorite = app.buttons["media-library.favorite-action"]
        XCTAssertTrue(addLibraryFavorite.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(addLibraryFavorite.isHittable)
        XCTAssertEqual(addLibraryFavorite.label, "Add to Favorites")
        let addLibraryAlbum = app.buttons["media-library.add-to-album"]
        XCTAssertTrue(addLibraryAlbum.exists, app.debugDescription)
        XCTAssertEqual(addLibraryAlbum.label, "Add to Album")
        addLibraryFavorite.tap()
        assertCommandRecorded("favorite:library-action-item.png:true", in: commandLog)

        addLibraryAlbum.tap()
        let roadTripChoice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Road Trip")).firstMatch
        XCTAssertTrue(roadTripChoice.waitForExistence(timeout: 5), app.debugDescription)
        roadTripChoice.tap()
        assertCommandRecorded("add:Road Trip:library-action-item.png", in: commandLog)

        app.tabBars.buttons["Collections"].tap()
        let favoritesLink = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Favorites")).firstMatch
        XCTAssertTrue(favoritesLink.waitForExistence(timeout: 5), app.debugDescription)
        favoritesLink.tap()
        XCTAssertTrue(app.navigationBars["Favorites"].waitForExistence(timeout: 5), app.debugDescription)
        selectCompactDensity(in: app)

        let favoriteItem = app.cells["favorite-action-item.png"]
        XCTAssertTrue(favoriteItem.waitForExistence(timeout: 5), app.debugDescription)
        favoriteItem.tap()
        let removeFavorite = app.buttons["media-library.favorite-action"]
        XCTAssertTrue(removeFavorite.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(removeFavorite.label, "Remove from Favorites")
        let addFavoriteAlbum = app.buttons["media-collection.add-to-album"]
        XCTAssertTrue(addFavoriteAlbum.exists, app.debugDescription)
        removeFavorite.tap()
        assertCommandRecorded("favorite:favorite-action-item.png:false", in: commandLog)

        addFavoriteAlbum.tap()
        let weekendChoice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Weekend")).firstMatch
        XCTAssertTrue(weekendChoice.waitForExistence(timeout: 5), app.debugDescription)
        weekendChoice.tap()
        assertCommandRecorded("add:Weekend:favorite-action-item.png", in: commandLog)

        app.tabBars.buttons["Collections"].tap()
        let roadTripLink = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Road Trip")).firstMatch
        XCTAssertTrue(roadTripLink.waitForExistence(timeout: 5), app.debugDescription)
        roadTripLink.tap()
        XCTAssertTrue(app.navigationBars["Road Trip"].waitForExistence(timeout: 5), app.debugDescription)
        selectCompactDensity(in: app)

        let albumItem = app.cells["album-action-item.png"]
        XCTAssertTrue(albumItem.waitForExistence(timeout: 5), app.debugDescription)
        albumItem.tap()
        let removeFocusedAlbumItem = app.buttons["media-collection.remove-from-album"]
        XCTAssertTrue(removeFocusedAlbumItem.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(removeFocusedAlbumItem.label, "Remove from Album")
        XCTAssertTrue(app.buttons["media-library.favorite-action"].exists, app.debugDescription)

        let selectItems = app.buttons["media-collection.select-items"]
        XCTAssertTrue(selectItems.waitForExistence(timeout: 5), app.debugDescription)
        selectItems.tap()
        albumItem.tap()
        let removeSelected = app.buttons["media-collection-selection.remove-from-album"]
        XCTAssertTrue(removeSelected.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(removeSelected.isHittable)
        removeSelected.tap()
        assertCommandRecorded("remove:Road Trip:album-action-item.png", in: commandLog)
    }

    private func waitForViewerEvidence(
        _ phase: ViewerDismissalEvidence.Phase,
        in element: XCUIElement,
        epoch: String? = nil,
        after earlierEpoch: String? = nil,
    ) -> ViewerDismissalEvidence? {
        var observed: ViewerDismissalEvidence?
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { candidate, _ in
            guard let label = (candidate as? XCUIElement)?.label,
                  let status = ViewerDismissalEvidence(label),
                  status.phase == phase,
                  epoch == nil || status.epoch == epoch,
                  status.epoch != earlierEpoch
            else {
                return false
            }

            observed = status
            return true
        }, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "Viewer \(phase): \(element.label)")
        return observed
    }

    private func recordViewerEvidence(_ name: String, _ evidence: String) {
        let attachment = XCTAttachment(string: evidence)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertDismissalEvidenceRejectsIncompleteInteractions() {
        let frame = CGRect(x: 12, y: 60, width: 44, height: 44)
        let cases: [(String, CGRect, ViewerDismissalEvidence.Rejection)] = [
            ("fit|current", frame, .missingRecognition),
            ("recognized|current", frame, .missingDisplacement),
            ("displaced|current", frame, .missingReset),
            ("reset|current", frame.offsetBy(dx: 0, dy: 1), .backFrameMismatch),
            ("reset|previous", frame, .invalidEpoch),
            ("invalid", frame, .invalidEpoch),
            ("reset||current", frame, .invalidEpoch),
            ("reset|current", frame, .none),
        ]
        for (label, observed, expected) in cases {
            XCTAssertEqual(
                ViewerDismissalEvidence.rejection(
                    expectedEpoch: "current",
                    label: label,
                    startingFrame: frame,
                    observedFrame: observed,
                ),
                expected,
                label,
            )
        }
    }

    func testMediaViewerNativeGesturesAndChrome() throws {
        assertDismissalEvidenceRejectsIncompleteInteractions()
        let app = XCUIApplication()
        app.launchArguments = ["--library-organization", "--media-viewer", "--observe-viewer-dismissal"]
        app.launch()

        let first = app.cells["library-action-item.png"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        let back = app.buttons["media-viewer.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["media-viewer.share"].isEnabled)
        XCTAssertFalse(app.buttons["media-viewer.delete"].isEnabled)
        let commandLog = app.staticTexts.matching(identifier: "organization-command-log").firstMatch
        app.buttons["media-library.favorite-action"].tap()
        assertCommandRecorded("favorite:library-action-item.png:true", in: commandLog)
        app.buttons["media-viewer.more"].tap()
        app.buttons["Add to Album"].tap()
        let roadTripChoice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Road Trip")).firstMatch
        XCTAssertTrue(roadTripChoice.waitForExistence(timeout: 5))
        roadTripChoice.tap()
        assertCommandRecorded("add:Road Trip:library-action-item.png", in: commandLog)

        let image = app.images["media-viewer.image"]
        XCTAssertTrue(image.waitForExistence(timeout: 10), app.debugDescription)
        let firstPosition = image.value as? String
        image.swipeLeft()
        let pageChanged = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", firstPosition ?? ""),
            object: image,
        )
        XCTAssertEqual(XCTWaiter.wait(for: [pageChanged], timeout: 5), .completed)
        let secondPosition = image.value as? String
        let previousCommands = commandLog.label
        app.buttons["media-library.favorite-action"].tap()
        assertCommandRecorded("favorite:favorite-action-item.png:false", in: commandLog)
        XCTAssertEqual(commandLog.label, previousCommands + "|favorite:favorite-action-item.png:false")
        image.pinch(withScale: 1.8, velocity: 1)
        image.swipeLeft()
        XCTAssertEqual(image.value as? String, secondPosition)
        image.pinch(withScale: 0.3, velocity: -1)
        let evidence = app.staticTexts["viewer-dismissal-evidence"]
        let fitted = try XCTUnwrap(waitForViewerEvidence(.fit, in: evidence))

        image.doubleTap()
        let zoomed = try XCTUnwrap(waitForViewerEvidence(.zoomed, in: evidence, after: fitted.epoch))

        recordViewerEvidence("Zoomed", zoomed.label)
        image.swipeDown()
        XCTAssertTrue(back.exists)
        XCTAssertEqual(image.value as? String, secondPosition)
        image.doubleTap()

        let settled = try XCTUnwrap(waitForViewerEvidence(.fit, in: evidence, epoch: zoomed.epoch))

        let startingFrame = back.frame
        XCTAssert(!startingFrame.isEmpty, "Viewer fit changed during Back reference capture")
        XCTAssert(evidence.label == settled.label, "Viewer fit changed during Back reference capture")

        recordViewerEvidence("Settled fit", "\(settled.label), Back: \(startingFrame)")
        let shortStart = image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
        let shortEnd = image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.54))
        shortStart.press(forDuration: 0.08, thenDragTo: shortEnd)
        var rejection = ViewerDismissalEvidence.Rejection.missingRecognition
        var finalLabel = ""
        var finalFrame: CGRect?
        let dismissalReset = XCTNSPredicateExpectation(
            predicate: NSPredicate { candidate, _ in
                finalFrame = (candidate as? XCUIElement)?.frame
                finalLabel = evidence.label
                rejection = ViewerDismissalEvidence.rejection(
                    expectedEpoch: settled.epoch,
                    label: finalLabel,
                    startingFrame: startingFrame,
                    observedFrame: finalFrame,
                )
                return rejection == .none
            },
            object: back,
        )
        let result = XCTWaiter.wait(for: [dismissalReset], timeout: 5)
        recordViewerEvidence("Dismissal and reset", "\(finalLabel), Back: \(String(describing: finalFrame))")
        XCTAssertEqual(result, .completed, "Short dismissal drag: \(rejection.rawValue)")
        XCTAssert(result == .completed)

        app.buttons["media-viewer.more"].tap()
        app.buttons["Info"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["media-viewer.info.date-added"]
            .firstMatch
            .waitForExistence(timeout: 4))
        app.buttons["media-viewer.panel.done"].tap()
        image.swipeDown()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(back.exists)

        app.tabBars.buttons["Collections"].tap()
        let favorites = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Favorites")).firstMatch
        XCTAssertTrue(favorites.waitForExistence(timeout: 5))
        favorites.tap()
        let favoriteItem = app.cells["favorite-action-item.png"]
        XCTAssertTrue(favoriteItem.waitForExistence(timeout: 5), app.debugDescription)
        favoriteItem.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        let removeFavorite = app.buttons["media-library.favorite-action"]
        XCTAssertEqual(removeFavorite.label, "Remove from Favorites")
        let removeFavoriteEnabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isEnabled == true"),
            object: removeFavorite,
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [removeFavoriteEnabled], timeout: 5),
            .completed,
            app.debugDescription,
        )
        removeFavorite.tap()
        let favoriteCommand = "favorite:favorite-action-item.png:false"
        let expectedLog = previousCommands + "|" + favoriteCommand + "|" + favoriteCommand
        let removedFavorite = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", expectedLog),
            object: commandLog,
        )
        let commandWaitResult = XCTWaiter.wait(for: [removedFavorite], timeout: 5)
        XCTAssertEqual(
            commandWaitResult,
            .completed,
            "Expected exact favorite command log: \(expectedLog)\nObserved: \(commandLog.label)\n\(app.debugDescription)",
        )
        back.tap()
        app.navigationBars["Favorites"].buttons["Collections"].tap()

        let album = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Road Trip")).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        album.tap()
        let albumItem = app.cells["album-action-item.png"]
        XCTAssertTrue(albumItem.waitForExistence(timeout: 5), app.debugDescription)
        albumItem.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        app.buttons["media-viewer.more"].tap()
        app.buttons["Remove from Album"].tap()
        let expectedRemovalLog = [
            "favorite:library-action-item.png:true",
            "add:Road Trip:library-action-item.png",
            favoriteCommand,
            favoriteCommand,
            "remove:Road Trip:album-action-item.png",
        ].joined(separator: "|")
        let removalPredicate = NSPredicate(
            format: "identifier == %@ AND label == %@",
            "organization-command-log",
            expectedRemovalLog,
        )
        let removalRecorded = app.staticTexts.matching(removalPredicate).firstMatch
        XCTAssertTrue(
            removalRecorded.waitForExistence(timeout: 5),
            "Expected exact removal history: \(expectedRemovalLog)\nObserved: \(commandLog.label)",
        )
    }

    func testGridPreferenceAlertWaitsForViewerDismissal() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-organization", "--media-viewer", "--viewer-queued-alert"]
        app.launch()

        let item = app.cells["library-action-item.png"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.tap()
        let back = app.buttons["media-viewer.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        let alert = app.alerts["Couldn't Save View Preferences"]
        XCTAssertFalse(alert.exists)
        back.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["OK"].tap()
    }

    private func menuOption(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func visibleGridColumnCount(in grid: XCUIElement) -> Int {
        let cells = grid.cells.allElementsBoundByIndex.filter(\.isHittable)
        guard let firstRow = cells.map(\.frame.minY).min() else {
            return 0
        }

        return cells.count(where: { abs($0.frame.minY - firstRow) < 1 })
    }

    private func selectCompactDensity(in app: XCUIApplication) {
        let options = app.buttons["Display options"]
        XCTAssertTrue(options.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(options.isHittable, app.debugDescription)
        options.tap()
        menuOption("Compact", in: app).tap()
    }

    private func assertCommandRecorded(_ command: String, in commandLog: XCUIElement) {
        let recorded = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", command),
            object: commandLog,
        )
        XCTAssertEqual(XCTWaiter.wait(for: [recorded], timeout: 5), .completed, commandLog.label)
    }

    func testUserScrollCommitsLogicalAnchorThroughStablePositionCallback() {
        let app = XCUIApplication()
        app.launch()

        let scrollView = app.scrollViews["browser.tab-overview.scroll-view"]
        XCTAssertTrue(scrollView.waitForExistence(timeout: 10))

        let savedAnchor = app.staticTexts["browser.tab-overview.saved-anchor"]
        XCTAssertTrue(savedAnchor.waitForExistence(timeout: 10))
        let initialValue = savedAnchor.label
        XCTAssertEqual(initialValue, "anchor-0|commits-0")

        let dragStart = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        let dragEnd = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        dragStart.press(forDuration: 0.1, thenDragTo: dragEnd)

        let anchorWasCommitted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", initialValue),
            object: savedAnchor,
        )
        XCTAssertEqual(XCTWaiter.wait(for: [anchorWasCommitted], timeout: 10), .completed)

        let committedValue = savedAnchor.label.split(separator: "|")
        XCTAssertEqual(committedValue.count, 2)
        XCTAssertNotEqual(committedValue[0], "anchor-0")
        XCTAssertTrue(committedValue[1].hasPrefix("commits-"))
        XCTAssertGreaterThan(Int(committedValue[1].dropFirst("commits-".count)) ?? 0, 0)
    }

    func testReducerAnchorRestorationDoesNotPersistProgrammaticScrollEchoes() {
        let app = XCUIApplication()
        app.launchArguments = ["--restore-last-tab"]
        app.launch()

        let savedAnchor = app.staticTexts["browser.tab-overview.saved-anchor"]
        XCTAssertTrue(savedAnchor.waitForExistence(timeout: 10))
        XCTAssertEqual(savedAnchor.label, "anchor-39|commits-0")

        let restoreState = app.staticTexts["browser.tab-overview.programmatic-restore-state"]
        XCTAssertTrue(restoreState.waitForExistence(timeout: 10))
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "settled"),
            object: restoreState,
        )
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 10), .completed)
        XCTAssertEqual(savedAnchor.label, "anchor-39|commits-0")
    }

    func testTabRemovalReconciliationDoesNotPersistProgrammaticScrollEchoes() {
        let app = XCUIApplication()
        app.launchArguments = ["--reconcile-close-last-tab"]
        app.launch()

        let savedAnchor = app.staticTexts["browser.tab-overview.saved-anchor"]
        XCTAssertTrue(savedAnchor.waitForExistence(timeout: 10))
        XCTAssertEqual(savedAnchor.label, "anchor-39|commits-0")

        let restoreState = app.staticTexts["browser.tab-overview.programmatic-restore-state"]
        XCTAssertTrue(restoreState.waitForExistence(timeout: 10))
        let initialRestoreSettled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "settled"),
            object: restoreState,
        )
        XCTAssertEqual(XCTWaiter.wait(for: [initialRestoreSettled], timeout: 10), .completed)

        let closeButtons = app.buttons.matching(
            NSPredicate(format: "label == %@", "Close Start Page"),
        )
        XCTAssertGreaterThan(closeButtons.count, 0)
        closeButtons.element(boundBy: closeButtons.count - 1).tap()

        let reconciled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "anchor-38|commits-0"),
            object: savedAnchor,
        )
        XCTAssertEqual(XCTWaiter.wait(for: [reconciled], timeout: 10), .completed)
        let reconciliationSettled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "settled"),
            object: restoreState,
        )
        XCTAssertEqual(XCTWaiter.wait(for: [reconciliationSettled], timeout: 10), .completed)
        XCTAssertEqual(savedAnchor.label, "anchor-38|commits-0")
    }

    func testAuthenticatedShellTabsAreAccessibleAndChangeDestinations() {
        let app = XCUIApplication()
        app.launchArguments = ["--vault-lock-control"]
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))

        let collections = app.tabBars.buttons["Collections"]
        XCTAssertTrue(collections.waitForExistence(timeout: 10), app.debugDescription)
        collections.tap()
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 10), app.debugDescription)

        let browser = app.tabBars.buttons["Browser"]
        XCTAssertTrue(browser.waitForExistence(timeout: 10), app.debugDescription)
        browser.tap()
        XCTAssertTrue(app.staticTexts["Start Page"].waitForExistence(timeout: 10), app.debugDescription)

        let library = app.tabBars.buttons["Library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10), app.debugDescription)
        library.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 10), app.debugDescription)

        app.terminate()
    }

    func testPersistentLockControlIsAccessibleAcrossAuthenticatedDestinations() {
        for destination in ["library", "collections", "browser-start", "browser-navigation", "tab-overview"] {
            let app = XCUIApplication()
            app.launchArguments = [
                "--vault-lock-control",
                "--vault-lock-destination=\(destination)",
            ]
            app.launch()
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), destination)

            let lock = assertLockControlIsAccessible(in: app)

            switch destination {
            case "library":
                XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 10))
                assertSettingsIsReachableBesideLock(in: app, lock: lock)
            case "collections":
                XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 10))
                assertSettingsIsReachableBesideLock(in: app, lock: lock)
            case "browser-start":
                let heading = app.staticTexts["Start Page"]
                XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
                assertDoesNotOverlap(lock, heading, context: destination)
                assertBelowLock(lock, heading, context: destination)
                let search = app.textFields["Search or enter website"]
                XCTAssertTrue(search.waitForExistence(timeout: 10))
                assertDoesNotOverlap(lock, search, context: destination)
            case "browser-navigation":
                let address = app.textFields["Search or enter website"]
                XCTAssertTrue(address.waitForExistence(timeout: 10))
                XCTAssertEqual(address.value as? String, "example.com")
                assertDoesNotOverlap(lock, address, context: destination)
                let showTabs = app.buttons
                    .matching(
                        NSPredicate(format: "label BEGINSWITH %@", "Show Tabs"),
                    )
                    .firstMatch
                XCTAssertTrue(showTabs.exists)
                assertDoesNotOverlap(lock, showTabs, context: destination)
            case "tab-overview":
                XCTAssertTrue(app.scrollViews["browser.tab-overview.scroll-view"].waitForExistence(timeout: 10))
                let heading = app.staticTexts["Tabs"]
                XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
                assertDoesNotOverlap(lock, heading, context: destination)
                assertBelowLock(lock, heading, context: destination)
                let newTab = app.buttons["New Tab"]
                XCTAssertTrue(newTab.exists)
                assertDoesNotOverlap(lock, newTab, context: destination)
                assertBelowLock(lock, newTab, context: destination)
                XCTAssertTrue(lock.isEnabled, app.debugDescription)
                lock.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                let fixturePhase = app.staticTexts["vault-lock-control.fixture-phase"]
                XCTAssertTrue(fixturePhase.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertEqual(fixturePhase.label, "vault-phase:locked")
                XCTAssertTrue(app.staticTexts["Calculator display"].waitForExistence(timeout: 10), app.debugDescription)
            default:
                XCTFail("Unexpected destination: \(destination)")
            }

            app.terminate()
        }
    }

    func testSettingsLockReturnsToCalculatorFromTopLevelAndBrowserSettings() {
        for destination in ["top-level", "browser"] {
            let app = XCUIApplication()
            app.launchArguments = ["--vault-lock-control", "--vault-lock-destination=library"]
            app.launch()
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), destination)

            let shellSettings = app.buttons["Settings"]
            XCTAssertTrue(shellSettings.waitForExistence(timeout: 10), app.debugDescription)
            shellSettings.tap()
            XCTAssertTrue(app.staticTexts["Auto-Lock"].waitForExistence(timeout: 10), app.debugDescription)

            if destination == "browser" {
                let browserSettingsCandidates = app.buttons
                    .matching(
                        NSPredicate(format: "label == %@", "Browser"),
                    )
                    .allElementsBoundByIndex
                guard let browserSettings = browserSettingsCandidates.first(where: { $0.isHittable }) else {
                    XCTFail("Browser Settings link was not hittable. \(app.debugDescription)")
                    app.terminate()
                    continue
                }

                browserSettings.tap()
                XCTAssertTrue(app.navigationBars["Browser"].waitForExistence(timeout: 10), app.debugDescription)

                let browserNavigationBar = app.navigationBars["Browser"]
                let navigationButtons = browserNavigationBar.buttons
                XCTAssertGreaterThanOrEqual(navigationButtons.count, 2, app.debugDescription)
                let backButton = navigationButtons.element(boundBy: 0)
                let nestedLockButtons = browserNavigationBar.buttons.matching(identifier: "vault.lock")
                XCTAssertEqual(nestedLockButtons.count, 1, app.debugDescription)
                let nestedLock = nestedLockButtons.firstMatch
                XCTAssertTrue(nestedLock.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertEqual(nestedLock.label, "Lock")
                XCTAssertFalse(nestedLock.frame.intersects(backButton.frame), app.debugDescription)
                tapSettingsLockAndAssertCalculator(
                    nestedLock,
                    dismissing: browserNavigationBar,
                    in: app,
                    context: destination,
                )
            } else {
                let settingsNavigationBar = app.navigationBars["Settings"]
                XCTAssertTrue(settingsNavigationBar.waitForExistence(timeout: 10), app.debugDescription)
                let lockButtons = settingsNavigationBar.buttons.matching(identifier: "vault.lock")
                XCTAssertEqual(lockButtons.count, 1, app.debugDescription)
                let lock = lockButtons.firstMatch
                XCTAssertTrue(lock.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertEqual(lock.label, "Lock")
                XCTAssertFalse(lock.frame.intersects(app.staticTexts["Auto-Lock"].frame), app.debugDescription)
                tapSettingsLockAndAssertCalculator(
                    lock,
                    dismissing: settingsNavigationBar,
                    in: app,
                    context: destination,
                )
            }

            app.terminate()
        }
    }

    func testShowTabsSelectedCardPlacementRegressionFixtureA() {
        runShowTabsFixture(
            fixture: "A",
            selectedIndex: 8,
            anchorIndex: 0,
        )
    }

    func testShowTabsSelectedCardPlacementControlFixtureB() {
        runShowTabsFixture(
            fixture: "B",
            selectedIndex: 0,
            anchorIndex: 12,
        )
    }

    func testShowTabsSelectedCardPlacementAlreadyVisibleControlFixtureC() {
        runShowTabsFixture(
            fixture: "C",
            selectedIndex: 8,
            anchorIndex: 8,
            expectsTransitionTargetRequest: false,
        )
    }

    func testShowTabsSelectedCardPlacementCompactRegressionFixtureA() {
        runShowTabsFixture(
            fixture: "A",
            selectedIndex: 8,
            anchorIndex: 0,
            sizeClass: "compact",
        )
    }

    func testShowTabsSelectedCardPlacementCompactControlFixtureB() {
        runShowTabsFixture(
            fixture: "B",
            selectedIndex: 0,
            anchorIndex: 12,
            sizeClass: "compact",
        )
    }

    func testShowTabsSelectedCardPlacementCompactAlreadyVisibleControlFixtureC() {
        runShowTabsFixture(
            fixture: "C",
            selectedIndex: 8,
            anchorIndex: 8,
            sizeClass: "compact",
            expectsTransitionTargetRequest: false,
        )
    }

    private func assertLockControlIsAccessible(in app: XCUIApplication) -> XCUIElement {
        let lock = app.buttons["vault.lock"]
        XCTAssertTrue(lock.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(lock.label, "Lock")
        XCTAssertTrue(lock.isHittable)
        return lock
    }

    private func assertSettingsIsReachableBesideLock(in app: XCUIApplication, lock: XCUIElement) {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        assertDoesNotOverlap(lock, settings, context: "Library Settings")
        XCTAssertTrue(settings.isHittable, app.debugDescription)
        settings.tap()
        XCTAssertTrue(app.staticTexts["Auto-Lock"].waitForExistence(timeout: 10), app.debugDescription)
    }

    private func tapSettingsLockAndAssertCalculator(
        _ lock: XCUIElement,
        dismissing settingsNavigationBar: XCUIElement,
        in app: XCUIApplication,
        context: String,
    ) {
        XCTAssertTrue(lock.isHittable, "\(context): \(app.debugDescription)")
        lock.tap()

        let fixturePhase = app.staticTexts["vault-lock-control.fixture-phase"]
        XCTAssertTrue(fixturePhase.waitForExistence(timeout: 10), "\(context): \(app.debugDescription)")
        XCTAssertEqual(fixturePhase.label, "vault-phase:locked", context)
        XCTAssertTrue(app.staticTexts["Calculator display"].waitForExistence(timeout: 10), app.debugDescription)

        let settingsDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: settingsNavigationBar,
        )
        XCTAssertEqual(XCTWaiter.wait(for: [settingsDismissed], timeout: 10), .completed, context)
    }

    private func assertDoesNotOverlap(_ lock: XCUIElement, _ control: XCUIElement, context: String) {
        XCTAssertFalse(
            lock.frame.intersects(control.frame),
            "\(context): Lock (\(lock.frame)) overlaps \(control.label) (\(control.frame))",
        )
    }

    private func assertBelowLock(_ lock: XCUIElement, _ control: XCUIElement, context: String) {
        XCTAssertGreaterThanOrEqual(
            control.frame.minY,
            lock.frame.maxY,
            "\(context): \(control.label) (\(control.frame)) is inside the Lock top strip (\(lock.frame))",
        )
    }

    func testContextualQuotaUpgradePresentationCapturesSimulatorEvidence() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-quota-review"]
        app.launch()
        app.activate()

        let quotaHeading = app.staticTexts["Free limit reached"]
        XCTAssertTrue(quotaHeading.waitForExistence(timeout: 10), app.debugDescription)
        let purchase = app.buttons["Purchase Pro"]
        let restore = app.buttons["Restore Purchases"]
        scrollToVisible(restore, in: app)
        XCTAssertTrue(purchase.isHittable, app.debugDescription)
        XCTAssertTrue(restore.isHittable, app.debugDescription)

        captureSimulatorEvidence(named: "contextual-quota-upgrade-available", in: app)
        app.terminate()
    }

    func testRevokedEntitlementPresentationCapturesSimulatorEvidence() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-quota-review", "--library-revoked"]
        app.launch()
        app.activate()

        let notice = app.staticTexts
            .containing(
                NSPredicate(format: "label CONTAINS %@", "Pro is not active or could not be verified"),
            )
            .firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 10), app.debugDescription)
        let purchase = app.buttons["Purchase Pro"]
        let restore = app.buttons["Restore Purchases"]
        scrollToVisible(restore, in: app)
        XCTAssertTrue(purchase.isHittable, app.debugDescription)
        XCTAssertTrue(restore.isHittable, app.debugDescription)

        captureSimulatorEvidence(named: "contextual-quota-upgrade-revoked", in: app)
        app.terminate()
    }

    private func captureSimulatorEvidence(named name: String, in app: XCUIApplication) {
        XCTContext.runActivity(named: name) { activity in
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }
    }

    private func scrollToVisible(_ element: XCUIElement, in app: XCUIApplication) {
        let scrollView = app.scrollViews.firstMatch
        XCTAssertTrue(scrollView.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0 ..< 50 where !element.isHittable {
            scrollView.swipeUp()
        }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    private func runShowTabsFixture(
        fixture: String,
        selectedIndex: Int,
        anchorIndex: Int,
        sizeClass: String = "regular",
        expectsTransitionTargetRequest: Bool = true,
    ) {
        for run in 1 ... 3 {
            let context = "fixture \(fixture), run \(run)"
            let app = XCUIApplication()
            app.launchArguments = [
                "--show-tabs-placement",
                "--show-tabs-placement-size-class=" + sizeClass,
                "--show-tabs-placement-fixture=\(fixture)",
            ]
            app.launch()

            let status = app.staticTexts["browser.show-tabs-placement.status"]
            XCTAssertTrue(
                status.waitForExistence(timeout: 15),
                "\(context): status did not appear",
            )
            XCTAssertEqual(
                app.staticTexts
                    .matching(
                        identifier: "browser.show-tabs-placement.status",
                    )
                    .count,
                1,
                "\(context): expected one fixture status",
            )

            let showTabs = app.buttons
                .matching(
                    NSPredicate(format: "label == %@", "Show Tabs, 24 tabs"),
                )
                .firstMatch
            XCTAssertTrue(
                showTabs.waitForExistence(timeout: 10),
                "\(context): production Show Tabs button did not appear",
            )
            XCTAssertTrue(
                showTabs.isHittable,
                "\(context): production Show Tabs button was not hittable",
            )

            let initialStatus = ShowTabsPlacementStatusFields(status.label)
            XCTAssertEqual(initialStatus.value(for: "fixture"), fixture, context)
            XCTAssertEqual(
                initialStatus.value(for: "selected"),
                "\(selectedIndex)",
                context,
            )
            XCTAssertEqual(
                initialStatus.value(for: "anchor"),
                "\(anchorIndex)",
                context,
            )
            XCTAssertEqual(initialStatus.value(for: "sizeClass"), sizeClass, context)

            showTabs.tap()

            let transitionFinished = XCTNSPredicateExpectation(
                predicate: NSPredicate { object, _ in
                    guard let statusElement = object as? XCUIElement else {
                        return false
                    }

                    let label = statusElement.label
                    let failed = label.contains("sawMissingDestination=true")
                        || label.contains("sawPresentationUnavailable=true")
                    let completed = label.contains("animatorCompleted=true")
                        && label.contains("transitionReleased=true")
                    return failed || completed
                },
                object: status,
            )
            XCTAssertEqual(
                XCTWaiter.wait(for: [transitionFinished], timeout: 30),
                .completed,
                "\(context): transition did not reach a terminal observation",
            )

            let finalStatus = ShowTabsPlacementStatusFields(status.label)
            let finalContext = "\(context): \(status.label)"
            XCTAssertEqual(
                finalStatus.value(for: "targetRequested"),
                String(expectsTransitionTargetRequest),
                finalContext,
            )
            XCTAssertEqual(finalStatus.value(for: "targetReady"), "true", finalContext)
            XCTAssertEqual(
                finalStatus.value(for: "targetContainedAtReady"),
                "true",
                finalContext,
            )
            XCTAssertEqual(finalStatus.value(for: "readySettled"), "true", finalContext)
            XCTAssertEqual(finalStatus.value(for: "readyObservationCount"), "1", finalContext)
            XCTAssertEqual(finalStatus.value(for: "readinessViolation"), "false", finalContext)
            XCTAssertEqual(finalStatus.value(for: "sawMissingDestination"), "false", finalContext)
            XCTAssertEqual(
                finalStatus.value(for: "sawPresentationUnavailable"),
                "false",
                finalContext,
            )
            XCTAssertEqual(finalStatus.value(for: "targetContained"), "true", finalContext)
            XCTAssertEqual(finalStatus.value(for: "scrollPhase"), "idle", finalContext)
            XCTAssertEqual(finalStatus.value(for: "animatorCreated"), "true", finalContext)
            XCTAssertEqual(finalStatus.value(for: "animatorCompleted"), "true", finalContext)
            XCTAssertEqual(finalStatus.value(for: "animatorCompletion"), "end", finalContext)
            XCTAssertEqual(finalStatus.value(for: "execution"), "geometry", finalContext)
            XCTAssertEqual(finalStatus.value(for: "terminal"), "revealed", finalContext)
            XCTAssertEqual(finalStatus.value(for: "transitionActive"), "false", finalContext)
            XCTAssertEqual(
                finalStatus.value(for: "transitionRequestCount"),
                expectsTransitionTargetRequest ? "1" : "0",
                finalContext,
            )
            XCTAssertEqual(
                finalStatus.value(for: "transitionReleaseCount"),
                expectsTransitionTargetRequest ? "1" : "0",
                finalContext,
            )
            XCTAssertEqual(finalStatus.value(for: "transitionReleased"), "true", finalContext)
            XCTAssertEqual(
                finalStatus.value(for: "anchor"),
                "\(anchorIndex)",
                "\(context): saved logical anchor changed",
            )

            XCTAssertEqual(finalStatus.value(for: "anchorChangeCount"), "0", finalContext)
            XCTAssertEqual(finalStatus.value(for: "anchorMissing"), "false", finalContext)
            XCTAssertEqual(
                finalStatus.value(for: "live"),
                String(selectedIndex),
                finalContext + ": live transition destination did not match selected tab",
            )

            let statusAttachment = XCTAttachment(string: status.label)
            statusAttachment.name = "show-tabs-placement-\(fixture)-run-\(run)"
            statusAttachment.lifetime = .keepAlways
            add(statusAttachment)
            app.terminate()
        }
    }
}

private struct ShowTabsPlacementStatusFields {
    private let values: [String: String]

    init(_ label: String) {
        values = Dictionary(
            uniqueKeysWithValues: label.split(separator: "|").compactMap { component in
                guard let separator = component.firstIndex(of: "=") else {
                    return nil
                }

                let key = String(component[..<separator])
                let value = String(component[component.index(after: separator)...])
                return (key, value)
            },
        )
    }

    func value(for key: String) -> String? {
        values[key]
    }
}

private struct ViewerDismissalEvidence {
    enum Phase: String {
        case fit
        case zoomed
        case recognized
        case displaced
        case reset
    }

    enum Rejection: String {
        case none
        case invalidEpoch = "viewer observation became invalid or changed epoch"
        case missingRecognition = "dismissal pan was not recognized"
        case missingDisplacement = "no downward presentation displacement was observed"
        case missingReset = "displaced viewer did not settle at its reference geometry"
        case backFrameMismatch = "Back rectangle did not exactly match its reference"
    }

    let phase: Phase
    let epoch: String
    let label: String

    init?(_ label: String) {
        let fields = label.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count >= 2, !fields[1].isEmpty, let parsedPhase = Phase(rawValue: String(fields[0])) else {
            return nil
        }

        phase = parsedPhase
        epoch = String(fields[1])
        self.label = label
    }

    static func rejection(
        expectedEpoch: String,
        label: String,
        startingFrame: CGRect,
        observedFrame: CGRect?,
    ) -> Rejection {
        guard let status = Self(label), status.epoch == expectedEpoch else {
            return .invalidEpoch
        }

        switch status.phase {
        case .fit,
             .zoomed:
            return .missingRecognition
        case .recognized:
            return .missingDisplacement
        case .displaced:
            return .missingReset
        case .reset:
            return observedFrame == startingFrame ? .none : .backFrameMismatch
        }
    }
}
