# Media Library Domain Context

The proposed [Media Library Experience](docs/product/media-library-experience.md) is the canonical contract within this change. The primary repository baseline remains authoritative until the documentation PR merges. This file defines shared terms used across product requirements, implementation issues, and qualification records.

## Assets and organization

- **Logical asset:** One user-visible media item. It may contain several canonical resources, such as a still image and its motion component.
- **Resource:** A file or representation belonging to a logical asset. A usable resource does not define whether the asset record itself remains valid.
- **Destination:** A Library, album, smart collection, or search result context that presents an ordered set of eligible assets.
- **Membership:** A relationship between an asset and an album. Removing membership does not delete the logical asset.
- **Smart collection:** A computed view of assets, not an independently owned album or duplicate membership.
- **Manual order:** A durable, user-curated sequence independent of alternate chronological or alphabetical presentation sorts.
- **Thumbnail framing:** Aspect Fill or Aspect Fit inside a fixed square grid cell. It is separate from density.
- **Date grouping:** Presentation of ordered results in localized date sections. It is separate from sort.
- **Organizational deletion:** Removing albums, folders, and their membership relationships without destroying media. This is separate from permanent media deletion.

## Search and selection

- **Base destination:** The durable Library or Collections destination from which contextual search begins.
- **Effective search scope:** The temporary result scope and filters applied to a query, such as This Collection or All Library.
- **Captured result IDs:** The ordered logical assets accepted when a viewer or slideshow begins. Later changes to the live grid do not silently expand that sequence.
- **Selection scope:** Eligible assets in the current accepted result set, independent of which cells are visible.
- **Record management eligibility:** Authority to perform an action on an authorized asset record under that action’s prerequisites. It does not generally depend on continued membership in the originating result set.
- **Membership-dependent action:** An action that requires a specific current relationship, such as Remove from Album or Make Album Cover.

## Viewing and transitions

- **Viewing context:** The current asset, zoom, focal point or pan, chrome visibility, and captured viewer sequence. It is not authentication authority or collection membership.
- **Entry anchor:** The originating grid representation used to establish the viewer’s starting context.
- **Return target:** The originating grid representation toward which the viewer transitions on dismissal.
- **Visual return target:** A transient, authorized representation used only for a dismissal animation. It is not real membership, selection, or a normal action target.
- **Immersive viewing:** Viewer mode with ordinary chrome hidden and Lock visibility governed by a separate preference.
- **Temporary concealment:** A temporary protection of presentation that may allow a validated same-session return. It is distinct from Lock.
- **Lock:** The operation that terminates access authority and discards transient private presentation state.

## Playback and qualification

- **Playback intent:** Whether a visited video was playing or paused before ordinary paging. It is saved presentation state, not authority to play.
- **Pass history:** Slideshow progression state, kept separate from the current item and the pending remainder. Appearance alone does not consume an item.
- **Operation admission:** The boundary at which a confirmed operation is accepted for processing and must settle to an actual outcome.
- **Outbound handoff:** The point at which an explicitly authorized representation is transferred to another app or system destination. Showing a presentation is not itself a completed handoff.
- **Scoped qualification evidence:** Candidate-bound evidence with explicit acceptance criteria and provenance. It supports only the obligation it records; it does not imply completion of a broader audit or public-v1 readiness.

Use these terms consistently. Keep unresolved decisions visible in the owning issue and do not infer product behavior from saved presentation state or temporary UI representations.
