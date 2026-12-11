#!/usr/bin/env bash
# Export from the result bundle inside the selected Xcode environment. Keep any
# readable report when another export fails so failed runs still have diagnostics.
set -u

command=$1
bundle=$2
scale=${3:-}
prefix=${bundle%.xcresult}
status=0

if [[ ! -d "$bundle" ]]; then
  printf 'Missing test result bundle: %s\n' "$bundle" >&2
  exit 1
fi
xcrun xcresulttool get test-results summary --path "$bundle" --compact > "$prefix-summary.json" || status=1
xcrun xcresulttool get test-results tests --path "$bundle" --compact > "$bundle.selection.json" || status=1
if [[ "$command" != test ]]; then
  xcrun xcresulttool export attachments --path "$bundle" --output-path "$prefix-attachments" \
    > "$prefix-export.log" 2>&1 || status=1
  cat "$prefix-export.log"
fi
if [[ "$command" == test-native-snapshots ]]; then
  python3 -c "$NATIVE_SNAPSHOT_VALIDATE" "$prefix-summary.json" "$prefix-attachments" "$scale" "${prefix##*/}" \
    > "$prefix-validation.log" 2>&1 || status=1
  cat "$prefix-validation.log"
fi
exit "$status"
