#!/usr/bin/env python3
"""Exercise selection checks with test trees independent of the repository inventory."""

from copy import deepcopy
import importlib.util
from pathlib import Path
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
