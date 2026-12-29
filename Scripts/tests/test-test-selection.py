#!/usr/bin/env python3
"""Exercise selection checks with test trees independent of the repository inventory."""

from copy import deepcopy
import importlib.util
import json
from pathlib import Path
from urllib.parse import quote
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "validate-test-selection.py"
spec = importlib.util.spec_from_file_location("validate_test_selection", SCRIPT)
validator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(validator)

UDID = "11111111-1111-4111-8111-111111111111"
SUITE = "VaultTests/PrivacyTests"
BUNDLE_URL = "test://com.apple.xcode/App/VaultTests"


class SelectionTests(unittest.TestCase):
    def setUp(self):
        self.profile = {
            "scheme": "App",
            "suites": {SUITE: {"locks()": {}, "occludes(_:)": {".compact": "aa", ".regular": "bb"}}},
        }
        self.method = self.case("locks()")
        self.parameterized = self.case("occludes(_:)")
        self.arguments = [
            {"nodeType": "Arguments", "name": name, "result": "Passed",
             "nodeIdentifierURL": self.parameterized["nodeIdentifierURL"] + "?args=" + token}
            for name, token in ((".compact", "aa"), (".regular", "bb"))
        ]
        self.parameterized["children"] = self.arguments
        self.methods = [self.method, self.parameterized]
        self.suite = {"nodeType": "Test Suite", "name": "Privacy", "result": "Passed",
                      "nodeIdentifierURL": BUNDLE_URL + "/PrivacyTests", "children": self.methods}
        self.bundle = {"nodeType": "Unit test bundle", "name": "VaultTests", "result": "Passed",
                       "nodeIdentifierURL": BUNDLE_URL, "children": [self.suite]}
        self.plan = {"nodeType": "Test Plan", "name": "App", "result": "Passed",
                     "children": [self.bundle]}
        self.device = {"deviceId": UDID, "platform": "iOS Simulator", "osVersion": "27.2"}
        self.tree = {"devices": [self.device], "testNodes": [self.plan]}
        counts = {"expectedFailures": 0, "failedTests": 0, "skippedTests": 0}
        self.configuration = dict(counts, device=self.device.copy(), passedTests=3)
        self.summary = dict(counts, result="Passed", totalTestCount=2, passedTests=2,
                            testFailures=[], devicesAndConfigurations=[self.configuration])

    def case(self, name):
        identifier = "PrivacyTests/" + name
        return {"nodeType": "Test Case", "nodeIdentifier": identifier, "result": "Passed",
                "nodeIdentifierURL": BUNDLE_URL + "/" + identifier}

    def validate(self):
        validator.validate_selection(self.tree, self.profile, UDID.lower(), "27.2", summary=self.summary)

    def test_all_required_methods_and_argument_rows_pass_in_any_order(self):
        self.methods.reverse()
        self.arguments.reverse()
        self.validate()

    def test_rejects_missing_method_while_sibling_passes(self):
        self.methods.remove(self.method)
        with self.assertRaisesRegex(ValueError, r"locks\(\)"):
            self.validate()

    def test_viewer_replacements_are_required_individually(self):
        inventory = json.loads(validator.INVENTORY.read_text())
        required = {
            "functional-app": {
                "AppHostedTests/AppHostedUITests/ViewerInteractionTests": (
                    "authenticatedAlbumRemovalRefreshesAttachedViewer()",
                    "`a failed preference save stays queued until the visible Viewer closes`()",
                    "displayFrameWaitRejectsMissingInsufficientAndLateSamples()",
                    "`mounted page identity and interrupted dismissal return to the same Viewer geometry`()",
                    "`mounted Viewer controls preserve selected asset and command identity`()",
                ),
            },
            "functional-package": {
                "MediaLibraryTests/MediaViewerPagerTests": (
                    "`horizontal paging admission follows fit state`()",
                ),
                "AppFeatureTests/AuthenticatedCollectionTests": (
                    "roadTripRemovalFollowsLiveRevision()",
                    "collectionFixtureKeepsProjectionAndRevisionInSync()",
                    "`collection submissions reject stale authority and duplicates while saving`()",
                    "`viewer organization commands preserve the five action history`()",
                    "`writer drift reloads before a collection command can apply`()",
                ),
                "AppFeatureTests/VaultShellFeatureTests": (
                    "removeRequiresCurrentPanelAndVisibleViewer()",
                    "`a panel callback cannot submit after the same viewer opens its next panel`()",
                ),
                "MediaLibraryTests/MediaGridPreferencesFeedbackTests": (
                    "`an old OK callback cannot acknowledge a replacement session`()",
                    "`one displayed OK acknowledges the sole warning once`()",
                    "`only the displayed OK acknowledges its keyed warning`()",
                ),
            },
        }
        expected_counts = {
            "functional-app": {
                "AppHostedTests/AppHostedUITests/ViewerInteractionTests": (5, 5),
            },
            "functional-package": {
                "MediaLibraryTests/MediaViewerPagerTests": (1, 1),
                "AppFeatureTests/AuthenticatedCollectionTests": (5, 5),
                "AppFeatureTests/VaultShellFeatureTests": (2, 2),
                "MediaLibraryTests/MediaGridPreferencesFeedbackTests": (3, 3),
            },
        }
        for profile_name, suites in required.items():
            profile = inventory["profiles"][profile_name]
            for suite, methods in suites.items():
                expected_method_count, expected_execution_count = expected_counts[profile_name][suite]
                self.assertEqual(len(methods), expected_method_count)
                expected_methods = {method: {} for method in methods}
                self.assertEqual(len(expected_methods), expected_method_count)
                selected_methods = profile["suites"].get(suite)
                self.assertIsNotNone(selected_methods)
                if profile_name == "functional-app":
                    self.assertEqual(set(selected_methods), set(expected_methods))
                for method in methods:
                    with self.subTest(profile=profile_name, method=method):
                        self.assertEqual(selected_methods.get(method), {})
                        expected_profile = {"scheme": profile["scheme"], "suites": {suite: expected_methods}}
                        project = "ApplicationFoundation" if profile_name == "functional-package" else "App"
                        base_url = f"test://com.apple.xcode/{project}"
                        bundle = suite.split("/", 1)[0]
                        bundle_url = f"{base_url}/{bundle}"
                        suite_url = f"{base_url}/{suite}"
                        cases = []
                        for name, arguments in expected_methods.items():
                            method_name = name.removesuffix("()")
                            method_url = f"{suite_url}/{quote(method_name, safe='()_')}"
                            argument_nodes = [
                                {
                                    "nodeType": "Arguments",
                                    "name": argument,
                                    "result": "Passed",
                                    "nodeIdentifierURL": f"{method_url}?args={token}",
                                }
                                for argument, token in arguments.items()
                            ]
                            cases.append({
                                "nodeType": "Test Case",
                                "nodeIdentifier": f"{suite.split('/', 1)[1]}/{name}",
                                "nodeIdentifierURL": method_url,
                                "result": "Passed",
                                "children": argument_nodes,
                            })
                        tree = {
                            "devices": [self.device.copy()],
                            "testNodes": [{
                                "nodeType": "Test Plan",
                                "name": profile["scheme"],
                                "result": "Passed",
                                "children": [{
                                    "nodeType": "Unit test bundle",
                                    "name": bundle,
                                    "nodeIdentifierURL": bundle_url,
                                    "result": "Passed",
                                    "children": [{
                                        "nodeType": "Test Suite",
                                        "name": suite,
                                        "nodeIdentifierURL": suite_url,
                                        "result": "Passed",
                                        "children": cases,
                                    }],
                                }],
                            }],
                        }
                        configuration = deepcopy(self.configuration)
                        configuration.update({
                            "totalTestCount": expected_execution_count,
                            "passedTests": expected_execution_count,
                        })
                        summary = {
                            "result": "Passed",
                            "totalTestCount": expected_method_count,
                            "passedTests": expected_method_count,
                            "failedTests": 0,
                            "skippedTests": 0,
                            "expectedFailures": 0,
                            "testFailures": [],
                            "devicesAndConfigurations": [configuration],
                        }
                        validator.validate_selection(tree, expected_profile, UDID, "27.2", summary=summary)
                        missing_identifier = f"{suite.split('/', 1)[1]}/{method}"
                        missing_tree = deepcopy(tree)
                        missing_tree["testNodes"][0]["children"][0]["children"][0]["children"] = [
                            case for case in cases if case["nodeIdentifier"] != missing_identifier
                        ]
                        with self.assertRaises(ValueError) as error:
                            validator.validate_selection(missing_tree, expected_profile, UDID, "27.2")
                        self.assertIn(f"{suite}/{method}", str(error.exception))

                        bad_summary = deepcopy(summary)
                        bad_summary["totalTestCount"] += 1
                        with self.assertRaisesRegex(ValueError, "summary totalTestCount"):
                            validator.validate_selection(tree, expected_profile, UDID, "27.2", summary=bad_summary)

                        bad_execution_count = deepcopy(summary)
                        bad_execution_count["devicesAndConfigurations"][0]["passedTests"] += 1
                        with self.assertRaisesRegex(ValueError, "device configuration passedTests"):
                            validator.validate_selection(
                                tree,
                                expected_profile,
                                UDID,
                                "27.2",
                                summary=bad_execution_count,
                            )

    def test_rejects_repeated_method(self):
        self.methods.append(deepcopy(self.method))
        with self.assertRaisesRegex(ValueError, r"locks\(\)"):
            self.validate()

    def test_rejects_unselected_method(self):
        self.methods.append(self.case("unlock()"))
        with self.assertRaisesRegex(ValueError, r"unlock\(\)"):
            self.validate()

    def test_rejects_missing_argument(self):
        self.arguments.pop()
        with self.assertRaisesRegex(ValueError, "regular"):
            self.validate()

    def test_rejects_argument_substitution_at_equal_count(self):
        self.arguments[1]["name"] = ".compact"
        with self.assertRaisesRegex(ValueError, "occludes"):
            self.validate()

    def test_rejects_additional_argument_on_parameterless_method(self):
        self.method["children"] = [deepcopy(self.arguments[0])]
        with self.assertRaisesRegex(ValueError, "locks"):
            self.validate()

    def test_rejects_failed_or_skipped_evidence_even_with_a_passing_plan(self):
        for status in ("Failed", "Skipped", "Expected Failure"):
            for node in (self.suite, self.method, self.parameterized, self.arguments[0]):
                with self.subTest(status=status, kind=node["nodeType"]):
                    node["result"] = status
                    with self.assertRaises(ValueError):
                        self.validate()
                    node["result"] = "Passed"

    def test_rejects_wrong_argument_parent_and_duplicate_argument_identifier(self):
        for url in (self.method["nodeIdentifierURL"] + "?args=bb", self.arguments[0]["nodeIdentifierURL"]):
            with self.subTest(url=url):
                self.arguments[1]["nodeIdentifierURL"] = url
                with self.assertRaises(ValueError):
                    self.validate()

    def test_rejects_exchanged_argument_ids_with_unchanged_display_names(self):
        first, second = self.arguments
        first["nodeIdentifierURL"], second["nodeIdentifierURL"] = second["nodeIdentifierURL"], first["nodeIdentifierURL"]
        with self.assertRaisesRegex(ValueError, "argument identity"):
            self.validate()

    def test_rejects_wrong_suite_attribution(self):
        self.suite["nodeIdentifierURL"] = BUNDLE_URL + "/OtherSuite"
        with self.assertRaises(ValueError):
            self.validate()

    def test_rejects_malformed_children_even_on_a_passing_method(self):
        for children in (None, {}, ""):
            with self.subTest(children=children):
                self.method["children"] = children
                with self.assertRaises(ValueError):
                    self.validate()

    def test_rejects_empty_duplicate_bundle_alongside_complete_results(self):
        self.plan["children"].append(dict(self.bundle, children=[]))
        with self.assertRaisesRegex(ValueError, "bundle"):
            self.validate()

    def test_preserves_one_explicit_execution_and_rejects_an_extra_execution(self):
        repetitions = [{"nodeType": "Test Case Run", "result": "Passed"}]
        self.arguments[0]["children"] = [{"nodeType": "Device", "children": [
            {"nodeType": "Test Plan Configuration", "children": repetitions}]}]
        self.validate()
        repetitions.append({"nodeType": "Test Case Run", "result": "Passed"})
        with self.assertRaisesRegex(ValueError, "occludes"):
            self.validate()

    def test_rejects_mismatched_and_multiple_destinations(self):
        for key, value in (("deviceId", "22222222-2222-4222-8222-222222222222"),
                           ("osVersion", "27.1"), ("platform", "iOS")):
            with self.subTest(key=key):
                original = self.device[key]
                self.device[key] = value
                with self.assertRaises(ValueError):
                    self.validate()
                self.device[key] = original
        self.tree["devices"].append(self.device.copy())
        with self.assertRaises(ValueError):
            self.validate()

    def test_rejects_wrong_command_scheme(self):
        self.plan["name"] = "Other"
        with self.assertRaises(ValueError):
            self.validate()

    def test_xctest_url_can_omit_empty_parentheses(self):
        self.method["nodeIdentifierURL"] = self.method["nodeIdentifierURL"].removesuffix("()")
        self.validate()

    def test_summary_counts_methods_and_the_device_counts_expanded_executions(self):
        self.validate()
        self.summary["totalTestCount"] = self.summary["passedTests"] = 3
        with self.assertRaisesRegex(ValueError, "expected 2"):
            self.validate()
        self.summary["totalTestCount"] = self.summary["passedTests"] = 2
        self.configuration["passedTests"] = 2
        with self.assertRaisesRegex(ValueError, "expected 3"):
            self.validate()

    def test_rejects_skips_failures_and_expected_failures_at_either_summary_level(self):
        for counts in (self.summary, self.configuration):
            for field in ("failedTests", "expectedFailures", "skippedTests"):
                with self.subTest(field=field, top=counts is self.summary):
                    counts[field] = 1
                    with self.assertRaisesRegex(ValueError, field):
                        self.validate()
                    counts[field] = 0

    def test_rejects_malformed_counts_and_retained_failure_records(self):
        for value in (True, "2", 2.0, None, 1):
            with self.subTest(value=value):
                self.summary["passedTests"] = value
                with self.assertRaisesRegex(ValueError, "passedTests"):
                    self.validate()
        self.summary["passedTests"] = 2
        self.summary["testFailures"] = [{"testName": "locks()"}]
        with self.assertRaisesRegex(ValueError, "testFailures"):
            self.validate()

    def test_rejects_summary_from_another_device(self):
        self.configuration["device"]["deviceId"] = "22222222-2222-4222-8222-222222222222"
        with self.assertRaisesRegex(ValueError, "destination"):
            self.validate()


if __name__ == "__main__":
    unittest.main()
