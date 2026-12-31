#!/bin/bash
set -euo pipefail

die() { echo "$*" >&2; exit 1; }
for tool in git python3 xcrun cmp make; do
  command -v "$tool" >/dev/null || die "Missing required tool: $tool"
done
developer=$(./Scripts/select-xcode-27.3.sh)
DEVELOPER_DIR="$developer" xcrun swift-format --version

# Without this extension, --worktree silently writes the shared configuration.
[[ $(git config --local --bool --get extensions.worktreeConfig) == true ]] ||
  die "Enable extensions.worktreeConfig first. See docs/development/testing.md."
hooks=$(git rev-parse --show-toplevel)/.githooks
[[ -x "$hooks/pre-commit" ]] || die "Missing executable $hooks/pre-commit"
if configured=$(git config --get core.hooksPath); then
  [[ "$configured" == "$hooks" ]] || die "Preserve existing core.hooksPath ($configured). Integrate $hooks/pre-commit manually."
else
  for hook in "$(git rev-parse --git-path hooks)"/*; do
    [[ "$hook" == *.sample || ! -f "$hook" || ! -x "$hook" ]] ||
      die "Existing hook $hook would be hidden. Integrate $hooks/pre-commit manually."
  done
fi

if ! command -v git-format-staged >/dev/null; then
  command -v brew >/dev/null || die "Install Homebrew or provide git-format-staged on PATH."
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_UPGRADE=1 brew install git-format-staged
fi
git-format-staged --version
git config --worktree core.hooksPath "$hooks"
