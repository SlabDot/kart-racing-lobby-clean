#!/usr/bin/env bash
# Comment ratchet: every comment block of 3+ lines, worst file first.
#
# CLAUDE.md caps a comment at ONE line (two for a real trap). This finds where that is not true
# yet, the same way analyze.sh finds type errors: a number to hold, not a wall to fix at once.
#
#   scripts/comments.sh              the files you changed (vs HEAD)
#   scripts/comments.sh --all        everything under src/
#   scripts/comments.sh --summary    repo totals only
#   scripts/comments.sh <path...>    named files or folders
set -uo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-changed}"
case "$MODE" in
	--all)     mapfile -t FILES < <(find src -name "*.luau" -not -path "*/Packages/*" -not -path "*/_index/*") ;;
	--summary) mapfile -t FILES < <(find src -name "*.luau" -not -path "*/Packages/*" -not -path "*/_index/*") ;;
	changed)   mapfile -t FILES < <(git diff --name-only HEAD -- "*.luau"; git ls-files --others --exclude-standard -- "*.luau") ;;
	*)         mapfile -t FILES < <(for a in "$@"; do [[ -d "$a" ]] && find "$a" -name "*.luau" || echo "$a"; done) ;;
esac

[[ ${#FILES[@]} -eq 0 ]] && { echo "no .luau files to check"; exit 0; }

# Generated and vendored code is exempt: Blink output says so in its own header.
printf '%s\n' "${FILES[@]}" \
	| grep -v -e '/Net/Blink' -e '/Utilities/' -e '/Packages/' \
	| PYTHONIOENCODING=utf-8 python -c '
import sys
summary = "--summary" in sys.argv
rows, tb, tl = [], 0, 0
for path in (l.strip() for l in sys.stdin if l.strip()):
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        continue
    run = blocks = clines = longest = 0
    inblock = False
    for ln in lines:
        s = ln.strip()
        if inblock:
            if "]]" in s: inblock = False
            continue
        if s.startswith("--[["):
            inblock = "]]" not in s
            run = 0
            continue
        if s.startswith("--") and not s.startswith("--!"):
            run += 1
        else:
            if run >= 3: blocks += 1; clines += run; longest = max(longest, run)
            run = 0
    if run >= 3: blocks += 1; clines += run; longest = max(longest, run)
    tb += blocks; tl += clines
    if blocks: rows.append((clines, blocks, longest, len(lines), path))
rows.sort(reverse=True)
if not summary:
    print(" lines blocks longest   LOC  file")
    for c, b, lg, loc, f in rows:
        print(f"  {c:>4}   {b:>4}    {lg:>3} {loc:>5}  {f}")
    print()
print(f"{tb} comment blocks of 3+ lines, {tl} lines in them, across {len(rows)} files")
if rows and not summary:
    print("CLAUDE.md caps a comment at one line (two for a trap) — see \"Comments — write FEWER\".")
' "$MODE"
