#!/usr/bin/env bash
set -euo pipefail

for developer in "$(xcode-select -p)" /Applications/Xcode*.app/Contents/Developer; do
  if ! sdk=$(DEVELOPER_DIR="$developer" xcrun --sdk iphoneos --show-sdk-version 2>/dev/null); then
    continue
  fi
  if python3 -c 'import sys; sys.exit(tuple(map(int,sys.argv[1].split("."))) < (18,0))' "$sdk"; then
    echo "DEVELOPER_DIR=$developer" >> "$GITHUB_ENV"
    echo "Selected $developer (iOS SDK $sdk)"
    exit 0
  fi
done
echo 'No installed Xcode provides iOS SDK 18.0 or newer (required to weak-link Translation while targeting iOS 17.0).' >&2
exit 1
