#!/usr/bin/env bash
# selene: the lint pass that catches what the type checker cannot.
#
# These two tools do NOT overlap:
#   luau-lsp (scripts/analyze.sh) catches `local ok, err = pcall(fn)` where fn returns nothing.
#   selene   catches `local a, b = if c then f() else g()` -- an if-EXPRESSION yields ONE value, so
#            `b` is always nil. luau-lsp does not flag this; selene found 7, one of them a live crash.
# Run both.
set -uo pipefail
cd "$(dirname "$0")/.."

SELENE=".tools/selene/selene.exe"
[[ -x "$SELENE" ]] || SELENE=".tools/selene/selene"

if [[ ! -x "$SELENE" ]]; then
	echo "selene not installed -- run scripts/analysis-setup.sh" >&2
	exit 1
fi

# selene wants <files> BEFORE its flags, and needs the pattern because this project is .luau.
exec "$SELENE" "${@:-src}" --pattern "**/*.luau" --display-style quiet
