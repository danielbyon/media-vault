# Issue #131 — Proposed Tracker Reconciliation Package

Status: Frozen proposal for later owner-authorized tracker publication. The complete expected bodies, exact digests, stable follow-up identities, and dependency projection are in `publication-evidence/expected-publication-state.json`. No substantive issue-body changes, new issues, or dependency edges have been published.

Repository: danielbyon/media-vault
Reviewed baseline: 71701146ee6f0809c0695c9160e740453403f848
Canonical specification candidate: docs/product/media-library-experience.md
Policy: 2026.12.07 / cf0537b14343b64f4080ff0c5c5b809ca64fd776
Pre-hold snapshot: pre-hold-issue-state.json

## 1. Current reconciliation holds

Holds are installed on the 18 affected open issues: #1, #19, #20, #22, #27–30, #32–35, #44, #49–51, #58, and #131. Each record now has needs-triage and one hold comment; ready-for-agent was removed where it was present. Issue #131 retains needs-info. Full prior bodies, labels, updated timestamps, and comment counts are preserved in the pre-hold snapshot. The verified post-hold read-back, including current labels, updated timestamps, and hold-comment IDs, is in hold-readback.json.

The common hold comment is:

> This issue is held from implementation while the owner-approved Media Library Experience specification and affected tracker records are reconciled under #131. Its existing requirements and evidence remain in force; this hold does not revise them. Keep the issue open and out of implementation-ready status until the reviewed reconciliation is authorized, applied, and verified against tracker state.

No body or dependency change listed below has been applied.

## 2. Proposed existing-issue body amendments

Apply these exact targeted changes after separate authorization. Retain all unrelated body text, acceptance evidence, and requirements. Add a link to the canonical Media Library Experience contract where specified. The contract supersedes earlier text only for the explicitly reconciled behavior.

### #1 — Implement iOS/iPadOS private media vault MVP

- Add a link to docs/product/media-library-experience.md under the Library and Collections implementation decisions.
- Replace user story 24 with: “As a user, I want Lock to preserve my valid underlying Library or Collections destination and scroll position while discarding transient viewer, slideshow, search, and selection state, so reauthentication returns to the protected base grid. Browser state remains governed by its separate contract.”
- Replace user story 36 with: “As a user deleting a non-empty folder, I want to confirm deletion of its contained folders and albums or cancel, so organization is removed without destroying media.”
- Replace user story 53 with: “As a user, I want a newly visited video to start paused and an uninterrupted same-session revisit to restore its position and play/pause state after the transition, while concealment or lifecycle interruption leaves later revisits paused and Lock discards playback state, so video never resumes from stale play intent.”
- Replace user story 64 with: “As a user, I want slideshow to honor collection order or choose a fresh shuffle order once per pass; completed items and committed forward skips consume progression, while explicit revisits and unfinished backward navigation preserve pass history, so automatic playback advances only when eligible pending work remains.”
- Replace user story 75 with: “As a user, I want a temporary interruption to pause and preserve only still-authorized same-session slideshow position, while Lock ends the slideshow and never auto-resumes after authentication, so private media remains protected.”
- Replace user story 80 with: “As a user, I want filter-only search to preserve a compatible explicit temporary sort, otherwise a compatible inherited sort, and to use Date Added newest first only when neither is compatible. Text or semantic search without a compatible explicit temporary sort uses Relevance, so ordering follows the active query and scope.”
- Replace the lifecycle implementation decision that preserves navigation/viewer/Browser state across Lock with: “Preserve the valid underlying Library or Collections destination and scroll position across same-process reauthentication. Lock discards transient viewer, slideshow, search, and selection state and returns to the underlying grid. Temporary concealment may restore eligible same-session viewer state after session and resource revalidation. Keep Browser behavior under its separate contract.”
- Replace the viewer-sequence implementation decision with: “Capture the accepted ordered logical assets and base destination at viewer entry. Search viewers retain their effective scope and return to captured results; live membership does not silently expand the sequence.”
- Replace the video implementation decision and user story with the same new-visit/revisit, seek-priority, concealment, lifecycle, and Lock distinctions in the canonical contract. Only an uninterrupted ordinary same-session revisit restores prior play/pause state after its transition. Concealment, backgrounding, audio interruption, or route loss clears play intent; later visits stay paused. Keep Fit/Fill, HDR and wide-color preservation, no unnecessary transcoding, Pause at End default, and optional Loop.
- Replace the Live Photo implementation decision with: “Keep one logical asset and show its key still first. Motion and sound require press-and-hold or an accessible playback action; paging does not autoplay, and the still returns after motion. Preserve fidelity on supported sharing and export.”
- Replace the slideshow implementation decision with: “Offer slideshow from every non-empty grid and viewer, including Library, Collections, Favorites, smart collections, and search. Capture the accepted sequence; grid launch starts at the first result and viewer launch starts at the current asset and completes a full pass. In Shuffle mode, establish one order per pass and preserve it through Previous; only an explicit Order change may rearrange pending items. Persist Order (Collection order or Shuffle; Collection order default), End behavior (Repeat or Stop; Repeat default), Still duration (3, 5, 10, 15, or 30 seconds or Custom raw duration; 5 seconds default), Transition (Cut, Crossfade, Slide, or Ken Burns; Crossfade default), and Video audio (On or Off; On default). Videos play once to completion, Live Photos use the key still, RAW uses the current rendered representation, and animated media plays for the still duration. Preserve native options, swipe navigation and accessible/keyboard alternatives, controls, auto-hide, and idle-timer behavior. Reduce Motion uses Crossfade. Transition changes apply to subsequent transitions, duration changes to subsequent timed items, audio changes immediately, and order changes only to the pending remainder. Video seeking is independent of slideshow-item navigation. Apply the pass-accounting rules in this package; keep every unaffected slideshow requirement.”
- In the search implementation decision, apply the final widened-search ordering rule from #44 and docs/product/media-library-experience.md §4. Do not apply that correction to slideshow.
- Preserve all other parent requirements, issue history, qualification evidence, and unrelated calculator and Browser behavior.

### #19 — Folder Hierarchy and Folder Deletion

Replace the acceptance criterion offering “Delete Folder and Contained Albums, Move Contents Up One Level, or Cancel” with:

- Deleting a non-empty folder requires confirmation. The available choices are Delete Folder and Contained Albums or Cancel. Deletion recursively removes contained folders, albums, and their organizational memberships without deleting media. Cancel leaves the hierarchy unchanged.

Retain nesting, cycle prevention, persistence, and destructive-choice test requirements. Remove the rejected Move Contents Up One Level behavior.

### #20 — Album Ordering and Cover Management

Replace the custom-cover removal criterion with:

- An automatic cover is the most recently added eligible album member, independent of the current sort. A custom cover must be an album member. Permanent removal of that member clears the custom choice and returns to automatic selection; temporary unavailability may use an authorized display fallback without clearing the saved choice.

Retain independent manual order, supported alternate sorts, and deterministic transformation coverage.
Retain #20 as the owner for computed smart-collection membership. Membership follows defined rules, may overlap, and creates neither duplicate assets nor album membership.

### #22 — Grid Selection and Context Interaction

Add acceptance criteria that selection is scoped to eligible assets in the current accepted result set, not the visible viewport; Select All applies to that entire set. Preserve selection across sort, density, framing, grouping, and scrolling, and prune assets that leave results or lose eligibility. Keep record-management eligibility separate from grid-selection and membership-dependent action eligibility. Preserve explicit Select entry, disable context menus while selection is active, and keep the Add to Album picker and idempotent membership addition under #22.

### #27 — Video Viewer and Playback

Replace “Videos enter paused when paged into” with:

- A newly visited video begins at the start, paused. Only an uninterrupted ordinary revisit during the same viewer session restores its position and prior play/pause state, and only after the transition completes.
- Concealment, backgrounding, audio interruption, or route loss clears saved play intent. Preserve position only while same-session resource authority remains valid; the video and all later revisits remain paused after those interruptions. Lock discards playback state.
- Seeking controls and targeted seek gestures take precedence over item paging and slideshow navigation. Video seeking never consumes a slideshow item.
- Offscreen, concealed, locked, or unauthorized media cannot play or emit audio. Do not expose vault-derived system playback metadata, PiP, AirPlay, or external playback.

Retain Fit/Fill, native-first playback, explicit controls, fidelity, and normal Pause at End/Loop behavior.

### #28 — Live Photo Viewing

Add that paging never autoplays Live Photo motion, an accessible playback action is available, and the viewer restores the still after motion. A slideshow uses the key still. Retain one logical asset and paired-resource fidelity.

### #29 — RAW and RAW+JPEG Viewing

Add that v1 has no user-facing representation switcher, Info identifies available formats, and original export preserves the complete canonical resource set. Retain immutable originals and the current rendered representation for ordinary viewing.

### #30 — Animated Image Viewing

Add that only the current eligible asset animates. Grid thumbnails remain still, and offscreen, concealed, or locked media does not animate. A slideshow presents animation for the configured still duration.

### #32 — Missing and Corrupt Media Resource Handling

Add that an authorized damaged asset record remains selectable and manageable even when a resource cannot render. Disable or exclude only operations requiring unavailable resources. Distinguish routine loading, degraded compound assets, and genuine unavailability; never infer deletion from missing resources or automatically delete the record.

### #33 — Share and Save Visible Media

Add explicit consent and operation admission. Protect and clean prepared copies, revalidate authority when delayed providers access them, and cancel work on Lock where the established boundary permits. Report the actual prepared, handed-off, committed, saved, failed, partial, or unknown outcome for each route. Confirm before a known partial bulk transfer. Never expose canonical files through unrestricted provider access or claim atomic success for a partial transfer.

Add the interruption contract: dismiss pending outbound confirmations without mutation, and expire confirmed-but-unadmitted consent so it cannot execute later. Admitted transfers follow their established cancellation and commit boundaries. Report whether each route was handed off, committed or saved, failed, partial, or unknown. Internal settlement authority does not authorize private reads, rendering, or new handoffs.

### #34 — Export Original and Metadata Controls

Rename the normal-export Metadata option to Other Metadata. Keep Location and Other Metadata independent, with both defaulting to On where supported. Specify all four combinations, apply both choices to every exported component, and retain fields required for decoding, orientation, color, and compound-resource association. If a requested option cannot be honored, require cancellation, a separately selected supported representation, or explicit authorization of revised options. Export Original preserves the full original resource set byte-for-byte, ignores stripping options, and is never an automatic fallback.

### #35 — Permanent Vault Deletion and Resource Cleanup

Bind confirmed deletion to the accepted target snapshot and exact identities. Revalidate authority at admission and never expand the target set silently. Newly included folder descendants require renewed confirmation, and concealment expires confirmation. Distinguish confirmed-but-unadmitted, admitted, and committed operations. Commit permanently retires the logical asset; resource-cleanup failure is recoverable and cannot resurrect it. Preserve operation-specific idempotency and report actual outcomes.

Add the interruption contract: dismiss pending destructive confirmations without mutation and expire confirmed-but-unadmitted consent so it cannot execute later. Admitted deletion follows its established cancellation and commit boundaries. Report actual committed or partial outcomes. Internal settlement authority never restores private presentation authority.

### #44 — Metadata Search and Structured Filters

Replace “Filter-only results preserve library/collection ordering; free-text results may use relevance with supported alternate date sorts” with:

- Preserve a compatible explicit temporary sort and direction.
- Without one, text or semantic search uses Relevance and no date grouping.
- For filter-only search, use a compatible explicit temporary sort first; otherwise preserve a compatible inherited sort; use Date Added newest first only if neither is compatible.
- Example: when an album’s filter-only search widens to All Library, inherited Manual or Date Added to Album is incompatible. Without a compatible explicit temporary override, use Date Added newest first.
- Manual and Date Added to Album are invalid for All Library results.
- Narrowing retains the current temporary sort if compatible; otherwise apply the same fallback.
- Sort controls show the active order. Closing search restores base preferences exactly and never persists query- or scope-specific settings.

Retain structured filters, This Collection default, All Library scope, local-only metadata, and native contextual search.

### #49 — Slideshow Sequence and Playback

Preserve every unaffected setting, default, and media requirement. Replace only the ambiguous pass-consumption text with:

- A captured sequence uses collection order or one shuffled permutation of eligible items per pass. Viewer launch starts with the current asset, then visits the remainder and wraps as needed.
- Completion and a committed explicit forward skip consume progression. Appearance alone does not. Committed Previous away from an unfinished item leaves it unconsumed at its existing position in the captured pass order; Previous does not reshuffle or move it within the pending remainder. An unfinished video resumes at its saved in-pass position when active again and currently authorized.
- Committed Next consumes the unfinished item as an explicit skip. Cancelled or superseded navigation changes neither the current committed item nor pass state.
- Manual revisits retain consumed history. Replaying an already consumed item never queues a second occurrence or makes it pending again. Automatic advancement selects the pending eligible remainder. If A completes and B is consumed, then B is partially replayed before Previous commits back to A, B stays consumed and absent from the pending remainder. After A completes, progression continues to the next pending eligible item.
- Shuffle uses one established order per pass. For example, in A, B, C, D, if C is unfinished and Previous commits to B, C remains pending before D; Previous does not reshuffle or move it.
- Reordering changes only the pending remainder. Repeat starts a fresh pass; Replay resets pass history.
- Stop waits for eligible pending items to be consumed or handled by the unavailable-item rules. It does not stop because every item has merely appeared.
- Bound attempts across captured items and provide a paused terminal Retry, Skip, or Done state for no-progress failures.
- Keep saved in-pass positions subordinate to current playback authority. They never survive Lock or authorize playback.
- Temporary concealment pauses the slideshow and preserves position only while same-session authority remains valid. Lock ends the slideshow, and authentication never resumes it automatically.

Retain all approved slideshow settings, options, defaults, and persistence; Custom still duration; Ken Burns; Reduce Motion; settings-change timing; media-specific presentation and playback; native controls; and accessible and keyboard alternatives. Keep video seeking independent of item navigation. Apply the slideshow P3 correction only to pass accounting; do not apply the widened-search P3 to slideshow behavior.

### #50 — Slideshow Transitions and Reduce Motion

Retain Cut, Crossfade, Slide, Ken Burns, and Crossfade default. Add that transition changes affect subsequent transitions, duration changes affect subsequent timed items, audio changes apply immediately, and order changes reorder the pending remainder without immediately repeating the current item. Persist changed global defaults. Reduce Motion remains a presentation override and does not erase the saved transition choice.

### #51 — Ken Burns Saliency and Deterministic Fallback

Retain Apple-local saliency/subject information where available and the deterministic geometric fallback. Keep Reduce Motion substitution, source integrity, and fixed-fixture coverage. No cloud or bundled custom vision model.

### #58 — iPad Drag-In and Drag-Out

Add a distinct internal drag-and-drop path: dragging an existing authorized asset onto an album adds membership without duplicating the asset. Keep external drag-in on the protected durable-ingestion path and drag-out on the approved outbound representation/privacy contract.

### #131 — Define and complete the pre-v1 Media Library Experience

Replace the stale Favorite-defect bullet in “Observations on Issue #23 / PR #130” with the completed historical disposition. Preserve the original failure and retry evidence, the accepted #23 foundation disposition, the remaining #131 rotation refinement on iPhone and iPad, and #133’s UNVERIFIED memory attribution. Preserve #53 restore acceptance under D1, the unresolved grid-preference backup classification, and the separate Q12 owner visual-approval release requirement. Keep #131 open until adoption, actual tracker read-back, applicable CI, and cleanup evidence exist.

### Exact expected publication state

`publication-evidence/expected-publication-state.json` contains the full intended body for each of the 18 affected existing issues and each of the four stable follow-up drafts. It records exact prior and intended body digests, the pre-hold and held-state evidence, the unchanged-state digests for the other 70 issues, intended labels and hold identities, and the complete blocker-to-target graph with stable follow-up identity endpoints.

The read-only duplicate search is recorded in `publication-evidence/duplicate-detection.json`. It found no issue matching any stable identity. The title search for MV-131-A returned only parent #131; that issue is not a matching follow-up. Repeat duplicate detection immediately before each authorized creation.

| Digest | SHA-256 | Definition |
| --- | --- | --- |
| Prior affected-issue state | `2bda42c051735f0949d41cbc5dfec3858332499a5b1d00238fea5b6e51982245` | SHA-256 of [prior-state-digest-input.json](publication-evidence/prior-state-digest-input.json), the 18 pre-hold rows with label metadata copied in source order. |
| Full live prepublication inventory | `909e8394d2c0c277e1154527e6c15e74773a159a3215444a5a475ff8360c4c33` | Digest of the 88-issue title, state, label, and body-digest projection captured before publication. |
| Intended publication state | `e34be9e85a81407930bf2af254896cb9a25af5f0813419af32a87cd65edce4f2` | SHA-256 of the exact bytes in [intended-state-digest-input.json](publication-evidence/intended-state-digest-input.json), the canonical expected-state projection used by Q8. |
| Superseded intended-state digest | `dcc3cb897b208c2bdc549311efa0941d8db24daf6dc5d147306fae6152f75105` | Preserved for audit; its original projection did not identify a reproducible preimage. |
| Proposed dependency edges | `c8dd33198a99eae3377b72d4424680cc147ed26312441469c083643c6ff1d0bb` | Canonically sorted 159 blocker-to-target edges in the previously verified acyclic graph. |
| Pre-hold snapshot file | `1d37d04c0bdfa199bcaa80ca5133612c5c6f4b75618a634eb1c70e583ca29357` | Exact source snapshot used for the prior-state projection. |
| Reconciliation-hold comment | `b5d131d2a448a969cf89bd7a3b1b37f252cfbc23eba974849a4415170a3c36d9` | SHA-256 of the exact hold text required on existing and new issues. |

The JSON is the full body authority; the prose above summarizes the targeted changes. Body hashes cover exact UTF-8 bytes. After issue creation is separately authorized, map each stable identity to its verified assigned number, substitute only those graph endpoints, and compute the resolved expected-state digest. Q8 compares actual issue bodies, labels, hold comments, states, and the complete resolved edge set against that projection. Q8 remains pending.

## 3. New follow-up issue drafts

These drafts have stable visible identities, exact reviewed bodies, and SHA-256 digests. The full issue bodies are in follow-up-drafts:

| Stable draft identity | Proposed title | Body file | SHA-256 |
| --- | --- | --- | --- |
| MV-131-S | Shared Media Library Presentation and Availability Contracts | follow-up-drafts/MV-131-S.md | 5d52b64859cf58fd10a17d25892f69820b2b0938be2634734aec5ce81e9a6b02 |
| MV-131-V | Common Media Viewer Experience Refinement | follow-up-drafts/MV-131-V.md | eec05c53ed02c4991a2db241e0ef396322a6ce750d0760c874cb6e6bb0a004cb |
| MV-131-G | Library Grid Presentation Refinement | follow-up-drafts/MV-131-G.md | bc6b0863ec39fb8595c2e2f597275568396b40d6ed61b82d5256b7f9b983f660 |
| MV-131-A | Integrated Media Library Experience Pre-v1 Acceptance | follow-up-drafts/MV-131-A.md | 05818cb4e64e458208457ba8a849ae9e366896baf05096ad40aac025d2ddf2ce |

Create each only after explicit tracker-publication authorization. At creation, use the exact body in the frozen payload, include its stable identity in the visible body, apply `needs-triage`, omit `ready-for-agent`, and post the explicit reconciliation-hold comment. Keep each issue open and not implementation-ready.

## 4. Proposed dependency migration

Direction is blocker → target. Retain the exact approved graph; its 159 edges and digest are recorded in the frozen payload and the existing deterministic validation result. Migrate only affected records to native GitHub dependencies. Remove a body fallback list only after each corresponding native edge is read back successfully. Preserve unrelated upstream representations and do not change dependencies to fit the corrected follow-up scopes.

| Target | Proposed blocker changes |
| --- | --- |
| #19 | Add MV-131-S; remove closed #18 |
| #20 | Migrate #19 to native dependency; remove closed #18 |
| #22 | Add MV-131-G; remove #21 |
| #27 | Migrate #24 to native dependency; add MV-131-V; remove #23 |
| #28–30 | Migrate #25 to native dependency; add MV-131-V; remove #23 |
| #32–33 | Migrate blockers #27–30 to native dependencies |
| #34 | Migrate blockers #25 and #33 to native dependencies |
| #35 | Migrate #32 to native dependency; remove #18 and #23 |
| #44 | Add MV-131-G; remove #18 and #21 |
| #49 | Migrate #27–30 to native dependencies; add #44; remove #9 and #18 |
| #50 | Migrate #49 to native dependency |
| #51 | Migrate #50 to native dependency |
| #58 | Migrate #17, #34, and #57 to native dependencies |
| MV-131-V | Block on MV-131-S |
| MV-131-G | Block on #20 |
| MV-131-A | Direct blockers are #8, #26, #31, #35, #46, #47, #48, #51, #52, #58, and #133 |

Preserve `#39 → #52` and `#52 → #53`. Add `#52 → MV-131-A` as listed, so Integrated Acceptance remains transitively dependent on #39 through `#39 → #52 → MV-131-A`. The only proposed changes incident to #23 are the listed removals of `#23 → #27–30` and `#23 → #35`; preserve `#23 → #133` and every other unlisted relationship. Do not edit the #23 or #52 issue bodies, change `#39 → #52` or `#52 → #53`, or alter any unlisted edge. Leave #42, #43, #53, #59–62, unrelated Browser issues, and application-configuration issues and their dependency representations unchanged. For #53, retain the applicable media-restore evidence described above and in MV-131-A.

The reviewed graph was acyclic, and the previously proposed Shared Contracts consumers remained transitively dependent on Shared Contracts. Repeat graph validation after authorized publication. This static result does not satisfy Q8.

## 5. Duplicate prevention, interruption recovery, and publication order

1. Preserve the pre-hold inventory and verify the existing reconciliation holds.
2. Prepare the canonical documentation and complete expected publication state, including full bodies, stable draft identities, and exact digests.
3. Complete independent review and direct ChatGPT inspection of the full payload and ownership matrix.
4. Obtain explicit owner authorization for substantive tracker publication, including new issue creation.
5. Before creating an issue, search for its stable identity and exact title. Reuse one matching issue only after its full body and hold state match the reviewed payload. Stop if multiple matches exist.
6. Create each absent issue with its reviewed full body, stable identity, reconciliation hold, `needs-triage` label, and no implementation-ready status. Do not publish dependent edges yet.
7. After a timeout, interruption, or ambiguous creation result, search and read back by stable identity before retrying. Reuse a verified matching issue number. Retry only after read-back establishes that creation did not occur; never blindly retry.
8. Verify all assigned numbers, titles, stable identities, full bodies, and hold states before publishing dependent edges. Substitute assigned numbers only in the reviewed graph endpoints.
9. Apply reviewed existing-issue body changes and dependency edges. Read back each native edge before removing its body fallback entry. Preserve every hold through partial publication and rejected merge readiness.
10. Satisfy Q8 by comparing actual tracker state against the exact reviewed expected state and its resolved digest. Documentation merge readiness remains false until this read-back succeeds.
11. Obtain separate merge authorization. After adoption, verify that documentation and tracker agree, then release only reconciliation-specific holds whose original disposition and current qualification permit readiness restoration.

## 6. Qualification disposition

Q1–Q7 and Q9–Q11 are evidenced in the review package and applicable repository validation. Q8 is pending: no substantive tracker changes or new issues have been published. Do not call the documentation merge-ready. D1 permits scoped media-specific evidence from #59–62 while preserving all four audits as public-v1 gates, #133 as a separate UNVERIFIED obligation, and #53 restore acceptance. Q12 owner visual approval remains a release requirement and is outside the documentation-consolidation integration gates.
