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
  printf 'Expected rejection observed: %s\n' "$message"
}

"${check[@]}"
object=$(find "$run/App.xcresult" -type f ! -name Info.plist -print -quit)
if [[ -z "$object" ]]; then
  echo "expected a regular retained XCResult file" >&2
  exit 1
fi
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
candidate="$scratch/without-one-required-method"
fixture_run=$(find "$fixture_parent" -mindepth 1 -maxdepth 1 -type d -name 'xcodebuild-test.*' -print -quit)
if [[ -z "$fixture_run" ]]; then
  echo "expected one retained fixture invocation" >&2
  exit 1
fi

while IFS='|' read -r bundle test_bundle suite method; do
  [[ -n "$bundle" ]] || continue
  rm -rf -- "$candidate"
  cp -R "$fixture_parent" "$candidate"
  candidate_run=$(find "$candidate" -mindepth 1 -maxdepth 1 -type d -name 'xcodebuild-test.*' -print -quit)
  if [[ -z "$candidate_run" ]]; then
    echo "expected one retained candidate invocation" >&2
    exit 1
  fi

  selection="$candidate_run/$bundle.xcresult.selection.json"
  validated="$candidate_run/$bundle.validated.json"
  cp "$fixture_run/$bundle.xcresult.selection.json" "$selection"
  cp "$fixture_run/$bundle.validated.json" "$validated"
  python3 -B - "$candidate_run" "$bundle" "$suite" "$method" <<'PY'
import json
from pathlib import Path
import sys

invocation = Path(sys.argv[1])
bundle_name, suite, method = sys.argv[2:]
selection = invocation / f"{bundle_name}.xcresult.selection.json"
tree = json.loads(selection.read_text())
target = f"{suite}/{method}"
removed = False

def remove_method(node):
    global removed
    children = node.get("children", [])
    for index, child in enumerate(children):
        if child.get("nodeType") == "Test Case" and child.get("nodeIdentifier") == target:
            children.pop(index)
            removed = True
            return
        remove_method(child)
        if removed:
            return

for node in tree.get("testNodes", []):
    remove_method(node)
if not removed:
    raise SystemExit(f"did not find named selector in complete {bundle_name} result: {target}")
selection.write_text(json.dumps(tree, indent=2) + "\n")

sys.path.insert(0, "Scripts")
import test_evidence

bundle = invocation / f"{bundle_name}.xcresult"
validated = bundle.with_suffix(".validated.json")
validated.write_text(json.dumps(test_evidence.outputs(bundle, "test"), indent=2, sort_keys=True) + "\n")
PY
  reject "missing required methods (1): $test_bundle/$suite/$method" \
    python3 -B Scripts/test_evidence.py retained test "$candidate" "$primary" --ipad-device "$ipad"
done <<'CASES'
App|AppHostedTests|AppHostedUITests/ViewerInteractionTests|`a failed preference save stays queued until the visible Viewer closes`()
App|AppHostedTests|AppHostedUITests/ViewerInteractionTests|`mounted page identity and interrupted dismissal return to the same Viewer geometry`()
App|AppHostedTests|AppHostedUITests/ViewerInteractionTests|`mounted Viewer controls preserve selected asset and command identity`()
ApplicationFoundation|AppFeatureTests|AuthenticatedCollectionTests|`collection submissions reject stale authority and duplicates while saving`()
ApplicationFoundation|AppFeatureTests|AuthenticatedCollectionTests|collectionFixtureKeepsProjectionAndRevisionInSync()
ApplicationFoundation|AppFeatureTests|AuthenticatedCollectionTests|`viewer organization commands preserve the five action history`()
ApplicationFoundation|AppFeatureTests|AuthenticatedCollectionTests|`writer drift reloads before a collection command can apply`()
ApplicationFoundation|AppFeatureTests|VaultShellFeatureTests|`a panel callback cannot submit after the same viewer opens its next panel`()
ApplicationFoundation|MediaLibraryTests|MediaGridPreferencesFeedbackTests|`an old OK callback cannot acknowledge a replacement session`()
ApplicationFoundation|MediaLibraryTests|MediaGridPreferencesFeedbackTests|`one displayed OK acknowledges the sole warning once`()
ApplicationFoundation|MediaLibraryTests|MediaGridPreferencesFeedbackTests|`only the displayed OK acknowledges its keyed warning`()
ApplicationFoundation|AppFeatureTests|AuthenticatedCollectionTests|roadTripRemovalFollowsLiveRevision()
ApplicationFoundation|AppFeatureTests|VaultShellFeatureTests|removeRequiresCurrentPanelAndVisibleViewer()
App|AppHostedTests|AppHostedUITests/ViewerInteractionTests|authenticatedAlbumRemovalRefreshesAttachedViewer()
CASES

"${check[@]}"
