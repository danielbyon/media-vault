# Test Gates

Use the [testing architecture](../adr/0001-testing-architecture.md) when choosing
a test. The [test and qualification audit](../testing-audit.md) identifies the
test families, their required arguments and captures, and the checks that run
separately from CI.

Local and CI test gates require Xcode 27.3 release build `27C47` and the iOS
27.2 simulator runtime build `24B8117`. The toolchain wrapper checks the Xcode
version and SDKs, then checks the simulator runtime before running a command. It
does not download simulator runtimes. CI also records the runner image, source
revision, and selected simulator UDID.

Three test commands run as blocking CI gates. `make test` checks functional
behavior on iPhone and hosted privacy behavior on iPad.
`make test-snapshots` compares visual snapshots against the canonical 2x iPad
baseline. `make test-native-snapshots` qualifies the focused root and hosted
snapshots at the destination's native scale, defaulting to the 3x iPhone.

Owner direction for [issue #143](https://github.com/danielbyon/media-vault/issues/143#issuecomment-8061682069)
disables all XCUITest execution. The dedicated `BrowserTabOverviewUITests`
scheme is removed from active shared schemes, and its test and host targets
are detached from the project's active target list. Their Swift source files
remain unchanged as read-only reference material. `AppHostedTests` remains an
in-process test bundle under the App scheme; it is not an XCUITest target.

The current functional gate retains only `App`, `App-iPadPrivacy` and
`ApplicationFoundation` result bundles. The former 23 XCUITest selectors and
the `ViewerInteraction.xcresult` name remain in the selection manifest as
reference-only, not executed. F06 selection, destination and retention checks
remain active for the three functional bundles, including rejection of an
unexpected UI bundle and a missing non-UI bundle. The in-process Viewer checks run inside
AppHostedTests and ApplicationFoundation. The iPhone App selection expects
93 methods and 105 executions, the iPad privacy selection 3 and 18, and the
package selection 696 and 795. The destination harness maintains these counts
independently of the selection manifest.

### Swift formatting and lint

Use Xcode 27.3 (27C47) with its bundled `swift-format` 6.4.4. Run
`make bootstrap` in each worktree. It runs the pinned `make tools` setup
and installs `git-format-staged` through Homebrew only if it is missing.
The staged workflow uses version 4.0.2. Keep Python 3 and the tools on
the PATH used by your Git client.

The hook uses Git's worktree configuration. If your clone has this feature
disabled, review `git help worktree` under CONFIGURATION FILE before enabling
`git config extensions.worktreeConfig true` for the clone. Bootstrap stops
if changing the hook path would hide existing hooks. In that case, keep
your hooks and invoke the repository's `.githooks/pre-commit` last from
your existing pre-commit hook, propagating its exit status.

1. Use `make format` to rewrite all tracked first-party Swift files in
   place, including manifests and scripts. `make lint` checks the same
   working files with strict diagnostics. Both skip generated, vendored,
   dependency, build and cache files and the [protected test files](../testing-audit.md#current-execution-status).
2. Stage changes with `git add` or `git add -p`, then run plain `git commit`.
   The hook requires identical staged and working copies of `.swift-format`.
   It formats staged Swift, checks those blobs, then runs `make lint`.
   An unrelated unstaged violation can block the commit.
3. A failed hook can leave edits staged. A patch warning means the working
   copy may still need formatting. Inspect `git diff --cached` and `git diff`,
   reconcile the two versions, then stage only the intended changes and retry.

`make quality` runs native lint, static SwiftLint, compiler analysis,
release identity and whitespace checks. Use `make lint-analyze` for
compiler analysis alone. `make all` runs quality, build and functional tests.

### Viewer behavior

The authenticated Road Trip test starts with a locked vault. Unlock installs
the production revision observer. The test must see the accepted initial read,
one authorized Remove, a successful edit and the newer projection before Back.
The writer can publish a change before its completion reaches the reducer.
Test both orders and reject a failed write without changing membership.
During loading, the Viewer keeps its ID and selected asset but retires the old
presentation token. Use the current token for dismissal.

Keep the five-command history separate. It includes two deliberate Favorite-off
commands and checks the settled history after lock. The mounted host also checks
image readiness within ten seconds of the second command, measured pager and
image reset, and suppression of queued preference warnings until dismissal.
The one-warning and paired-warning paths use a single five-second budget from
Back through alert settlement. The package tests exercise the displayed OK
callback and binding dismissal writes.

For Favorites, require the exact label `Remove from Favorites` when the correct
image and Back first satisfy readiness. A wrong or missing label fails immediately.
Enablement has five seconds from that same decision. A later label or a later
successful tap cannot repair a missed checkpoint. Keep the four-second Info
deadline and the other original interaction deadlines.

The R9 physical campaign remains stopped. R1 and R2 were accepted for that
candidate. R3, R4 and physical H2 remain unverified. See the
[coverage audit](../testing-audit.md) for the limits of the hosted observations.

## Privacy test layers

Privacy coverage uses three layers so UIKit protection does not depend on
pixel-perfect full-window images.

| Layer | Purpose and coverage | Command |
| --- | --- | --- |
| A. Policy and session state | `ScenePrivacyCoverPolicyTests`, `RootFeatureTests`, and `VaultShellFeatureTests.navigationStateTracksTabsAndSettings` cover policy transitions, lock timing, cancellation, verification ordering, expired returns, tab selection, and Settings state transitions with deterministic state and clocks. | `make test` |
| B. UIKit protection behavior | App-hosted `ScenePrivacyCoverTests` exercise the real `RootView`, TCA store, scene, primary window, calculator decoy, and separate cover window. The hosted suites check attachment, occlusion, hit-test and accessibility isolation, reveal ordering, expiry, and cleanup without golden full-window snapshot comparisons. The sentinel-occlusion test runs on both the iPhone and canonical iPad destinations to exercise compact and regular fixtures. Former shell-navigation XCUITest observations are historical; the current gate does not establish user-driven navigation through native controls. | `make test` for hosted behavior; legacy UI observations are not executed |
| C. Native presentation snapshots | SnapshotTesting compares production calculator and Library content at compact and regular sizes. Locked and expired states share calculator references; authenticated and resumed states share Library references. The shell's rendered controls are covered by Layer B. Separate calculator snapshots cover the overlay's glyphs, keys, colors, and layout. Comparisons are exact. | `make test-snapshots`; focused root/hosted native-scale checks use `make test-native-snapshots` |

`make test` runs Layer A and the app-hosted part of Layer B. The iPhone
invocation skips root-surface snapshots, hosted presentation snapshots, and
the five package snapshot suites. A separate App invocation on the canonical
iPad runs sentinel occlusion, viewer-token retirement and loaded-viewer pixel
occlusion with both compact and regular fixtures. `make test-snapshots` runs
Layer C and the repository's other exact visual suites. UIKit protection is
checked through state, accessibility, hit-testing, and synthetic private-pixel
occlusion assertions. Former shell navigation and Lock-control XCUITests are
preserved as historical references and are not part of the current gate.

The hosted privacy behavior tests cover compact and regular fixtures in
`make test`. No XCUITest scheme or selector runs in the current local or CI
gates.

Fail the hosted test if teardown times out or any restoration or absence
check fails. Verify that the cover and decoy are gone before detaching the
controller. Detachment can hide a cleanup failure. Quarantine the host unless
every check succeeds. If setup failed, keep that error and report any cleanup
failures separately.

Layer B privacy fixtures use 320x568 compact and 1024x1366 regular dimensions.
The former `BrowserTabOverviewUITests` used simulator-default geometry and did
not assert a compact/regular trait pair; those observations are historical. Layer C regular content snapshots use the 834x1194
iPad Pro fixture. The regular-width layouts use distinct dimensions for the
behavior and snapshot layers.

### Legacy privacy coverage migration

The tables map each former lifecycle assertion and the 16 full-window
references retired in the privacy migration to their replacements. Before the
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
its own result bundle. The ApplicationFoundation package selection runs on
iPhone. The current functional result set is `App`, `App-iPadPrivacy` and
`ApplicationFoundation`. The in-process Viewer suite runs in `App`.
The iPhone App invocation skips the root-surface and hosted presentation
snapshots, plus the hosted grid-preference protection test. Their selectors
are:

- `-skip-testing:AppTests/RootSurfaceSnapshotTests`
- `-skip-testing:'AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/rootPresentationSnapshotsCoverPrimaryShellStates()'`
- `-skip-testing:'AppHostedTests/AppHostedUITests/MediaGridPreferencesProtectionTests/atomicPublicationPreservesVaultProtection()'`

The package atomic-publication test must pass. Both the initial write and the
replacement must succeed. Check the published file's protection and backup
exclusion **before reload** because loading reapplies protection. Verify
changed bytes and the reloaded value. On a failed replacement, the predecessor
must remain intact and stale writes must stay fenced. The simulator may
return `nil` for the protection attribute. Check the app's request for
`.complete` and its failure handling whenever the writer changes.

The hosted method remains directly selectable for investigating an observed
protection failure. On hardware it requires `.complete` after both writes and
attaches the observed attributes. Its earlier iPhone result remains evidence
for `ce404947`. The approved file-protection boundary retires the dedicated
device gate for proving iOS lock-state or encryption enforcement. Changes to
the writer still require evidence for first-party publication, protection
requests, backup exclusion and integrity. [Historical device result](https://github.com/danielbyon/media-vault/pull/129) · [Approved boundary](https://github.com/danielbyon/media-vault/issues/143#issuecomment-7606663117)

The ApplicationFoundation package scheme runs every test target except these
five snapshot suites:

1. `AppFeatureTests/VaultFeatureViewSnapshotTests`
2. `CalculatorFeatureTests/CalculatorViewSnapshotTests`
3. `MediaLibraryTests/MediaLibrarySnapshotTests`
4. `BrowserFeatureTests/BrowserViewSnapshotTests`
5. `PresentationSupportTests/ScenePrivacyCoverCalculatorSnapshotTests`

The functional iPhone package selection includes `CalculatorDatabaseSnapshotTests`.
Its first load creates the table. Compare the empty database with GRDBSnapshotTesting
so a changed column, missing constraint or unexpected default row is visible in
[`freshCalculatorSchema.1.txt`](../../Packages/ApplicationFoundation/Tests/CalculatorFeatureTests/__Snapshots__/CalculatorDatabaseSnapshotTests/freshCalculatorSchema.1.txt).
Check saved values through the production decoder after closing and reopening
the file. JSON key order has no bearing on the restored calculator state.

Keep `record: .never` throughout. For an approved new database reference, run
only the named comparison locally and retain the initial missing-reference
failure. SnapshotTesting attaches the candidate to the Xcode test result
without writing the reference file.

Export the attachment and compare its contents with the expected schema.
If they match, copy the file unchanged to the approved reference path.
For `freshCalculatorSchema`, use the exact path linked above. Review the
full change list, then immediately rerun the same comparison with recording
disabled and confirm it passes. An accepted reference can change only with
approval of the contract change and review of its diff.

The original functional-gate baseline recorded 77 passing App tests and 446
passing ApplicationFoundation tests. These are baseline counts, not results
for the current candidate. `make test` also runs the sentinel-occlusion test
on `IPAD_DESTINATION`, which defaults to the canonical iPad Pro 11-inch (M5).
Set `VERIFIED_IPAD_SIMULATOR_UDID` to select a verified device explicitly.
The iPad result must contain both sentinel and viewer-token retirement layouts
and all 14 viewer-pixel surface and layout combinations. No ViewerInteraction
bundle is expected or accepted. Each active test and argument must pass. A
positive bundle count alone cannot detect a partially matched selection.

### Historical Viewer XCUITest observations

The former gesture test waited for the selected image to zoom, return to fit,
and hold the same presentation geometry across two consecutive display
samples before reading the Back button's reference rectangle. Its test host
observed the UIKit dismissal pan and sampled the pager and image in window
coordinates. The short drag was required to begin dismissal, move both
surfaces down, and end with both surfaces settled at their original geometry.
A shared five-second waiter required an exact Back rectangle match. These
observations and result bundles are historical; the current gate does not run
this XCUITest.

For a reused grid cell, check for the placeholder itself. Rejecting only the
new blue image can miss the old red image still on screen. Test eligible
display, reuse with cancellation and loss of eligibility without cancellation
separately. Use distinct resources or fresh caches so the first load cannot
satisfy a held request. For the uncancelled load, verify that the image
reaches the cell's eligibility check and that bypassing it makes the test fail.

The large-original thumbnail regression decodes one synthetic 8064×6048 JPEG
through the file repository and checks the decoded 4096×3072 output. It also
checks rejection of corrupt image bytes whose length and digest match the
stored metadata. Earlier process-memory measurements remain in
[the historical qualification record](https://github.com/danielbyon/media-vault/pull/129).
That measurement had no enforced threshold. Physical iPhone viewer retention
is tracked in [Issue #133](https://github.com/danielbyon/media-vault/issues/133).

`make all` runs `lint`, `build`, and the functional gate. Lint includes
release-identity and whitespace checks and compiler-backed SwiftLint analysis.
Build covers Debug and Release on iPhone and Debug on iPad. Run
`make test-snapshots` and `make test-native-snapshots` separately for the
two required snapshot gates.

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
Settings reducer transitions.

The former shell selectors covered Collections, Browser and Library
navigation, the persistent Lock control, and Settings lock behavior. Their
identities remain in `Scripts/test-selections.json` under
`historicalXCUITestReferences`; they are not executable selections. This
historical audit does not establish those native interactions under the
current gate. The hosted Layer C selector remains:

`-only-testing:'AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/rootPresentationSnapshotsCoverPrimaryShellStates()'`

The ApplicationFoundation scheme runs these five package snapshot suites:

1. `AppFeatureTests/VaultFeatureViewSnapshotTests`
2. `CalculatorFeatureTests/CalculatorViewSnapshotTests`
3. `MediaLibraryTests/MediaLibrarySnapshotTests`
4. `BrowserFeatureTests/BrowserViewSnapshotTests`
5. `PresentationSupportTests/ScenePrivacyCoverCalculatorSnapshotTests`

The historical privacy migration went from 32 to 34 package snapshot tests
and kept 5 App snapshot tests.
Match both bundles to the required methods and comparisons. The App selection
includes three root image methods, the root structural method and the hosted
presentation method. For the package selection, the adaptive grid alone has
12 comparisons across three layouts and four densities. Each needs a match
even when the containing method passes.

Before the privacy migration, the snapshot suites contained 37 methods and
65 references (61 PNGs and four text files). The migration produced the
39-method, 55-reference canonical baseline below. It added the hosted root
presentation method and two calculator methods, added six content and
calculator references, and retired 16 full-window lifecycle images. At the
audited revision `d32411e`, 52 handwritten methods made 87 canonical
comparisons against 83 files (77 PNGs and six text references). The four
extra comparisons are the hosted phases that share reference files. The
audited cases and paths are in the [qualification audit](../testing-audit.md).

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

The hosted tests post `UIScene` notifications and use an injected clock for
expiry. Physical lifecycle acceptance has its own evidence. The owner observed
real iPhone expiry/return and single-scene iPad transitions. The iPhone record
also includes same-process suspension/resumption evidence. Preserve those
results at their recorded revisions. The accessibility portions of PAC-1 and
TAC-5 remain with the pre-launch audit. [Lifecycle disposition](https://github.com/danielbyon/media-vault/issues/9) · [Accessibility audit](https://github.com/danielbyon/media-vault/issues/59)

Snapshot recording remains disabled by
`TEST_RUNNER_SNAPSHOT_TESTING_RECORD=never`; a missing reference fails the
test. Hosted content and calculator snapshots use exact comparison.
Do not record or replace references from a failing run;
candidate actual, reference, and difference images belong in external
comparison evidence.

### 2a. Focused native-scale qualification

When native-scale qualification was introduced, seven 3x PNGs supplemented
the 55 canonical references. The focused gate uses three root image references
ending in `.3x.png` and four hosted references ending in `-3x.png`. It also
runs the root structural comparison. The five package snapshot suites run in
the canonical 2x gate. At `d32411e`, a further 24 Media Library 3x PNGs
belonged to direct selections, bringing the tracked inventory to 114 files.
Their selection and owning methods are in the [audit](../testing-audit.md).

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
The native environment validator reads `manifest.json`, resolves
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
The environment receipts establish what the test process received and which
scale it used. Use the successful comparison evidence to identify each
reference and, for the hosted method, each lifecycle phase that used it.
Direct Xcode runs without these overrides are allowed for development; their
receipts do not qualify the run.

The hosted native layouts accept a 32-point top inset on iPad and a 54-point
top inset on iPhone. These are accepted native test-host geometries. They do
not establish physical-device layout or lifecycle behavior, and the two scales
need not produce identical point geometry.

When a native selection fails, start with `AppTests-xcodebuild.log` or
`AppHostedTests-xcodebuild.log` beside the bundle. The corresponding
`-export.log` and `-validation.log` record the attachment export and the
native environment checks.

## 3. Result bundles and failure handling

Set `TEST_RESULTS_DIRECTORY` to keep the results of a local run. Each of the
three Make commands creates a fresh subdirectory there. Xcode writes every
`.xcresult` directly into it. Build cleanup removes the temporary DerivedData
and leaves the evidence written so far. With the variable unset, the functional
and canonical commands keep their results in the temporary build directory and
remove them on exit. The native command retains results by default under
`NATIVE_SNAPSHOT_BUILD_DIRECTORY/TestResults`. [Makefile](../../Makefile)

To trace `App.xcresult` to its source and simulator, read the records beside
it. The other bundles follow the same naming convention.

1. Make writes one `run.json` per command. It records `command`, a fresh `runID`,
   `commit`, `tree` and `candidate`. A clean checkout uses its commit SHA
   as the candidate. A local run with uncommitted changes uses a digest of
   the commit and edits. CI requires the event SHA and records the GitHub run
   ID, attempt and job under `workflow`.
2. `App.launch.json` records the actual `xcodebuild` arguments (`argv`), the
   verified simulator name and UDID, and the runtime version and build. Its
   invocation UUID identifies this Xcode call within the Make run.
   After Xcode succeeds, `App.result.json` pairs that UUID with the bundle's
   root object ID (`rootID`) from `Info.plist`.
3. `App-summary.json` reports the result and destination.
   `App.xcresult.selection.json` contains the detailed test tree. Make checks
   the summary against the launch and the executed methods and arguments
   against the expected selection. Snapshot commands also check the required
   comparisons using the receipts in `App-attachments/`.
4. After these checks pass, `App.validated.json` records SHA-256 digests for
   the bundle, the launch and result records, and the required exports and
   logs. The bundle digest covers the path and contents of every file,
   including every XCResult `Data` object. For snapshots the attachment digest
   also covers the manifest and exported files. [Result exporter](../../Scripts/export-test-result.sh) · [Evidence checks](../../Scripts/test_evidence.py)

`make test` stops at the first failed invocation or evidence check. Each
snapshot command continues to the second selection if the first fails.
It attempts to validate both bundles and exits nonzero on any Xcode or
validation failure.

The snapshot commands pass `TEST_RUNNER_SNAPSHOT_TESTING_RECORD=never` through
Xcode. The test process receives `SNAPSHOT_TESTING_RECORD=never`. A required
comparison must fail on a missing reference or a mismatch. For an image
mismatch, inspect the actual, reference and difference attachments. Check the
effective recording policy at the assertion and verify the reference files
after the run. [SnapshotTesting recording precedence](https://github.com/pointfreeco/swift-snapshot-testing/blob/59a99c458de4d2dee580529b61b4f78dca7b7fa6/Sources/SnapshotTesting/AssertSnapshot.swift#L300-L305)

## 4. Continuous integration

The Tests workflow requires all three jobs. Use the artifact for the attempt
you are investigating. [Tests workflow](../../.github/workflows/tests.yml)

| Actions job | Make command | Required `.xcresult` bundles |
| --- | --- | --- |
| `test` · iOS tests | `make test` | `App` and `ApplicationFoundation` on iPhone; `App-iPadPrivacy` on iPad |
| `snapshot-qualification` · Snapshot qualification (2x iPad) | `make test-snapshots` | `App` and `ApplicationFoundation` on iPad |
| `native-snapshot-qualification` · Native snapshot qualification (3x iPhone) | `make test-native-snapshots` | `AppTests` and `AppHostedTests` on iPhone |

Xcode can fetch packages during destination verification. Each job restores
SwiftPM’s bare Git repositories before that first query. Xcode recreates working
copies and resolves the workspace normally. The functional job also restores
Mint tools and always runs `make tools`. Only a successful functional job on a
push to `main` can publish caches, after it retains the test evidence.

The keys include the runner OS and architecture, Xcode build and Swift compiler.
SwiftPM uses all three tracked `Package.resolved` files. Mint uses
`Scripts/swift-tools.lock`. A miss, a partial match or a damaged payload leaves
the dependency directory empty for normal setup. Unsafe paths stop the job.
Lock drift and failed validation still fail the job. If staging or uploading
a cache fails, inspect the warning before using the run to measure performance.
A successful save step alone cannot confirm publication. Check the cache entry
for the expected ref, key, version and size, then verify an exact warm restore.

For a local bypass, start with fresh dependency directories and omit both
cache actions. Compare the first destination log’s fetches and prebuilt
downloads with the restore duration and bytes in the job log. A cache hit
alone says nothing about time saved.

On attempt 1, download `iphone-test-evidence` for the functional job or
`2x-ipad-snapshot-evidence` for the canonical job. Reruns append `-attempt-N`
to those names. Native runs always use
`native-3x-iphone-snapshot-evidence-run-<run-id>-attempt-N`.

Each job tees the Make command's output and errors to `command.log` in its
`run-<run-id>-attempt-N` directory. The step uses `pipefail` so a failing
Make command still fails the step.

Before upload, the retention action requires a nonempty `command.log`, one
Make run for this candidate, job and attempt, and the exact bundle set for
the command. It checks each bundle against its launch and the independently
verified destination, then recomputes the digests in its `.validated.json`.
For the functional job, `App-iPadPrivacy` must match the separately verified
iPad UDID. `App` and `ApplicationFoundation` must match the iPhone UDID.

Validation, upload and reporting each use `always()` so a failed test or
validation can still leave an artifact for diagnosis. The job summary records
the test, validation and upload outcomes. Qualification requires all three to
succeed and the upload to return a positive numeric artifact ID, a URL and a
SHA-256 digest (64 hexadecimal characters). Preserve the original failed,
skipped or cancelled attempt and its available diagnostics when a rerun
succeeds. [Retention action](../../.github/actions/retain-test-evidence/action.yml)

The functional job has an 80-minute budget. Both snapshot jobs allow 45
minutes for Make within a 60-minute job, leaving time to upload after a test
step timeout. If preflight fails before any tests start, use the job log to
  check the destination, Xcode 27.3 build `27C47` and runtime build `24B8117`.
A successful automated comparison establishes agreement with the reviewed
reference. The owner decides whether that reference depicts the intended appearance.

Each CI job resolves its own simulator UDID through `make verify-test-destination`
or `make verify-snapshot-destination`. The Makefile owns the expected device names
and OS versions. The resolver reads structured simulator inventories, requires an
available device with the complete expected name in the pinned runtime and build,
and checks that the App scheme lists its UDID as an available destination. Duplicate
names fail unless `VERIFIED_SIMULATOR_UDID` selects one valid device explicitly.

For `make test`, CI passes the iPhone and iPad preflight results as
`VERIFIED_SIMULATOR_UDID` and `VERIFIED_IPAD_SIMULATOR_UDID`, respectively.
Local runs resolve `IPHONE_DESTINATION` and `IPAD_DESTINATION` at the start
of the target. The canonical snapshot job passes the iPad UDID as
`VERIFIED_SIMULATOR_UDID`.

Before each test invocation, the helper checks the intended scheme's destinations
and rechecks simulator availability, then executes
`xcodebuild -destination 'platform=iOS Simulator,id=<verified-UDID>'`. Its log records
the expected and resolved names, runtime identifier and build, UDID, and executed
command. A device that becomes unavailable causes that invocation to fail.

The [destination helper](../../Scripts/resolve-xcode-27.3-destination.py)
passes `-skipMacroValidation` exactly once for builds and tests, including
`test -enumerate-tests`. It leaves inspection commands and enumeration with
`test-without-building` alone. It preserves option values, even filenames
that look like flags. The execution log and launch record use the same
arguments as the command.

The helper keeps one `-skipPackagePluginValidation` flag only if the caller
explicitly supplies it for a build or test. The standard gates omit it.
The [flag exception](https://github.com/danielbyon/media-vault/issues/143#issuecomment-7626423882)
and [preference exception](https://github.com/danielbyon/media-vault/issues/143#issuecomment-7634663584)
applied only to the closed pilots. Do not add the plugin flag, change Xcode
trust preferences or disable the plugin sandbox for ordinary builds or CI.

Run `make destination-test` for the host regression suite. It uses synthetic
inventories and records the commands received at the execution boundary for
all three Make test targets. CI also runs `make clean-test` against disposable
Git checkouts and `make tools` to bootstrap pinned Swift tools.

## 5. Changing the selection

1. Identify the claim, owning target and suite in the [audit](../testing-audit.md).
   For a new parameter or snapshot, name the required argument, presentation
   state or lifecycle phase, reference path, destination and expected number
   of comparisons. Record why an intentionally repeated execution belongs on
   each destination. Keep separately scheduled checks with their existing gate.
2. Review the method and argument expectations and the list of comparisons
   independently of runner output. Check the scheme or package target membership
   and the selectors in the Makefile. A file can contain a snapshot suite and
   a separately selected behavior suite. [Method and argument roster](../../Scripts/test-selections.json) · [Capture expectations](../../Scripts/snapshot_capture_expectations.py)
3. Match the detailed result tree and comparison evidence to the expectations
   for that command. Include the candidate revision, destination model and UDID,
   runtime/build, native scale where relevant, run attempt and result bundle.
   Count a capture after its exact comparison succeeds. An environment receipt
   taken before comparison only identifies the rendering conditions. Reject
   missing, unreadable, skipped, failed, duplicate or ambiguously attributed evidence.
   When locked and expired share a calculator reference, both phases must
   perform their own comparison on each required layout.
4. Exercise a passing control and then omit one method with its siblings still
   passing. Also remove one parameter and one comparison from a surviving
   method. Check that duplicating one phase, substituting another bundle, and
   withholding an artifact each fail for the intended reason. Use the existing
   harness for result-format cases and an actual run for discovery, comparison
   and destination behavior.

### Clocks and asynchronous checkpoints

Use Swift Dependencies’ `continuousClock` for app-owned delays and `mainQueue` for work that must run on a later main-queue turn. Override them with a fresh `TestClock` or test scheduler, then advance to the boundary the test asserts. Use callbacks, streams, or exact reducer actions to order work that does not depend on elapsed time. Real-time watchdogs can fail a hung test. Native waits can observe display frames or platform callbacks, and performance qualification measures real elapsed time.

### 5a. Fixtures and reference changes

Use handwritten SnapshotTesting for static and lifecycle-dependent views.
The [Prefire pilots](../testing-audit.md#41-prefire-pilots) ended without
adoption. Select each required comparison explicitly in the owning suite.
For states that depend on loading or a transition, wait for the expected
content or control state. A callback returning or pixels settling can leave
the loading frame on screen. Avoid fixed delays.

Use `FoundationTestSupport` for reusable clocks, IDs, dates and device
configurations. The feature owns its synthetic media, resource authority,
state and store. Give previews and snapshots the same nonshipping fixture
builder for the production view. Fix locale, calendar and time zone when
formatting matters. Preserve Los Angeles chronology where the fixture calls
for it and UTC for the adaptive grid. Each test target owns its references under
`__Snapshots__`. The two existing Calculator canvas previews are development
fixtures. [Shared support](../../Packages/ApplicationFoundation/Sources/FoundationTestSupport/DeterministicTestSupport.swift) · [Calculator previews](../../Packages/ApplicationFoundation/Sources/CalculatorFeature/CalculatorView.swift)

1. For an intended visual change, identify the affected states and paths and
   inspect the old reference, actual render and difference. In a separate
   local run, enable recording only for the intended tests on the matching
   toolchain, device and scale. Review the changed PNGs or text and their
   file list. Keep the temporary recording override out of the submitted diff.
2. Restore comparison-only settings and rerun the affected qualification
   commands. Compare reference paths and content hashes before and after
   qualifying, including on failure. A newly written file is a change even
   when all tracked files have the same hashes. CI must never record to pass.
3. Require comparison mode with `.never` recording, image precision `1` and
   perceptual precision `1`. Reject overrides that record or bypass comparison.
   Check that a missing reference fails and a changed view fails against an
   unchanged reference. Use isolated copies for these controls. Verify the real
   screen scale, pixel dimensions and reviewed path for each image.
4. When fixture or tooling boundaries change, inspect Release link inputs,
   embedded products and resources for preview data, mock clients, test
   libraries, generators and Playbook.

### 5b. Exceptions and inherited acceptance

For a material replacement or exclusion, obtain approval for the proposed
scope before changing the test. Record the original identity, unique claim,
proposed substitute or exclusion, failure modes and remaining risk. Keep the
old gate through qualification. Retire it only under the applicable disposition.
For a transfer, name the owner, dependencies, due gate and acceptance criteria.
A later pass leaves a prior failure or inconclusive result in its original record.
For integration, give a non-authoring reviewer the approved contract, policy
pin, baseline-to-candidate diff, source, tests and audit dispositions. Review
corrections against the cumulative change. The orchestrator inspects the
source, tests, actual integration revision and applicable CI evidence.

| Obligation | Timing and evidence |
| --- | --- |
| Accessibility and system preferences | Keep feature checks for first-party labels, values, traits, actions and reading order. Evaluating accessibility images and VoiceOver text is exploratory only. Mandatory pre-launch acceptance includes VoiceOver, Voice Control, Switch Control, focus, Lock across five destinations, Dynamic Type and system preferences. [Accessibility audit](https://github.com/danielbyon/media-vault/issues/59) |
| Privacy, release identity and exceptional UI interactions | The release audits cover privacy manifests, system exposure and outbound data, release configuration and production logging, and exceptional cold launch, credentials/permissions, import/share/export, lock/resume, icon and browser interactions. Each keeps its own schedule. [Privacy](https://github.com/danielbyon/media-vault/issues/60) · [Release identity](https://github.com/danielbyon/media-vault/issues/61) · [XCUITest](https://github.com/danielbyon/media-vault/issues/62) |
| Still-image viewer memory | Physical iPhone memory attribution remains **UNVERIFIED** before v1. The earlier integration exception applies to the viewer foundation. Preserve the accepted iPad evidence and its candidate. [Device qualification](https://github.com/danielbyon/media-vault/issues/133) |
| Integrated Media Library acceptance | The 22 reconciliation holds were released. Shared authority, viewer, grid and integrated acceptance keep their individual prerequisites. The grid-preference backup decision stays with its owner before affected persistence work. Integrated iPhone/iPad acceptance remains a release obligation. [Consolidation closeout](https://github.com/danielbyon/media-vault/issues/131#issuecomment-7603803696) · [Acceptance and dependencies](https://github.com/danielbyon/media-vault/issues/142) |

The earlier grid device result and its physical rerun trigger are historical.
The current first-party checks are described under the functional gate. The
same boundary applies to protection requests before reading or publishing
Browser sessions, vault resources and import staging. Preserve atomic promotion,
rollback, byte/hash integrity and recovery. [Grid closeout](https://github.com/danielbyon/media-vault/issues/21#issuecomment-7321471638) · [Prior adjudication](https://github.com/danielbyon/media-vault/issues/132#issuecomment-7537565406) · [Prior approval](https://github.com/danielbyon/media-vault/issues/132#issuecomment-7537653993) · [Publication correction](https://github.com/danielbyon/media-vault/pull/135#issuecomment-7540499338)

Downloads remain suspended. The frozen candidate's locked-read observation,
failed sentinel, inconclusive protected-data result and allowlisted simulator
skip keep their recorded status. The replacement candidate still has distinct
WebKit handoff, scratch ownership, re-protection and recovery obligations.
Reconcile its physical-gate wording when that work resumes. Any change to
the default `.complete` class needs its own security disposition. The
historical audit retains its original policy, failures and corrections.
[Frozen contract](https://github.com/danielbyon/media-vault/issues/42#issuecomment-7172138528) · [Current downloads contract](https://github.com/danielbyon/media-vault/issues/42) · [Prior audit closeout](https://github.com/danielbyon/media-vault/issues/132#issuecomment-7570798417)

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
