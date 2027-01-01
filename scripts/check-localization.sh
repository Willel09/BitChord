#!/bin/zsh
# The String Catalogs must be complete in Swedish.
#
#   scripts/ui-check.sh mac && scripts/ui-check.sh ios && scripts/check-localization.sh
#
# Fails on: a key without `sv`, a translation whose format placeholders differ
# from the key's, and a key the code uses that the catalogue does not have.
# The used keys are the ones the compiler extracted in ui-check.sh's builds, so
# build first: a string added since the last build is not seen.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
key=$(print -n "$root" | shasum | cut -c1-10)
exec python3 -I - "$root" "${1:-/tmp/bitchord-dd-$key}" <<'PY'
import glob, json, os, re, sys

root, derived = sys.argv[1:3]
catalogues = os.path.join(root, "AppleApp/Resources/Localization")
problems = []
SPEC = re.compile(r"%%|%(?:(\d+)\$)?[-+0#]*\d*(?:\.\d+)?(lld|llu|ld|lu|d|u|f|@)|\$\{\w+\}")


def placeholders(text):
    """(position, type) of every argument, plus the ${name} ones of App Shortcuts."""
    out, position = [], 0
    for match in SPEC.finditer(text):
        if match.group(0) == "%%":
            continue
        if match.group(0).startswith("$"):
            out.append((0, match.group(0)))
            continue
        position += 1
        out.append((int(match.group(1) or position), match.group(2)))
    return sorted(out)


def values(localization):
    """Every text of one language: plain, plural variants, substitutions."""
    substitutions = localization.get("substitutions", {})
    plain = localization.get("stringUnit")
    if plain:
        text = plain["value"]
        for name, sub in substitutions.items():
            text = text.replace(f"%#@{name}@", f"%{sub['argNum']}${sub['formatSpecifier']}")
            for form in sub["variations"]["plural"].values():
                if form["stringUnit"]["value"].count("%arg") != 1:
                    yield f"%#@{name}@ variant without %arg"
        yield text
    for form in localization.get("variations", {}).get("plural", {}).values():
        yield form["stringUnit"]["value"]
    if "stringSet" in localization:
        yield from localization["stringSet"]["values"]


keys = {}
for path in glob.glob(os.path.join(catalogues, "*.xcstrings")):
    table = os.path.basename(path)[: -len(".xcstrings")]
    strings = json.load(open(path, encoding="utf-8"))["strings"]
    keys[table] = set(strings)
    for name, entry in strings.items():
        if entry.get("shouldTranslate") is False or not name:
            continue
        localizations = entry.get("localizations", {})
        sv = list(values(localizations.get("sv", {})))
        if not sv:
            problems.append(f"{table}: no sv: {name!r}")
            continue
        # InfoPlist and App Shortcuts keys are identifiers; their English is the source.
        en = list(values(localizations.get("en", {})))
        source = en[-1] if en and table != "Localizable" else name
        for text in sv:
            if placeholders(text) != placeholders(source):
                problems.append(f"{table}: placeholders differ: {name!r} -> {text!r}")

data = glob.glob(os.path.join(derived, "Build/Intermediates.noindex/BitChord.build/**/*.stringsdata"), recursive=True)
if not data:
    sys.exit(f"check-localization: no build in {derived}; run scripts/ui-check.sh mac first")
used = {}
for path in data:
    extracted = json.load(open(path, encoding="utf-8"))
    source = extracted.get("source", "")
    if not os.path.isfile(source):
        continue
    for table, entries in extracted.get("tables", {}).items():
        for entry in entries:
            used.setdefault((table, entry["key"]), os.path.relpath(source, root))
for (table, name), source in sorted(used.items()):
    if name and name not in keys.get(table, set()):
        problems.append(f"{table}: not in the catalogue: {name!r} ({source})")

for line in problems[:60]:
    print(line)
total = sum(len(v) for v in keys.values())
print(f"check-localization: {total} keys, {len(used)} used in code, {len(problems)} problems")
sys.exit(1 if problems else 0)
PY
