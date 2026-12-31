"""Run Xcode's formatter over first-party Swift files selected by Git."""

import glob
import os
from pathlib import Path
import shlex
import subprocess
import sys


# Xcode 27.3 can leave spacing and trailing commas for subsequent passes.
# BrowserChromeView needs three passes to settle with the repository configuration.
FORMAT_PASSES = 3
EXCLUDED = {
    ".build", ".swiftpm", ".tools", ".cache", "build", "deriveddata",
    "generated", "vendor", "vendored", "thirdparty", "third-party",
    "pods", "carthage", "sourcepackages", "node_modules",
    "browsertaboverviewuitests", "browsertaboverviewuitesthost",
}


def included(path):
    return (
        path != Path("AppHostedTests/AppHostedUITests.swift")
        and not path.name.lower().endswith(".generated.swift")
        and EXCLUDED.isdisjoint(part.lower() for part in path.parts[:-1])
    )


def run(*args):
    result = subprocess.run(args)
    if result.returncode:
        sys.exit(result.returncode)


def main(mode):
    os.environ["DEVELOPER_DIR"] = subprocess.check_output(
        ["./Scripts/select-xcode-27.3.sh"], text=True
    ).strip()
    command = ["git", "ls-files"]
    if mode == "staged":
        command = ["git", "diff", "--cached", "--no-renames", "--diff-filter=AM", "--name-only"]
    names = subprocess.check_output([*command, "-z", "--", "*.swift"])
    paths = [Path(os.fsdecode(name)) for name in names.split(b"\0") if name]
    files = [path for path in paths if included(path)]
    if mode == "staged":
        if not files:
            return
        # git-format-staged matches patterns against Git's quoted diff-index output.
        for path in files:
            name = str(path)
            if not name.isascii() or not name.isprintable() or '"' in name or "\\" in name or name.startswith("!"):
                sys.exit(f"Cannot safely format this staged Swift path: {name!r}. Rename it before committing.")
        patterns = [glob.escape(str(path)) for path in files]
        # Apply one patch to the working copy, even when the blob needs multiple passes.
        formatter = "xcrun swift-format format --configuration .swift-format -"
        pipeline = " | ".join([formatter] * FORMAT_PASSES)
        run("git-format-staged", "--formatter", "bash -o pipefail -c " + shlex.quote(pipeline),
            "--", *patterns)
        run("git-format-staged", "--no-write", "--formatter",
            "xcrun swift-format lint --strict --configuration .swift-format - >&2", "--", *patterns)
        return

    if not files:
        sys.exit("No tracked first-party Swift sources found.")
    for path in files:
        if path.is_symlink() or not path.is_file():
            sys.exit(f"Expected a regular Swift file at {path}. Stage deletions before running {mode}.")
    flag = "--strict" if mode == "lint" else "--in-place"
    for _ in range(FORMAT_PASSES if mode == "format" else 1):
        run("xcrun", "swift-format", mode, flag, "--parallel", "--configuration", ".swift-format",
            *[f"./{path}" for path in files])


if __name__ == "__main__":
    main(sys.argv[1])
