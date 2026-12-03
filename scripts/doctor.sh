#!/bin/sh
# doctor.sh - diagnose why vpp-snmp-agent cannot reach snmpd over AgentX.
#
# Usage: sudo ./doctor.sh [NETNS]
# With no argument it inspects every network namespace it can find.
set -u

SNMP_CONF=${SNMP_CONF:-/etc/snmp/snmpd.conf}
AGENTX_PORT=${AGENTX_PORT:-705}
problems=0

say() { printf '%s\n' "$*"; }
ok() { printf '  [ ok ] %s\n' "$*"; }
bad() { printf '  [FAIL] %s\n' "$*"; problems=$((problems + 1)); }
warn() { printf '  [warn] %s\n' "$*"; }

say "== host =="
if [ "$(id -u)" -ne 0 ]; then
	bad "run as root: needed to enter namespaces"
fi

if [ -f "$SNMP_CONF" ]; then
	ok "config $SNMP_CONF present"
	agentx_lines=$(grep -cE '^[[:space:]]*agentXSocket' "$SNMP_CONF" 2>/dev/null)
	agentx_lines=${agentx_lines:-0}
	if [ "${agentx_lines:-0}" -eq 0 ]; then
		bad "$SNMP_CONF has no agentXSocket line; the agent connects to tcp:localhost:$AGENTX_PORT"
	elif ! grep -qE "tcp:(localhost|127\.0\.0\.1):$AGENTX_PORT" "$SNMP_CONF"; then
		warn "agentXSocket does not mention tcp:localhost:$AGENTX_PORT"
		say "        found: $(grep -E '^[[:space:]]*agentXSocket' "$SNMP_CONF" | tr '\n' ' ')"
	fi
	if ! grep -qE '^[[:space:]]*master[[:space:]]+agentx' "$SNMP_CONF"; then
		bad "$SNMP_CONF has no 'master agentx' line"
	else
		ok "master agentx enabled"
	fi

	dup=$(grep -E '^[[:space:]]*agentaddress' "$SNMP_CONF" | awk '{$1=""; print}' | sort | uniq -d)
	if [ -n "$dup" ]; then
		bad "duplicate agentaddress entries: $dup"
		say "        snmpd binds the same endpoint twice -> EADDRINUSE, reported as"
		say "        'Error opening specified endpoint'. Keep one line per address."
	fi
	if grep -qE 'agentaddress.*\[::1\]' "$SNMP_CONF"; then
		ok "config listens on [::1] too; IPv6 must be enabled in the namespace"
	fi
else
	bad "missing $SNMP_CONF (apt install snmpd)"
fi

names=""
if [ $# -ge 1 ]; then
	names=$1
else
	names=$(ip netns list 2>/dev/null | awk '{print $1}')
fi

if [ -z "$names" ]; then
	say
	say "== namespaces =="
	warn "no network namespace found; running in the host namespace is a valid setup"
	if ss -lnt 2>/dev/null | grep -q ":$AGENTX_PORT "; then
		ok "something listens on tcp:$AGENTX_PORT on the host"
	else
		bad "nothing listens on tcp:$AGENTX_PORT on the host"
	fi
	exit 0
fi

for ns in $names; do
	say
	say "== namespace '$ns' =="
	if [ ! -e "/var/run/netns/$ns" ]; then
		bad "/var/run/netns/$ns missing (namespace name typo?)"
		continue
	fi
	ok "/var/run/netns/$ns exists"

	if ip netns exec "$ns" ip link show lo >/dev/null 2>&1; then
		state=$(ip netns exec "$ns" ip link show lo | head -1)
		case "$state" in
		*",UP,"* | *"<LOOPBACK,UP"* | *",UP>"*) ok "lo is UP" ;;
		*) bad "lo is DOWN inside '$ns'; snmpd cannot bind -> 'Error opening specified endpoint'" ;;
		esac

		if ip netns exec "$ns" ip -4 addr show dev lo 2>/dev/null | grep -q '127\.0\.0\.1'; then
			ok "127.0.0.1 present on lo"
		else
			bad "127.0.0.1 missing on lo; bring lo up: ip netns exec $ns ip link set lo up"
		fi
		if ip netns exec "$ns" ip -6 addr show dev lo 2>/dev/null | grep -q '::1'; then
			ok "::1 present on lo"
		else
			warn "::1 missing; if agentaddress includes [::1], snmpd fails to start"
		fi
	fi

	if ip netns exec "$ns" ss -lnt 2>/dev/null | grep -q ":$AGENTX_PORT "; then
		ok "AgentX tcp:$AGENTX_PORT is listening inside '$ns'"
	else
		bad "nothing listens on tcp:$AGENTX_PORT inside '$ns'"
		say "        start it: systemctl enable --now snmpd@$ns"
		say "        then check: journalctl -u snmpd@$ns -n 30 --no-pager"
	fi

	# snmpd only reports "Error opening specified endpoint" when its listen
	# address is already taken. Most often that is an snmpd started by another
	# unit (stock snmpd, snmpd-dataplane, a manual run) inside the same namespace.
	holders=$(ip netns exec "$ns" ss -lnup 2>/dev/null | grep ":161 ")
	if [ -n "$holders" ]; then
		pids=$(printf '%s\n' "$holders" | sed -n 's/.*pid=\([0-9]*\).*/\1/p' | sort -u)
		if [ -z "$pids" ]; then
			warn "port 161 inside '$ns' is in use by an unidentified process"
			say "        snmpd@$ns will fail with 'Error opening specified endpoint'"
			say "        find it with: sudo ip netns exec $ns ss -lnup 'sport = :161'"
		else
			for pid in $pids; do
				unit=$(sed -n 's#.*/\([^/]*\.service\)$#\1#p' "/proc/$pid/cgroup" 2>/dev/null | head -1)
				cmd=$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null)
				if [ "snmpd@${ns}.service" = "$unit" ]; then
					ok "port 161 held by snmpd@$ns (pid $pid)"
					continue
				fi
				bad "port 161 inside '$ns' is already taken by ${unit:-pid $pid}: ${cmd:-?}"
				say "        snmpd@$ns cannot bind and exits with"
				 say "        'Error opening specified endpoint'"
				if [ -n "$unit" ]; then
					say "        stop it first: systemctl disable --now $unit"
				else
					say "        kill it first: kill $pid"
				fi
			done
		fi
	fi

	# Can snmpd create its unix socket at all?
	for dir in /var/run/agentx-dataplane /var/run/agentx; do
		[ -d "$dir" ] || continue
		owner=$(stat -c '%U:%G %a' "$dir" 2>/dev/null)
		case "$owner" in
		Debian-snmp* | *:vpp* | *" 777"* | *" 770"*)

			ok "$dir writable by snmpd user ($owner)"
			;;
		*) warn "$dir owned by $owner; snmpd drops to Debian-snmp and may fail to bind the unix socket" ;;
		esac
	done
done

say
if [ "$problems" -eq 0 ]; then
	say "No blocking problem found. If the agent still loops with 'connection refused',"
	say "check the unit it was started with is the one for this namespace:"
	say "  systemctl status 'vpp-snmp-agent@<netns>' 'snmpd@<netns>'"
else
	say "$problems problem(s) found above."
fi
exit 0
