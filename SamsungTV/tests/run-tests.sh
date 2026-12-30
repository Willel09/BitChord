#!/bin/sh
# Runs every BitChord TV test: JS logic (JavaScriptCore), config/package checks and the companion (Python).
set -eu
cd "$(dirname "$0")/.."

JSC="${JSC:-}"
if [ -z "$JSC" ]; then
  for c in /System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc \
           /System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc \
           "$(command -v jsc 2>/dev/null || true)"; do
    if [ -n "$c" ] && [ -x "$c" ]; then JSC="$c"; break; fi
  done
fi

echo "== TV app logic (JavaScriptCore)"
if [ -n "$JSC" ]; then
  "$JSC" tests/js/main.js
  "$JSC" tests/js/features.js
  "$JSC" tests/js/media.js
else
  echo "jsc not found; set JSC=/path/to/jsc" >&2
  exit 1
fi

echo
echo "== Config, package and companion (Python)"
python3 -I -m unittest discover -s tests -p 'test_*.py' -v
