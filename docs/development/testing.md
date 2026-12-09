# Test Gates

Local and CI test gates require Xcode 27.2 release build `27B52` and the iOS
27.2 simulator runtime build `24B8117`. The toolchain wrapper checks both before
running a command and stops if either is missing. It does not download simulator
runtimes. CI also records the runner image, source revision, and selected
simulator UDID.

Three test commands run as blocking CI gates. `make test` checks functional
behavior on iPhone and the hosted privacy sentinel on iPad.
`make test-snapshots` compares visual snapshots against the canonical 2x iPad
baseline. `make test-native-snapshots` qualifies the focused root and hosted
snapshots at the destination's native scale, defaulting to the 3x iPhone.

The functional gate also runs the still-image viewer's focused interaction
tests in the `BrowserTabOverviewUITests` scheme. These tests drive UIKit
gestures through the authenticated shell and check that queued grid alerts
wait until the viewer closes. The iPad hosted privacy selection checks that
native scene concealment retires the viewer's presentation token. The
canonical snapshot gate includes the viewer references in
`MediaLibrarySnapshotTests`.

## Privacy test layers

Privacy coverage uses three layers so UIKit protection does not depend on
pixel-perfect full-window images.

| Layer | Purpose and coverage | Command |
| --- | --- | --- |
| A. Policy and session state | `ScenePrivacyCoverPolicyTests`, `RootFeatureTests`, and `VaultShellFeatureTests.navigationStateTracksTabsAndSettings` cover policy transitions, lock timing, cancellation, verification ordering, expired returns, tab selection, and Settings state transitions with deterministic state and clocks. | `make test` |
| B. UIKit protection behavior | App-hosted `ScenePrivacyCoverTests` exercise the real `RootView`, TCA store, scene, primary window, calculator decoy, and separate cover window. The hosted suites check attachment, occlusion, hit-test and accessibility isolation, reveal ordering, expiry, and cleanup without golden full-window snapshot comparisons. The sentinel-occlusion test runs on both the iPhone and canonical iPad destinations to exercise compact and regular fixtures. `BrowserTabOverviewUITests/BrowserTabOverviewScrollUITests.testAuthenticatedShellTabsAreAccessibleAndChangeDestinations` checks Collections, Browser, and Library navigation in the simulator's default layout; it does not establish the two-layout privacy fixture matrix. | `make test` for hosted behavior; separate `BrowserTabOverviewUITests` selectors below |
| C. Native presentation snapshots | SnapshotTesting compares production calculator and Library content at compact and regular sizes. Locked and expired states share calculator references; authenticated and resumed states share Library references. The shell's rendered controls are covered by Layer B. Separate calculator snapshots cover the overlay's glyphs, keys, colors, and layout. Comparisons are exact. | `make test-snapshots`; focused root/hosted native-scale checks use `make test-native-snapshots` |

`make test` runs Layer A and the app-hosted part of Layer B. The iPhone
invocations skip root-surface snapshots, hosted presentation snapshots, and
the five package snapshot suites. A separate App invocation on the canonical
iPad runs `rootPrivacyCoverSynchronouslyOccludesPrivateSentinel`; on iPad that
test exercises both the compact and regular fixtures. Shell navigation and
Lock-control UI tests run separately in the `BrowserTabOverviewUITests`
scheme. `make test-snapshots` runs Layer C and the repository's other exact
visual suites. UIKit protection is checked through state, accessibility,
hit-testing, and synthetic private-pixel occlusion assertions.

The hosted privacy behavior tests cover compact and regular fixtures in
`make test`. Shell-control UI tests run in the separate
`BrowserTabOverviewUITests` scheme.

Layer B privacy fixtures use 320x568 compact and 1024x1366 regular dimensions.
`BrowserTabOverviewUITests` use simulator-default geometry and do not assert a
compact/regular trait pair. Layer C regular content snapshots use the 834x1194
iPad Pro fixture. The regular-width layouts use distinct dimensions for the
behavior and snapshot layers.

### Legacy privacy coverage migration

The tables map each former lifecycle assertion and the 16 full-window
references removed by this candidate to its replacement coverage. Before the
removal, the replacement behavior tests and presentation snapshots passed
locally. The evidence statuses in this migration table record the
pre-correction baseline; the corrective qualification is recorded in Section 7.
Historical CI run `42738343511` failed on three full-window captures
from a different host; the cause remains unknown. Later CI run `42774304680`
passed on the pre-correction candidate at `636bf7687f9fca95fa3dce94b23e874144f4a1b7`.
Its first snapshot attempt stopped when the XCTest runner hung before it
connected to the simulator. The successful second attempt passed the updated
snapshot suites. That CI result does not cover later corrective commits.

| Former assertion group | Layer | Current test or identity | Coverage | Evidence status | Qualification gate |
| --- | --- | --- | --- | --- | --- |
| `coveredSceneInstallsSceneBoundBarrier` | A, B | `ScenePrivacyCoverPolicyTests.activeSceneFollowsCallerCoverageUpdates`; `coveredSceneInstallsSceneBoundBarrier`; `rootPrivacyCoverSynchronouslyOccludesPrivateSentinel`; `BrowserTabOverviewUITests/BrowserTabOverviewScrollUITests.testAuthenticatedShellTabsAreAccessibleAndChangeDestinations` | Policy state, cover-window contract, modal accessibility, same-scene cover level above the primary window, direct hit-testing to visible interactive cover content, and shell actions in the UI-test simulator's default layout. The touch-delivery path is not executed. | Passed in final local Layer A/B qualification. | `A/B gate` |
| `hiddenCoverIsLaidOutBeforeFirstDeactivation` | B | `hiddenCoverIsLaidOutBeforeFirstDeactivation`; `rootPrivacyCoverSynchronouslyOccludesPrivateSentinel`; `rootPrivacyReturnAndExpiryOrdering` through `expectRootPrivacyCoverAttached` | Initial cover attachment, hidden state, loaded controller, nonzero bounds and frames, accessibility traits, and layout before deactivation in both layouts. | Passed in final local Layer A/B qualification. | `A/B gate` |
| `sceneWillDeactivateImmediatelyShowsPrimaryDecoy` | B | `sceneWillDeactivateImmediatelyShowsPrimaryDecoy`; `rootPrivacyCoverSynchronouslyOccludesPrivateSentinel` | Library and Browser decoy behavior in the iPhone test run, plus synthetic sentinel occlusion in compact and regular fixtures on the iPad run. | Passed in final local Layer A/B qualification. | `A/B gate` |
| `sceneDidEnterBackgroundImmediatelyShowsPrimaryDecoy` | B | `sceneDidEnterBackgroundImmediatelyShowsPrimaryDecoy`; `rootPrivacyReturnAndExpiryOrdering`; `rootPrivacyCoverSynchronouslyOccludesPrivateSentinel` | Background notification, cover visibility, and return ordering in hosted behavior tests; synthetic sentinel occlusion runs in compact and regular fixtures on iPad. | Passed in final local Layer A/B qualification. | `A/B gate` |
| `calculatorFaceFitsCompactPhoneAndWideIPadLayouts` | B, C | `calculatorFaceFitsCompactPhoneAndWideIPadLayouts`; `ScenePrivacyCoverCalculatorSnapshotTests.compactPhoneSnapshot`; `ScenePrivacyCoverCalculatorSnapshotTests.regularIPadSnapshot` | Production calculator layout at compact and regular sizes. | Exact snapshots passed; the key-geometry mutation failed all 8 snapshots as expected. | `A/B gate` and `C gate` |
| `validatedCallerUpdateRevealsAfterInactiveCoverage` | A, B | `ScenePrivacyCoverPolicyTests.validatedUpdateAfterActivationRevealsScene`; `validatedCallerUpdateRevealsAfterInactiveCoverage`; `rootPrivacyReturnAndExpiryOrdering` | Validation ordering, cover presence before reveal, and post-activation reveal. | Passed in final local Layer A/B qualification. | `A/B gate` |
| `coveredCallerUpdateBeforeWillDeactivateRemainsAcknowledged` | A, B | `ScenePrivacyCoverPolicyTests.coverageBeforeDeactivationAcknowledgesTransition`; `coveredCallerUpdateBeforeWillDeactivateRemainsAcknowledged` | Coverage acknowledged before deactivation and retained through the transition. | Passed in final local Layer A/B qualification. | `A/B gate` |
| `staleUncoveredUpdateDoesNotRevealAfterActivation` | A, B | `ScenePrivacyCoverPolicyTests.staleUncoveredUpdateNeedsCoverageAcknowledgement`; `staleUncoveredUpdateDoesNotRevealAfterActivation` | A stale uncovered result cannot reveal without the required acknowledgement. | Passed in final local Layer A/B qualification. | `A/B gate` |
| `validatedCallerUpdateBeforeActivationRevealsAfterActivation` | A, B | `ScenePrivacyCoverPolicyTests.validatedUpdateBeforeActivationWaitsForActivation`; `validatedCallerUpdateBeforeActivationRevealsAfterActivation` | A validated update remains covered until scene activation. | Passed in final local Layer A/B qualification. | `A/B gate` |
| `initiallyCoveredInactiveSceneWaitsForActivation` | A, B | `ScenePrivacyCoverPolicyTests.initiallyInactiveSceneWaitsForActivation`; `initiallyCoveredInactiveSceneWaitsForActivation` | Initial inactive coverage remains closed until activation and validation. | Passed in final local Layer A/B qualification. | `A/B gate` |

The 16 retired images formed eight groups: one primary-window image per layout,
plus scene-cover images for inactive and background states.

| Former lifecycle reference group | Layer | Current test or identity | Coverage | Evidence status | Qualification gate |
| --- | --- | --- | --- | --- | --- |
| Authenticated active primary window | B, C | `BrowserTabOverviewUITests/BrowserTabOverviewScrollUITests.testAuthenticatedShellTabsAreAccessibleAndChangeDestinations`; `BrowserTabOverviewUITests/BrowserTabOverviewScrollUITests.testPersistentLockControlIsAccessibleAcrossAuthenticatedDestinations`; `root-content-v1-library-compact-iphone`; `root-content-v1-library-regular-ipad` | Root-content captures show authenticated Library content at compact and regular widths; separate UI tests exercise tab navigation and Lock control. | Strict root-content snapshots passed; the Library-control mutation failed the new root-presentation snapshot. The two focused UI tests passed separately. | `A/B gate` and `C gate` |
| Inactive protected primary window | B | `rootPrivacyCoverSynchronouslyOccludesPrivateSentinel` | Pixel occlusion, same-scene cover level above the primary window, and hit-test routing to a visible interactive cover descendant. Root-content calculator snapshots separately cover the locked decoy presentation. | The alpha-zero privacy mutation failed the alpha and private-pixel occlusion assertions; exact snapshots passed after restoration. | `A/B gate` |
| Inactive protected scene cover | B | `coveredSceneInstallsSceneBoundBarrier`; `rootPrivacyCoverSynchronouslyOccludesPrivateSentinel` | Cover visibility, key status, modal accessibility, cover level above the primary window, and direct hit-test routing in both layouts. | Layer B passed; the test checks cover level above the primary window and direct cover hit testing, not scene-wide ordering. | `A/B gate` |
| Background protected primary window | B | `rootPrivacyReturnAndExpiryOrdering`; `rootPrivacyCoverSynchronouslyOccludesPrivateSentinel` | Background grace, cover retention, sentinel occlusion, and primary-window state at both layouts. | Functional CI passed the behavior tests; the three old full-window captures were the only snapshot failures. | `A/B gate` |
| Background protected scene cover | B | `rootPrivacyReturnAndExpiryOrdering` | Cover remains visible and key during background grace and expiry at both layouts. | Functional CI passed the behavior tests; the three old full-window captures were the only snapshot failures. | `A/B gate` |
| Locked calculator decoy primary window | B, C | Calculator face checks; `root-content-v1-calculator-compact-iphone`; `root-content-v1-calculator-regular-ipad` | Production calculator content at both layouts. | The new native calculator snapshots failed 2/2 under the key-height mutation; the legacy calculator suite failed 8/8. | `A/B gate` and `C gate` |
| Resumed authenticated primary window | B, C | `rootPrivacyReturnAndExpiryOrdering`; `root-content-v1-library-compact-iphone`; `root-content-v1-library-regular-ipad` | Validated return ordering and Library content at both layouts. | The Import-control style mutation failed the root-presentation snapshot test; strict snapshots passed after restoration. | `A/B gate` and `C gate` |
| Expired return before authentication | B, C | `rootPrivacyReturnAndExpiryOrdering`; `root-content-v1-calculator-compact-iphone`; `root-content-v1-calculator-regular-ipad` | Expiry during cover, reveal ordering, and calculator content at both layouts. | Expiry and decoy behavior passed in Layer B; exact snapshots passed after restoration. | `A/B gate` and `C gate` |

The four Layer C content identities are
`root-content-v1-calculator-compact-iphone`,
`root-content-v1-calculator-regular-ipad`,
`root-content-v1-library-compact-iphone`, and
`root-content-v1-library-regular-ipad`. Locked and expired states share the
calculator identity. Authenticated and resumed states share the Library
identity. Xcode 27.2 build 27B52 and iOS 27.2 build 24B8117 recorded these
references on the canonical 2x iPad Pro 11-inch (M5). The three old
cross-host full-window failures belong to the historical run above. The later
green run used the migrated selectors after those references were removed.

## 1. Functional test gate

Run `make test`. The command uses `IPHONE_DESTINATION`, which defaults to
`platform=iOS Simulator,name=iPhone 17,OS=27.2`.

The App scheme includes the `AppTests` and `AppHostedTests` test bundles.
The functional gate builds the Debug App test products once on the verified
iPhone destination, then runs separate iPhone and iPad selections with
`test-without-building`. Each selection revalidates its destination and writes
its own result bundle. The package and viewer interaction selections keep
their existing build and test commands.
The iPhone App invocation skips the root-surface and hosted presentation
snapshots, plus the hosted grid-preference protection test. Their selectors
are:

- `-skip-testing:AppTests/RootSurfaceSnapshotTests`
- `-skip-testing:'AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/rootPresentationSnapshotsCoverPrimaryShellStates()'`
- `-skip-testing:'AppHostedTests/AppHostedUITests/MediaGridPreferencesProtectionTests/atomicPublicationPreservesVaultProtection()'`

The package atomic-publication test must pass. It checks successful initial
and replacement writes, the published file attributes and backup exclusion,
changed archive bytes, and reload. The hosted test is still directly selectable
for device qualification. On a physical device it requires `.complete` after
both writes and attaches the observed attributes. Reassess the
[recorded device evidence](https://github.com/danielbyon/media-vault/pull/129)
if publication or replacement changes, the protection or backup policy changes,
or the supported device configuration changes in a way that affects those
guarantees.

The ApplicationFoundation package scheme runs every test target except these
five snapshot suites:

1. `AppFeatureTests/VaultFeatureViewSnapshotTests`
2. `CalculatorFeatureTests/CalculatorViewSnapshotTests`
3. `MediaLibraryTests/MediaLibrarySnapshotTests`
4. `BrowserFeatureTests/BrowserViewSnapshotTests`
5. `PresentationSupportTests/ScenePrivacyCoverCalculatorSnapshotTests`

The original functional-gate baseline recorded 77 passing App tests and 446
passing ApplicationFoundation tests. These are baseline counts, not results
for the current candidate. `make test` also runs the sentinel-occlusion test
on `IPAD_DESTINATION`, which defaults to the canonical iPad Pro 11-inch (M5).
Set `VERIFIED_IPAD_SIMULATOR_UDID` to select a verified device explicitly.
The iPad result must contain both sentinel and viewer-token retirement layouts
and all 14 viewer-pixel surface and layout combinations. The viewer UI result
must contain both selected methods. Each required test and argument must pass.
A positive bundle count alone cannot detect a partially matched selection.

The viewer gesture test waits for the selected image to zoom, return to fit,
and hold the same presentation geometry across two consecutive display
samples before reading the Back button's reference rectangle. The opted-in
test host observes the existing UIKit dismissal pan and samples the pager
and image in window coordinates. The short drag must begin dismissal, move
both surfaces down, and end with both surfaces settled at their original
geometry. The same five-second waiter also requires an exact match for the
Back rectangle. XCTest keeps the fit, displacement, and reset measurements
in the result bundle.

The large-original thumbnail regression decodes one synthetic 8064×6048 JPEG
through the file repository and checks the decoded 4096×3072 output. It also
checks rejection of corrupt image bytes whose length and digest match the
stored metadata. Earlier process-memory measurements remain in
[the historical qualification record](https://github.com/danielbyon/media-vault/pull/129).
That measurement had no enforced threshold. Physical iPhone viewer retention
is tracked in [Issue #133](https://github.com/danielbyon/media-vault/issues/133).

`make all` runs `lint`, `build`, and `test`, including the iPad sentinel test.
It does not run snapshot suites. Snapshot evidence comes from
`make test-snapshots`.

## 2. Two-times iPad snapshot gate

Run `make test-snapshots`. The command uses `SNAPSHOT_DESTINATION`, which
defaults to `IPAD_DESTINATION`:
`platform=iOS Simulator,name=iPad Pro 11-inch (M5),OS=27.2`.

The canonical model is the iPad Pro 11-inch (M5) on iOS 27.2. The iPad mini
(A17 Pro) is available locally, but its availability on the `xcode-27` CI
runner is unverified. The implementation keeps one model for local and CI use
and does not switch models automatically.

The selected simulator reports:

- Runtime build: `24B8117`
- Main-screen scale: `2.000000`
- Main-screen size: `1668` by `2420` pixels
- Model identifier: `iPad17,2`

The App scheme runs these selections:

1. `AppTests/RootSurfaceSnapshotTests`
2. The hosted root presentation snapshot method.

The hosted root presentation method snapshots production content views with
SnapshotTesting's native SwiftUI `.image(layout:traits:)` strategy and its
default non-window capture. Locked and expired-return states snapshot
`decoySession.rootView`; authenticated and resumed states snapshot
`MediaLibraryView` after its load completes. Each pair shares the same
reference identity at compact phone and regular iPad sizes. These images cover
calculator and Library content, not shell toolbar, tabs, or material surfaces.
`VaultShellFeatureTests.navigationStateTracksTabsAndSettings` checks tab and
Settings reducer transitions. The separate `BrowserTabOverviewUITests` scheme
contains
`BrowserTabOverviewScrollUITests.testAuthenticatedShellTabsAreAccessibleAndChangeDestinations`,
which navigates among Collections, Browser, and Library;
`testPersistentLockControlIsAccessibleAcrossAuthenticatedDestinations`, which
checks the persistent Lock control in selected authenticated destinations; and
`testSettingsLockReturnsToCalculatorFromTopLevelAndBrowserSettings`, which
checks the Settings Lock action from top-level Settings and Browser Settings.
These UI tests are outside `make test`; they do not prove the two-layout
fixture matrix or PAC-1/TAC-5, which remain deferred to Issue #59.
The hosted Layer C selector is:

`-only-testing:'AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/rootPresentationSnapshotsCoverPrimaryShellStates()'`

The separate shell UI command targets the simulator's default layout:

```sh
./Scripts/with-xcode-27.2.sh xcodebuild \
  -workspace App.xcworkspace \
  -scheme BrowserTabOverviewUITests \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=27.2' \
  -parallel-testing-enabled NO \
  -only-testing:BrowserTabOverviewUITests/BrowserTabOverviewScrollUITests/testAuthenticatedShellTabsAreAccessibleAndChangeDestinations \
  -only-testing:BrowserTabOverviewUITests/BrowserTabOverviewScrollUITests/testPersistentLockControlIsAccessibleAcrossAuthenticatedDestinations \
  -only-testing:BrowserTabOverviewUITests/BrowserTabOverviewScrollUITests/testSettingsLockReturnsToCalculatorFromTopLevelAndBrowserSettings \
  test
```

The ApplicationFoundation scheme runs these five package snapshot suites:

1. `AppFeatureTests/VaultFeatureViewSnapshotTests`
2. `CalculatorFeatureTests/CalculatorViewSnapshotTests`
3. `MediaLibraryTests/MediaLibrarySnapshotTests`
4. `BrowserFeatureTests/BrowserViewSnapshotTests`
5. `PresentationSupportTests/ScenePrivacyCoverCalculatorSnapshotTests`

The historical privacy migration went from 32 to 34 package snapshot tests
and kept 5 App snapshot tests.
Both result bundles must contain passing results for their required
selections. The App result checks the three root image methods, the root
structural method and the hosted presentation method by identity. The package
result checks each selected suite and the required adaptive grid, still-image
viewer and privacy-cover calculator methods.

Baseline HEAD contains 37 snapshot methods and 65 reference files: 61 PNG
files and 4 text files. The canonical 2x baseline contains 39 methods and 55 reference
files: 51 PNG files and 4 text files. It adds one hosted root-presentation
method, a two-case calculator suite, four hosted content references, and two
calculator references, and retires the 16 full-window lifecycle images.

| Suite | Snapshot methods | PNG references | Text references |
| --- | ---: | ---: | ---: |
| `RootSurfaceSnapshotTests` | 4 | 3 | 1 |
| `VaultFeatureViewSnapshotTests` | 7 | 7 | 0 |
| `CalculatorViewSnapshotTests` | 8 | 8 | 0 |
| `MediaLibrarySnapshotTests` | 6 | 3 | 3 |
| `BrowserViewSnapshotTests` | 11 | 24 | 0 |
| `ScenePrivacyCoverCalculatorSnapshotTests` | 2 | 2 | 0 |
| `ScenePrivacyCoverTests` | 1 | 4 | 0 |

The 44 PNG references from the original baseline migration use the 2x rendering
scale for the canonical destination. That migration replaced all 44 PNG
references with suite-and-method paths and preserved the four text references.
The 44 migrated images were checked against the prior 3x references for the
expected 1.5x pixel-scale relationship and layout-equivalent content. The 16
former hosted privacy references covered these states and windows at compact
and regular widths. Their names remain here as migration history; their image
files are no longer snapshot inputs. The compact-phone states were captured as
compact fixtures by the canonical iPad snapshot run:

- Authenticated active, primary window:
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-authenticated-primary-window-compact-iphone.png`
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-authenticated-primary-window-regular-ipad.png`
- Inactive protected, primary window:
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-inactive-protected-primary-window-compact-iphone.png`
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-inactive-protected-primary-window-regular-ipad.png`
- Inactive protected, scene cover:
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-inactive-protected-scene-cover-compact-iphone.png`
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-inactive-protected-scene-cover-regular-ipad.png`
- Background protected, primary window:
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-background-protected-primary-window-compact-iphone.png`
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-background-protected-primary-window-regular-ipad.png`
- Background protected, scene cover:
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-background-protected-scene-cover-compact-iphone.png`
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-background-protected-scene-cover-regular-ipad.png`
- Locked calculator decoy, primary window:
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-locked-decoy-primary-window-compact-iphone.png`
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-locked-decoy-primary-window-regular-ipad.png`
- Resumed authenticated, primary window:
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-resumed-primary-window-compact-iphone.png`
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-resumed-primary-window-regular-ipad.png`
- Expired return before authentication, primary window:
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-expired-before-authentication-primary-window-compact-iphone.png`
  - `assertLiveWindowSnapshot-of-in-named.real-root-v3-expired-before-authentication-primary-window-regular-ipad.png`

The root content method adds four references: calculator and Library content
at each layout. Locked and expired states share calculator references;
authenticated and resumed states share Library references. The 16 former
lifecycle paths listed above remain here as migration history. Their files
were removed after replacement behavior and content coverage passed locally
and on the matching runner. They are no longer snapshot inputs.
Reference ownership follows the test target: hosted root images belong under
`AppHostedTests/__Snapshots__/ScenePrivacyCoverTests/`, and calculator view
images belong under
`Packages/ApplicationFoundation/Tests/PresentationSupportTests/__Snapshots__/ScenePrivacyCoverCalculatorSnapshotTests/`.

Source qualification records, original reference hashes, and comparison
manifests remain external evidence and are not test inputs. The 2x baseline
migration did not change snapshot precision, tolerance, or rendering
configuration.

The lifecycle snapshot method and its 16 full-window images are retired. Layer
B's occlusion sentinel, hit-test routing, and reveal-ordering tests verify real
UIKit cover behavior in both layouts. Layer C snapshots production calculator
and Library content through SnapshotTesting's native SwiftUI strategy. The
separate calculator suite tests the production UIKit calculator view. Snapshot
comparisons remain exact.

The tests post `UIScene` lifecycle notifications through `NotificationCenter`
and use an injected clock for expiry cases. These notifications are synthetic:
they do not exercise the operating system's background and suspension path or
qualify physical-device lifecycle behavior. TAC-3 and TAC-4 still require
separate device evidence. A background notification or observed process
identifier does not establish OS suspension. Accessibility qualification is
tracked separately under Issue #59.

Snapshot recording remains disabled by
`TEST_RUNNER_SNAPSHOT_TESTING_RECORD=never`; a missing reference fails the
test. Hosted content and calculator snapshots use exact comparison.
Do not record or replace references from a failing run;
candidate actual, reference, and difference images belong in external
comparison evidence.

### 2a. Focused native-scale qualification

The 55 canonical reference files remain unchanged: 51 PNGs and four text files.
Seven additional 3x PNGs bring the reference inventory to 62 files without adding
snapshot methods. At 2x, root and hosted content assertions retain their existing
reference identities. At 3x, root image names use `.3x.png`, and hosted content
names end in `-3x.png`. The five package snapshot suites remain qualified at 2x.

`make test-native-snapshots` uses `NATIVE_SNAPSHOT_DESTINATION`, which defaults
to `IPHONE_DESTINATION`, and `NATIVE_SNAPSHOT_EXPECTED_SCALE=3`. An explicit 2x
run uses the canonical iPad:

```sh
make test-native-snapshots \
  NATIVE_SNAPSHOT_DESTINATION='platform=iOS Simulator,name=iPad Pro 11-inch (M5),OS=27.2' \
  NATIVE_SNAPSHOT_EXPECTED_SCALE=2 \
  TEST_RESULTS_DIRECTORY="$HOME/Library/Logs/native-snapshot-evidence"
```

`NATIVE_SNAPSHOT_BUILD_DIRECTORY` defaults to the checkout's `.build`.
An external directory keeps DerivedData off the internal disk.
`SOURCE_PACKAGES_DIRECTORY` continues to accept the existing Make override.
The functional and canonical snapshot commands retain their defaults and
canonical 2x references.

The target runs two App-scheme selections sequentially, with parallel testing
disabled and `-collect-test-diagnostics never`. Expected-failure diagnostics
have previously hung; the result bundles and exported attachments supply the
evidence. There are no retries or test skips. The second selection and evidence
validation are attempted even if the first selection fails.

1. `AppTests/RootSurfaceSnapshotTests` must report exactly four passed tests.
   The structural method is checked by identity. Its three image methods each
   emit one environment receipt:
   `compactPhoneSnapshot()`, `largePhoneSnapshot()`, and
   `regularWidthIPadSnapshot()`. The fourth test covers text.
2. `AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/rootPresentationSnapshotsCoverPrimaryShellStates()`
   must report exactly one passed test. It performs eight hosted snapshot
   assertions across four identities:
   `root-content-v1-{calculator|library}-{compact-iphone|regular-ipad}`.
   Each identity must have exactly two receipts, attributed to that method.

Each summary must report the exact total and passed counts, zero failed tests,
and zero skipped tests. The target exports all attachments for each bundle.
The inline Python standard-library validator reads `manifest.json`, resolves
receipt files through `exportedFileName`, and recognizes their
`native-snapshot-environment` prefix through either that name or
`suggestedHumanReadableName`. Exporter suffixes do not change receipt identity.
Each receipt must belong to the corresponding test ID in the manifest.

Schema version 1 requires raw `qualification`, `expectedScale`, and
`recordMode` values of `"1"`, the requested `"2"` or `"3"`, and `"never"`.
Both numeric `nativeScale` and `referenceScale` must equal the requested scale.
The receipt also requires the expected `capture` and `target` (`AppTests` or
`AppHostedTests`), a positive integer `processID`, a nonempty `processName`,
and `validationError: null`. Missing, malformed, duplicated, mismatched, or
misattributed evidence fails qualification even when Xcode exits successfully.

The Make invocation clears ambient `NATIVE_SNAPSHOT_QUALIFICATION`,
`NATIVE_SNAPSHOT_EXPECTED_SCALE`, and `SNAPSHOT_TESTING_RECORD`. It explicitly
passes `TEST_RUNNER_NATIVE_SNAPSHOT_QUALIFICATION=1`,
`TEST_RUNNER_NATIVE_SNAPSHOT_EXPECTED_SCALE=2` or `3`, and
`TEST_RUNNER_SNAPSHOT_TESTING_RECORD=never` through Xcode's runner transport.
The receipts prove what the test process received and which scale it used.
Direct Xcode runs without these overrides are allowed for development; their
receipts do not qualify the run.

The hosted native layouts accept a 32-point top inset on iPad and a 54-point
top inset on iPhone. These are accepted native test-host geometries. They do
not establish physical-device layout or lifecycle behavior, and the two scales
need not produce identical point geometry.

Every invocation creates a fresh evidence directory below
`TEST_RESULTS_DIRECTORY`, or below
`NATIVE_SNAPSHOT_BUILD_DIRECTORY/TestResults` when that option is unset.
Both bundles, all attachment exports, summaries, Xcode logs, export logs, and
validation logs remain there after build cleanup, including on failure.
Interrupted runs can leave partial evidence; partial evidence does not qualify.

## 3. Result bundles and failure handling

`make test` and `make test-snapshots` treat `TEST_RESULTS_DIRECTORY` as optional.
When set, each test invocation writes an `xcresult` bundle below the temporary
test root and copies it into the external directory before the temporary root is removed. When unset, result bundles stay
inside the temporary root and are deleted with the rest of the build artifacts.

After each `xcodebuild test` invocation, the Makefile reads that scheme's own
bundle with `xcresulttool get test-results summary --path <bundle> --compact`.
A missing or unreadable bundle, a summary without `totalTestCount`, and a zero
count each produce a distinct explicit diagnostic and mark the command as
failed. `make test` stops at its first failure.

`make test-snapshots` runs both schemes even when the first scheme fails. It
records each scheme's `xcodebuild` status and result-bundle validation status
independently, attempts validation for both bundles regardless of either
`xcodebuild` result, and reports every failure category it observed. The target
exits nonzero when any status fails; a later passing scheme cannot clear an
earlier failure. Preserved `xcresult` bundles remain the source for the
per-scheme executed counts.

`make test` validates each bundle immediately after that scheme's test
command, so a validation failure stops the target before the second scheme
starts. `make test-snapshots` also validates each bundle immediately after its
scheme's test command, but a validation failure does not stop the second scheme;
it records the failure and continues. The target reports every failure it
observed.

Both snapshot `xcodebuild test` commands set
`TEST_RUNNER_SNAPSHOT_TESTING_RECORD=never`. `TEST_RUNNER_` is Xcode's
test-runner environment propagation prefix, and the test process receives the
suffix as `SNAPSHOT_TESTING_RECORD=never`. SnapshotTesting therefore fails when
an expected reference is missing instead of creating one. A comparison failure
against an existing reference still fails and still attaches its actual,
reference, and difference artifacts to the result bundle. Neither behavior
replaces a tracked reference.

## 4. Continuous integration

`.github/workflows/tests.yml` defines three jobs.

1. `test`, named `iOS tests`, is the blocking gate. It runs `make test` on the
   iPhone destination and has no `continue-on-error` setting.
2. `snapshot-qualification`, named
   `Snapshot qualification (2x iPad)`, runs `make test-snapshots` on the 2x iPad
   destination. It has no `continue-on-error` setting, so a snapshot mismatch,
   build failure, simulator failure, or timeout fails the job and the `Tests`
   workflow.

3. `native-snapshot-qualification`, named
   `Native snapshot qualification (3x iPhone)`, runs the focused native target
   with a 60-minute job timeout and a 45-minute test-step timeout. It uses the
   same pinned `xcode-27` runner, Xcode/runtime preflight, and package cache.
   A failed command blocks the workflow. An `always()` upload preserves the
   bundles and exported evidence under
   `native-3x-iphone-snapshot-evidence-run-<run>-attempt-<attempt>`.

The functional job passes `TEST_RESULTS_DIRECTORY` so both iPhone bundles survive
the run, and an `if: always()` step uploads them as the `iphone-test-evidence`
artifact. A missing bundle is reported as a warning, and an upload failure does
not change the test step outcome or the blocking gate.

The jobs are separate so their time budgets are independent. The snapshot
job has a 60-minute job timeout and a 45-minute timeout on the test step, so a
hung snapshot run cannot consume the iPhone job's time budget, and the snapshot
outcome is visible on its own job. The snapshot job is also a required gate. A
failed command can mean a reference mismatch, a build error, an unavailable
simulator destination, or a timeout; inspect its artifact or job log before
attributing a cause. The job's final step reports the observed step outcomes to
the workflow run summary and deliberately stays cause-neutral.

A passing snapshot command confirms that the committed 2x references match in
the automated run and that both schemes recorded positive test counts. It does
not constitute final owner visual approval; that approval is a separate
acceptance decision.

The snapshot job preserves evidence on failure. The test step passes
`TEST_RESULTS_DIRECTORY` so each `xcresult` bundle is copied out of the
temporary test root, and the upload step runs with `if: always()` to publish the
`2x-ipad-snapshot-evidence` artifact. The step timeout is shorter than the job
timeout so a hung test run still reaches that upload step. A missing artifact is
reported as a warning, and a skipped job or missing artifact must not be read as
snapshot qualification.

If the `xcode-27` runner does not have the iPad Pro 11-inch (M5) iOS 27.2
destination, the snapshot job fails and therefore the `Tests` workflow fails.
The preflight also requires Xcode 27.2 build `27B52` and runtime build
`24B8117`. Its logs and result bundle are preserved for diagnosis.

Each CI job resolves its own simulator UDID through `make verify-test-destination`
or `make verify-snapshot-destination`. The Makefile owns the expected device names
and OS versions. The resolver reads structured simulator inventories, requires an
available device with the complete expected name in the pinned runtime and build,
and checks that the App scheme lists its UDID as an available destination. Duplicate
names fail unless `VERIFIED_SIMULATOR_UDID` selects one valid device explicitly.

For `make test`, CI passes the preflight iPhone UDID as `VERIFIED_SIMULATOR_UDID`.
The iPad privacy sentinel resolves separately using `IPAD_DESTINATION`, which
defaults to the canonical iPad. `VERIFIED_IPAD_SIMULATOR_UDID` can pin a specific
eligible device. Local runs resolve both destinations at the start of the target.
The snapshot target uses `VERIFIED_SIMULATOR_UDID` for its canonical iPad
destination.
Before each test invocation, the helper checks the intended scheme's destinations
and rechecks simulator availability, then executes
`xcodebuild -destination 'platform=iOS Simulator,id=<verified-UDID>'`. Its log records
the expected and resolved names, runtime identifier and build, UDID, and executed
command. A device that becomes unavailable causes that invocation to fail.

Run `make destination-test` for the host regression suite. It uses synthetic
inventories and records the commands received at the execution boundary, including
all three Make test targets. It does not create, erase, or modify simulators.

## 5. Changing the selection

The suite selectors and canonical destination are defined once near the top of
the Makefile. When adding or removing a snapshot suite, update both the Makefile
selector and this document, then verify executed and skipped counts from a fresh
`xcresult` bundle.

## 6. Baseline local qualification (2026-11-09)

The separated privacy candidate passed its local gates on 2026-11-09 with
Xcode 27.2 release build `27B52` and the iOS 27.2 runtime build `24B8117`.
`make lint` exited 0 with four SwiftLint analysis passes over 146 files and no
violations. `make build` exited 0 for Debug iPhone, Release iPhone, and Debug
iPad. `make test` passed 79 App tests and 450 ApplicationFoundation tests on
iPhone 17 simulator `5427190A-1362-49FA-9294-7D3DB219EAC0`; its iPad invocation
passed one parameterized sentinel-occlusion test with both compact and regular
arguments on iPad Pro 11-inch (M5), `EF3E9282-D537-4E4A-953E-E21DBBD838DB`.
`make test-snapshots` passed 5 App snapshots and 34 ApplicationFoundation
snapshots on that iPad. Snapshot recording was set to `never`. Logs and result
bundles are preserved under the Qwizlab qualification directory.

The pre-correction candidate at `636bf7687f9fca95fa3dce94b23e874144f4a1b7`
passed CI run [42774304680](https://github.com/danielbyon/media-vault/actions/runs/42774304680).
The iOS test job passed 79 App tests, 452 ApplicationFoundation tests, and the
iPad privacy test. The initial snapshot attempt stopped before XCTest connected
to the simulator because the runner hung during launch; it reported no snapshot
assertion failure. The successful rerun passed 5 App snapshots and 34
ApplicationFoundation snapshots. The workflow finished green. Its evidence
artifacts are [iPhone tests](https://github.com/danielbyon/media-vault/actions/runs/42774304680/artifacts/13744168171),
[initial snapshot attempt](https://github.com/danielbyon/media-vault/actions/runs/42774304680/artifacts/13744383108),
and [successful snapshot rerun](https://github.com/danielbyon/media-vault/actions/runs/42774304680/artifacts/13746151239).

The Debug configuration retains `DEVELOPMENT_TEAM = HSX7X97PF8` for owner
signing of physical-device builds. Simulator qualification does not rely on
this team setting, and it does not substitute for physical-device evidence.

## 7. Corrective local qualification (2026-11-10)

The PR #118 correction passed its local gates with Xcode 27.2 release build
`27B52` and the iOS 27.2 runtime build `24B8117`. `make lint` passed four
complete-corpus analyzer runs over 146 files with zero violations. `make build`
passed Debug iPhone, Release iPhone, and Debug iPad builds. `make test` passed
79 App tests and 452 ApplicationFoundation tests on iPhone 17; the canonical
iPad invocation passed the sentinel-occlusion test with both compact and
regular fixture parameters. `make test-snapshots` passed 5 App and 34
ApplicationFoundation snapshots on iPad Pro 11-inch (M5). Snapshot recording
was disabled and every comparison remained exact.

`VaultFeatureTests.globalLockFencesPendingBrowserProfileTransition` failed
against the pre-correction implementation: the lock state stayed at generation
1 and the adapter retired the existing context. It passed 1/1 after the
correction and again in `make test`. The
`BrowserTabOverviewUITests/BrowserTabOverviewScrollUITests.testSettingsLockReturnsToCalculatorFromTopLevelAndBrowserSettings`
selector passed 1/1 on iPhone 17 and 1/1 on iPad Pro 11-inch (M5). It exercises
both Settings destinations on each device, asserts one visible Lock control,
activates it, and checks that the locked calculator replaces Settings.

The correction changed no snapshot references. CI run `42774304680` applies to
the pre-correction SHA `636bf7687f9fca95fa3dce94b23e874144f4a1b7`; it does not
qualify this correction. Corrective logs and result bundles are preserved in
the Qwizlab corrective-review evidence directory.
