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

## Current payload edge-set reconciliation

The current tracker package has SHA-256 `c43c619283754a070c66c14f7836c9067ed9df3aa7b09e7e583dc36f3c7c8c8a`. Its intended-state digest is `9ccae86e7f67dd4a27599d38bec31baa7176b9b7b320a3cb7f67b8805db9cc05`, the SHA-256 of the exact bytes in [intended-state-digest-input.json](publication-evidence/intended-state-digest-input.json). The live prepublication inventory is `909e8394d2c0c277e1154527e6c15e74773a159a3215444a5a475ff8360c4c33`.

A canonical set comparison found all 159 edges in the current expected state exactly match the 159 edges in the previously validated proposal. Their shared edge-set digest is `c8dd33198a99eae3377b72d4424680cc147ed26312441469c083643c6ff1d0bb`. The existing result records that graph as acyclic, so the prior graph result remains applicable to this payload. This comparison did not rerun the graph algorithm.

The prior-state digest is `2bda42c051735f0949d41cbc5dfec3858332499a5b1d00238fea5b6e51982245`, reproduced from [prior-state-digest-input.json](publication-evidence/prior-state-digest-input.json). The earlier intended-state digest `dcc3cb897b208c2bdc549311efa0941d8db24daf6dc5d147306fae6152f75105` is retained as superseded history because its exact preimage was not materialized. Q8 is pending separately authorized tracker publication and exact live read-back.
