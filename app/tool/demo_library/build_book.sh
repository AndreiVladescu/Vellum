#!/usr/bin/env bash
#
# One demo book: clones its Standard Ebooks source repository and builds the
# EPUB. Called by tool/demo_library.sh, never by hand.
#
#   build_book.sh <tool bin dir> <output dir> <repository url> <file name>
set -euo pipefail

bin=$1 out=$2 url=$3 file=$4
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "  build $file"
GIT_TERMINAL_PROMPT=0 git clone -q --depth 1 "$url.git" "$work/src"
mkdir "$work/out"
# The compatible EPUB, the one the site offers first. A book of many drawings
# (Through the Looking-Glass) takes far too long to convert; by then its
# "advanced" EPUB is done, and only lacks a cover the app can draw.
if timeout "${DEMO_BUILD_TIMEOUT:-180}" "$bin/se" build -o "$work/out" "$work/src" \
    > "$work/log" 2>&1; then
  built=$(find "$work/out" -name '*.epub' ! -name '*_advanced.epub' | head -1)
else
  advanced=$(find "$work/out" -name '*_advanced.epub' | head -1)
  [ -n "$advanced" ] || { echo "  $file failed:" >&2; tail -5 "$work/log" >&2; exit 1; }
  built=$work/fixed.epub
  "$bin/python" "$(dirname "$0")/jpeg_cover.py" "$advanced" "$built"
fi
unzip -tqq "$built" > /dev/null
cp "$built" "$out/$file.part"
mv "$out/$file.part" "$out/$file"
