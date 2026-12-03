#!/bin/sh
# Install prebuilt vpp-snmp-agent from GitHub Releases.
# Usage: ./install.sh [VERSION]        e.g. ./install.sh v0.1.0
#        VERSION=v0.1.0 ./install.sh  # or via env
#        NETNS=dataplane ./install.sh # skip the namespace prompt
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

# Units and example config travel in the archive, so a tarball install gets the
# same layout as the .deb (skip silently if a release predates this).
for unit in vpp-snmp-agent@.service snmpd@.service; do
	[ -f "$TMP/$unit" ] && install -m 0644 "$TMP/$unit" "/usr/lib/systemd/system/$unit"
done
if [ -f "$TMP/vpp-snmp-agent.yaml" ] && [ ! -f /etc/vpp/vpp-snmp-agent.yaml ]; then
	mkdir -p /etc/vpp
	install -m 0644 "$TMP/vpp-snmp-agent.yaml" /etc/vpp/vpp-snmp-agent.yaml
fi

echo "Installed $PREFIX/$BIN ($VERSION, linux/$ARCH)"
"$PREFIX/$BIN" -version

# ---------------------------------------------------------------------------
# Pick the network namespace VPP's linux-cp TAPs live in. The units are
# templates (snmpd@.service, vpp-snmp-agent@.service), so the namespace name is
# an argument: systemctl enable --now vpp-snmp-agent@<netns>
# ---------------------------------------------------------------------------
detect_netns() {
	[ -n "${NETNS:-}" ] && { echo "$NETNS"; return; }
	names=$(ip netns list 2>/dev/null | awk '{print $1}') || names=""
	[ -z "$names" ] && return
	for n in $names; do
		[ "$n" = dataplane ] && { echo dataplane; return; }
	done
	# exactly one namespace: unambiguous
	[ "$(echo "$names" | wc -l)" -eq 1 ] && { echo "$names"; return; }
	# several: ask when interactive, otherwise stay silent
	if [ -t 0 ]; then
		printf 'Network namespaces found:\n' >&2
		echo "$names" | sed 's/^/  - /' >&2
		printf 'Which namespace holds the VPP linux-cp interfaces? ' >&2
		read -r answer
		echo "$answer"
	fi
}

NS=$(detect_netns || true)

if [ -z "$NS" ]; then
	echo
	echo "Could not determine the VPP linux-cp network namespace automatically."
	echo "Check with: ip netns list"
	echo "Then enable the template units with that name, for example:"
	echo "  sudo systemctl enable --now snmpd@dataplane vpp-snmp-agent@dataplane"
	exit 0
fi

echo "Using network namespace: ${NS}"

if [ -f /usr/lib/systemd/system/vpp-snmp-agent@.service ]; then
	systemctl daemon-reload
	systemctl enable --now "snmpd@${NS}" "vpp-snmp-agent@${NS}"
	echo "Enabled snmpd@${NS} and vpp-snmp-agent@${NS}"
	systemctl --no-pager status "vpp-snmp-agent@${NS}" | head -5 || true
else
	echo "Package units not found. To install them:"
	echo "  sudo dpkg -i vpp-snmp-agent_${VERSION#v}_${ARCH}.deb"
	echo "Or run manually inside the namespace:"
	echo "  sudo ip netns exec ${NS} ${PREFIX}/${BIN} -a localhost:705 -p 30s -c /etc/vpp/vpp-snmp-agent.yaml"
fi
