#!/usr/bin/env bash
# Builds the two artifacts luau-lsp needs to understand this place. Without them `analyze` cannot
# resolve `workspace`, any Roblox class, or a require across modules -- it silently degrades to a
# syntax-and-locals check that reports Player as an unknown type and finds almost nothing.
#
# Re-run after moving/adding/renaming files (the sourcemap is a map of the DataModel, not of disk).
set -euo pipefail
cd "$(dirname "$0")/.."

DEFS_URL="https://raw.githubusercontent.com/JohnnyMorganz/luau-lsp/main/scripts/globalTypes.d.luau"
SELENE_VERSION="0.31.0"

mkdir -p .tools

echo "==> Roblox type definitions"
curl -sSL --fail -o .tools/globalTypes.d.luau "$DEFS_URL"
printf '    .tools/globalTypes.d.luau (%s lines)\n' "$(wc -l < .tools/globalTypes.d.luau | tr -d ' ')"

# Argon, not Rojo: this project syncs with Argon and Rojo is not in the toolchain.
# --non-scripts so instance paths (WaitForChild("Events") and friends) resolve too.
echo "==> sourcemap"
argon sourcemap default.project.json --output sourcemap.json --non-scripts --yes >/dev/null 2>&1
printf '    sourcemap.json (%s bytes)\n' "$(wc -c < sourcemap.json | tr -d ' ')"

echo "==> selene"
if [[ -x .tools/selene/selene.exe || -x .tools/selene/selene ]]; then
	printf '    already installed (%s)\n' "$(.tools/selene/selene.exe --version 2>/dev/null || .tools/selene/selene --version)"
else
	mkdir -p .tools/selene
	curl -sSL --fail -o .tools/selene/selene.zip \
		"https://github.com/Kampfkarren/selene/releases/download/${SELENE_VERSION}/selene-${SELENE_VERSION}-windows.zip"
	(cd .tools/selene && unzip -o -q selene.zip && rm -f selene.zip)
	printf '    installed %s\n' "$SELENE_VERSION"
fi

echo
echo "Done. Now run: scripts/analyze.sh  (types)  and  scripts/lint.sh  (lints)"
