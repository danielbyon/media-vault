#!/usr/bin/env python3
"""Exercise snapshot comparison accounting with xcresult attachment export fixtures."""

from collections import Counter
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
from snapshot_capture_expectations import expected_captures
from snapshot_capture_fixture import append_snapshot_captures


VALIDATOR = SCRIPTS / "validate-snapshot-captures.py"
METHOD = "AppHostedUITests/ScenePrivacyCoverTests/rootPresentationSnapshotsCoverPrimaryShellStates()"
DIRECTORY = "AppHostedTests/__Snapshots__/ScenePrivacyCoverTests"
STEM = "assertRootPresentationContentSnapshot-of-layout-name.root-content-v1-"
DEVICE = "D1B3C585-F737-41AF-9547-05CFA3DE35EB"
CANDIDATE = "d32411e92fbfb7740717e5325584761cfd793d55"
RUN = "native-hosted-attempt"
RUNTIME = "27.2"


def validate(directory, command="test-native-snapshots", result="AppHostedTests", scale=3):
    return subprocess.run(
        [sys.executable, "-B", str(VALIDATOR), "--attachments", str(directory),
         "--command", command, "--result", result, "--candidate", CANDIDATE,
         "--run-id", RUN, "--destination", DEVICE, "--runtime", RUNTIME, "--scale", str(scale)],
        capture_output=True, text=True, check=False,
    )


def fixture_environment(command, result):
    return {
        "TEST_RUNNER_SNAPSHOT_EVIDENCE_CANDIDATE": CANDIDATE, "TEST_RUNNER_SNAPSHOT_EVIDENCE_RUN_ID": RUN,
        "TEST_RUNNER_SNAPSHOT_EVIDENCE_COMMAND": command, "TEST_RUNNER_SNAPSHOT_EVIDENCE_RESULT": result,
        "TEST_RUNNER_SNAPSHOT_EVIDENCE_DESTINATION": DEVICE, "TEST_RUNNER_SNAPSHOT_EVIDENCE_RUNTIME": RUNTIME,
        "TEST_RUNNER_SNAPSHOT_TESTING_RECORD": "never",
    }


class SnapshotCaptureTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.export = Path(temporary.name)
        self.entries = []
        self.files = []
        # Independent hosted fixture. Both repeated surfaces must have a receipt at each layout and phase.
        for layout in ("compact-iphone", "regular-ipad"):
            for phase, surface in (("locked", "calculator"), ("authenticated", "library"),
                                   ("resumed", "library"), ("expired", "calculator")):
                reference = f"{DIRECTORY}/{STEM}{surface}-{layout}-3x.png"
                receipt = {
                    "schemaVersion": 1, "target": "AppHostedTests", "phase": phase, "reference": reference,
                    "candidate": CANDIDATE, "runID": RUN, "command": "test-native-snapshots",
                    "result": "AppHostedTests", "destination": DEVICE, "runtime": RUNTIME,
                    "scale": 3, "recordMode": "never",
                }
                filename = f"{len(self.files)}.json"
                (self.export / filename).write_text(json.dumps(receipt))
                self.files.append(receipt)
                self.entries.append({
                    "exportedFileName": filename,
                    "suggestedHumanReadableName": f"snapshot-comparison_{len(self.files)}_uuid.json",
                    "deviceId": DEVICE, "isAssociatedWithFailure": False,
                })
        self.manifest = [{
            "testIdentifier": METHOD,
            "testIdentifierURL": f"test://com.apple.xcode/App/AppHostedTests/{METHOD}",
            "attachments": self.entries,
        }]

    def run_hosted(self):
        (self.export / "manifest.json").write_text(json.dumps(self.manifest))
        return validate(self.export)

    def update_receipt(self, index, **changes):
        filename = self.entries[index]["exportedFileName"]
        (self.export / filename).write_text(json.dumps({**self.files[index], **changes}))

    def assert_rejected(self, result, *details):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("Traceback", result.stderr)
        for detail in details:
            self.assertIn(detail, result.stderr)

    def test_all_hosted_comparisons_can_share_four_references(self):
        result = self.run_hosted()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("8 required snapshot comparisons", result.stdout)
        self.assertEqual(len({receipt["reference"] for receipt in self.files}), 4)

    def test_missing_comparison_in_passing_method(self):
        self.entries.pop()
        self.assert_rejected(self.run_hosted(), "missing comparison", METHOD, "[expired]", "calculator-regular-ipad-3x")

    def test_duplicate_phase_substitutes_for_another_comparison_of_the_same_reference(self):
        self.assertEqual(self.files[1]["reference"], self.files[2]["reference"])
        self.update_receipt(2, phase="authenticated")
        self.assert_rejected(self.run_hosted(), "missing comparison", "[resumed]", "duplicated comparison", "[authenticated]")

    def test_extra_successful_comparison_is_rejected(self):
        (self.export / "extra.json").write_text(json.dumps(self.files[0]))
        self.entries.append({**self.entries[0], "exportedFileName": "extra.json"})
        self.assert_rejected(self.run_hosted(), "duplicated comparison", "[locked]")

    def test_receipt_under_another_method(self):
        self.manifest[0].update(testIdentifier="Other/root()", testIdentifierURL="test://com.apple.xcode/App/AppHostedTests/Other/root()")
        self.assert_rejected(self.run_hosted(), "missing comparison", METHOD, "Other/root()")

    def test_receipt_from_another_target(self):
        self.manifest[0]["testIdentifierURL"] = f"test://com.apple.xcode/App/OtherTests/{METHOD}"
        self.assert_rejected(self.run_hosted(), "testIdentifierURL")

    def test_receipt_from_another_project_with_same_target_and_method(self):
        self.manifest[0]["testIdentifierURL"] = f"test://com.apple.xcode/OtherProject/AppHostedTests/{METHOD}"
        self.assert_rejected(self.run_hosted(), "testIdentifierURL")

    def test_project_url_is_optional_in_an_xcresult_export(self):
        del self.manifest[0]["testIdentifierURL"]
        result = self.run_hosted()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_another_attachment_with_a_similar_name_cannot_supply_a_comparison(self):
        self.entries[0]["suggestedHumanReadableName"] = "snapshot-comparison-notes.txt"
        self.assert_rejected(self.run_hosted(), "missing comparison", "[locked]")

    def test_bindings_and_comparison_fields_must_match(self):
        for key, value, detail in (
            ("candidate", "other-tree", "candidate"), ("command", "test-snapshots", "command"),
            ("result", "AppTests", "result"), ("runID", "stale-attempt", "runID"),
            ("destination", "other-simulator", "destination"), ("runtime", "27.1", "runtime"),
            ("recordMode", "all", "recordMode"), ("scale", 2, "3x"), ("scale", True, "3x"),
            ("schemaVersion", True, "schemaVersion"), ("target", "AppTests", "testIdentifierURL"),
            ("reference", self.files[4]["reference"], "missing comparison"), ("phase", None, "phase"),
        ):
            with self.subTest(field=key, value=value):
                self.update_receipt(0, **{key: value})
                self.assert_rejected(self.run_hosted(), detail)

    def test_owner_device_failure_status_and_parameters(self):
        for key, value, detail in (
            ("deviceId", "other-device", "deviceId"), ("isAssociatedWithFailure", True, "failed attachment"),
            ("isAssociatedWithFailure", None, "attachment status"), ("arguments", ["unexpected"], "parameter row"),
        ):
            with self.subTest(field=key):
                original = self.entries[0].copy()
                self.entries[0][key] = value
                self.assert_rejected(self.run_hosted(), detail)
                self.entries[0] = original

    def test_xcode_can_lowercase_the_same_simulator_udid(self):
        self.entries[0]["deviceId"] = DEVICE.lower()
        result = self.run_hosted()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_ambiguous_json_fields_cannot_authenticate_a_receipt(self):
        path = self.export / self.entries[0]["exportedFileName"]
        path.write_text('{"phase": "expired", ' + json.dumps(self.files[0])[1:])
        self.assert_rejected(self.run_hosted(), "duplicate JSON field")

    def test_missing_unreadable_or_reused_attachment(self):
        receipt = self.export / self.entries[0]["exportedFileName"]
        receipt.unlink()
        self.assert_rejected(self.run_hosted(), "regular file")
        receipt.write_text("{")
        self.assert_rejected(self.run_hosted(), receipt.name)
        receipt.unlink()
        receipt.symlink_to(self.export / self.entries[1]["exportedFileName"])
        self.assert_rejected(self.run_hosted(), "regular file")
        receipt.unlink()
        receipt.write_text(json.dumps(self.files[0]))
        self.entries[1]["exportedFileName"] = receipt.name
        self.assert_rejected(self.run_hosted(), "duplicate exported file")
        self.entries[0]["exportedFileName"] = "../0.json"
        self.assert_rejected(self.run_hosted(), "invalid exportedFileName")

    def test_missing_unreadable_manifest_and_unrelated_evidence(self):
        self.assert_rejected(validate(self.export), "manifest.json")
        (self.export / "manifest.json").write_text("{")
        self.assert_rejected(validate(self.export), "manifest.json")
        for attachment in self.entries:
            attachment["suggestedHumanReadableName"] = "native-snapshot-environment_0.json"
        self.assert_rejected(self.run_hosted(), "missing comparison", "[authenticated]")

    def test_each_result_has_its_own_capture_and_scale_inventory(self):
        for command, result, scale, methods, comparisons in (
            ("test-snapshots", "ApplicationFoundation", 2, 47, 75), ("test-snapshots", "App", 2, 5, 12),
            ("test-native-snapshots", "AppTests", 3, 4, 4), ("test-native-snapshots", "AppHostedTests", 3, 1, 8),
            ("test-native-snapshots", "AppTests", 2, 4, 4), ("test-native-snapshots", "AppHostedTests", 2, 1, 8),
        ):
            with self.subTest(command=command, result=result, scale=scale):
                bundle = self.export / f"{command}-{scale}" / f"{result}.xcresult"
                append_snapshot_captures(bundle, fixture_environment(command, result), scale)
                outcome = validate(bundle / "exports", command, result, scale)
                self.assertEqual(outcome.returncode, 0, outcome.stderr)
                self.assertIn(f"{comparisons} required", outcome.stdout)
                obligations = expected_captures(command, result, scale)
                self.assertEqual(len({(c.target, c.method) for c in obligations}), methods)
                for capture in obligations:
                    self.assertTrue((SCRIPTS.parent / capture.reference).is_file(), capture.reference)

    def test_canonical_package_matches_reference_inventory_and_method_boundaries(self):
        captures = expected_captures("test-snapshots", "ApplicationFoundation", 2)
        self.assertEqual(Counter(c.target for c in captures), {
            "MediaLibraryTests": 34, "BrowserFeatureTests": 24, "CalculatorFeatureTests": 8,
            "AppFeatureTests": 7, "PresentationSupportTests": 2,
        })
        files = {
            path.relative_to(SCRIPTS.parent).as_posix()
            for folder in {Path(c.reference).parent for c in captures}
            for path in (SCRIPTS.parent / folder).iterdir()
            if path.suffix in (".png", ".txt") and not path.name.endswith(("-3x.png", ".3x.png"))
        }
        self.assertEqual({c.reference for c in captures}, files)
        methods = Counter(c.method for c in captures)
        self.assertEqual(methods["MediaLibrarySnapshotTests/adaptiveLibraryGridSnapshots()"], 12)
        self.assertEqual(methods["BrowserViewSnapshotTests/browserLibrary()"], 6)
        self.assertEqual(methods["BrowserViewSnapshotTests/overview()"], 3)
        self.assertEqual(sum(c.reference.endswith(".txt") for c in captures), 5)

    def test_wrong_command_result_or_physical_scale(self):
        for command, result, scale in (
            ("test-snapshots", "AppTests", 2), ("test-native-snapshots", "ApplicationFoundation", 3),
            ("test-snapshots", "App", 3),
        ):
            with self.subTest(command=command, result=result, scale=scale):
                self.assert_rejected(validate(self.export, command, result, scale), "unsupported snapshot")

    def test_two_passing_browser_methods_cannot_exchange_receipts_from_the_shared_helper(self):
        command = "test-snapshots"
        result = "ApplicationFoundation"
        bundle = self.export / f"{result}.xcresult"
        append_snapshot_captures(bundle, fixture_environment(command, result), 2)
        directory = bundle / "exports"
        manifest_path = directory / "manifest.json"
        manifest = json.loads(manifest_path.read_text())
        owners = {item["testIdentifier"]: item["attachments"] for item in manifest}
        fresh = owners["BrowserViewSnapshotTests/freshStartPage()"]
        bookmark = owners["BrowserViewSnapshotTests/bookmarkStartPage()"]
        fresh[0], bookmark[0] = bookmark[0], fresh[0]
        manifest_path.write_text(json.dumps(manifest))
        self.assert_rejected(validate(directory, command, result, 2), "missing comparison",
                             "unexpected or duplicated comparison", "freshStartPage()", "bookmarkStartPage()")

    def test_a_complete_capture_set_can_still_belong_to_a_failed_or_skipped_method(self):
        captures = self.run_hosted()
        self.assertEqual(captures.returncode, 0, captures.stderr)
        bundle_url = "test://com.apple.xcode/App/AppHostedTests"
        for outcome in ("Passed", "Failed", "Skipped"):
            with self.subTest(outcome=outcome):
                selection = {
                    "devices": [{"deviceId": DEVICE, "osVersion": RUNTIME, "platform": "iOS Simulator"}],
                    "testNodes": [{
                        "nodeType": "Test Plan", "name": "App", "result": "Passed", "children": [{
                            "nodeType": "Unit test bundle", "name": "AppHostedTests", "result": "Passed",
                            "nodeIdentifierURL": bundle_url, "children": [{
                                "nodeType": "Test Case", "nodeIdentifier": METHOD, "result": outcome,
                                "nodeIdentifierURL": f"{bundle_url}/{METHOD}",
                            }],
                        }],
                    }],
                }
                result = subprocess.run(
                    [sys.executable, "-B", str(SCRIPTS / "validate-test-selection.py"),
                     "--profile", "native-hosted", "--device-id", DEVICE, "--runtime", RUNTIME],
                    input=json.dumps(selection), capture_output=True, text=True, check=False,
                )
                if outcome == "Passed":
                    self.assertEqual(result.returncode, 0, result.stderr)
                else:
                    self.assert_rejected(result, METHOD)

    def test_destination_harness_can_remove_a_capture_duplicate_a_phase_or_misattribute_a_receipt(self):
        for scenario, command, result, scale, detail in (
            ("missing-comparison", "test-snapshots", "ApplicationFoundation", 2, "missing comparison"),
            ("duplicate-comparison-phase", "test-native-snapshots", "AppHostedTests", 3, "[resumed]"),
            ("misattributed-comparison", "test-snapshots", "App", 2, "unexpected or duplicated comparison"),
        ):
            with self.subTest(scenario=scenario):
                bundle = self.export / scenario / f"{result}.xcresult"
                append_snapshot_captures(bundle, fixture_environment(command, result), scale, scenario)
                self.assert_rejected(validate(bundle / "exports", command, result, scale), detail)


if __name__ == "__main__":
    unittest.main()
