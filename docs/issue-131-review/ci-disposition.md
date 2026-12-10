# Issue #131 hosted CI disposition

## Run and failed job

- Workflow run: [48476046328](https://github.com/danielbyon/media-vault/actions/runs/48476046328)
- Functional job: [148911765145](https://github.com/danielbyon/media-vault/actions/runs/48476046328/job/148911765145)
- Tested candidate: `c461d7adcdc361f6adef885842faef2727e50daa`, integrated with base `71701146ee6f0809c0695c9160e740453403f848` as merge commit `7184cd9b69a39976f6818ae5f121c08e7e980d5d`.
- Retained functional result bundle: [artifact 16369821545](https://github.com/danielbyon/media-vault/actions/runs/48476046328/artifacts/16369821545), SHA-256 `f6e0a99d3b8b81b1df7c1b7a2be55d0ff64eb44e956fd442c575a79a4ff46478`.

The aggregate result summary reports 87 test cases: 86 passed, 1 failed, and 0 skipped. The detailed test-case tree also contains 87 cases: 86 passed in `AppHostedTests`, and one failed `AppTests` system-failure case, `xctest (38705) encountered an error` — “The test runner hung before establishing connection.” The failure is not an application assertion.

The retained xcresult summary also has an inconsistent device-configuration counter: it reports 98 passed and 1 failed, although its aggregate reports 86 passed and 1 failed and the detailed tree contains 87 cases. The bundle does not establish why this field differs. The raw summary is preserved in [xcresult-summary.json](qualification/xcresult-summary.json); [xcresult-test-tree.json](qualification/xcresult-test-tree.json) and [xcresult-count-audit.json](qualification/xcresult-count-audit.json) record the case-level count and the unresolved discrepancy. No count was inferred to reconcile the device field.

The retained spindump identifies `xctest [38705]` as suspended under `launchd_sim [38476]`, with 459 seconds since fork. It records 273 sampled stacks at `_dyld_start`; `testmanagerd [38584]` requested the XCTest diagnostics. This supports a Simulator/XCTest startup or connection hang. It does not establish the underlying cause. The spindump SHA-256 is `a34f5c76e7ffa3e001fcb98a2959c8c1ee3b4c959918f27565254ca127d39130`; the job log SHA-256 is `b9046e3ced9e956e7c386f85af63c79c73ec7e7bc190da0e2229c320f38c3ffc`.

## Other gates from that run

- The [two-device iPad snapshot job 148911764817](https://github.com/danielbyon/media-vault/actions/runs/48476046328/job/148911764817) passed; retained artifact [16370071786](https://github.com/danielbyon/media-vault/actions/runs/48476046328/artifacts/16370071786).
- The [three-device iPhone job 148911765207](https://github.com/danielbyon/media-vault/actions/runs/48476046328/job/148911765207) passed; retained artifact [16369072619](https://github.com/danielbyon/media-vault/actions/runs/48476046328/artifacts/16369072619).

These passes and the functional startup failure remain historical evidence bound to `c461d7a`. No application code or tests were changed to obtain a passing documentation PR. The corrected candidate still requires the mandatory final integration-context CI gates after publication; prior evidence does not make that candidate merge-ready. No unrelated application defect was established by this failure.
