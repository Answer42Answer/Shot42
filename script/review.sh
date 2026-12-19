#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
. script/compile.sh
compile_shot debug
app="$PWD/.build/Shot42 Review.app"
dir=$(mktemp -d "$PWD/.build/review-XXXXXX")
assemble_shot "$app"
sign_sparkle "$app" - --timestamp=none
plutil -replace CFBundleIdentifier -string studio.safeshot.review "$app/Contents/Info.plist"
plutil -remove CFBundleDocumentTypes "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "$dir"
open -n "$app" --env SHOT_REVIEW="$dir" --args --ui-review "$@"
for (( i=0; i<600; i++ )); do
  if [[ -f "$dir/request" ]]; then
    read -r id name < "$dir/request"
    [[ "$id" =~ ^[1-9][0-9]*$ && "$name" =~ ^[a-z-]+$ ]] || exit 2
    screencapture -x -o -l "$id" "$dir/$name.png"
    mv "$dir/request" "$dir/$name.id"
  fi
  if [[ -f "$dir/review.log" ]] && grep -Eq 'FAIL|DONE' "$dir/review.log"; then break; fi
  sleep 0.08
done
cat "$dir/review.log"
grep -q DONE "$dir/review.log"
