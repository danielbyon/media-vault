#!/bin/bash
set -euo pipefail

configuration_directory="App/Configuration"
release_configuration="$configuration_directory/Release.xcconfig"
debug_configuration="$configuration_directory/Debug.xcconfig"

read_setting() {
  local key="$1"
  local file="$2"
  awk -F ' = ' -v expected_key="$key" '$1 == expected_key { print $2; exit }' "$file"
}

release_display_name=$(read_setting APP_DISPLAY_NAME "$release_configuration")
debug_display_name=$(read_setting APP_DISPLAY_NAME "$debug_configuration")
release_identifier=$(read_setting PRODUCT_BUNDLE_IDENTIFIER "$release_configuration")
debug_identifier=$(read_setting PRODUCT_BUNDLE_IDENTIFIER "$debug_configuration")
release_product_identifier=$(read_setting PRO_PRODUCT_IDENTIFIER "$release_configuration")
debug_product_identifier=$(read_setting PRO_PRODUCT_IDENTIFIER "$debug_configuration")

if [ -z "$release_display_name" ] || [ -z "$debug_display_name" ] \
  || [ -z "$release_identifier" ] || [ -z "$debug_identifier" ] \
  || [ -z "$release_product_identifier" ] || [ -z "$debug_product_identifier" ]; then
  printf '%s\n' "Release and Debug identity settings must be present." >&2
  exit 1
fi

if [ "$debug_display_name" != "$release_display_name Dev" ]; then
  printf '%s\n' "Debug display identity must append the internal suffix." >&2
  exit 1
fi

if [ "$debug_identifier" != "$release_identifier.dev" ]; then
  printf '%s\n' "Debug bundle identity must append the internal suffix." >&2
  exit 1
fi

if [ "$release_product_identifier" != "$release_identifier.pro" ]; then
  printf '%s\n' "Release Pro product identity must append the Pro suffix." >&2
  exit 1
fi

if [ "$debug_product_identifier" != "$debug_identifier.pro" ]; then
  printf '%s\n' "Debug Pro product identity must append the Pro suffix." >&2
  exit 1
fi

case "$release_identifier" in
  com.danielbyon.*) ;;
  *)
    printf '%s\n' "The release bundle identity must use the approved company namespace." >&2
    exit 1
    ;;
esac

if ! rg -q '<string>\$\(APP_DISPLAY_NAME\)</string>' App/Resources/Info.plist \
  || ! rg -q '<string>\$\(PRODUCT_BUNDLE_IDENTIFIER\)</string>' App/Resources/Info.plist \
  || ! rg -q -U '<key>PRO_PRODUCT_IDENTIFIER</key>\r?\n[[:space:]]*<string>\$\(PRO_PRODUCT_IDENTIFIER\)</string>' App/Resources/Info.plist; then
  printf '%s\n' "The application resource must consume identity through build settings." >&2
  exit 1
fi

# The published issue snapshot quotes the release identity. Verify its original
# bytes and location before excluding it from the text scan.
readonly review_archive="docs/issue-131-review/publication-evidence/live-issue-snapshot.json"
readonly review_sha256="543b85a9697db99ff6c8f96e3fae921ea1f768106b43158d82dcc3fd92b71bf4"
if [[ ! -f "$review_archive" || -L "$review_archive" ||
      "$(realpath "$review_archive")" != "$(pwd -P)/$review_archive" ]]; then
  printf 'Expected regular, non-symlink review archive at %s.\n' "$review_archive" >&2
  exit 1
fi
if ! printf '%s *%s\n' "$review_sha256" "$review_archive" | shasum -a 256 --check --status; then
  printf 'Review archive SHA-256 mismatch at %s.\n' "$review_archive" >&2
  exit 1
fi

assert_identity_isolated() {
  local value="$1"
  local description="$2"

  local matches
  local scan_status

  if matches=$(rg -n -i --hidden --fixed-strings -e "$value" . \
    --glob '!.git/**' \
    --glob '!.chatgpt/**' \
    --glob '!.codegraph/**' \
    --glob '!.serena/**' \
    --glob '!App/Configuration/**' \
    --glob '!App/Resources/**' \
    --glob "!/$review_archive" \
    --glob '!docs/design/icon-family/artwork/**' \
    --glob '!.build/**' \
    --glob '!.swiftpm/**'); then
    printf '%s\n' "$matches"
    printf '%s\n' "$description leaked outside the approved configuration/resource boundary." >&2
    exit 1
  else
    scan_status=$?
    if [ "$scan_status" -ne 1 ]; then
      printf '%s\n' "The identity isolation scan failed for $description." >&2
      exit 1
    fi
  fi
}

assert_identity_isolated "$release_display_name" "Release display identity"
assert_identity_isolated "$debug_display_name" "Debug display identity"
assert_identity_isolated "$release_identifier" "Release bundle identity"
assert_identity_isolated "$debug_identifier" "Debug bundle identity"
assert_identity_isolated "$release_product_identifier" "Release Pro product identity"
assert_identity_isolated "$debug_product_identifier" "Debug Pro product identity"

printf '%s\n' "Release and Debug identity isolation passed."
