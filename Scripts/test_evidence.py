#!/usr/bin/env python3
"""Bind the retained Xcode result and its exported evidence to the test invocation."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import sys
import uuid


SCRIPTS = Path(__file__).resolve().parent
PROFILES = {
    "test": {"App": "functional-app", "ApplicationFoundation": "functional-package",
             "App-iPadPrivacy": "ipad-privacy"},
    "test-snapshots": {"App": "canonical-app", "ApplicationFoundation": "canonical-package"},
    "test-native-snapshots": {"AppTests": "native-root", "AppHostedTests": "native-hosted"},
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def checkout():
    """Identify local edits as well as HEAD. Hosted qualification requires the event checkout."""
    def git(*args):
        return subprocess.check_output(["git", "--no-optional-locks", *args])

    head = git("rev-parse", "HEAD").decode().strip()
    tree = git("rev-parse", "HEAD^{tree}").decode().strip()
    changes = git("diff", "--binary", "--full-index", "--no-ext-diff", "--no-textconv", "HEAD", "--")
    untracked = git("ls-files", "--others", "--exclude-standard", "-z").split(b"\0")[:-1]
    candidate = head
    if changes or untracked:
        digest = hashlib.sha256(head.encode() + hashlib.sha256(changes).digest())
        for name in sorted(untracked):
            path = Path(os.fsdecode(name))
            data = os.fsencode(os.readlink(path)) if path.is_symlink() else path.read_bytes()
            digest.update(name + b"\0" + str(path.lstat().st_mode).encode() + b"\0" + hashlib.sha256(data).digest())
        candidate = digest.hexdigest()
    if os.getenv("GITHUB_ACTIONS") == "true":
        require(head == candidate == os.environ["GITHUB_SHA"], "checkout differs from the workflow candidate")
    return {"commit": head, "tree": tree, "candidate": candidate}


def workflow():
    return {key: os.environ.get(key) for key in ("GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT", "GITHUB_JOB")}


def read(path):
    return json.loads(path.read_bytes())


def write_new(path, data):
    with path.open("x", encoding="utf-8") as output:
        json.dump(data, output, indent=2, sort_keys=True)
        output.write("\n")


def start(command, directory):
    write_new(directory / "run.json", {**checkout(), "command": command, "runID": str(uuid.uuid4()),
                                       "workflow": workflow()})


def result_id(bundle):
    with (bundle / "Info.plist").open("rb") as source:
        value = plistlib.load(source)["rootId"]["hash"]
    require(isinstance(value, str) and value, f"missing XCResult root identifier in {bundle}")
    return value


def run_xcodebuild(argv, bundle, device, runtime, build):
    """Capture the verified launch arguments and the root ID of the bundle Xcode actually wrote."""
    run = read(bundle.parent / "run.json")
    command = os.environ["TEST_EVIDENCE_COMMAND"]
    require(all(run[k] == v for k, v in checkout().items()), "candidate changed before xcodebuild")
    require(command == run["command"] and bundle.stem in PROFILES[command], f"unexpected result {bundle}")
    require(not bundle.exists(), f"result already exists: {bundle}")
    invocation = str(uuid.uuid4())
    launch = {"invocation": invocation, "runID": run["runID"], "command": command, "candidate": run["candidate"],
              "result": bundle.stem, "argv": argv, "deviceID": device["udid"], "deviceName": device["name"],
              "runtime": runtime, "runtimeBuild": build}
    write_new(bundle.with_suffix(".launch.json"), launch)
    environment = os.environ.copy()
    if command != "test":
        fields = {"CANDIDATE": run["candidate"], "COMMAND": command, "RESULT": bundle.stem,
                  "RUN_ID": invocation, "DESTINATION": device["udid"], "RUNTIME": runtime}
        environment.update({"TEST_RUNNER_SNAPSHOT_EVIDENCE_" + k: v for k, v in fields.items()})
    with subprocess.Popen(argv, env=environment) as process:
        previous = signal.signal(signal.SIGTERM, lambda signum, _: process.send_signal(signum))
        try:
            status = process.wait()
        finally:
            signal.signal(signal.SIGTERM, previous)
    if status:
        return status if status > 0 else 128 - status
    write_new(bundle.with_suffix(".result.json"), {"invocation": invocation, "rootID": result_id(bundle)})
    return 0


def provenance(bundle, run):
    launch = read(bundle.with_suffix(".launch.json"))
    for key in ("candidate", "runID", "command"):
        require(launch[key] == run[key], f"{bundle.name}: wrong {key}")
    require(launch["result"] == bundle.stem, f"{bundle.name}: wrong result name")
    require(read(bundle.with_suffix(".result.json")) == {"invocation": launch["invocation"], "rootID": result_id(bundle)},
            f"{bundle.name}: result does not belong to its recorded launch")
    return launch


def tree_digest(directory):
    """Hash each relative filename and payload, including XCResult's content-addressed Data objects."""
    digest = hashlib.sha256()
    files = sorted(path for path in directory.rglob("*") if not path.is_dir() or path.is_symlink())
    require(files, f"empty evidence directory: {directory}")
    for path in files:
        require(path.is_file() and not path.is_symlink(), f"unexpected evidence entry: {path}")
        digest.update(os.fsencode(path.relative_to(directory)) + b"\0")
        content = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                content.update(chunk)
        digest.update(content.digest())
    return digest.hexdigest()


def outputs(bundle, command):
    """Hash the exports the validators consumed so retention can detect a lost or substituted file."""
    paths = [bundle.with_suffix(".launch.json"), bundle.with_suffix(".result.json"),
             bundle.with_suffix(".xcresult.selection.json"), bundle.with_name(bundle.stem + "-summary.json"),
             bundle.with_name(bundle.stem + "-summary.log")]
    digests = {bundle.name: tree_digest(bundle)}
    if command != "test":
        attachments = bundle.with_name(bundle.stem + "-attachments")
        require((attachments / "manifest.json").is_file(), f"missing export manifest: {attachments}")
        digests[attachments.name] = tree_digest(attachments)
        paths.append(bundle.with_name(bundle.stem + "-export.log"))
    if command == "test-native-snapshots":
        paths.extend(bundle.with_name(bundle.stem + "-" + kind + ".log")
                     for kind in ("xcodebuild", "validation"))
    digests.update({path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in paths})
    return digests


def check(command, bundle, device_id, scale):
    run = read(bundle.parent / "run.json")
    require(command == run["command"], f"wrong command for {bundle.name}")
    require(all(run[k] == v for k, v in checkout().items()), "candidate changed while testing")
    launch = provenance(bundle, run)
    require(launch["deviceID"].lower() == device_id.lower(), f"{bundle.name}: wrong verified device")
    summary_path = bundle.with_name(bundle.stem + "-summary.json")
    configurations = read(summary_path)["devicesAndConfigurations"]
    require(len(configurations) == 1, f"{bundle.name}: expected exactly one device and configuration")
    device = configurations[0]["device"]
    require(device["deviceId"].lower() == device_id.lower() and device["deviceName"] == launch["deviceName"]
            and device["osVersion"] == launch["runtime"] and device["osBuildNumber"] == launch["runtimeBuild"]
            and device["platform"] == "iOS Simulator", f"{bundle.name}: summary destination/runtime differs from launch")
    with bundle.with_suffix(".xcresult.selection.json").open("rb") as selection:
        subprocess.run([sys.executable, "-B", SCRIPTS / "validate-test-selection.py",
                        "--profile", PROFILES[command][bundle.stem], "--device-id", device_id,
                        "--runtime", launch["runtime"], "--summary", summary_path], stdin=selection, check=True)
    if command != "test":
        require(scale in ("2", "3"), f"{bundle.name}: expected a snapshot scale")
        subprocess.run([sys.executable, "-B", SCRIPTS / "validate-snapshot-captures.py",
                        "--attachments", bundle.with_name(bundle.stem + "-attachments"),
                        "--command", command, "--result", bundle.stem, "--candidate", run["candidate"],
                        "--run-id", launch["invocation"], "--destination", launch["deviceID"],
                        "--runtime", launch["runtime"], "--scale", scale], check=True)
    write_new(bundle.with_suffix(".validated.json"), outputs(bundle, command))


def retained(command, directory, primary_device, ipad_device=None):
    invocations = [path for path in directory.iterdir() if path.is_dir()]
    require(len(invocations) == 1 and not invocations[0].is_symlink(),
            f"expected one invocation under {directory}, found {len(invocations)}")
    invocation = invocations[0]
    run = read(invocation / "run.json")
    require(run["command"] == command and run["workflow"] == workflow(), "evidence belongs to another command or job")
    require(all(run[k] == v for k, v in checkout().items()), "evidence belongs to another candidate")
    bundles = {path.stem: path for path in invocation.glob("*.xcresult")}
    expected = set(PROFILES[command])
    unexpected = sorted(set(bundles) - expected)
    require(not unexpected, f"unexpected result bundle(s): {unexpected}")
    missing = sorted(expected - set(bundles))
    require(not missing, f"missing required result bundle(s): {missing}")
    if command == "test":
        require(ipad_device and ipad_device.lower() != primary_device.lower(), "expected separate iPhone and iPad destinations")
    for name, bundle in bundles.items():
        launch = provenance(bundle, run)
        expected_device = ipad_device if name == "App-iPadPrivacy" else primary_device
        require(expected_device and launch["deviceID"].lower() == expected_device.lower(), f"{name}: wrong job destination")
        with bundle.with_suffix(".xcresult.selection.json").open("rb") as selection:
            subprocess.run(
                [sys.executable, "-B", SCRIPTS / "validate-test-selection.py",
                 "--profile", PROFILES[command][name], "--device-id", launch["deviceID"],
                 "--runtime", launch["runtime"], "--summary", bundle.with_name(bundle.stem + "-summary.json")],
                stdin=selection,
                check=True,
            )
        require(read(bundle.with_suffix(".validated.json")) == outputs(bundle, command),
                f"{name}: retained files differ from the validated exports")
    if os.getenv("GITHUB_ACTIONS") == "true":
        require((directory / "command.log").stat().st_size > 0, "missing command log")
    print(f"Verified {len(bundles)} results from make {command} for {run['candidate']} (run {run['runID']})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    for action in ("start", "check", "retained"):
        sub = commands.add_parser(action)
        sub.add_argument("command", choices=PROFILES)
        sub.add_argument("path", type=Path)
        if action != "start":
            sub.add_argument("device")
        if action == "check":
            sub.add_argument("--scale", choices=("2", "3"))
        if action == "retained":
            sub.add_argument("--ipad-device")
    args = parser.parse_args()
    if args.action == "start":
        start(args.command, args.path)
    elif args.action == "check":
        check(args.command, args.path, args.device, args.scale)
    else:
        retained(args.command, args.path, args.device, args.ipad_device)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, TypeError, ValueError, OSError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        sys.exit(f"Test evidence invalid: {error}")
