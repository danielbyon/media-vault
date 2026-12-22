#!/usr/bin/env python3
"""Exercise destination selection and Make's execution boundary without simulators."""

import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
UDID = "11111111-1111-4111-8111-111111111111"
OTHER_UDID = "22222222-2222-4222-8222-222222222222"
MAKE = str(Path(subprocess.check_output(
    ["/usr/bin/xcrun", "--find", "make"], text=True).strip()).with_name("gnumake"))
NAME = "iPhone 17"
DESTINATION = "platform=iOS Simulator,name=iPhone 17,OS=27.2"


class XcodeSwiftPathTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.developer_directory = self.root / "Xcode-27.3.app/Contents/Developer"
        self.swift_path = self.developer_directory / "Toolchains/XcodeDefault.xctoolchain/usr/bin/swift"
        self.swift_path.parent.mkdir(parents=True)
        self.swift_path.write_text("#!/bin/sh\nexit 0\n")
        self.swift_path.chmod(0o755)
        self.alias = self.root / "Xcode_27.3.0.app"
        self.alias.symlink_to(self.developer_directory.parents[1], target_is_directory=True)
        self.helper = ROOT / "Scripts/verify-xcode-swift-path.py"

    def verify(self, developer_directory, swift_path):
        return subprocess.run(
            [sys.executable, str(self.helper), str(developer_directory), str(swift_path)],
            capture_output=True,
            text=True,
        )

    def test_accepts_swift_from_same_canonical_developer_directory(self):
        result = self.verify(self.alias / "Contents/Developer", self.swift_path)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_swift_from_different_canonical_developer_directory(self):
        other_swift = self.root / "Xcode-27.3-other.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift"
        other_swift.parent.mkdir(parents=True)
        other_swift.write_text("#!/bin/sh\nexit 0\n")
        other_swift.chmod(0o755)
        result = self.verify(self.alias / "Contents/Developer", other_swift)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("outside the selected Xcode", result.stderr)

    def test_rejects_malformed_selected_swift_path(self):
        result = self.verify(self.alias / "Contents/Developer", self.root / "missing/swift")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Unable to resolve Xcode Swift paths", result.stderr)

    def test_rejects_missing_developer_directory(self):
        result = self.verify(self.root / "missing/Contents/Developer", self.swift_path)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Unable to resolve Xcode Swift paths", result.stderr)

    def test_rejects_missing_expected_swift_file(self):
        developer_without_swift = self.root / "No-Swift-Xcode/Contents/Developer"
        developer_without_swift.mkdir(parents=True)
        result = self.verify(developer_without_swift, self.swift_path)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Unable to resolve Xcode Swift paths", result.stderr)

    def test_rejects_selected_swift_symlink_to_another_xcode(self):
        other_swift = self.root / "Other-Xcode/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift"
        other_swift.parent.mkdir(parents=True)
        other_swift.write_text("#!/bin/sh\nexit 0\n")
        other_swift.chmod(0o755)
        escaped_swift = self.root / "selected-swift"
        escaped_swift.symlink_to(other_swift)
        result = self.verify(self.alias / "Contents/Developer", escaped_swift)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("outside the selected Xcode", result.stderr)

# Only process boundaries are replaced. The resolver, shell entry point, and
# Make recipes run unchanged against these inventories and command recordings.
TOOL = r'''#!/usr/bin/env python3
import json, os, pathlib, sys
args = sys.argv[1:]
root = pathlib.Path(os.environ["FIXTURE_ROOT"])
tool = pathlib.Path(sys.argv[0]).name
if tool == "swift":
    print("Apple Swift version 6.3")
elif tool == "xcrun":
    if args == ["--find", "swift"]:
        print("/fixture/Xcode/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift")
    elif args[:3] == ["simctl", "list", "devices"]:
        count_file = root / "device-reads"
        count = int(count_file.read_text()) if count_file.exists() else 0
        count_file.write_text(str(count + 1))
        filename = "devices-after.json" if count and (root / "devices-after.json").exists() else "devices.json"
        print((root / filename).read_text())
    elif args[:3] == ["simctl", "list", "runtimes"]:
        if "--json" in args:
            print((root / "runtimes.json").read_text())
        else:
            print("iOS 27.2 (27.2 - 24B8117) - com.apple.CoreSimulator.SimRuntime.iOS-27-2")
    elif args[:4] == ["xcresulttool", "get", "test-results", "summary"]:
        bundle = pathlib.Path(args[args.index("--path") + 1])
        summary = bundle / "summary.json"
        print(summary.read_text())
        if os.environ.get("SCENARIO") == "summary-error": sys.exit(2)
    elif args[:4] == ["xcresulttool", "get", "test-results", "tests"]:
        bundle = pathlib.Path(args[args.index("--path") + 1])
        scenario = os.environ.get("SCENARIO", "")
        executions = [json.loads(line) for line in (root / "executed.jsonl").read_text().splitlines()]
        command = next(cmd for cmd in reversed(executions) if "-resultBundlePath" in cmd and
                       pathlib.Path(cmd[cmd.index("-resultBundlePath") + 1]) == bundle)
        scheme = command[command.index("-scheme") + 1]
        udid = command[command.index("-destination") + 1].rsplit("=", 1)[-1]
        devices = json.loads((root / "devices.json").read_text())["devices"]
        device = next(item for items in devices.values() for item in items if item["udid"] == udid)

        # Apply the recorded xcodebuild selectors to the source inventory. The mock exporter
        # must also expose an accidentally added method when a recipe drops a skip or filter.
        inventory = json.loads(pathlib.Path("Scripts/test-selections.json").read_text())
        catalog = {}
        profiles = ["functional-app", "functional-package", "viewer-ui", "canonical-app", "canonical-package"]
        if device["name"].startswith("iPad"):
            profiles.append("ipad-privacy")
        for name in profiles:
            profile = inventory["profiles"][name]
            if profile["scheme"] == scheme:
                for suite, methods in profile["suites"].items():
                    catalog.update({suite + "/" + method: rows for method, rows in methods.items()})
        for method in inventory["separatelySelectable"]:
            if scheme == ("BrowserTabOverviewUITests" if method.startswith("BrowserTabOverviewUITests/") else "App"):
                catalog[method] = {}

        def matches(selector, method):
            return method == selector or method.removesuffix("()") == selector or method.startswith(selector + "/")

        only = [arg.split(":", 1)[1] for arg in command if arg.startswith("-only-testing:")]
        skip = [arg.split(":", 1)[1] for arg in command if arg.startswith("-skip-testing:")]
        project = "ApplicationFoundation" if scheme == "ApplicationFoundation-Package" else "App"
        base_url = "test://com.apple.xcode/" + project + "/"
        selected = {}
        for method, rows in catalog.items():
            if (only and not any(matches(s, method) for s in only)) or any(matches(s, method) for s in skip):
                continue
            url = base_url + method
            selected[method] = dict(nodeType="Test Case", nodeIdentifier=method.split("/", 1)[1],
                                    nodeIdentifierURL=url, result="Passed",
                                    children=[dict(nodeType="Arguments", name=row, result="Passed",
                                                   nodeIdentifierURL=url + "?args=" + token) for row, token in rows.items()])

        root_image = "AppTests/RootSurfaceSnapshotTests/compactPhoneSnapshot()"
        host = "AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/"
        snapshots = "MediaLibraryTests/MediaLibrarySnapshotTests/"
        viewer = "BrowserTabOverviewUITests/BrowserTabOverviewScrollUITests/testMediaViewerNativeGesturesAndChrome()"
        omissions = {
            "missing-root-method": root_image,
            "missing-hosted-snapshot-method": host + "rootPresentationSnapshotsCoverPrimaryShellStates()",
            "missing-regular-ipad-image": snapshots + "committedStillRegularWidthIPad()",
            "missing-snapshot-sibling": "AppFeatureTests/VaultFeatureViewSnapshotTests/authenticationLargePhone()",
            "missing-protection": "MediaLibraryTests/MediaGridPreferencesStoreTests/atomicPublicationPreservesVaultProtection()",
            "missing-functional-hosted-method": "AppHostedTests/AppHostedUITests/AppHostedBrowserProfileTests/browserMountRestoresSelectedTabAfterEntry()",
            "missing-native-gesture": viewer,
        }
        if scenario in omissions:
            selected.pop(omissions[scenario], None)
        if scenario == "missing-snapshot-family":
            selected = {k: v for k, v in selected.items() if not k.startswith("AppFeatureTests/VaultFeatureViewSnapshotTests/")}
        if scenario == "duplicate-root-method" and root_image in selected:
            selected[root_image + "#duplicate"] = selected[root_image]
        repetitions = [dict(nodeType="Repetition", name=str(n), result="Passed") for n in (1, 2)]
        if viewer in selected:
            runs = selected[viewer]["children"]
            if scenario == "duplicate-viewer-run":
                runs.extend(repetitions)
            if scenario == "nested-duplicate-viewer-run":
                runs.append(dict(nodeType="Device", children=[dict(nodeType="Test Plan Configuration", children=repetitions)]))
            if scenario == "failed-nested-wrapper":
                runs.append(dict(nodeType="Test Suite", result="Failed", children=repetitions[:1]))
            if scenario == "missing-run-result":
                runs.append(dict(nodeType="Test Case Run"))
        if bundle.stem == "App-iPadPrivacy":
            pixels = selected[host + "nativeConcealmentOccludesLoadedViewer(_:_:)"]["children"]
            if scenario == "nested-privacy-argument":
                pixels[0]["children"] = [pixels[0].copy()]
            if scenario == "duplicate-privacy-run":
                pixels[0]["children"] = repetitions
            if scenario == "missing-viewer-case":
                pixels.pop()
            if scenario == "duplicate-case":
                pixels[-1] = pixels[0]
            if scenario == "skip-layout":
                selected[host + "rootPrivacyCoverSynchronouslyOccludesPrivateSentinel(_:)"]["children"][1]["result"] = "Skipped"
            if scenario == "fail-retirement":
                selected[host + "nativeConcealmentRetiresViewerToken(_:)"]["children"][1]["result"] = "Failed"
        package_case = "FoundationTestSupportTests/NativeSnapshotScaleTests/unsupportedScale(_:)"
        if scenario == "missing-package-argument" and package_case in selected:
            selected[package_case]["children"].pop()

        bundles, suites = {}, {}
        for method, case in selected.items():
            suite = method.rsplit("/", 1)[0]
            target = suite.split("/", 1)[0]
            if target not in bundles:
                kind = "UI test bundle" if target == "BrowserTabOverviewUITests" else "Unit test bundle"
                bundles[target] = dict(nodeType=kind, name=target, result="Passed",
                                       nodeIdentifierURL=base_url + target, children=[])
            if suite not in suites:
                suites[suite] = dict(nodeType="Test Suite", name=suite, result="Passed",
                                     nodeIdentifierURL=base_url + suite, children=[])
                bundles[target]["children"].append(suites[suite])
            suites[suite]["children"].append(case)
        result_device = dict(deviceId=udid, osVersion="27.2", platform="iOS Simulator")
        if scenario == "wrong-selection-device":
            result_device["deviceId"] = "33333333-3333-4333-8333-333333333333"
        if scenario == "wrong-selection-runtime":
            result_device["osVersion"] = "27.1"
        plan = dict(nodeType="Test Plan", name=scheme, result="Passed", children=list(bundles.values()))
        print("{" if scenario == "unreadable-selection" else json.dumps(dict(testNodes=[plan], devices=[result_device])))
        failed_bundles = {"selection-command-failed": "App", "package-selection-command-failed": "ApplicationFoundation",
                          "privacy-selection-command-failed": "App-iPadPrivacy", "viewer-selection-command-failed": "ViewerInteraction",
                          "native-root-selection-command-failed": "AppTests", "native-hosted-selection-command-failed": "AppHostedTests"}
        if failed_bundles.get(scenario) == bundle.stem:
            sys.exit("fixture could not export selection for " + bundle.stem)
    elif args[:3] == ["xcresulttool", "export", "attachments"]:
        bundle = pathlib.Path(args[args.index("--path") + 1])
        output = pathlib.Path(args[args.index("--output-path") + 1])
        __import__("shutil").copytree(bundle / "exports", output, dirs_exist_ok=True)
        if os.environ.get("SCENARIO") == "export-error": sys.exit(2)
    else:
        sys.exit("Unexpected xcrun arguments: " + repr(args))
elif tool == "xcodebuild":
    if args == ["-version"]:
        print("Xcode 27.3\nBuild version 27C47")
    elif "-showdestinations" in args:
        scheme = args[args.index("-scheme") + 1]
        print('Destinations compatible with the "' + scheme + '" scheme:')
        print((root / "destinations.txt").read_text())
        print('Destinations incompatible with the "' + scheme + '" scheme:')
        print((root / "ineligible.txt").read_text())
    else:
        with (root / "executed.jsonl").open("a") as stream:
            stream.write(json.dumps(args) + "\n")
        if "-resultBundlePath" in args:
            if os.environ.get("SCENARIO") == "missing-bundle": sys.exit(0)
            bundle = pathlib.Path(args[args.index("-resultBundlePath") + 1])
            bundle.mkdir(parents=True)
            import plistlib, uuid
            (bundle / "Info.plist").write_bytes(plistlib.dumps({"rootId": {"hash": str(uuid.uuid4())}}))
            (bundle / "Data").mkdir()
            (bundle / "Data" / "test-object").write_bytes(b"fixture payload")
            udid = args[args.index("-destination") + 1].split("id=")[1]
            devices = json.loads((root / "devices.json").read_text())["devices"]
            device = next(d for entries in devices.values() for d in entries if d["udid"] == udid)
            result_device = {"deviceId": udid, "deviceName": device["name"], "osVersion": "27.2",
                             "osBuildNumber": "24B8117", "platform": "iOS Simulator"}
            if os.environ.get("SCENARIO") == "wrong-result-runtime":
                result_device["osBuildNumber"] = "wrong"
            # The result contract counts test methods and expanded parameter cases per device.
            method_count, case_count = {
                "test": {"App": (89, 101), "ApplicationFoundation": (681, 779),
                         "App-iPadPrivacy": (3, 18), "ViewerInteraction": (2, 2)},
                "test-snapshots": {"App": (5, 5), "ApplicationFoundation": (47, 47)},
                "test-native-snapshots": {"AppTests": (4, 4), "AppHostedTests": (1, 1)},
            }[os.environ["TEST_EVIDENCE_COMMAND"]][bundle.stem]
            passing = {"failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
            config = dict(passing, device=result_device, passedTests=case_count)
            summary = dict(passing, devicesAndConfigurations=[config], result="Passed", testFailures=[],
                           totalTestCount=method_count, passedTests=method_count)
            scenario = os.environ.get("SCENARIO", "")
            if scenario == "package-xcode-failure" and bundle.stem == "ApplicationFoundation":
                print("Simulated package test failure", file=sys.stderr)
                sys.exit(65)
            if scenario == "inconsistent-summary-total" and bundle.stem == "ApplicationFoundation":
                summary.update(totalTestCount=3, passedTests=3)
            if scenario == "inconsistent-device-total" and bundle.stem == "App":
                config["passedTests"] = method_count
            (bundle / "summary.json").write_text(json.dumps(summary))
            if os.environ.get("TEST_RUNNER_NATIVE_SNAPSHOT_QUALIFICATION") == "1":
                with (root / "environment.jsonl").open("a") as stream:
                    stream.write(json.dumps(dict(os.environ)) + "\n")
                hosted = "Hosted" in bundle.name
                if scenario == "zero": summary["totalTestCount"] = 0
                if scenario == "bad-summary": summary = "not a summary"
                if scenario == "boolean-count": summary["skippedTests"] = False
                if scenario == "skipped": summary["skippedTests"] = 1
                if scenario == "failed": summary["failedTests"] = 1
                if scenario == "extra": summary["totalTestCount"] += 1
                if scenario == "missing-count": del summary["skippedTests"]
                (bundle / "summary.json").write_text(json.dumps(summary))
                exports = bundle / "exports"
                exports.mkdir()
                captures = ([f"root-content-v1-{content}-{layout}" for content in ("calculator", "library")
                             for layout in ("compact-iphone", "regular-ipad")] * 2 if hosted else
                            ["compactPhoneSnapshot()", "largePhoneSnapshot()", "regularWidthIPadSnapshot()"])
                manifest = []
                for index, capture in enumerate(captures):
                    method = ("AppHostedUITests/ScenePrivacyCoverTests/"
                              "rootPresentationSnapshotsCoverPrimaryShellStates()" if hosted else
                              "RootSurfaceSnapshotTests/" + capture)
                    receipt = dict(schemaVersion=1, qualification="1",
                                   expectedScale=os.environ["TEST_RUNNER_NATIVE_SNAPSHOT_EXPECTED_SCALE"],
                                   recordMode="never", nativeScale=int(os.environ["TEST_RUNNER_NATIVE_SNAPSHOT_EXPECTED_SCALE"]),
                                   referenceScale=int(os.environ["TEST_RUNNER_NATIVE_SNAPSHOT_EXPECTED_SCALE"]),
                                   capture=capture, target="AppHostedTests" if hosted else "AppTests",
                                   processID=123, processName="TestHost", validationError=None)
                    mutations = {"scale": ("nativeScale", 2 if receipt["nativeScale"] == 3 else 3),
                                 "reference": ("referenceScale", 1), "qualification": ("qualification", None),
                                 "expected": ("expectedScale", "2"), "record": ("recordMode", "all"),
                                 "validation": ("validationError", "bad environment"), "schema": ("schemaVersion", True),
                                 "pid": ("processID", 0), "process": ("processName", ""),
                                 "target": ("target", "Other"), "capture": ("capture", "Other")}
                    if scenario in mutations:
                        key, value = mutations[scenario]
                        receipt[key] = value
                    filename = (f"opaque-{index}.json" if scenario == "opaque-filenames" else
                                f"native-snapshot-environment-{index}.json")
                    (exports / filename).write_text("{" if scenario == "bad-json" else json.dumps(receipt))
                    attachment = dict(exportedFileName=filename, suggestedHumanReadableName=f"native-snapshot-environment_{index}.json")
                    if scenario == "missing-file": (exports / filename).unlink()
                    manifest.append(dict(testIdentifier="Wrong/method()" if scenario == "attribution" else method,
                                         attachments=[attachment]))
                if scenario == "missing": manifest.pop()
                if scenario == "duplicate": manifest.append(manifest[0])
                (exports / "manifest.json").write_text("{" if scenario == "bad-manifest" else json.dumps(manifest))
                if scenario == "no-manifest": (exports / "manifest.json").unlink()
                if scenario == "xcode-failure" and not hosted: sys.exit(65)
            if os.environ.get("TEST_RUNNER_SNAPSHOT_EVIDENCE_COMMAND") in ("test-snapshots", "test-native-snapshots"):
                sys.path.insert(0, str(pathlib.Path.cwd() / "Scripts/tests"))
                from snapshot_capture_fixture import append_snapshot_captures
                scale = int(os.environ.get("TEST_RUNNER_NATIVE_SNAPSHOT_EXPECTED_SCALE", "2"))
                append_snapshot_captures(bundle, os.environ, scale, os.environ.get("SCENARIO", ""))
else:
    sys.exit("Unexpected tool: " + tool)
'''


class DestinationTests(unittest.TestCase):
    def fixture_environment(self):
        # Nested Make and Git processes must write only into this disposable fixture.
        return {
            "PATH": f"{self.bin}:{os.environ['PATH']}", "HOME": str(self.root), "TMPDIR": str(self.root),
            "DEVELOPER_DIR": "/fixture/Xcode", "FIXTURE_ROOT": str(self.root),
            "GITHUB_OUTPUT": str(self.root / "outputs"), "PYTHONDONTWRITEBYTECODE": "1",
        }

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin = self.root / "bin"
        self.env = self.fixture_environment()
        # The recipes verify the source revision before running the simulated Xcode commands.
        subprocess.run(["git", "init", "-q", str(self.root)], env=self.env, check=True)
        (self.root / ".git" / "info" / "exclude").write_text("*\n")
        subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                        "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
                        "commit", "--allow-empty", "-qm", "fixture"], cwd=self.root, env=self.env, check=True)
        self.bin.mkdir()
        for name in ("xcrun", "xcodebuild", "swift"):
            path = self.bin / name
            path.write_text(TOOL)
            path.chmod(0o755)
        self.wrapper = self.bin / "wrapper"
        self.wrapper.write_text('#!/usr/bin/env bash\nexec "$@"\n')
        self.wrapper.chmod(0o755)
        self.devices = {"devices": {RUNTIME: [self.device()]}}
        self.runtimes = {"runtimes": [{"identifier": RUNTIME, "version": "27.2",
                                      "buildversion": "24B8117", "isAvailable": True}]}
        self.destinations = [self.destination()]
        (self.root / "ineligible.txt").write_text("")

    def test_cache_keys_track_every_lock_and_the_toolchain(self):
        locks = subprocess.check_output(["git", "ls-files", "*Package.resolved"], cwd=ROOT, text=True).splitlines()
        self.assertEqual(len(locks), 3)
        locks.append("Scripts/swift-tools.lock")
        for path in locks:
            (self.root / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / path, self.root / path)

        def identify(success=True, **changes):
            output = self.root / "outputs"
            output.write_text("")
            env = dict(self.env, RUNNER_OS="macOS", RUNNER_ARCH="ARM64")
            result = subprocess.run([ROOT / "Scripts/verify-xcode-27.3-destination.sh", "--cache-identity"],
                                    cwd=self.root, env={**env, **changes}, capture_output=True, text=True)
            self.assertEqual(result.returncode == 0, success, result.stderr)
            return dict(line.split("=", 1) for line in output.read_text().splitlines())

        initial = identify()
        self.assertEqual(initial, identify())
        self.assertFalse((self.root / "device-reads").exists())
        for path in locks:
            (self.root / path).write_text("changed")
            current = identify()
            changed = "mint" if path == locks[-1] else "swiftpm"
            self.assertEqual([k for k in initial if initial[k] != current[k]], [changed])
            (self.root / path).unlink()
            self.assertNotIn("swiftpm", identify(False))
            shutil.copyfile(ROOT / path, self.root / path)
        for current in (identify(RUNNER_OS="other"), identify(RUNNER_ARCH="X64")):
            for key in ("swiftpm", "mint"):
                self.assertNotEqual(initial[key], current[key])
        swift = self.bin / "swift"
        swift.write_text(swift.read_text().replace("6.3", "6.4.2"))
        self.assertNotEqual(initial["swiftpm"], identify()["swiftpm"])
        swift.write_text("#!/bin/bash\nexit 1\n")
        self.assertEqual(identify(False), {})

    def test_cache_workflow_order_and_write_boundary(self):
        workflow = (ROOT / ".github/workflows/tests.yml").read_text()
        self.assertNotIn("restore-keys", workflow)
        self.assertEqual(workflow.count("uses: actions/cache/save@v6"), 2)
        for name in ("test", "snapshot-qualification", "native-snapshot-qualification"):
            job = workflow.split(f"\n  {name}:\n")[1].split("\n  #", 1)[0].split("\n  native-snapshot-", 1)[0]
            anchor = "&" if name == "test" else "*"
            order = [job.index(anchor + step) for step in ("cache_identity", "restore_packages", "verify_packages")]
            self.assertLess(order[0], order[1])
            self.assertLess(order[1], order[2])
            self.assertLess(order[2], job.index("make verify-"))
            if name != "test":
                self.assertNotIn("cache/save", job)
                self.assertNotIn(".build/cache-mint", job)
        for kind in ("mint", "swiftpm"):
            save = workflow.split(f"- name: Save {kind} cache")[1].split("\n\n")[0]
            self.assertIn("if: github.event_name == 'push' && github.ref == 'refs/heads/main' && "
                          "github.repository == 'danielbyon/media-vault' && steps." + kind +
                          ".outputs.cache-hit != 'true'", save)
            self.assertIn(f"&& steps.prepare_{kind}.outcome == 'success' && "
                          f"steps.prepare_{kind}.outputs.eligible == 'true'\n", save)
            self.assertIn("continue-on-error: true", save)
            self.assertIn(f"if: steps.save_{kind}.outcome == 'failure'", workflow)
            self.assertIn("path: .build/cache-" + kind, save)
            self.assertEqual(workflow.count("key: ${{ steps.identity.outputs." + kind + " }}"), 2)

        self.assertEqual(workflow.count("continue-on-error:"), 2)
        self.assertLess(workflow.index("Retain iPhone test evidence"), workflow.index("Check dependency locks"))
        self.assertLess(workflow.index("Check dependency locks"), workflow.index("Prepare swiftpm cache"))

    def cache_step(self, kind, mode, hit="true", key="test", prelude=""):
        workflow = (ROOT / ".github/workflows/tests.yml").read_text()
        code = textwrap.dedent(workflow.split("run: &payload |\n")[1].split("\n      - ", 1)[0])
        output = self.root / "outputs"
        output.write_text("")
        result = subprocess.run(["python3", "-B", "-c", prelude + code], cwd=self.root, check=True,
                                capture_output=True, text=True,
                                env=dict(self.env, KIND=kind, MODE=mode, HIT=hit, CACHE_KEY=key))
        return result.stdout, output.read_text()

    def test_optional_cache_staging_error_cannot_authorize_upload(self):
        tool = self.root / ".tools/mint/version/mint"
        tool.parent.mkdir(parents=True)
        tool.write_text("tool")
        warning, eligibility = self.cache_step(
            "mint", "save", prelude="import shutil, unittest.mock as mock\n"
            "shutil.copy2 = mock.Mock(side_effect=OSError('disk full'))\n")
        self.assertIn("::warning::", warning)
        self.assertEqual(eligibility, "")
        self.assertFalse((self.root / ".build/cache-mint/sha256").exists())

    def test_cache_staged_read_error_skips_only_operational_failures(self):
        tool = self.root / ".tools/mint/version/mint"
        tool.parent.mkdir(parents=True)
        tool.write_text("valid tool")
        stage = self.root / ".build/cache-mint"
        prelude = """import errno
from pathlib import Path
original_open = Path.open
def fail_staged_read(path, mode="r", *args, **kwargs):
    if path == Path(".build/cache-mint/files/version/mint") and mode == "rb":
        raise OSError(errno.CODE, "injected staged read failure")
    return original_open(path, mode, *args, **kwargs)
Path.open = fail_staged_read
"""
        try:
            warning, eligibility = self.cache_step("mint", "save", prelude=prelude.replace("CODE", "EIO"))
        except subprocess.CalledProcessError as error:
            self.fail(f"Staged read should suppress publication without failing the job: {error.stderr}")
        self.assertEqual((stage / "files/version/mint").read_text(), "valid tool")
        self.assertIn("::warning::", warning)
        self.assertEqual(eligibility, "")
        self.assertFalse((stage / "sha256").exists())
        shutil.rmtree(stage)
        with self.assertRaises(subprocess.CalledProcessError) as raised:
            self.cache_step("mint", "save", prelude=prelude.replace("CODE", "ELOOP"))
        self.assertIn("injected staged read failure", raised.exception.stderr)
        self.assertEqual((self.root / "outputs").read_text(), "")
        self.assertFalse((stage / "sha256").exists())

    def test_unsafe_cache_input_remains_fatal(self):
        tool = self.root / ".tools/mint/version/mint"
        tool.parent.mkdir(parents=True)
        tool.symlink_to(ROOT / "Makefile")
        with self.assertRaises(subprocess.CalledProcessError) as raised:
            self.cache_step("mint", "save")
        self.assertIn("Unsafe Mint input", raised.exception.stderr)
        self.assertEqual((self.root / "outputs").read_text(), "")

    def test_cache_mirror_excludes_local_settings_hooks_and_checkout_state(self):
        source = self.root / ".build/SourcePackages"
        repo = source / "repositories/example"
        lock = self.root / "App.xcworkspace/xcshareddata/swiftpm/Package.resolved"
        lock.parent.mkdir(parents=True)
        url = "https://github.com/example/package"
        lock.write_text(json.dumps({"pins": [{"location": url}]}))
        subprocess.run(["git", "init", "-q", "--bare", repo], check=True, env=self.env)
        (repo / "packed-refs").touch()
        (repo / "config").write_text(f'[remote "origin"]\n url = {url}\n[http]\n extraHeader = private\n')
        (source / "workspace-state.json").touch()
        (repo / "refs").rename(self.root / "refs")
        with self.assertRaises(subprocess.CalledProcessError) as raised:
            self.cache_step("swiftpm", "save")
        self.assertIn("Unsafe or incomplete mirror", raised.exception.stderr)
        self.assertEqual((self.root / "outputs").read_text(), "")
        (self.root / "refs").rename(repo / "refs")
        shutil.rmtree(self.root / ".build/cache-swiftpm")
        pipe = repo / "objects/info/pipe"
        pipe.parent.mkdir(parents=True, exist_ok=True)
        os.mkfifo(pipe)
        with self.assertRaises(subprocess.CalledProcessError) as raised:
            self.cache_step("swiftpm", "save")
        self.assertIn("Unexpected cache entry", raised.exception.stderr)
        self.assertEqual((self.root / "outputs").read_text(), "")
        pipe.unlink()
        shutil.rmtree(self.root / ".build/cache-swiftpm")
        self.assertEqual(self.cache_step("swiftpm", "save"), ("", "eligible=true\n"))
        cached = self.root / ".build/cache-swiftpm/files/example"
        self.assertEqual({p.name for p in cached.iterdir()}, {"HEAD", "packed-refs", "refs", "objects", "config"})
        self.assertNotIn("private", (cached / "config").read_text())
        shutil.rmtree(source)
        self.cache_step("swiftpm", "restore", key="another")
        self.assertFalse(repo.exists())
        # Git needs refs even when packed-refs holds all branch and tag data.
        shutil.copytree(cached / "refs", self.root / "saved-refs")
        shutil.rmtree(cached / "refs")
        self.cache_step("swiftpm", "restore")
        self.assertFalse(repo.exists(), "missing refs directory promoted")
        shutil.copytree(self.root / "saved-refs", cached / "refs")
        self.cache_step("swiftpm", "restore")
        self.assertTrue((repo / "HEAD").is_file())
        self.assertFalse((source / "workspace-state.json").exists())

    def test_cache_payload_rejects_damage_partial_matches_and_links(self):
        def execute(mode, hit="true"):
            return self.cache_step("mint", mode, hit)

        target = self.root / ".tools/mint"
        stage = self.root / ".build/cache-mint"
        stage.parent.mkdir()
        execute("restore", "")
        self.assertFalse(target.exists())
        (target / "version").mkdir(parents=True)
        (target / "version/mint").write_text("tool")
        self.assertEqual(execute("save"), ("", "eligible=true\n"))
        shutil.rmtree(target)
        execute("restore")
        self.assertEqual((target / "version/mint").read_text(), "tool")
        shutil.rmtree(stage)
        self.assertEqual(execute("save"), ("", "eligible=true\n"))
        shutil.rmtree(target)
        item = stage / "files/version/mint"
        item.write_text("damaged")
        execute("restore")
        self.assertFalse(target.exists())
        item.unlink()
        item.symlink_to(ROOT / "Makefile")
        execute("restore")
        self.assertFalse(target.exists())
        item.unlink()
        item.write_text("tool")
        execute("restore", "false")
        self.assertFalse(target.exists())
        self.assertFalse(stage.exists())

    def device(self, name=NAME, udid=UDID, available=True):
        return {"name": name, "udid": udid, "isAvailable": available, "state": "Shutdown"}

    def destination(self, name=NAME, udid=UDID):
        return f"{{ platform:iOS Simulator, arch:arm64, id:{udid}, OS:27.2, name:{name} }}"

    def write_inventory(self):
        (self.root / "devices.json").write_text(json.dumps(self.devices))
        (self.root / "runtimes.json").write_text(json.dumps(self.runtimes))
        (self.root / "destinations.txt").write_text("\n".join(self.destinations))

    def verify(self, expected="", destination=NAME, execute=False, flags=(), actions=("test",)):
        self.write_inventory()
        command = ["bash", str(ROOT / "Scripts/verify-xcode-27.3-destination.sh"), destination, expected]
        if execute:
            command += ["--", "xcodebuild", *flags, "-workspace", "App.xcworkspace", "-scheme", "App", *actions]
        return subprocess.run(command, env=self.env, cwd=ROOT, text=True, capture_output=True)

    def executions(self):
        path = self.root / "executed.jsonl"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def assert_rejected(self, **kwargs):
        result = self.verify(**kwargs)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.executions(), [])

    def test_exact_valid_device_returns_verified_udid(self):
        result = self.verify()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.splitlines()[-1], UDID)
        self.assertIn(f"simulator_udid={UDID}", (self.root / "outputs").read_text())

    def test_similar_name_suffix_is_rejected(self):
        self.devices["devices"][RUNTIME] = [self.device(name="iPhone 17 Pro")]
        self.destinations = [self.destination(name="iPhone 17 Pro")]
        self.assert_rejected()

    def test_similar_name_prefix_is_rejected(self):
        self.devices["devices"][RUNTIME] = [self.device(name="Test iPhone 17")]
        self.destinations = [self.destination(name="Test iPhone 17")]
        self.assert_rejected()

    def test_exact_name_under_wrong_runtime_is_rejected(self):
        self.devices["devices"] = {"com.apple.CoreSimulator.SimRuntime.iOS-27-1": [self.device()]}
        self.assert_rejected()

    def test_wrong_runtime_build_is_rejected(self):
        self.runtimes["runtimes"][0]["buildversion"] = "24B9999"
        self.assert_rejected()

    def test_unavailable_device_is_rejected(self):
        self.devices["devices"][RUNTIME][0]["isAvailable"] = False
        self.assert_rejected()

    def test_ambiguous_exact_names_are_rejected(self):
        self.devices["devices"][RUNTIME].append(self.device(udid=OTHER_UDID))
        self.destinations.append(self.destination(udid=OTHER_UDID))
        self.assert_rejected()

    def test_explicit_udid_disambiguates_exact_names(self):
        self.devices["devices"][RUNTIME].append(self.device(udid=OTHER_UDID))
        self.destinations.append(self.destination(udid=OTHER_UDID))
        result = self.verify(expected=OTHER_UDID)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.splitlines()[-1], OTHER_UDID)

    def test_explicit_mismatching_udid_is_rejected(self):
        self.assert_rejected(expected=OTHER_UDID)

    def test_device_absent_from_scheme_destinations_is_rejected(self):
        self.destinations = [self.destination(udid=OTHER_UDID)]
        self.assert_rejected()

    def test_ineligible_destination_is_rejected(self):
        self.destinations = []
        (self.root / "ineligible.txt").write_text(self.destination())
        self.assert_rejected()

    def test_bracketed_macos_variant_does_not_hide_valid_simulator(self):
        self.destinations.insert(0, "{ platform:macOS, arch:arm64, "
                                 "variant:Designed for [iPad,iPhone], "
                                 "id:00006040-000A298921A0801C, name:My Mac }")
        result = self.verify(expected=UDID, execute=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        executed, = self.executions()
        self.assertEqual(executed[executed.index("-destination") + 1],
                         "platform=iOS Simulator,id=11111111-1111-4111-8111-111111111111")

    def test_unbalanced_destination_brackets_are_rejected(self):
        for variant in ("Designed for [iPad,iPhone", "Designed for iPad,iPhone]"):
            with self.subTest(variant=variant):
                self.destinations = [f"{{ platform:macOS, variant:{variant}, name:My Mac }}",
                                     self.destination()]
                self.assert_rejected(execute=True)

    def test_malformed_destination_field_is_rejected(self):
        self.destinations.insert(0, "{ platform:macOS, invalid field, name:My Mac }")
        self.assert_rejected(execute=True)

    def test_duplicate_destination_field_is_rejected(self):
        self.destinations.insert(0, "{ platform:macOS, name:My Mac, name:Other Mac }")
        self.assert_rejected(execute=True)

    def test_unsupported_destination_is_rejected(self):
        self.assert_rejected(destination="platform=macOS,name=iPhone 17,OS=27.2")

    def test_verified_device_unavailable_before_execution_is_rejected(self):
        (self.root / "devices-after.json").write_text(json.dumps({"devices": {RUNTIME: [self.device(available=False)]}}))
        self.assert_rejected(expected=UDID, execute=True)

    def test_verified_udid_reaches_actual_xcodebuild_arguments(self):
        result = self.verify(expected=UDID, execute=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        executed, = self.executions()
        self.assertEqual(executed[executed.index("-destination") + 1],
                         "platform=iOS Simulator,id=11111111-1111-4111-8111-111111111111")

    def test_normalized_flags_match_the_execution_log(self):
        macro = "-skipMacroValidation"
        plugin = "-skipPackagePluginValidation"
        for flags in ((), (macro,), (plugin,), (macro, plugin, macro, plugin)):
            with self.subTest(flags=flags):
                result = self.verify(execute=True, flags=flags, actions=("test", "-quiet"))
                self.assertEqual(result.returncode, 0, result.stderr)
                args = self.executions()[-1]
                self.assertEqual(args.count(macro), 1)
                self.assertEqual(args.count(plugin), int(plugin in flags))
                logged, = [line for line in result.stderr.splitlines() if line.startswith("Executing: ")]
                self.assertEqual(shlex.split(logged[len("Executing: "):]), ["xcodebuild", *args])

    def test_combined_default_and_inspection_commands(self):
        for actions, expected in [((), 1), (("clean", "build"), 1),
                                  (("build", "-showBuildTimingSummary"), 1),
                                  (("-derivedDataPath", "archive"), 1),
                                  (("-derivedDataPath", "build", "clean"), 0), (("build-for-testing",), 1),
                                  (("test-without-building",), 1), (("clean",), 0),
                                  (("-showBuildSettings",), 0), (("test", "-enumerate-tests"), 1),
                                  (("test-without-building", "-enumerate-tests",
                                    "-test-enumeration-output-path", "summary"), 0),
                                  (("test-without-building", "-enumerate-tests",
                                    "-test-enumeration-output-path", "test"), 0)]:
            with self.subTest(actions=actions):
                result = self.verify(execute=True, actions=actions)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.executions()[-1].count("-skipMacroValidation"), expected)

    def test_enumeration_preserves_flag_shaped_output_filenames(self):
        for filename in ("-skipMacroValidation", "-skipPackagePluginValidation"):
            with self.subTest(filename=filename):
                result = self.verify(execute=True, actions=("test", "-enumerate-tests",
                                                            "-test-enumeration-output-path", filename))
                self.assertEqual(result.returncode, 0, result.stderr)
                args = self.executions()[-1]
                self.assertEqual(args[-2:], ["-test-enumeration-output-path", filename])
                self.assertEqual(args[:-2].count("-skipMacroValidation"), 1)
                self.assertNotIn("-skipPackagePluginValidation", args[:-2])

    def test_building_enumeration_records_the_effective_command(self):
        self.env["TEST_EVIDENCE_COMMAND"] = "test"
        for flags in ((), ("-skipMacroValidation", "-skipMacroValidation",
                           "-skipPackagePluginValidation", "-skipPackagePluginValidation")):
            with self.subTest(flags=flags):
                directory = self.root / ("explicit-flags" if flags else "default-flags")
                directory.mkdir()
                subprocess.run(["python3", "-B", "Scripts/test_evidence.py", "start", "test", str(directory)],
                               cwd=ROOT, env=self.env, check=True)
                bundle = directory / "App.xcresult"
                result = self.verify(execute=True, flags=flags, actions=(
                    "-resultBundlePath", str(bundle), "-only-testing:AppTests", "test", "-enumerate-tests",
                ))
                self.assertEqual(result.returncode, 0, result.stderr)
                args = self.executions()[-1]
                self.assertEqual(args[-3:], ["-only-testing:AppTests", "test", "-enumerate-tests"])
                self.assertEqual(args.count("-skipMacroValidation"), 1)
                self.assertEqual(args.count("-skipPackagePluginValidation"), int(bool(flags)))
                logged, = [line.removeprefix("Executing: ") for line in result.stderr.splitlines()
                           if line.startswith("Executing: ")]
                launch = json.loads(bundle.with_suffix(".launch.json").read_text())
                self.assertEqual(launch["argv"], ["xcodebuild", *args])
                self.assertEqual(shlex.split(logged), launch["argv"])

    def test_make_binds_each_invocation_to_its_expected_destination(self):
        checkout = self.root / "checkout"
        checkout.mkdir()
        shutil.copy2(ROOT / "Makefile", checkout / "Makefile")
        (checkout / "Scripts").symlink_to(ROOT / "Scripts", target_is_directory=True)
        ipad_name = "iPad Pro 11-inch (M5)"
        for target in ("test", "test-snapshots"):
            with self.subTest(target=target):
                if target == "test":
                    ipad_udid = OTHER_UDID
                    self.devices = {"devices": {RUNTIME: [
                        self.device(name=NAME, udid=UDID),
                        self.device(name=ipad_name, udid=ipad_udid),
                    ]}}
                    self.destinations = [
                        self.destination(name=NAME, udid=UDID),
                        self.destination(name=ipad_name, udid=ipad_udid),
                    ]
                    expected_schemes = ["App", "App", "App", "BrowserTabOverviewUITests",
                                        "ApplicationFoundation-Package"]
                    expected_udids = [UDID, UDID, ipad_udid, UDID, UDID]
                else:
                    self.devices = {"devices": {RUNTIME: [self.device(name=ipad_name)]}}
                    self.destinations = [self.destination(name=ipad_name)]
                    expected_schemes = ["App", "ApplicationFoundation-Package"]
                    expected_udids = [UDID, UDID]
                self.write_inventory()
                (self.root / "executed.jsonl").unlink(missing_ok=True)
                evidence = self.root / ("retained-" + target)
                options = ("XCODEBUILD_OPTIONS=-skipPackagePluginValidation -skipPackagePluginValidation"
                           if target == "test-snapshots" else "XCODEBUILD_OPTIONS=-skipMacroValidation")
                result = subprocess.run([MAKE, target, options, f"XCODE_WRAPPER={self.wrapper}",
                                         f"TEST_RESULTS_DIRECTORY={evidence}",
                                         f"VERIFIED_SIMULATOR_UDID={UDID}", f"PATH={self.env['PATH']}"],
                                        cwd=checkout, env=self.env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                commands = self.executions()
                for args in commands:
                    self.assertEqual(args.count("-skipMacroValidation"), 1)
                    self.assertEqual(args.count("-skipPackagePluginValidation"), int(target == "test-snapshots"))
                    if "-resultBundlePath" in args:
                        bundle = Path(args[args.index("-resultBundlePath") + 1])
                        launch = json.loads(bundle.with_suffix(".launch.json").read_text())
                        self.assertEqual(launch["argv"], ["xcodebuild", *args])
                check = (["bash", "Scripts/tests/test-evidence-retention.sh", str(evidence), UDID, ipad_udid]
                         if target == "test" else
                         ["python3", "-B", "Scripts/test_evidence.py", "retained", target, str(evidence), UDID])
                retained = subprocess.run(check, cwd=checkout, env=self.env, text=True, capture_output=True)
                self.assertEqual(retained.returncode, 0, retained.stdout + retained.stderr)
                self.assertEqual([args[args.index("-scheme") + 1] for args in commands],
                                 expected_schemes)
                self.assertEqual([args[args.index("-destination") + 1].rsplit("=", 1)[-1]
                                  for args in commands], expected_udids)
                if target == "test":
                    self.assertEqual([command[-1] for command in commands],
                                     ["build-for-testing", "test-without-building", "test-without-building",
                                      "test", "test"])
                    app_builds = [args[args.index("-derivedDataPath") + 1]
                                  for args in (commands[0], commands[1], commands[2])]
                    self.assertEqual(len(set(app_builds)), 1)
                    self.assertFalse(any(arg.startswith(("-skip-testing:", "-only-testing:"))
                                         for arg in commands[0]))
                    self.assertIn(
                        "-only-testing:AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/"
                        "nativeConcealmentRetiresViewerToken(_:)",
                        commands[2],
                    )
                    self.assertIn(
                        "-only-testing:AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/"
                        "nativeConcealmentOccludesLoadedViewer(_:_:)",
                        commands[2],
                    )
                    viewer_suite = "-only-testing:BrowserTabOverviewUITests/BrowserTabOverviewScrollUITests/"
                    self.assertEqual(
                        [arg for arg in commands[3] if arg.startswith("-only-testing:")],
                        [
                            viewer_suite + "testMediaViewerNativeGesturesAndChrome",
                            viewer_suite + "testGridPreferenceAlertWaitsForViewerDismissal",
                        ],
                    )
                    missing_viewer = subprocess.run(
                        [MAKE, target, f"XCODE_WRAPPER={self.wrapper}",
                         f"VERIFIED_SIMULATOR_UDID={UDID}", f"PATH={self.env['PATH']}"],
                        cwd=checkout, env=dict(self.env, SCENARIO="missing-viewer-case"),
                        text=True, capture_output=True,
                    )
                    self.assertNotEqual(missing_viewer.returncode, 0)
                    self.assertIn("expected 14 distinct passing cases", missing_viewer.stderr)


    def test_make_retains_independent_results_before_package_failure(self):
        checkout = self.root / "checkout"
        checkout.mkdir()
        shutil.copy2(ROOT / "Makefile", checkout / "Makefile")
        (checkout / "Scripts").symlink_to(ROOT / "Scripts", target_is_directory=True)
        evidence = self.root / "evidence"
        command = [MAKE, "test", f"XCODE_WRAPPER={self.wrapper}", f"PATH={self.env['PATH']}",
                   f"VERIFIED_SIMULATOR_UDID={UDID}", f"VERIFIED_IPAD_SIMULATOR_UDID={OTHER_UDID}"]

        # A missing iPad must stop admission before even the iPhone build.
        self.write_inventory()
        rejected = subprocess.run(command, cwd=checkout, env=self.env, text=True, capture_output=True)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertEqual(self.executions(), [])

        ipad = "iPad Pro 11-inch (M5)"
        self.devices["devices"][RUNTIME].append(self.device(name=ipad, udid=OTHER_UDID))
        self.destinations.append(self.destination(name=ipad, udid=OTHER_UDID))
        self.write_inventory()
        failed = subprocess.run(
            [*command, f"TEST_RESULTS_DIRECTORY={evidence}"], cwd=checkout,
            env=dict(self.env, SCENARIO="package-xcode-failure"), text=True, capture_output=True,
        )
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("Simulated package test failure", failed.stderr)
        bundles = [Path(args[args.index("-resultBundlePath") + 1]) for args in self.executions()
                   if "-resultBundlePath" in args]
        self.assertEqual([bundle.stem for bundle in bundles],
                         ["App", "App-iPadPrivacy", "ViewerInteraction", "ApplicationFoundation"])
        run, = evidence.glob("xcodebuild-test.*")
        for bundle in bundles:
            self.assertEqual(bundle.parent, run)
            self.assertTrue(bundle.is_dir())
        for bundle in bundles[:-1]:
            receipt = json.loads(bundle.with_suffix(".validated.json").read_text())
            self.assertIn(bundle.name, receipt)
            self.assertTrue(all((run / name).exists() for name in receipt))
        self.assertFalse(bundles[-1].with_suffix(".validated.json").exists())

    def test_make_leaves_callers_ci_evidence_directory_empty(self):
        caller = self.root / "real-job-evidence"
        caller.mkdir()
        with patch.dict(os.environ, TEST_RESULTS_DIRECTORY=str(caller), GITHUB_ACTIONS="true",
                        GITHUB_SHA="a" * 40, GITHUB_RUN_ID="123", GITHUB_RUN_ATTEMPT="2", GITHUB_JOB="test",
                        GITHUB_OUTPUT=str(caller / "outputs"), MAKEFLAGS=f" -- TEST_RESULTS_DIRECTORY={caller}"):
            env = self.fixture_environment()
        checkout = self.root / "checkout"
        checkout.mkdir()
        shutil.copy2(ROOT / "Makefile", checkout / "Makefile")
        (checkout / "Scripts").symlink_to(ROOT / "Scripts", target_is_directory=True)
        ipad = "iPad Pro 11-inch (M5)"
        self.devices = {"devices": {RUNTIME: [self.device(name=ipad)]}}
        self.destinations = [self.destination(name=ipad)]
        self.write_inventory()
        result = subprocess.run([MAKE, "test-snapshots", f"XCODE_WRAPPER={self.wrapper}"],
                                cwd=checkout, env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(list(caller.iterdir()), [])

    def test_make_rejects_incomplete_required_selections(self):
        checkout = self.root / "selection-checkout"
        checkout.mkdir()
        shutil.copy2(ROOT / "Makefile", checkout / "Makefile")
        (checkout / "Scripts").symlink_to(ROOT / "Scripts", target_is_directory=True)
        ipad_name = "iPad Pro 11-inch (M5)"
        self.devices = {"devices": {RUNTIME: [
            self.device(name=NAME, udid=UDID),
            self.device(name=ipad_name, udid=OTHER_UDID),
        ]}}
        self.destinations = [
            self.destination(name=NAME, udid=UDID),
            self.destination(name=ipad_name, udid=OTHER_UDID),
        ]
        self.write_inventory()
        environments = (
            ("test", "duplicate-case"), ("test", "skip-layout"), ("test", "fail-retirement"),
            ("test", "missing-protection"), ("test", "duplicate-viewer-run"),
            ("test", "duplicate-privacy-run"), ("test", "nested-duplicate-viewer-run"),
            ("test", "nested-privacy-argument"), ("test", "missing-run-result"),
            ("test", "failed-nested-wrapper"),
            ("test", "missing-functional-hosted-method"), ("test", "missing-package-argument"),
            ("test", "missing-native-gesture"), ("test", "wrong-selection-device"),
            ("test", "wrong-selection-runtime"),
            ("test", "viewer-selection-command-failed"), ("test", "package-selection-command-failed"),
            ("test", "privacy-selection-command-failed"), ("test-snapshots", "missing-root-method"),
            ("test-snapshots", "missing-regular-ipad-image"),
            ("test-snapshots", "missing-comparison"), ("test-snapshots", "duplicate-comparison-phase"),
            ("test", "wrong-result-runtime"), ("test-snapshots", "inconsistent-summary-total"),
            ("test", "inconsistent-device-total"),
            ("test-snapshots", "duplicate-root-method"), ("test-snapshots", "missing-snapshot-family"),
            ("test-snapshots", "missing-snapshot-sibling"),
            ("test-snapshots", "unreadable-selection"), ("test-snapshots", "selection-command-failed"),
        )
        hosted_snapshot = "AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/rootPresentationSnapshotsCoverPrimaryShellStates()"
        required_stderr = {
            "missing-comparison": (
                f"missing comparison: {hosted_snapshot} [expired]",
                "missing comparison: MediaLibraryTests/MediaLibrarySnapshotTests/adaptiveLibraryGridSnapshots() [comparison]",
            ),
            "duplicate-comparison-phase": (
                f"missing comparison: {hosted_snapshot} [resumed]",
                f"unexpected or duplicated comparison: {hosted_snapshot} [authenticated]",
            ),
            "wrong-result-runtime": ("Test evidence invalid: App.xcresult: summary destination/runtime differs from launch",),
            "inconsistent-summary-total": ("summary totalTestCount: expected 47, found 3",),
            "inconsistent-device-total": ("device configuration passedTests: expected 101, found 89",),
        }
        for target, scenario in environments:
            with self.subTest(scenario=scenario):
                (self.root / "executed.jsonl").unlink(missing_ok=True)
                result = subprocess.run(
                    [MAKE, target, f"XCODE_WRAPPER={self.wrapper}",
                     f"PATH={self.env['PATH']}"],
                    cwd=checkout, env=dict(self.env, SCENARIO=scenario), text=True, capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                if scenario in required_stderr:
                    for message in required_stderr[scenario]:
                        self.assertIn(message, result.stderr)
                else:
                    diagnostic = {
                        "missing-functional-hosted-method": "missing required methods (1): AppHostedTests",
                        "missing-package-argument": "distinct passing cases for FoundationTestSupportTests/NativeSnapshotScaleTests/unsupportedScale",
                        "missing-native-gesture": "missing required methods (1): BrowserTabOverviewUITests",
                        "missing-snapshot-sibling": "missing required methods (1): AppFeatureTests/VaultFeatureViewSnapshotTests/authenticationLargePhone",
                    }.get(scenario, "fixture could not export selection" if scenario.endswith("command-failed")
                          else "Required test selection invalid")
                    self.assertIn(diagnostic, result.stdout + result.stderr)
                if target == "test-snapshots":
                    self.assertEqual(len(self.executions()), 2, result.stdout + result.stderr)

    def native_run(self, scenario="", scale="3", **overrides):
        checkout = self.root / "native-checkout"
        checkout.mkdir(exist_ok=True)
        shutil.copy2(ROOT / "Makefile", checkout / "Makefile")
        scripts = checkout / "Scripts"
        if not scripts.exists():
            scripts.symlink_to(ROOT / "Scripts", target_is_directory=True)
        self.write_inventory()
        self.env.update(SCENARIO=scenario, NATIVE_SNAPSHOT_QUALIFICATION="ambient",
                        NATIVE_SNAPSHOT_EXPECTED_SCALE="ambient", SNAPSHOT_TESTING_RECORD="all")
        command = [MAKE, "test-native-snapshots", f"XCODE_WRAPPER={self.wrapper}",
                   f"PATH={self.env['PATH']}", f"NATIVE_SNAPSHOT_EXPECTED_SCALE={scale}",
                   f"NATIVE_SNAPSHOT_BUILD_DIRECTORY={self.root / 'external build'}",
                   f"TEST_RESULTS_DIRECTORY={self.root / 'evidence'}",
                   f"SOURCE_PACKAGES_DIRECTORY={self.root / 'package cache'}"]
        command += [f"{key}={value}" for key, value in overrides.items()]
        return subprocess.run(command, cwd=checkout, env=self.env, text=True, capture_output=True)

    def test_native_recipe_validates_and_preserves_both_bundles(self):
        result = self.native_run()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        commands = self.executions()
        self.assertEqual(len(commands), 2)
        selectors = [next(arg for arg in args if arg.startswith("-only-testing:")) for args in commands]
        self.assertEqual(selectors, ["-only-testing:AppTests/RootSurfaceSnapshotTests",
                                    "-only-testing:AppHostedTests/AppHostedUITests/ScenePrivacyCoverTests/"
                                    "rootPresentationSnapshotsCoverPrimaryShellStates()"])
        for args in commands:
            self.assertEqual(args[args.index("-scheme") + 1], "App")
            self.assertEqual(args[args.index("-parallel-testing-enabled") + 1], "NO")
            self.assertEqual(args[args.index("-collect-test-diagnostics") + 1], "never")
            self.assertTrue(args[args.index("-derivedDataPath") + 1].startswith(str(self.root / "external build")))
            self.assertEqual(args[args.index("-clonedSourcePackagesDirPath") + 1], str(self.root / "package cache"))
        self.assertEqual(commands[0][commands[0].index("-derivedDataPath") + 1],
                         commands[1][commands[1].index("-derivedDataPath") + 1])
        environments = [json.loads(line) for line in (self.root / "environment.jsonl").read_text().splitlines()]
        for env in environments:
            for key in ("NATIVE_SNAPSHOT_QUALIFICATION", "NATIVE_SNAPSHOT_EXPECTED_SCALE", "SNAPSHOT_TESTING_RECORD"):
                self.assertNotIn(key, env)
            self.assertEqual(env["TEST_RUNNER_NATIVE_SNAPSHOT_QUALIFICATION"], "1")
            self.assertEqual(env["TEST_RUNNER_NATIVE_SNAPSHOT_EXPECTED_SCALE"], "3")
            self.assertEqual(env["TEST_RUNNER_SNAPSHOT_TESTING_RECORD"], "never")
        self.assertEqual(len(list((self.root / "evidence").glob("*/*.xcresult"))), 2)
        self.assertEqual(len(list((self.root / "evidence").glob("*/*-attachments/manifest.json"))), 2)
        retained = subprocess.run(["python3", "-B", "Scripts/test_evidence.py", "retained", "test-native-snapshots",
                                   str(self.root / "evidence"), UDID], cwd=self.root / "native-checkout",
                                  env=self.env, text=True, capture_output=True)
        self.assertEqual(retained.returncode, 0, retained.stdout + retained.stderr)

    def test_native_recipe_accepts_explicit_2x_destination(self):
        name = "iPad Pro 11-inch (M5)"
        self.devices = {"devices": {RUNTIME: [self.device(name=name)]}}
        self.destinations = [self.destination(name=name)]
        result = self.native_run(scale="2", NATIVE_SNAPSHOT_DESTINATION=f"platform=iOS Simulator,name={name},OS=27.2")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_native_recipe_keeps_wrapper_chatter_out_of_summary_json(self):
        self.wrapper.write_text('#!/usr/bin/env bash\n'
                                'printf "Verified simulator runtime: fixture\\n"\n'
                                'exec "$@"\n')
        result = self.native_run()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        evidence, = (self.root / "evidence").iterdir()
        for target, count in (("AppTests", 4), ("AppHostedTests", 1)):
            summary = json.loads((evidence / f"{target}-summary.json").read_text())
            self.assertEqual(summary["totalTestCount"], count)
            self.assertIn("Verified simulator runtime: fixture",
                          (evidence / f"{target}-summary.log").read_text())
        self.assertEqual(len(self.executions()), 2)

    def test_native_recipe_uses_suggested_name_for_opaque_exports(self):
        result = self.native_run("opaque-filenames")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_both_native_commands_require_their_own_method_export(self):
        for scenario, diagnostic in (
            ("missing-root-method", "compactPhoneSnapshot"),
            ("missing-hosted-snapshot-method", "rootPresentationSnapshotsCoverPrimaryShellStates"),
            ("native-root-selection-command-failed", "fixture could not export selection for AppTests"),
            ("native-hosted-selection-command-failed", "fixture could not export selection for AppHostedTests"),
        ):
            with self.subTest(scenario=scenario):
                (self.root / "executed.jsonl").unlink(missing_ok=True)
                result = self.native_run(scenario)
                output = result.stdout + result.stderr
                self.assertNotEqual(result.returncode, 0, output)
                self.assertIn(diagnostic, output)
                self.assertEqual(len(self.executions()), 2, output)

    def test_native_recipe_keeps_fresh_evidence_for_each_run(self):
        for _ in range(2):
            result = self.native_run()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(len(list((self.root / "evidence").glob("*/*.xcresult"))), 4)

    def test_native_recipe_checks_evidence_with_python_optimization_enabled(self):
        self.env["PYTHONOPTIMIZE"] = "1"
        result = self.native_run("validation")
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(len(self.executions()), 2)

    def test_native_recipe_retains_default_evidence_after_build_cleanup(self):
        result = self.native_run(TEST_RESULTS_DIRECTORY="")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        build = self.root / "external build"
        self.assertEqual(len(list((build / "TestResults").glob("*/*.xcresult"))), 2)
        self.assertEqual(list(build.glob("xcodebuild-native-snapshot.*")), [])

    def test_native_recipe_rejects_bad_evidence_and_attempts_both(self):
        for scenario in ("zero", "extra", "skipped", "failed", "missing-count", "bad-summary", "boolean-count", "scale", "reference",
                         "qualification", "expected", "record", "validation", "schema", "pid", "process",
                         "target", "capture", "missing", "duplicate", "attribution", "bad-json",
                         "missing-file", "bad-manifest", "no-manifest", "xcode-failure",
                         "missing-bundle", "summary-error", "export-error", "misattributed-comparison"):
            with self.subTest(scenario=scenario):
                (self.root / "executed.jsonl").unlink(missing_ok=True)
                result = self.native_run(scenario)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(len(self.executions()), 2, result.stdout + result.stderr)

    def test_native_recipe_rejects_unsupported_scale_before_execution(self):
        result = self.native_run(scale="4")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.executions(), [])


if __name__ == "__main__":
    unittest.main()
