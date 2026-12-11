#!/usr/bin/env python3
"""Check successful snapshot comparisons against the expected methods, phases and references.

Pass the untouched output directory from xcresulttool export attachments for one result.
The Make recipe separately checks the result tree for failed, skipped and repeated tests.
"""

import argparse
from collections import Counter
import json
from pathlib import Path
import sys
from urllib.parse import unquote, urlsplit

from snapshot_capture_expectations import Capture, expected_captures


def unique_fields(pairs):
    fields = {}
    for key, value in pairs:
        if key in fields:
            raise ValueError(f"duplicate JSON field {key!r}")
        fields[key] = value
    return fields


def read_json(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"expected a regular file at {path}")
    try:
        return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_fields)
    except (UnicodeError, ValueError) as error:
        raise ValueError(f"{path}: {error}") from error


def observed_captures(directory, bindings, scale):
    manifest = read_json(directory / "manifest.json")
    if not isinstance(manifest, list):
        raise ValueError("attachment manifest must be an array")
    project = "ApplicationFoundation" if bindings["result"] == "ApplicationFoundation" else "App"
    seen_files = set()
    for test in manifest:
        if not isinstance(test, dict) or not isinstance(test.get("attachments"), list):
            raise ValueError("invalid test entry in attachment manifest")
        for attachment in test["attachments"]:
            if not isinstance(attachment, dict):
                raise ValueError("invalid attachment manifest entry")
            name = attachment.get("suggestedHumanReadableName")
            if not isinstance(name, str) or not (
                name == "snapshot-comparison.json"
                or (name.startswith("snapshot-comparison_") and name.endswith(".json"))
            ):
                continue
            method = test.get("testIdentifier")
            if not isinstance(method, str) or not method:
                raise ValueError(f"{name}: missing testIdentifier")
            filename = attachment.get("exportedFileName")
            if not isinstance(filename, str) or not filename or Path(filename).name != filename:
                raise ValueError(f"{method}: invalid exportedFileName {filename!r}")
            if filename in seen_files:
                raise ValueError(f"{method}: duplicate exported file {filename}")
            seen_files.add(filename)
            if attachment.get("isAssociatedWithFailure") is not False:
                raise ValueError(f"{method}: comparison has missing or failed attachment status")
            device_id = attachment.get("deviceId")
            if not isinstance(device_id, str) or device_id.lower() != bindings["destination"].lower():
                raise ValueError(f"{method}: attachment deviceId differs from the verified destination")
            if attachment.get("arguments"):
                raise ValueError(f"{method}: unexpected parameter row on snapshot comparison")
            receipt = read_json(directory / filename)
            if not isinstance(receipt, dict) or type(receipt.get("schemaVersion")) is not int or receipt["schemaVersion"] != 1:
                raise ValueError(f"{method}: invalid comparison schemaVersion in {filename}")
            for field, expected in bindings.items():
                if receipt.get(field) != expected:
                    raise ValueError(f"{method}: {filename} {field} expected {expected!r}, got {receipt.get(field)!r}")
            if type(receipt.get("scale")) not in (int, float) or receipt["scale"] != scale:
                raise ValueError(f"{method}: {filename} expected a {scale}x comparison")
            for field in ("target", "phase", "reference"):
                if not isinstance(receipt.get(field), str) or not receipt[field].strip():
                    raise ValueError(f"{method}: missing {field} in {filename}")
            owner_url = test.get("testIdentifierURL")
            if owner_url is not None:
                owner = f"/{project}/{receipt['target']}/{method}"
                if not isinstance(owner_url, str) or unquote(urlsplit(owner_url).path) != owner:
                    raise ValueError(f"{method}: testIdentifierURL disagrees with the expected project, target or method")
            yield Capture(receipt["target"], method, receipt["phase"], receipt["reference"])


def describe_counts(counts):
    return ", ".join(
        f"{item.target}/{item.method} [{item.phase}] {item.reference} ({count})"
        for item, count in sorted(counts.items())
    )


def validate(directory, bindings, scale):
    expected = Counter(expected_captures(bindings["command"], bindings["result"], scale))
    observed = Counter(observed_captures(directory, bindings, scale))
    errors = []
    missing = expected - observed
    extra = observed - expected
    if missing:
        errors.append("missing comparison: " + describe_counts(missing))
    if extra:
        errors.append("unexpected or duplicated comparison: " + describe_counts(extra))
    if errors:
        raise ValueError("\n".join(errors))
    return sum(observed.values())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--attachments", type=Path, required=True, help="xcresulttool attachment export directory")
    parser.add_argument("--command", required=True, choices=("test-snapshots", "test-native-snapshots"))
    parser.add_argument("--result", required=True, choices=("App", "ApplicationFoundation", "AppTests", "AppHostedTests"))
    parser.add_argument("--candidate", required=True)
    parser.add_argument("--run-id", required=True)
    parser.add_argument("--destination", required=True, help="resolver-verified simulator UDID")
    parser.add_argument("--runtime", required=True)
    parser.add_argument("--scale", type=int, required=True, choices=(2, 3))
    args = parser.parse_args()
    bindings = {
        "candidate": args.candidate, "runID": args.run_id, "command": args.command, "result": args.result,
        "destination": args.destination, "runtime": args.runtime, "recordMode": "never",
    }
    try:
        if not all(value.strip() for value in bindings.values()):
            raise ValueError("all evidence bindings must be nonempty")
        count = validate(args.attachments, bindings, args.scale)
    except (OSError, ValueError) as error:
        sys.exit(f"Snapshot comparison validation failed: {error}")
    print(f"{args.result}: {count} required snapshot comparisons at {args.scale}x")


if __name__ == "__main__":
    main()
