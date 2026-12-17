#!/usr/bin/env bash
set -euo pipefail

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  printf '%s\n' 'DEVELOPER_DIR is not set; invoke this check through with-xcode-27.2.sh.' >&2
  exit 1
fi

# Keep diagnostics on stderr so the last stdout line is the resolved UDID.
printf 'Runner image: OS=%s version=%s\n' "${ImageOS:-unknown}" "${ImageVersion:-unknown}" >&2
printf 'Source revision: %s\n' "${GITHUB_SHA:-local}" >&2
printf 'Developer directory: %s\n' "$DEVELOPER_DIR" >&2
xcode_version=$(xcodebuild -version)
swift_version=$(swift --version 2>&1)
printf '%s\n' "$xcode_version" "$swift_version" >&2
printf 'xcrun executable: %s\n' "$(command -v xcrun)" >&2
printf 'xcrun selected Swift: %s\n' "$(xcrun --find swift)" >&2

toolchain_id=$(printf '%s\n' "$xcode_version" "$swift_version" | shasum -a 256 | cut -d ' ' -f 1)
printf 'Toolchain cache id: %s\n' "$toolchain_id" >&2
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'id=%s\n' "$toolchain_id" >> "$GITHUB_OUTPUT"
fi

# Xcode resolves dependencies even for -showdestinations. CI needs the keys first.
if [[ "$1" == --cache-identity ]]; then
  [[ "$xcode_version" == $'Xcode 27.2\nBuild version 27B52' && "$swift_version" == *"Apple Swift version "* ]] || exit 1
  lockfiles=(
    App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
    App.xcworkspace/xcshareddata/swiftpm/Package.resolved
    Packages/ApplicationFoundation/Package.resolved
  )
  for file in "${lockfiles[@]}" Scripts/swift-tools.lock; do
    [[ -f "$file" && -s "$file" && ! -L "$file" ]] || { echo "Missing or invalid lock: $file" >&2; exit 1; }
  done
  packages=$(shasum -a 256 "${lockfiles[@]}" | shasum -a 256 | cut -d ' ' -f 1)
  tools=$(shasum -a 256 Scripts/swift-tools.lock | cut -d ' ' -f 1)
  platform="$RUNNER_OS-$RUNNER_ARCH-$toolchain_id"
  printf 'swiftpm=swiftpm-v2-%s-%s\nmint=mint-v2-%s-%s\n' "$platform" "$packages" "$platform" "$tools" >> "$GITHUB_OUTPUT"
  exit 0
fi

script_directory=$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)
exec python3 -B "$script_directory/resolve-xcode-27.2-destination.py" "$@"
