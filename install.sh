#!/bin/sh
# Install prebuilt vpp-snmp-agent from GitHub Releases.
# Usage: ./install.sh [VERSION]        e.g. ./install.sh v0.1.0
#        VERSION=v0.1.0 ./install.sh  # or via env
set -eu

REPO="Santainetwork/vpp-snmp-agent"
BIN="vpp-snmp-agent"
PREFIX="${PREFIX:-/usr/sbin}"

[ "$(id -u)" -eq 0 ] || { echo "error: run as root" >&2; exit 1; }

for c in curl tar sha256sum; do
	command -v "$c" >/dev/null || { echo "error: missing $c" >&2; exit 1; }
done

case "$(uname -m)" in
x86_64 | amd64) ARCH=amd64 ;;
aarch64 | arm64) ARCH=arm64 ;;
*) echo "error: unsupported arch $(uname -m)" >&2; exit 1 ;;
esac

[ "$(uname -s)" = Linux ] || { echo "error: linux only" >&2; exit 1; }

VERSION="${1:-${VERSION:-}}"
if [ -z "$VERSION" ]; then
	VERSION=$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" |
		sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)
fi
[ -n "$VERSION" ] || { echo "error: could not determine latest release" >&2; exit 1; }

ARCHIVE="${BIN}-${VERSION}-linux-${ARCH}.tar.gz"
BASE="https://github.com/${REPO}/releases/download/${VERSION}"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "Downloading ${ARCHIVE} (${VERSION})"
curl -fsSL -o "$TMP/$ARCHIVE" "$BASE/$ARCHIVE"
curl -fsSL -o "$TMP/$ARCHIVE.sha256" "$BASE/$ARCHIVE.sha256"

(cd "$TMP" && sha256sum -c "$ARCHIVE.sha256")

tar -xzf "$TMP/$ARCHIVE" -C "$TMP"
mkdir -p "$PREFIX"
install -m 0755 "$TMP/$BIN" "$PREFIX/$BIN"

echo "Installed $PREFIX/$BIN ($VERSION, linux/$ARCH)"
"$PREFIX/$BIN" -version
echo "Next: install vpp-snmp-agent.service or run '$BIN -a localhost:705 -p 30s -c /etc/vpp/vpp-snmp-agent.yaml'"
