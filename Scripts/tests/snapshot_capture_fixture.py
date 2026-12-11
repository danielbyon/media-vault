"""Add synthetic successful comparisons to the fake xcodebuild result used by the Make harness."""

import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from snapshot_capture_expectations import expected_captures


def append_snapshot_captures(bundle, env, scale, scenario=""):
    """Preserve native diagnostics and attach each comparison to its simulated test method."""
    command = env["TEST_RUNNER_SNAPSHOT_EVIDENCE_COMMAND"]
    result = bundle.stem
    captures = expected_captures(command, result, scale)
    exports = bundle / "exports"
    exports.mkdir(parents=True, exist_ok=True)
    manifest_path = exports / "manifest.json"
    if scenario in ("no-manifest", "bad-manifest") and command == "test-native-snapshots":
        return
    manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else []
    binding = {
        "candidate": env["TEST_RUNNER_SNAPSHOT_EVIDENCE_CANDIDATE"], "command": command,
        "result": env["TEST_RUNNER_SNAPSHOT_EVIDENCE_RESULT"], "runID": env["TEST_RUNNER_SNAPSHOT_EVIDENCE_RUN_ID"],
        "destination": env["TEST_RUNNER_SNAPSHOT_EVIDENCE_DESTINATION"], "runtime": env["TEST_RUNNER_SNAPSHOT_EVIDENCE_RUNTIME"],
        "recordMode": env["TEST_RUNNER_SNAPSHOT_TESTING_RECORD"],
    }
    project = "ApplicationFoundation" if result == "ApplicationFoundation" else "App"
    owners = {}
    if scenario == "missing-comparison":
        captures = captures[:-1]
    for index, capture in enumerate(captures):
        phase = capture.phase
        if scenario == "duplicate-comparison-phase" and phase == "resumed" and "-compact-iphone" in capture.reference:
            phase = "authenticated"
        method = "Unrelated/anotherMethod()" if scenario == "misattributed-comparison" and index == 0 else capture.method
        receipt = {
            **binding, "schemaVersion": 1, "scale": scale,
            "phase": phase, "target": capture.target, "reference": capture.reference,
        }
        filename = f"comparison-{index}.json"
        (exports / filename).write_text(json.dumps(receipt))
        attachments = owners.setdefault((capture.target, method), [])
        attachments.append({
            "exportedFileName": filename, "suggestedHumanReadableName": f"snapshot-comparison_{index}.json",
            "isAssociatedWithFailure": False, "deviceId": binding["destination"],
            "configurationName": "Test Scheme Action", "deviceName": "Fixture simulator",
        })
    for (target, method), attachments in owners.items():
        manifest.append({
            "testIdentifier": method, "testIdentifierURL": f"test://com.apple.xcode/{project}/{target}/{method}",
            "attachments": attachments,
        })
    manifest_path.write_text(json.dumps(manifest))
