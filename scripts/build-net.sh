#!/usr/bin/env bash
# Regenerate the Blink network modules from network/kart.blink.
# Auto-downloads the Blink compiler into .tools/ (gitignored) on first run — no global
# install, no package manager needed. Run from anywhere: `bash scripts/build-net.sh`.
set -euo pipefail

VERSION="0.18.8"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$ROOT/.tools/blink-$VERSION"

case "$(uname -s)" in
	MINGW* | MSYS* | CYGWIN*) ASSET="blink-windows-x86_64.tar.gz"; BIN="blink.exe" ;;
	Darwin) [ "$(uname -m)" = "arm64" ] && ASSET="blink-macos-aarch64.tar.xz" || ASSET="blink-macos-x86_64.tar.xz"; BIN="blink" ;;
	Linux) ASSET="blink-linux-x86_64.tar.xz"; BIN="blink" ;;
	*) echo "Unsupported OS: $(uname -s)" >&2; exit 1 ;;
esac

BLINK="$TOOLS/$BIN"
if [ ! -x "$BLINK" ]; then
	echo "Fetching Blink $VERSION ($ASSET)…"
	mkdir -p "$TOOLS"
	curl -fsSL -o "$TOOLS/dl" "https://github.com/1Axen/blink/releases/download/v$VERSION/$ASSET"
	tar -xf "$TOOLS/dl" -C "$TOOLS" # tar reads .tar.gz/.tar.xz (and Blink's mislabeled .zip)
	rm -f "$TOOLS/dl"
fi

echo "Generating network modules from network/kart.blink…"
(cd "$ROOT" && "$BLINK" network/kart.blink -y)
echo "Done — see src/ServerScriptService/Net/ and src/ReplicatedStorage/Net/"
