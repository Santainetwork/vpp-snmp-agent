#!/bin/sh
# Install prebuilt vpp-snmp-agent from GitHub Releases.
# Usage: ./install.sh [VERSION]        e.g. ./install.sh v0.1.0
#        VERSION=v0.1.0 ./install.sh  # or via env
#        NETNS=dataplane ./install.sh # skip the namespace prompt
set -eu

REPO="Santainetwork/vpp-snmp-agent"
BIN="vpp-snmp-agent"
PREFIX="${PREFIX:-/usr/sbin}"
UNIT_DIR="${UNIT_DIR:-/usr/lib/systemd/system}"
SNMP_CONF="${SNMP_CONF:-/etc/snmp/snmpd.conf}"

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
	[ -f "$TMP/$unit" ] && install -m 0644 "$TMP/$unit" "$UNIT_DIR/$unit"
done
if [ -f "$TMP/doctor.sh" ] || [ -f "$TMP/prepare-agentx-dir.sh" ]; then
	mkdir -p /usr/lib/vpp-snmp-agent
	for s in doctor.sh prepare-agentx-dir.sh; do
		[ -f "$TMP/$s" ] && install -m 0755 "$TMP/$s" "/usr/lib/vpp-snmp-agent/$s"
	done
fi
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

# Make snmpd actually listen for AgentX on tcp:localhost:705. Without an
# agentXSocket line snmpd only opens the default unix socket, and the agent
# reports the unhelpful "connection refused".
ensure_agentx_socket() {
	conf=$SNMP_CONF
	[ -f "$conf" ] || { echo "warning: $conf missing (apt install snmpd)"; return; }

	changed=0
	backup() {
		[ "$changed" -eq 0 ] && cp -a "$conf" "$conf.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null
		changed=1
	}

	grep -qE '^[[:space:]]*master[[:space:]]+agentx' "$conf" ||
		{ backup; printf '\nmaster       agentx\n' >>"$conf"; echo "Added 'master agentx'"; }

	grep -q 'tcp:localhost:705' "$conf" ||
		{ backup; printf 'agentXSocket tcp:localhost:705\n' >>"$conf"; echo "Added 'agentXSocket tcp:localhost:705'"; }

	# One view covering everything the agent plus snmpd should expose:
	#   .1 / .25 / 2021     OS basics, HOST-RESOURCES (disk, CPU), UCD
	#   .2 / .31.1.1        IF-MIB, served by this agent from VPP
	#   .8072.9999.1        VPP-only gauges (heap memory, buffers, vector rate)
	for oid in .1.3.6.1.2.1.1 .1.3.6.1.2.1.2 .1.3.6.1.2.1.25 \
		.1.3.6.1.2.1.31.1.1 .1.3.6.1.4.1.2021 .1.3.6.1.4.1.8072.9999.1; do
		esc=$(printf '%s' "$oid" | sed 's/\./\\./g')
		grep -qE "^[[:space:]]*view[[:space:]]+vppif[[:space:]]+included[[:space:]]+${esc}\$" "$conf" && continue
		backup
		printf 'view   vppif  included   %s\n' "$oid" >>"$conf"
		echo "Added 'view vppif included $oid'"
	done

	# snmpd honours the FIRST matching rocommunity line, so rewrite the
	# restrictive default instead of appending a second, ignored one.
	if grep -qE '^[[:space:]]*rocommunity[[:space:]]+public[[:space:]].*-V[[:space:]]+systemonly' "$conf"; then
		backup
		sed -i -E 's/^([[:space:]]*rocommunity[[:space:]]+public[[:space:]]+.*)-V[[:space:]]+systemonly/\1-V vppif/' "$conf"
		echo "Pointed 'rocommunity public' at view vppif"
	fi
	grep -qE '^[[:space:]]*rocommunity[[:space:]]+public' "$conf" ||
		{ backup; printf 'rocommunity public default -V vppif\n' >>"$conf"; echo "Added 'rocommunity public'"; }

	if [ "$changed" -gt 0 ]; then
		echo "snmpd.conf updated (backup: $conf.bak.*)"
	fi
}

# Stop anything that would fight for udp/161 or the namespace.
disarm_conflicting_units() {
	for u in snmpd.socket snmpd snmpd-dataplane; do
		if systemctl is-enabled --quiet "$u" 2>/dev/null; then
			systemctl disable --now "$u" >/dev/null 2>&1 || true
			echo "Disabled $u (replaced by snmpd@${NS})"
		fi
	done
}

ensure_agentx_socket
disarm_conflicting_units

systemctl daemon-reload
systemctl enable --now "snmpd@${NS}" >/dev/null 2>&1 || true
systemctl enable --now "vpp-snmp-agent@${NS}" >/dev/null 2>&1 || true

# Give snmpd a moment, then verify the real thing: does it listen on 705?
i=0
while [ $i -lt 10 ]; do
	ip netns exec "$NS" ss -lnt 2>/dev/null | grep -q ':705 ' && break
	i=$((i + 1))
	sleep 0.5
done

echo
if ip netns exec "$NS" ss -lnt 2>/dev/null | grep -q ':705 '; then
	echo "OK: snmpd is listening for AgentX inside '${NS}'."
	echo "Check the agent: systemctl status vpp-snmp-agent@${NS} --no-pager | head -5"
	echo "Walk the MIB:    snmpwalk -v2c -c public 127.0.0.1 1.3.6.1.2.1.2.2.1.2"
else
	echo "snmpd did not open tcp:705 in '${NS}'. Diagnose with:"
	echo "  sudo /usr/lib/vpp-snmp-agent/doctor.sh ${NS}"
	echo "  journalctl -u snmpd@${NS} -n 30 --no-pager"
	exit 1
fi
