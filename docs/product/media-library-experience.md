# Media Library Experience

Status: Proposed canonical consolidation of owner-approved requirements. It is canonical within this candidate change, but the primary repository baseline remains authoritative until the documentation PR merges.

This contract covers the Library and Collections experience for still images, videos, Live Photos, RAW media, animated images, albums, folders, Favorites, smart collections, search, viewing, and slideshows. The calculator and Browser experiences remain outside its scope. Browser acquisition continues to follow its existing contract.

The contract consolidates the unaffected Library requirements in [Issue #1](https://github.com/danielbyon/media-vault/issues/1), the settled design decisions and review corrections in [Issue #131](https://github.com/danielbyon/media-vault/issues/131), and its approved qualification terms. An owner decision supersedes an older requirement only where it explicitly changes that requirement. All other approved requirements, evidence, and release obligations remain in force.

## 1. Product boundaries and invariants

1. The Media Library is a private photo and video library, not a hidden folder or general file manager. Authentication remains the security boundary. Presentation state, animation, and camouflage never grant access to private media.
2. One logical asset may belong to multiple albums. Favorites is a global property. Albums and folders organize assets; folders contain only albums and nested folders.
3. A smart collection is a computed view. Smart collections may overlap and do not create duplicate assets or memberships.
4. Membership removal and permanent deletion are different operations. Removing an asset from an album changes that relationship. It does not destroy the logical asset. Permanent deletion is explicit and irreversible and removes the asset from every album. The logical deletion commit retires the asset; recoverable resource-cleanup failure cannot resurrect it. There is no Trash, Recently Deleted, or post-commit Undo, and no forensic secure-wipe claim.
5. Preserve canonical originals and the complete set of resources that belong to each logical asset. Generated thumbnails and search data remain derived, disposable data.
6. Apply eligibility and authority checks at the operation that reads, presents, changes, or transfers media. A saved viewer position, queued operation, or animation target is not authority to expose pixels or audio.
7. Prefer suitable native controls and presentations. A custom component is acceptable when a native component cannot meet the behavior, privacy, or accessibility contract; material custom UI needs a concrete reason.

## 2. Navigation, destinations, and collections

The app retains Library, Collections, and Browser as top-level destinations, with Settings available through navigation. Search is a contextual Library or Collections mode, not a separate top-level tab.

Library uses Date Added, newest first, as its default order. An album uses Date Added to Album, newest first, by default. Manual order is a durable destination order and remains independent from alternate sorts. Recently Added includes every asset added during today and the prior 29 local calendar days, with no arbitrary item limit; it sorts newest first by default. It updates at local day rollover and when the system date or time zone changes. When preference formats evolve, preserve existing v1 density, sort, and direction; assign defaults independently to new fields and keep smart-collection destination identities stable. Search overrides and selection remain transient.

Collections contains albums, folders, and built-in smart collections. Album tiles adapt to the available layout. Smart collections are computed and cannot be renamed or deleted:

- Photos includes still images, Live Photos, and RAW assets.
- Videos includes video assets.
- Live Photos includes Live Photo assets.
- RAW includes RAW, ProRAW, and RAW+JPEG assets.
- Animated includes animated image assets.
- Favorites includes favorited assets regardless of media type.

An album’s automatic cover is its most recently added eligible asset, independent of the current sort. An empty album or one without an authorized cover uses the native placeholder. A custom cover must be an album member. Removing the asset from the album or permanently deleting it clears the custom choice and restores automatic selection. Temporary unavailability may use an authorized fallback without clearing the saved choice.

Manual reordering is explicit. Dragging an ordinary thumbnail does not reorder the grid. New assets and child collections append to their manual sequence. Folder moves must prevent cycles. Deleting a non-empty folder requires confirmation and atomically removes its folders, albums, and organizational memberships without deleting media. The rejected “Move Contents Up One Level” behavior is not available.

Adding to an album uses a native adaptive picker with folder navigation, album search, and inline album creation. Each invocation adds to one destination. Adding an asset already in the album is idempotent and never duplicates the asset.

## 3. Grid presentation and preferences

Grids use edge-to-edge, uniform square cells with minimal spacing, square corners, and no individual card treatment. Cell geometry and row layout do not change with media aspect ratio.

The four density choices are Large, Medium, Small, and Compact. Medium is the default. Density adapts to available width and persists independently for each destination. Pinch gestures provide smooth visual feedback between the discrete choices, preserve the asset under the pinch focal point, and settle on a supported density. An accessible explicit density menu is also available.

Thumbnail framing and density are separate preferences:

- Aspect Fill crops into the square cell.
- Aspect Fit centers the uncropped image in the same square cell on a neutral background.
- Aspect Fill is the default.

Date grouping is independently configurable and defaults On for chronological grids. Grouped grids use localized daily sections, appropriate Today and Yesterday labels, and a pinned current header. Date grouping is independent of sort. Manual order has no date headers; returning to a chronological sort restores the saved grouping preference. Years, Months, Days, and All browsing are outside v1.

Date Captured uses recorded capture dates only. A missing capture date may use Date Added for sorting or section placement, but it must not be presented as a capture date or make an asset match a capture-date filter.

Density, framing, grouping, sort, and manual order remain distinct concepts and are persisted independently by destination, subject to the unresolved backup classification in Section 12. Compact density hides optional Favorite, type, and duration badges. It does not hide functional selection controls, accessible status, or unavailable-asset placeholders. Badges may identify Favorites, duration, Live Photo, RAW, animated media, and genuine resource failure. Ordinary stills do not receive a filename or type badge.

## 4. Search and filters

Search is a native contextual mode. This Collection is the default scope when search begins inside a collection; All Library is an explicit scope. Structured filters work without text. There are no saved searches or persistent recent searches in v1.

At entry, search inherits the originating destination’s saved grid preferences. While search is open, changes to density, framing, grouping, sort, direction, and scope are temporary presentation overrides. They do not change the base destination, its manual order, or any durable preference. Switching a collection search to All Library does not change this rule.

Structured filters include media type, Favorites, Album, Date Added, Date Captured, and useful dimension or orientation criteria. Search ordering follows these rules:

1. Keep an explicit temporary sort and direction when they are valid for the current result scope.
2. With a text or semantic query and no compatible explicit temporary sort, use Relevance without date grouping.
3. For filter-only search, use a compatible explicit temporary sort first. If none is compatible, preserve a compatible inherited sort. Use temporary Date Added newest first only when neither is compatible.
4. Manual and Date Added to Album are not valid sorts for All Library results.
5. When narrowing scope, keep the current temporary sort if it remains valid; otherwise apply the same fallback rules.
6. Display the actual active order in sort controls.
7. Closing search restores the base destination’s saved preferences exactly. Search never writes a temporary override back to the base destination and never creates query- or scope-specific preference records.
8. A viewer opened from search captures the accepted ordered result IDs and returns to that search result grid. All Library scope does not become album membership. Lock clears temporary search state and returns to the valid base destination, with a safe fallback if that destination was removed.

For example, when an album’s filter-only search widens to All Library and its inherited Manual or Date Added to Album sort is incompatible, use Date Added newest first if there is no compatible explicit temporary override. A compatible explicit temporary override takes precedence, and a compatible inherited sort is retained when no compatible explicit override exists. Text or semantic search without a compatible explicit temporary sort uses Relevance without date grouping.

Search Intelligence defaults On and uses supported Apple on-device capabilities for OCR, local visual semantics, and sampled-video visual semantics where available. Metadata search remains available when Search Intelligence is Off. Turning it Off requires confirmation, stops future intelligence generation, and deletes generated intelligence. Generated intelligence is disposable and excluded from backup. V1 has no facial clustering or audio transcription and adds no cloud or bundled custom model. A fresh process does not begin vault indexing until the user has authenticated at least once. The app does not index vault content through Spotlight or Siri.

## 5. Selection and action eligibility

Selection is an explicit mode. Tapping an item toggles its selection. Drag selection adds or removes items according to the starting item’s state; retracing a path does not toggle an item repeatedly. Edge auto-scroll and ordinary scrolling remain available. Context menus do not appear in Select mode.

Select All applies to every eligible asset in the current accepted result set, not only visible cells. Selection survives scrolling, sorting, density, framing, and grouping changes. It is pruned when an asset leaves the current result set or becomes ineligible. Done, leaving the destination, or Lock clears selection. A valid temporary interruption may preserve it within the same authorized session. Selection does not persist across process sessions.

Use native selection counts, Select All, Done, bulk actions, and overflow controls. Disable actions that have no selection. A successful non-destructive action keeps the selected items and selection mode. If no items remain selected after pruning, stay in Select mode until Done.

For mixed Favorites selections, Favorite applies to all if any selected asset is not favorited. Unfavorite applies if all are favorites. A mixed selection also offers explicit Unfavorite in overflow; it never independently inverts each asset.

Keep three eligibility checks distinct:

- Record management requires an authorized asset record, a valid action and presentation context, and that action’s prerequisites. It does not generally require the asset to remain in the originating result set.
- Grid selection requires an authorized record that belongs to the current accepted result set.
- A membership-dependent action also requires the specific destination relationship it uses. Remove from Album and Make Album Cover require current membership.

A retained viewer item that has left Favorites or an album remains eligible for otherwise authorized Favorite, Info, Add to Album, and permanent-delete actions. Removing it from an album or making it that album’s cover still requires current membership. Existing resource and session checks remain mandatory.

## 6. Viewer entry, presentation, and return

Opening a viewer captures the ordered logical assets accepted by the source destination or search result at entry. The captured sequence is separate from live grid membership, order, and later additions. The viewer also retains its base destination, effective search scope where applicable, current asset, and entry context.

A newly selected still opens at Fit, including when the user returns to a previously inspected asset through ordinary paging. A valid same-session return after temporary concealment may restore saved presentation state under the lifecycle rules below. Viewer fit uses the appropriate uncropped representation.

At Fit, horizontal navigation changes the current item and interactive drag may dismiss the viewer. A zoomed still pans instead of paging or dismissing. Back may dismiss from a zoomed state. Resizing or rotation preserves normalized focal position and meaningful magnification where possible; Fit remains Fit. Ordinary chrome may appear over a stable image viewport. Showing or hiding it does not change zoom, focal point, or pan.

The entry anchor and return target are different. If the selected thumbnail is fully visible in the unobscured content viewport, preserve the grid viewport. Fully visible means the whole thumbnail lies in the unobscured viewport, including pinned headers and chrome. If it is partly visible, scroll only enough to reveal it. If it is fully offscreen, center it vertically where the grid permits. Before interactive dismissal, prepare the grid position without animation so the target remains visible throughout the transition. If a drag is cancelled, retain that prepared grid position; the viewer stays open at rest.

The transition continuously interpolates image position, scale, clipping, background opacity, and chrome. It completes or reverses according to gesture distance and velocity. Reduce Motion uses a restrained alternative. Lock or concealment interrupts the transition and protects private pixels immediately.

Use at most one bounded visual return target, tied to the active asset, destination, session, and resource authority, and only for the current transition or minimal preparation. Discard it on completion, cancellation, concealment, Lock, invalidation, or destination removal. It is not membership, selection, search scope, persistence, or a normal action target. If an asset leaves its originating collection while remaining authorized, commit the membership change immediately, animate back to a visual-only target, then remove the thumbnail. Never let the animation delay or undo the edit. Use neutral dismissal if the asset, authorization, eligibility, or target is unavailable. If the originating album was deleted, return to the Collections index. Permanently deleted, withdrawn, locked, or otherwise ineligible content must never be exposed by a transition.

The normal viewer follows the effective app light or dark appearance. Immersive viewing uses a black background in either appearance. A new viewer starts with ordinary chrome visible. Immersive mode hides ordinary chrome and persists across paging, zoom, ordinary edits, and valid same-session return where safe. The device-local Show Lock in Immersive Mode preference defaults On and affects immersive viewing only. Restoring chrome restores Lock. Emergency gestures are independent and are never the only way to lock.

## 7. Media-specific viewing and playback

### Still images

Still images open at Fit. Double-tap around the tapped point toggles Fit and a useful magnification. Pinch zoom is continuous and pan is constrained to the image. Maximum magnification respects the source and safe rendering resolution. A higher-quality rendition may replace a lower-quality one without shifting the viewport.

Ordinary organization edits preserve the current asset, zoom, focal point, pan, chrome visibility, and captured sequence unless the asset’s actual eligibility or resources change. Favorite viewport preservation is implemented and integrated under Issue #23, which is closed under its accepted foundation disposition. Preserve its original failure and retry evidence in the #23 history; it records qualification history, not a current viewport defect. Remaining #131 rotation refinements must preserve focal position and magnification and eliminate transient double-image overlap on iPhone and iPad. Issue #133’s iPhone memory attribution remains UNVERIFIED and separate.

### Video

Newly visited videos open paused at the beginning and default to Fit. An uninterrupted ordinary revisit in the same viewer session restores its prior position and play/pause state only after the transition completes. After concealment or lifecycle interruption, later revisits remain paused. A new viewer session starts at the beginning, paused, with no persistent playback progress.

Provide visible controls and gestures for play/pause, a scrubber, playback speed, audio, and seeking by ten seconds. Seeking takes precedence when the user targets a seek control. It is independent of horizontal item navigation and slideshow previous/next navigation. Fit and Fill are stable modes. Both modes allow horizontal item paging and vertical interactive dismissal; targeted seek gestures take priority. Normal video viewing does not advance automatically. Pause at End is the default; a Loop preference repeats the current video. Replay is available at the end.

Explicit video playback is audible by default and follows system volume and routing; the mute choice is remembered within the viewer session. Only the current authorized item may play or emit audio. Offscreen videos do not play. Do not expose vault-derived Now Playing metadata or artwork, picture-in-picture, AirPlay, external playback, or external-display playback. Fence delayed playback commands to current authority. At most one item owns active playback. Ordinary control chrome may auto-hide during playback; paused controls remain visible unless the user hides them. Center tap toggles video controls and ordinary shared chrome. Remember mute choice within the viewer session.

An ordinary same-session page revisit restores the video's saved position and play/pause state only when no concealment or lifecycle interruption has occurred; apply that state after the item transition completes. Concealment, backgrounding, audio interruption, or route loss clears saved play intent. Preserve position only for a still-authorized same-session return, and keep the video paused on that return and every later revisit. Never resume automatically after an interruption. Lock discards playback state. A cancelled transition may resume the prior item only if no interruption occurred and its playback authority remains valid.

### Live Photos, animated images, and RAW

Live Photos are one logical asset. The still is the primary representation, with a Live Photo indicator. Motion and sound begin only through an explicit press-and-hold or accessible playback action. Paging does not autoplay motion. Still-image zoom gestures apply, and the still is restored after motion playback. Slideshows present the key still.

Animated images use supported source timing and loop behavior. Only the current eligible asset animates; grid thumbnails remain still, and concealed, locked, or offscreen assets do not animate. Play and pause are available in the viewer. A slideshow presents the animation for the configured still duration.

RAW and RAW+JPEG use the current rendered representation for ordinary viewing. V1 has no user-facing representation switcher. Info identifies available formats. Original export preserves the full canonical resource set.

## 8. Slideshow

A slideshow is available from every non-empty grid and viewer, including Library, albums, Favorites, smart collections, and search results. A grid launch begins with the first accepted ordered result. A viewer launch begins with the current asset in the captured viewer sequence and proceeds through a full collection pass, wrapping to the beginning as needed. In Shuffle mode, keep the current asset first and choose one shuffled order for the remaining eligible items in that pass. Keep that order through Previous navigation; only an explicit Order change may rearrange the pending remainder. Present each eligible item once per pass. A slideshow captures its sequence; later arrivals do not enter it. Deleted or ineligible assets are skipped under the established unavailable-item rules.

Persist these global settings across launches:

| Setting | Choices | Default |
| --- | --- | --- |
| Order | Collection order, Shuffle | Collection order |
| End behavior | Repeat, Stop | Repeat |
| Still duration | 3, 5, 10, 15, or 30 seconds; Custom raw duration | 5 seconds |
| Transition | Cut, Crossfade, Slide, Ken Burns | Crossfade |
| Video audio | On, Off | On |

Use the native options presentation while playing. Custom duration preserves the entered raw duration. Ken Burns may use Apple-local saliency or subject information when available and falls back deterministically. Reduce Motion uses Crossfade for every slideshow transition.

Stills display for the configured duration. Videos play once to completion and then advance, regardless of the normal viewer’s Loop setting. Video seeking is independent of moving to another slideshow item. Live Photos use their key still. RAW uses the current rendered representation. Animated media animates for the configured still duration.

Playback changes do not restart the current item unnecessarily. A transition change applies to subsequent transitions. Audio changes apply immediately. A duration change applies to subsequent timed items. An order change reorders only the pending remainder and does not immediately repeat the current item. Persist changed global defaults.

The presentation is immersive and provides play/pause, Done, options, and tap-to-show or hide controls. Controls may auto-hide during playback. Lock follows the immersive preference. Do not show visible previous or next buttons. At the end of a Stop slideshow, pause with controls visible and Replay available; Done exits. Swipes navigate items; accessible actions and contextual hardware-keyboard navigation provide alternatives. Seeking a video does not navigate slideshow items.

### Pass accounting

Once-per-pass limits automatic progression; it does not forbid explicit manual revisits. Track consumed history separately from the current item and pending remainder.

- Completion consumes the item. An explicit committed forward skip also consumes it. Merely displaying an item does not.
- A committed Previous away from an unfinished item leaves it unconsumed at its existing position in the captured pass order. Do not reshuffle or move it within the pending remainder because of Previous. Preserve an unfinished video’s in-pass playback position and resume it if it becomes active again, subject to current playback and lifecycle authority.
- A committed Next away from an unfinished item consumes it as an explicit skip.
- Cancelled or superseded navigation changes neither the committed item nor pass accounting.
- Revisiting an already consumed item never clears its consumed history or queues a second occurrence. After the revisit completes, automatic progression chooses the pending eligible remainder.
- An item cannot be both the active presentation and a separate queued occurrence. When a pending item becomes current, remove it from the pending remainder.
- Reordering changes only the pending remainder. Preserve the current item and consumed history.
- Repeat starts a new pass. Replay resets pass history and begins a fresh pass.
- Stop waits until the eligible pending items are consumed or handled by the established unavailable-item rules. It does not stop merely because every item has appeared once.

For example, if A completes, B plays halfway, and Previous commits to A, B remains unconsumed. After the A revisit completes, B resumes at its saved position, then the slideshow proceeds to C. In a shuffled pass ordered A, B, C, D, if C is unfinished and Previous commits to B, C stays pending before D; that navigation does not reshuffle or move it. If B had already been consumed before a manual revisit, navigating away from that revisit does not make B pending again. For example, if A is complete, B is consumed, and the user partially replays B before committing Previous to A, B remains consumed and never re-enters the pending remainder; when A completes, progression continues to the next pending eligible item.

Bound automatic attempts across the captured items. A failed video or unavailable item cannot cause an endless empty pass. A blocked slideshow reaches a paused terminal state with the appropriate Retry, Skip, and Done choices. A timed still’s duration begins when a usable rendition is presented and accrues only while playback is active. Pause freezes timed and playable media and settles transitions predictably. Restore the idle timer on pause, completion, blocked/no-progress state, concealment, Lock, and exit.

A grid-launched slideshow returns to its originating grid with the last eligible presented item visible. A viewer-launched slideshow returns to the current slideshow asset in the captured viewer sequence. If the current item is a video, return at the slideshow position and paused; slideshow playback authority does not carry into normal viewer playback. If the current item no longer qualifies, choose the deterministic next or previous surviving item from the captured context, then a valid grid or Collections fallback. Never carry another asset’s playback state.

An authorized temporary interruption retains slideshow position but pauses it. Lock ends the slideshow. Authentication never automatically resumes it.

## 9. Menus, information, and outbound actions

Use shared navigation and toolbar conventions across grids. Grids expose their title, Select, native sort and density menus, Import, Lock, and contextual Search; Settings remains in navigation. Outside Select mode, a native context menu may show an authorized still or poster preview and open the viewer where supported. It does not play media or enter Select mode. Concealment closes or obscures previews.

Use context-appropriate native actions: Favorite or Unfavorite, Info, Add to Album, Remove from Album, Make Album Cover, Share, Save to Photos, Export Original, Slideshow, and Delete Permanently. Do not show irrelevant actions. In the viewer, Back and Lock are in the upper navigation; a native bottom toolbar exposes Share, Favorite, More, and Delete Permanently. Info remains in overflow and grid context menus. V1 has no sequence-position indicator, thumbnail filmstrip, swipe-up Info, or dedicated Info toolbar control.

Info is a native adaptive, read-only sheet. Show available filename, formats, dimensions, size, duration, actual capture date, vault-added date, camera metadata, location information, and album membership. Omit unavailable optional fields and do not misstate import time as capture time. Preserve the no-network-location contract. V1 does not edit metadata such as dates, location, filenames, or captions. Favorites and organization remain editable.

The system Share Sheet and Save to Photos use the appropriate current visible representation. Export Original to Files preserves the complete canonical original resource set byte-for-byte. Viewer zoom, pan, and thumbnail framing never crop exported media.

Location and Other Metadata options default On where supported. Location controls optional location-bearing metadata; Other Metadata controls other optional descriptive metadata. Retain fields needed for correct decoding, orientation, color reproduction, and association of compound resources. Apply the selected options to every component of the exported representation. If the requested options cannot be met, stop before handoff and require cancellation, a separately selected supported representation, or explicit authorization of revised privacy options. Do not silently export an unstripped representation. Export Original preserves the complete originals and ignores stripping options; it is never an automatic fallback for a failed sanitized export.

Identify unavailable assets and require explicit confirmation before a bulk export that will be partial. Do not silently omit assets or substitute a representation that violates the requested export contract. Outbound preparation and handoff, delayed-provider access, interruption and cancellation requests at Lock, cleanup, and outcome reporting must preserve explicit user intent and current resource authority. Do not expose canonical files through unrestricted provider access. Report actual prepared, handed-off, saved, failed, partial, or unknown outcomes; do not claim an atomic result when only part succeeded or blindly repeat a successful save.

Permanent deletion requires native destructive confirmation that identifies the count and impact across all albums. Confirmed scope is fixed to the accepted result snapshot and target identities, not a live query that may expand. Revalidate authority and target scope before admitting the operation. A newly included descendant in recursive folder deletion requires renewed confirmation. Confirmation expires on concealment. Distinguish confirmed-but-not-admitted from admitted or committed work. Permanent media deletion never silently expands, resurrects, or exposes deleted pixels through a return animation. After viewer deletion, advance to the next eligible captured item, then the previous, or dismiss if none remain.

### Consent, admission, and commit

Bind confirmation to the explicit operation, target identities, relevant destination, authorization context, and user-visible scope. Outbound consent also binds the representation and privacy choices. Revalidate targets and authority before admission. Never silently expand confirmed scope; new targets require renewed consent.

| State when concealment or Lock occurs | Required outcome |
| --- | --- |
| Confirmation pending | Dismiss it; perform no mutation. |
| Confirmed but not admitted | Expire consent; perform no mutation; require renewed explicit consent before admission. |
| Admitted or executing | Follow established cancellation and commit boundaries. A cancellation request is not a cancellation result: report cancelled only if the operation stops before commit, committed if commit wins, and unknown if settlement cannot determine the outcome. |
| Committed | Preserve the committed outcome and do not report the operation as cancelled. |
| Failed or partially completed | Report the actual outcome and applicable recovery; do not claim atomic success. |

Concealment or Lock must not cause unadmitted work to execute later. Internal settlement authority is limited to an already admitted operation and never grants private presentation authority. Use existing writer and transaction boundaries; do not introduce a generalized transaction framework.

## 10. Lifecycle, privacy, and failure states

Lock preserves the valid underlying Library or Collections destination and its scroll position. It clears transient viewer, slideshow, search, and selection state and does not reopen a viewer after reauthentication. Temporary concealment is different from Lock: it may restore a valid same-session asset and presentation only after renewed session and resource-eligibility checks. Remove or conceal private pixels during interruption; saved presentation state is not display authority.

Immediately conceal private pixels and cancel private transitions. On concealment or Lock, dismiss menus, Info sheets, album pickers, uncommitted destructive confirmations, and app-owned outbound presentations as required to prevent further resource access. Do not reopen them automatically. Pending confirmation is dismissed; consent confirmed but not admitted expires without mutation and requires renewed intent. Admitted or executing work follows its established cancellation and commit boundaries. Preserve committed outcomes and report actual committed, failed, or partial results; never call committed work cancelled. Internal settlement authority does not restore access to private presentation state or authorize new reads, renders, or handoffs. Lock cannot retract data already handed to an external app.

Distinguish routine loading from genuine media damage. Use an authorized thumbnail or preview and progressively upgrade it without flashing routine loading text. Keep a still-authorized usable rendition if a quality upgrade fails. Show a genuine error with Retry when no usable rendition remains. For a damaged compound asset, state clearly which component is unavailable; do not automatically delete the asset record.

An authorized asset record remains selectable and manageable when a renderable resource is missing. Disable or exclude outbound operations that need unavailable resources. If a requested bulk transfer cannot include every selected asset, disclose the omissions and require explicit confirmation. Unknown resource presence never implies deletion.

Use concise, destination-specific native empty states: Library offers import, Favorites gives guidance, empty albums offer add, empty search suggests filter adjustment, and empty media-type collections explain the absence. Do not replace these states with an unnecessary custom framework.

Capture only user-authorized actions. A queued or delayed operation must revalidate current authority at its actual admission or handoff boundary. Preserve operation-specific idempotency and report actual outcomes. Do not silently broaden confirmed scope or retry a successful external save.

## 11. Accessibility and iPad behavior

Accessibility, iPad adaptation, and system preferences are release requirements.

Use native adaptive navigation. On regular-width iPad layouts, provide the appropriate sidebar and a full application-window viewer. Compact and narrow layouts remain single-window; include a menu button that opens or closes an in-window overlay or slide-over sidebar. This is not a second app scene or iPadOS multiwindow support.

Support contextual keyboard input: arrows navigate a focused grid, viewer, or slideshow; arrows pan a zoomed image; Shift-arrow extends selection; Command-A selects all in Select mode; Command-F searches; Command-N creates an album; Space toggles applicable playback; Delete asks for confirmation; Escape dismisses or exits Select. Delete while editing text must not trigger media deletion. Resolve gesture priority across selection and scroll, context menu and drag, Fit paging and zoomed pan, video seeking and item paging, and tap and double-tap. Lock takes priority once recognized and retires pending private actions.

Provide accessible alternatives for swipe slideshow navigation, pinch and double-tap zoom, drag gestures, and press-and-hold playback. Lock remains reachable through accessible controls and keyboard navigation in immersive mode. App-owned panels, sheets, and controls always provide an actionable Lock path. A required system-owned presentation may use dismiss-then-Lock only when focused native integration evidence establishes that a continuously visible Lock cannot coexist with that specific interface. For each exception, record the concrete platform limitation and its scope, and verify dismissal, the path to Lock, concealment, auto-lock, and resource-authority behavior throughout the presentation and dismissal. This exception does not change the existing background-only auto-lock contract. Native UI preference or immersive-mode settings do not create blanket exceptions. Emergency-lock behavior remains available where the platform permits and is never the sole required path.

Keep three iPad drag-and-drop paths distinct:

1. External drag-in acquires media through protected staging and the shared durable ingestion contract.
2. Internal drag-and-drop adds an existing asset to album membership without duplicating the asset.
3. Drag-out transfers the approved visible or original representation under the outbound privacy contract.

None of these paths provides unrestricted storage access.

## 12. Integrated acceptance and retained qualification

Before public v1, require an integrated Media Library Experience review and explicit owner approval. The review covers visual coherence, transitions and gestures, stable viewer context, native-first behavior, large libraries and media, bounded memory, accessibility, iPhone and iPad behavior, and privacy. Existing feature obligations remain attached to their owners; this consolidation does not turn missing evidence into a pass.

Integrated Media Library Experience Pre-v1 Acceptance may use sufficient applicable media-specific qualification evidence from Issues #59–62, recorded as scoped evidence entries with explicit acceptance criteria and candidate provenance. Subsequent changes invalidate affected evidence. This scoped evidence does not close or replace any audit. All four complete audits remain mandatory public-v1 release gates. Preserve Issue #59’s dedicated accessibility scheduling and Issue #62’s independence from #59. Media Library acceptance does not establish public-v1 readiness.

Retain Issue #133 as a separate mandatory memory-qualification obligation. Its status remains UNVERIFIED until evidence satisfies that issue.

Preserve Issue #53’s restore acceptance and evidence. Restored vault content still requires the vault credential; device-owner authentication is not a substitute. Biometric convenience may be configured separately only after credential authentication. Excluded disposable caches, search intelligence, and Browser session data are rebuilt or start empty as appropriate. Device-local icon choice returns to Default on new-device or reinstall restore. Restore integration tests and archive-to-domain snapshots cover valid, invalid-credential, damaged, incomplete, and excluded-state cases. Include applicable Issue #53 media-restore evidence in the Media Library acceptance record with explicit criteria and candidate provenance. Keep that evidence distinct from, and in addition to, D1's scoped #59–62 audit evidence. D1 does not waive or absorb any restore obligation.

Keep the existing backup prerequisite chain in blocker-to-target direction: #39 → #52, with Integrated Acceptance still transitively dependent on #39 through #52. The grid-preference backup classification remains unresolved and must be decided before affected persistence implementation.

The still-image foundation, including Favorite viewport preservation, is implemented and integrated under the accepted Issue #23 disposition; #23 is closed. Preserve its original failure and later retry evidence in the issue history. The remaining #131 rotation refinements include preserving focal position and magnification and eliminating transient double-image overlap on iPhone and iPad. #133 remains UNVERIFIED for iPhone memory attribution and is mandatory before public v1. Browser work, including Issue #42, remains separate and unchanged.

## 13. Domain vocabulary and traceability

Use the terms in the root [CONTEXT.md](../../CONTEXT.md). In particular:

- A viewing context is transient presentation state; it is not authentication authority or collection membership.
- An entry anchor identifies where the viewer was opened. A return target is the grid representation used for dismissal.
- A visual return target is a short-lived, authorized animation representation, not a real member or action target.
- A captured viewer sequence is the ordered logical assets accepted at viewer entry, not the live grid membership or order.
- Search separates its base destination, temporary effective scope and preferences, and captured result IDs.
- Pass history records slideshow progression independently from the currently displayed item.
- Temporary concealment protects presentation within a potentially valid session. Lock terminates access authority.

Requirement sources include Issue #1’s unchanged Library contract; Issue #131’s owner decisions Q1–Q109; the accepted independent-review corrections for operation eligibility, slideshow progression, search ordering, and outbound privacy; and the final P3 corrections for partially replayed consumed items and widened-search examples. The approved assurance contract and D1 are preserved without modification.
