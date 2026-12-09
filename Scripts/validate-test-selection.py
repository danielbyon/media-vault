#!/usr/bin/env python3
"""Require selected tests and privacy arguments in an Xcode result bundle."""

import argparse
from collections import Counter
import json
import sys


LAYOUTS = (".compactIPhone", ".regularWidthIPad")
SURFACES = (
    ".loaded", ".zoomed", ".info", ".albumEditor", ".dismissal",
    ".finishingDismissal", ".dismissalInterruptedByPanel",
)
PRIVACY_SUITE = "AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/"
PRIVACY_CASES = {
    PRIVACY_SUITE + "rootPrivacyCoverSynchronouslyOccludesPrivateSentinel(_:)": LAYOUTS,
    PRIVACY_SUITE + "nativeConcealmentRetiresViewerToken(_:)": LAYOUTS,
    PRIVACY_SUITE + "nativeConcealmentOccludesLoadedViewer(_:_:)":
        tuple(f"{surface}, {layout}" for surface in SURFACES for layout in LAYOUTS),
}


def test_cases(nodes, bundle=None):
    """Yield method nodes with their owning bundle from the xcresult test tree."""
    for node in nodes:
        kind = node["nodeType"]
        owner = node["name"] if kind in ("Unit test bundle", "UI test bundle") else bundle
        if kind == "Test Case":
            if owner is None:
                raise ValueError("test case is missing its bundle")
            yield f"{owner}/{node['nodeIdentifier']}", node
        else:
            yield from test_cases(node.get("children", []), owner)


def execution_count(children, *, allow_arguments=False):
    """Count terminal executions, following wrappers in the result tree."""
    count = 0
    for child in children:
        kind = child["nodeType"]
        if kind == "Arguments":
            if not allow_arguments:
                raise ValueError("unexpected nested test arguments")
            continue
        if "result" in child and child["result"] != "Passed":
            raise ValueError(f"{kind} has no passing result")
        descendants = execution_count(child.get("children", []))
        if kind in ("Repetition", "Test Case Run"):
            if child.get("result") != "Passed":
                raise ValueError(f"{kind} has no passing result")
            count += max(1, descendants)
        elif kind in ("Device", "Test Plan Configuration"):
            count += max(1, descendants)
        else:
            count += descendants
    return count


def require_single_execution(identifier, children, *, allow_arguments=False):
    """The passed method or argument is sufficient when Xcode omits run nodes."""
    try:
        count = execution_count(children, allow_arguments=allow_arguments)
    except ValueError as error:
        raise ValueError(f"{identifier}: {error}") from error
    if count > (0 if allow_arguments else 1):
        raise ValueError(f"expected a single passing execution for {identifier}")


def require_passed(identifier, matches, arguments=()):
    if len(matches) != 1 or matches[0].get("result") != "Passed":
        raise ValueError(f"expected one passing result for {identifier}")
    children = matches[0].get("children", [])
    require_single_execution(identifier, children, allow_arguments=bool(arguments))
    cases = [child for child in children if child["nodeType"] == "Arguments"]
    if arguments or cases:
        passed = Counter(case["name"] for case in cases if case.get("result") == "Passed")
        if len(cases) != len(arguments) or passed != Counter(arguments):
            raise ValueError(f"expected {len(arguments)} distinct passing cases for {identifier}")
        for case in cases:
            require_single_execution(f"{identifier} {case['name']}", case.get("children", []))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--test", action="append", default=[])
    parser.add_argument("--suite", action="append", default=[])
    parser.add_argument("--ipad-privacy", action="store_true")
    args = parser.parse_args()
    try:
        results = {}
        for identifier, node in test_cases(json.load(sys.stdin)["testNodes"]):
            results.setdefault(identifier, []).append(node)
        for identifier in args.test:
            require_passed(identifier, results.get(identifier, []))
        for suite in args.suite:
            members = [identifier for identifier in results if identifier.startswith(f"{suite}/")]
            if not members:
                raise ValueError(f"no tests found for {suite}")
            for identifier in members:
                require_passed(identifier, results[identifier])
        if args.ipad_privacy:
            for identifier, arguments in PRIVACY_CASES.items():
                require_passed(identifier, results.get(identifier, []), arguments)
    except (KeyError, ValueError, TypeError) as error:
        sys.exit(f"Required test selection invalid: {error}")


if __name__ == "__main__":
    main()
