#!/usr/bin/env bash
# Exercise the artifact check on copies of the functional harness's validated bundles.
set -euo pipefail

fixture_parent=$1
primary=$2
ipad=$3
scratch=$(mktemp -d "${TMPDIR:-/tmp}/test-evidence.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cp -R "$fixture_parent" "$scratch/results"
runs=("$scratch/results"/xcodebuild-test.*)
run=${runs[0]}
check=(python3 -B Scripts/test_evidence.py retained test "$scratch/results" "$primary" --ipad-device "$ipad")

reject() {
  local message=$1
  shift
  if "$@" > "$scratch/rejection.log" 2>&1; then
    printf 'Accepted invalid retained evidence: %s\n' "$message" >&2
    exit 1
  fi
  if ! grep -Fq -- "$message" "$scratch/rejection.log"; then
    cat "$scratch/rejection.log" >&2
    exit 1
  fi
}

"${check[@]}"
object="$run/App.xcresult/Data/test-object"
mv "$object" "$scratch/saved-object"
reject "retained files differ" "${check[@]}"
mv "$scratch/saved-object" "$object"
cp "$object" "$scratch/saved-object"
printf 'changed payload' > "$object"
reject "retained files differ" "${check[@]}"
mv "$scratch/saved-object" "$object"

cp -R "$run/App.xcresult" "$run/ViewerInteraction.xcresult"
reject "unexpected result bundle(s): ['ViewerInteraction']" "${check[@]}"
rm -rf -- "$run/ViewerInteraction.xcresult"
mv "$run/App-iPadPrivacy.xcresult" "$scratch/ipad-privacy"
reject "missing required result bundle(s): ['App-iPadPrivacy']" "${check[@]}"
mv "$scratch/ipad-privacy" "$run/App-iPadPrivacy.xcresult"
mv "$run/App.xcresult.selection.json" "$scratch/selection"
reject "App.xcresult.selection.json" "${check[@]}"
mv "$scratch/selection" "$run/App.xcresult.selection.json"

mv "$run/App.result.json" "$scratch/original-receipt"
cp "$run/App-iPadPrivacy.result.json" "$run/App.result.json"
reject "result does not belong" "${check[@]}"
mv "$scratch/original-receipt" "$run/App.result.json"
mkdir "$scratch/results/unattributed"
reject "expected one invocation" "${check[@]}"
rmdir "$scratch/results/unattributed"
reject "wrong job destination" python3 -B Scripts/test_evidence.py retained test "$scratch/results" "$primary" --ipad-device 33333333-3333-4333-8333-333333333333
reject "another command or job" env GITHUB_RUN_ATTEMPT=unrelated "${check[@]}"
reject "workflow candidate" env GITHUB_ACTIONS=true GITHUB_SHA=unrelated "${check[@]}"
"${check[@]}"
