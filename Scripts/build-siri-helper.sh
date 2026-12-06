#!/bin/bash
set -euo pipefail

if [[ $# != 3 ]]; then
    echo "Usage: $0 /path/to/output.app signing-identity bundle-identifier" >&2
    exit 2
fi

output=$1
signing_identity=$2
bundle_identifier=$3
if [[ "$output" != /*.app || -e "$output" || -L "$output" || ! -d "$(dirname "$output")" ]]; then
    echo "Choose an unused absolute .app path in an existing directory." >&2
    exit 2
fi
if [[ ! "$bundle_identifier" =~ ^[A-Za-z0-9]+([.-][A-Za-z0-9]+)+$ ]]; then
    echo "Supply a valid bundle identifier for the helper." >&2
    exit 2
fi

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
staging=$(mktemp -d "$(dirname "$output")/.imcp-siri-helper.XXXXXX")
trap 'rm -rf "$staging"' EXIT
bundle="$staging/$(basename "$output")"

mkdir -p "$bundle/Contents/MacOS"
cp "$repo_dir/SiriHelper/Info.plist" "$bundle/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_identifier" "$bundle/Contents/Info.plist"
xcrun swiftc -module-cache-path "$staging/cache" "$repo_dir/SiriHelper/main.swift" \
    -o "$bundle/Contents/MacOS/iMCP Siri Helper"

codesign --sign "$signing_identity" --options runtime --timestamp=none "$bundle"
codesign --verify --strict "$bundle"
# Do not replace an existing installation if another build finished first.
mv -n "$bundle" "$(dirname "$output")/"
if [[ -e "$bundle" ]]; then
    echo "Another build already created $output." >&2
    exit 1
fi
printf 'Built %s\n' "$output"
