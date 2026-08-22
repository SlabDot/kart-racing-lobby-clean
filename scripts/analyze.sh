#!/usr/bin/env bash
# Type-checks Luau with the DataModel actually resolved. Run scripts/analysis-setup.sh first.
#
#   scripts/analyze.sh                  # files changed vs HEAD (the usual one)
#   scripts/analyze.sh src/foo.luau ... # specific files
#   scripts/analyze.sh --all            # the whole place (~80s, ~15k pre-existing errors)
#   scripts/analyze.sh --all --summary  # counts by error shape, no detail
#   scripts/analyze.sh --deps src/...   # include errors from everything it requires, too
#
# analyze always CHECKS the full dependency graph; by default this prints only the files you named,
# because one file's report otherwise arrives buried under hundreds of lines from its dependencies.
set -uo pipefail
cd "$(dirname "$0")/.."

for artifact in sourcemap.json .tools/globalTypes.d.luau; do
	if [[ ! -f "$artifact" ]]; then
		echo "missing $artifact -- run scripts/analysis-setup.sh" >&2
		exit 1
	fi
done

SUMMARY=0
ALL=0
DEPS=0
FILES=()
for arg in "$@"; do
	case "$arg" in
		--summary) SUMMARY=1 ;;
		--all) ALL=1 ;;
		--deps) DEPS=1 ;;
		*) FILES+=("$arg") ;;
	esac
done

if (( ALL )); then
	mapfile -t FILES < <(find src -name '*.luau' -not -path '*/Packages/*' -not -path '*/_index/*')
elif (( ${#FILES[@]} == 0 )); then
	mapfile -t FILES < <(git diff --name-only HEAD -- '*.luau'; git ls-files --others --exclude-standard -- '*.luau')
	if (( ${#FILES[@]} == 0 )); then
		echo "nothing changed vs HEAD; pass paths or --all"
		exit 0
	fi
	echo "checking ${#FILES[@]} changed file(s)"
fi

# Batched: ~860 paths blows the Windows command-line limit and the run silently no-ops.
run() {
	printf '%s\0' "${FILES[@]}" \
		| xargs -0 -n 60 luau-lsp analyze \
			--sourcemap=sourcemap.json \
			--definitions=@roblox=.tools/globalTypes.d.luau \
			--no-strict-dm-types \
			--ignore='**/Packages/**' \
			--ignore='**/_index/**' 2>&1
}

out=$(mktemp)
full=$(mktemp)
pats=$(mktemp)
trap 'rm -f "$out" "$full" "$pats" "$out.mine"' EXIT
# awk dedupes rather than `sort -u`: a module required from two different batches is reported once
# per batch, but the report is far easier to read left in its original order.
run | grep -vE "^\[(INFO|WARN)\]" | awk '!seen[$0]++' > "$full"
# Gate on the UNfiltered run: a syntax error in something you require still breaks the game.
syntax=$(grep -c "SyntaxError" "$full" || true)
cp "$full" "$out"

# analyze reports the whole dependency graph, so a one-file check arrives buried in hundreds of lines
# from modules you did not touch. Default to only the files asked about; --deps for the rest.
if (( ! DEPS && ! ALL )); then
	printf '%s\n' "${FILES[@]}" | tr '/' '\\' > "$pats"
	if grep -Ff "$pats" "$out" > "$out.mine" 2>/dev/null; then
		mv "$out.mine" "$out"
	else
		: > "$out"
	fi
fi

if (( SUMMARY )); then
	grep -oE "(TypeError|SyntaxError|LocalUnused|ImportUnused|UnknownGlobal|UnknownRequire)" "$out" \
		| sort | uniq -c | sort -rn
else
	cat "$out"
fi

# Syntax errors are the only class that is always a real, must-fix break; everything else is a
# 15k-error legacy baseline to ratchet down, so only this gates the exit code.
echo
echo "SyntaxErrors: $syntax"
(( syntax == 0 ))
