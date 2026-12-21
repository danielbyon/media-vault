#!/usr/bin/env python3
"""Require xcrun's Swift executable to belong to the selected Xcode."""

from pathlib import Path
import sys


def main() -> int:
    if len(sys.argv) != 3:
        print("Usage: verify-xcode-swift-path.py <developer-directory> <swift-path>", file=sys.stderr)
        return 2

    developer_directory = Path(sys.argv[1])
    swift_path = Path(sys.argv[2])
    try:
        developer_directory = developer_directory.resolve(strict=True)
        expected_swift = (developer_directory / "Toolchains/XcodeDefault.xctoolchain/usr/bin/swift").resolve(
            strict=True
        )
        selected_swift = swift_path.resolve(strict=True)
    except (OSError, RuntimeError) as error:
        print(f"Unable to resolve Xcode Swift paths: {error}", file=sys.stderr)
        return 1

    if not expected_swift.is_file() or not selected_swift.is_file():
        print("The expected and selected Swift paths must be files.", file=sys.stderr)
        return 1
    if selected_swift != expected_swift:
        print(f"Selected Swift resolves outside the selected Xcode: {selected_swift}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
