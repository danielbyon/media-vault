# Issue #131 dependency validation

The graph uses blocker-to-target direction. It was reconstructed on 2026-12-10 from the live `danielbyon/media-vault` issue bodies and a read-only GitHub dependency query. The original issue-list capture SHA-256 is `5f575e1e3a2d6fbf5abef89e40dc8b94759cf435e187a95b2369dbb4a7e73227`. The published snapshot SHA-256 is `543b85a9697db99ff6c8f96e3fae921ea1f768106b43158d82dcc3fd92b71bf4`; the [redaction manifest](publication-evidence/redaction-manifest.json) records four local-path replacements in issue-body text. Issue numbers, states, labels, and dependency text are unchanged. The native-query SHA-256 is `8285c157572698dbab7e3123e466d94af447fb22a706f8880bed0ddf7bfd0e55`; the query returned zero native dependency edges.

There are 88 current issue records and 150 issue-to-issue blocker relationships. Issue #123 also names `PR #111` as a prerequisite. The graph models that pull request as a separate, non-issue node and includes its edge to #123, producing a full current graph of 89 nodes and 151 edges. This accounts for the one-node and one-edge difference between issue-only counts and the full graph.

## Result

| Graph | Issue nodes | Issue edges | External PR nodes/edges | Full nodes/edges | DAG result |
| --- | ---: | ---: | ---: | ---: | --- |
| Current tracker representation | 88 | 150 | 1 / 1 | 89 / 151 | Acyclic; Kahn's topological sort processed every node. |
| Proposed reconciliation | 92 | 158 | 1 / 1 | 93 / 159 | Acyclic; Kahn's topological sort processed every node. |

The proposal adds four stable draft issue identities: `MV-131-S`, `MV-131-V`, `MV-131-G`, and `MV-131-A`. It removes 13 edges and adds 21 reviewed edges. Ten migration groups cover 25 blocker relationships whose representation changes while the logical relationship remains. The complete edge lists, transformations, source hashes, and invariant results are in [dependency-validation.json](dependency-validation.json).

## Scope and preserved relationships

1. Preserve `#39 → #52`, add `#52 → MV-131-A`, and retain `#52 → #53`. The proposed graph therefore preserves the backup prerequisite path `#39 → #52 → MV-131-A` and #53's existing prerequisite.
2. Remove only the listed edges `#23 → #27–30` and `#23 → #35`; keep `#23 → #133` and all other unlisted relationships. The tracker package's earlier blanket sentence prohibiting all #23/#52 edge changes conflicted with its table and is corrected to state these exact exceptions. The #23 and #52 issue bodies remain unchanged.
3. Leave #42, #43, #53, and #59–62 unchanged. Do not migrate #43. Preserve unrelated Browser and application-configuration dependency representations.
4. The shared-contract consumers listed in the JSON remain transitively downstream of `MV-131-S`.
5. No path from #59–62 leads to `MV-131-A`; those issues remain separate mandatory public-v1 audit gates. D1 does not remove #53's media-specific restore acceptance, which remains tied to #53's criteria and candidate provenance, or change #133's UNVERIFIED status.
6. `MV-131-A`'s direct blockers match the reviewed tracker package. Q8 remains pending until tracker publication is separately authorized and the resulting state is read back from GitHub.

This is a deterministic proposed-graph validation only. It does not publish dependencies or qualify tracker state. Current hold status is recorded separately in [publication-evidence/hold-readback-current.json](publication-evidence/hold-readback-current.json).
