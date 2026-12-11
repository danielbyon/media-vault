"""Required comparisons for the two snapshot commands, maintained from the Swift tests.

Each entry binds a Swift Testing method to a committed reference. Some references are
named after a shared assertion helper, and the hosted root compares the same pixels
in two different lifecycle phases. Review this roster when changing either contract.
"""

from typing import NamedTuple


class Capture(NamedTuple):
    target: str
    method: str
    phase: str
    reference: str


def single_images(methods):
    return {method: [f"{method}.1.png"] for method in methods}


def browser_images(stem, names):
    return [f"{stem}.{name}.png" for name in names]


PACKAGE_SUITES = {
    ("AppFeatureTests", "VaultFeatureViewSnapshotTests"): single_images((
        "setupCompactPhone", "authenticationLargePhone", "authenticatedShellRegularWidthIPad",
        "authenticatedShellCompactPhone", "authenticatedShellCollectionsRegularWidthIPad",
        "authenticatedShellBrowserRegularWidthIPad", "authenticatedShellBrowserOverviewRegularWidthIPad",
    )),
    ("CalculatorFeatureTests", "CalculatorViewSnapshotTests"): single_images((
        "initialCompactPhone", "initialRegularWidthLayout", "narrowRegularWidthLayout",
        "accessibilityDynamicTypeUsesVerticalLayout", "completedLargePhone", "errorRegularWidthIPad",
        "hiddenCaptureRegularWidthIPad", "failedHiddenCandidateRegularWidthIPad",
    )),
    ("PresentationSupportTests", "ScenePrivacyCoverCalculatorSnapshotTests"): {
        "compactPhoneSnapshot": ["compactPhone.1.png"],
        "regularIPadSnapshot": ["regularIPad.1.png"],
    },
    ("BrowserFeatureTests", "BrowserViewSnapshotTests"): {
        "freshStartPage": browser_images("snapshot-_-named-config", ["fresh-start-page-compact-phone"]),
        "bookmarkStartPage": browser_images("snapshot-_-named-config", ["bookmark-order-large-phone"]),
        "loadedChromeAcrossSizeClasses": browser_images("snapshot-_-named-config", [
            "loaded-chrome-compact-phone", "loaded-chrome-regular-ipad",
        ]),
        "loading": browser_images("snapshot-_-named-config", ["loading-large-phone"]),
        "error": browser_images("snapshot-_-named-config", ["error-compact-phone"]),
        "overview": browser_images("snapshot-_-named-config", [
            "tab-overview-compact-phone", "tab-overview-large-phone", "tab-overview-regular-ipad",
        ]),
        "overviewLargeContentSize": ["overviewLargeContentSize.tab-overview-large-content-size-compact-phone.png"],
        "reducedMotion": ["reducedMotion.reduced-motion-compact-phone.png"],
        "bookmarkEditors": browser_images("presentationSnapshot-_-named-config", [
            "bookmark-editor-add", "bookmark-editor-validation", "bookmark-editor-existing",
        ]),
        "browserLibrary": browser_images("presentationSnapshot-_-named-config", [
            f"library-{tab}{state}-regular-ipad"
            for tab in ("bookmarks", "history") for state in ("-empty", "", "-empty-search")
        ]),
        "settings": browser_images("presentationSnapshot-_-named-config", [
            "settings-browser-large-phone", "settings-browser-ephemeral-confirmation-large-phone",
            "settings-browser-ephemeral-reset-confirmation-large-phone", "settings-browser-ask-every-time-large-phone",
        ]),
    },
    ("MediaLibraryTests", "MediaLibrarySnapshotTests"): {
        **single_images((
            "emptyLibraryCompactPhone", "committedStillRegularWidthIPad", "unsupportedImportCompactPhone",
            "populatedCollectionsCompactPhone", "favoritesCompactPhone", "albumDetailRegularWidthIPad",
            "newAlbumFromSelectionCompactPhone", "addToAlbumCompactPhone", "deleteAlbumConfirmationCompactPhone",
            "inlineAlbumNamingCompactPhone",
        )),
        **{method: [f"{method}.1.txt"] for method in (
            "sourceNormalization", "compoundDuplicateIdentity", "persistedDomainMapping",
            "persistedIngestionJournalMapping", "persistedAlbumChronology",
        )},
        "stillImageViewer": ["stillImageViewer.phone.png", "stillImageViewer.tablet.png", "stillImageViewer.unavailable.png"],
        "stillImageViewerZoom": ["stillImageViewerZoom.fit.png", "stillImageViewerZoom.zoomed.png"],
        "populatedStillImageViewer": ["populatedStillImageViewer.phone.png", "populatedStillImageViewer.tablet.png"],
        "adaptiveLibraryGridSnapshots": [
            f"adaptiveLibraryGridSnapshots.library-grid-{width}-{density}.png"
            for width in ("compact-phone", "large-phone", "regular-ipad")
            for density in ("large", "medium", "small", "compact")
        ],
    },
}


def package_captures():
    for (target, suite), methods in PACKAGE_SUITES.items():
        directory = f"Packages/ApplicationFoundation/Tests/{target}/__Snapshots__/{suite}"
        for method, filenames in methods.items():
            for filename in filenames:
                yield Capture(target, f"{suite}/{method}()", "comparison", f"{directory}/{filename}")


def root_captures(scale):
    suite = "RootSurfaceSnapshotTests"
    directory = f"AppTests/__Snapshots__/{suite}"
    yield Capture("AppTests", f"{suite}/rootStateSnapshot()", "comparison", f"{directory}/rootStateSnapshot.1.txt")
    suffix = "1" if scale == 2 else "3x"
    for method in ("compactPhoneSnapshot", "largePhoneSnapshot", "regularWidthIPadSnapshot"):
        yield Capture("AppTests", f"{suite}/{method}()", "comparison", f"{directory}/{method}.{suffix}.png")


def hosted_captures(scale):
    method = "AppHostedUITests/ScenePrivacyCoverTests/rootPresentationSnapshotsCoverPrimaryShellStates()"
    directory = "AppHostedTests/__Snapshots__/ScenePrivacyCoverTests"
    stem = "assertRootPresentationContentSnapshot-of-layout-name.root-content-v1-"
    suffix = "" if scale == 2 else "-3x"
    for layout in ("compact-iphone", "regular-ipad"):
        for phase, surface in (
            ("locked", "calculator"), ("authenticated", "library"), ("resumed", "library"), ("expired", "calculator"),
        ):
            yield Capture("AppHostedTests", method, phase, f"{directory}/{stem}{surface}-{layout}{suffix}.png")


def expected_captures(command, result, scale):
    """Return the obligations for one result at its physical display scale."""
    if command == "test-snapshots" and scale == 2:
        if result == "ApplicationFoundation":
            return tuple(package_captures())
        if result == "App":
            return (*root_captures(scale), *hosted_captures(scale))
    if command == "test-native-snapshots" and scale in (2, 3):
        if result == "AppTests":
            return tuple(root_captures(scale))
        if result == "AppHostedTests":
            return tuple(hosted_captures(scale))
    raise ValueError(f"unsupported snapshot command, result or scale: {command}, {result}, {scale}x")
