# Agent Instructions

## Swift changes

Run `make bootstrap` once per worktree. Use `make format` for a full rewrite
and `make lint` for a read-only check. Stage with `git add` or `git add -p`,
then run plain `git commit`. After a hook failure or patch warning, inspect
both `git diff --cached` and `git diff` before retrying. Follow the
[Swift workflow](docs/development/testing.md#swift-formatting-and-lint)
for protected files, recovery and the full quality checks.

## Code exploration toolset

When available, use CodeGraph and Serena before falling back to broad text searches or whole-file reads.

- **CodeGraph**: When `.codegraph/` exists at the repository root, use `codegraph explore "<question or symbol>"` or the equivalent CodeGraph MCP tool first for source-code questions. It provides symbol-aware source and call paths.
- **Serena**: Activate the current project and read its initial instructions before coding. Prefer Serena's symbol overview, symbol lookup, reference, and implementation tools for targeted source exploration; use pattern search for non-code files or when a symbol is not known.
- **Fallback**: If either tool is unavailable or cannot answer the question, use `rg` and targeted file reads.

## Agent skills

### Issue tracker

Issues live in this repository's GitHub Issues, operated with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Use the default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, and `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

This is a single-context repository using root `CONTEXT.md` and `docs/adr/`. See `docs/agents/domain.md`.

## Testing and qualification

1. Apply the [testing architecture](docs/adr/0001-testing-architecture.md) to existing and new features. Name the first-party failure each test should detect. Use the production reducer with `TestStore` for feature decisions and deterministic domain tests for storage or dependency behavior. Control clocks, inputs and interleavings. Explain any scoped departure from exhaustive assertions.
2. Use handwritten SnapshotTesting for static views and lifecycle states. Render production views with shared synthetic fixtures. Keep comparisons exact on each required destination and record references only as an intentional, reviewed change. Keep preview data and tooling out of Release. The [Prefire pilots](docs/testing-audit.md#41-prefire-pilots) are closed. Keep Prefire, plugin validation bypasses and trust preference changes out of normal builds.
3. Preserve focused native evidence for real window attachment, sensitive-pixel occlusion, callback delivery and complex input translation. Justify an exceptional XCUITest by the specific claim that requires driving the app.
4. Follow the [test guide](docs/development/testing.md) and update the [audit](docs/testing-audit.md) when coverage or selection changes. Account for each required method, argument, phase, capture and destination, including separately scheduled checks. Obtain approval before a material migration, then establish equivalence and obtain the applicable disposition before retiring the old check or switching its gate.
5. Do not use wall-clock sleeps, delays, or polling to advance a test. Inject a test clock for behavior that depends on elapsed time and use explicit signals to order asynchronous work. Keep the production path for the behavior under test. A bounded real-time observation window is allowed in native qualification when the claim requires observing real platform behavior over that interval; preserve its original trigger and duration. Use other real-time limits only as runner or test-harness watchdogs for hangs.

6. Keep the calculator schema comparison in the functional package gate. Use GRDBSnapshotTesting directly in `CalculatorFeatureTests`. Check decoding, durability and rejected writes separately. Follow the [database reference procedure](docs/development/testing.md#1-functional-test-gate) before recording.

@RTK.md
