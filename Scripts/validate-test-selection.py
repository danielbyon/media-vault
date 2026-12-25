#!/usr/bin/env python3
"""Check one command's exported xcresult test tree against test-selections.json.

Each profile names its scheme and methods. A parameter row pairs the displayed
arguments with the case identifier from Xcode's test URL. Update the expectations
when an intended selection changes. The separatelySelectable list records methods
that have their own entry points outside these commands.
"""

import argparse
from collections import Counter
import json
from pathlib import Path
import sys
from urllib.parse import unquote


BUNDLES = ("Unit test bundle",)
RUNS = ("Test Case Run", "Repetition")
WRAPPERS = ("Device", "Test Plan Configuration", "Test Suite")
INVENTORY = Path(__file__).with_name("test-selections.json")


def unique_keys(pairs):
    """Reject ambiguous keys in either the inventory or exported evidence."""
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def child_nodes(node):
    children = node.get("children", [])
    if not isinstance(children, list):
        raise ValueError(f"invalid children for {node['nodeType']}")
    return children


def test_cases(nodes, bundle=None, bundle_url="", parent_url=""):
    """Attribute each case to its bundle and verify the suite path in its Xcode URL."""
    for node in nodes:
        kind = node["nodeType"]
        url = node["nodeIdentifierURL"]
        if node.get("result") != "Passed":
            raise ValueError(f"{kind} did not pass: {url}")
        if parent_url and not url.startswith(parent_url + "/"):
            raise ValueError(f"{url} is outside its parent {parent_url}")
        if kind in BUNDLES and bundle is None:
            if not url or unquote(url.rsplit("/", 1)[-1]) != node["name"]:
                raise ValueError(f"incorrect bundle attribution: {url}")
            yield from test_cases(child_nodes(node), node["name"], url, url)
        elif kind == "Test Suite" and bundle:
            yield from test_cases(child_nodes(node), bundle, bundle_url, url)
        elif kind == "Test Case" and bundle:
            identifier = node["nodeIdentifier"]
            relative = unquote(url[len(bundle_url) + 1:])
            # XCTest omits () from a parameterless method's URL.
            if identifier not in (relative, relative + "()"):
                raise ValueError(f"incorrect test attribution: {identifier} at {url}")
            yield f"{bundle}/{identifier}", node
        else:
            raise ValueError(f"unexpected {kind} at {url}")


def execution_count(node, identifier):
    """Count terminal runs once when Xcode wraps them in devices or repetitions."""
    kind = node["nodeType"]
    if kind not in RUNS + WRAPPERS:
        raise ValueError(f"unexpected {kind} inside {identifier}")
    if ("result" in node or kind in RUNS) and node.get("result") != "Passed":
        raise ValueError(f"{kind} did not pass for {identifier}")
    if children := child_nodes(node):
        return sum(execution_count(child, identifier) for child in children)
    if kind != "Test Suite" and node.get("result") == "Passed":
        return 1
    raise ValueError(f"missing execution result for {identifier}")


def require_single_execution(identifier, node):
    if node.get("result") != "Passed":
        raise ValueError(f"expected one passing execution for {identifier}")
    # Xcode normally puts the pass directly on the method or argument leaf.
    if children := child_nodes(node):
        if sum(execution_count(child, identifier) for child in children) != 1:
            raise ValueError(f"expected one passing execution for {identifier}")


def require_arguments(identifier, method, arguments):
    if not arguments:
        require_single_execution(identifier, method)
        return
    children = child_nodes(method)
    rows = Counter(child["name"] for child in children if child["nodeType"] == "Arguments")
    expected = Counter(arguments.keys())
    if len(children) != len(expected) or rows != expected:
        raise ValueError(
            f"expected {len(arguments)} distinct passing cases for {identifier}, "
            f"missing {list((expected - rows).elements())}, unexpected {list((rows - expected).elements())}"
        )
    prefix = method["nodeIdentifierURL"] + "?args="
    seen = set()
    for child in children:
        url = child["nodeIdentifierURL"]
        if url != prefix + arguments[child["name"]] or url in seen:
            raise ValueError(f"incorrect or repeated argument identity for {identifier}: {url}")
        seen.add(url)
        require_single_execution(f"{identifier} {child['name']}", child)


def require_counts(scope, counts, passed, **extra):
    expected = {**extra, "passedTests": passed, "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
    for field, count in expected.items():
        actual = counts.get(field)
        if type(actual) is not int or actual != count:
            raise ValueError(f"{scope} {field}: expected {count}, found {actual!r}")


def validate_summary(summary, methods, device):
    """Xcode counts methods in the summary and expanded cases in each device configuration."""
    if summary.get("result") != "Passed" or summary.get("testFailures") != []:
        raise ValueError("expected a passing summary and an empty testFailures list")
    require_counts("summary", summary, len(methods), totalTestCount=len(methods))
    configurations = summary["devicesAndConfigurations"]
    if len(configurations) != 1:
        raise ValueError("expected one device configuration in the summary")
    configuration = configurations[0]
    reported = configuration["device"]
    if (reported["deviceId"].lower() != device["deviceId"].lower()
            or any(reported[field] != device[field] for field in ("osVersion", "platform"))):
        raise ValueError("summary and detailed tree have different destinations")
    executions = sum(max(1, len(rows)) for rows in methods.values())
    require_counts("device configuration", configuration, executions)


def validate_selection(tree, profile, device_id, runtime, *, summary=None):
    devices = tree["devices"]
    if len(devices) != 1:
        raise ValueError(f"expected one destination, found {len(devices)}")
    device = devices[0]
    if (not device_id or device["deviceId"].lower() != device_id.lower()
            or device["osVersion"] != runtime or device["platform"] != "iOS Simulator"):
        raise ValueError(f"expected simulator {device_id} at {runtime}, found {device}")

    plans = tree["testNodes"]
    scheme = profile["scheme"]
    if (len(plans) != 1 or plans[0]["nodeType"] != "Test Plan"
            or plans[0]["name"] != scheme or plans[0].get("result") != "Passed"):
        raise ValueError(f"expected one passing test plan for {scheme}")
    expected = {f"{suite}/{method}": rows for suite, methods in profile["suites"].items()
                for method, rows in methods.items()}
    bundles = child_nodes(plans[0])
    if any(bundle.get("nodeType") == "UI test bundle" for bundle in bundles):
        raise ValueError("unexpected UI test bundle")
    expected_bundles = {suite.split("/", 1)[0] for suite in profile["suites"]}
    actual_bundles = [bundle["name"] for bundle in bundles]
    if set(actual_bundles) - expected_bundles or len(actual_bundles) != len(set(actual_bundles)):
        raise ValueError(f"unexpected or repeated test bundle in {actual_bundles}")
    seen = set()
    for identifier, method in test_cases(bundles):
        if identifier not in expected:
            raise ValueError(f"unexpected method {identifier}")
        if identifier in seen:
            raise ValueError(f"repeated method {identifier}")
        seen.add(identifier)
        require_arguments(identifier, method, expected[identifier])
    missing = sorted(expected.keys() - seen)
    if missing:
        raise ValueError(f"missing required methods ({len(missing)}): {', '.join(missing[:5])}")
    if summary is not None:
        validate_summary(summary, expected, device)


def main():
    try:
        with INVENTORY.open() as stream:
            profiles = json.load(stream, object_pairs_hook=unique_keys)["profiles"]
        parser = argparse.ArgumentParser(description=__doc__)
        parser.add_argument("--profile", required=True, choices=profiles)
        parser.add_argument("--device-id", required=True, help="verified simulator UDID used by xcodebuild")
        parser.add_argument("--runtime", required=True, help="expected simulator OS version")
        parser.add_argument("--summary", type=Path, help="xcresult summary exported alongside this test tree")
        args = parser.parse_args()
        tree = json.load(sys.stdin, object_pairs_hook=unique_keys)
        summary = None
        if args.summary is not None:
            with args.summary.open() as stream:
                summary = json.load(stream, object_pairs_hook=unique_keys)
            if not isinstance(summary, dict):
                raise ValueError("expected a JSON object for the summary")
        validate_selection(tree, profiles[args.profile], args.device_id, args.runtime, summary=summary)
    except (AttributeError, KeyError, OSError, TypeError, ValueError) as error:
        sys.exit(f"Required test selection invalid: {error}")


if __name__ == "__main__":
    main()
