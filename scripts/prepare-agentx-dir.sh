#!/bin/sh
# prepare-agentx-dir.sh NETNS
# Create /var/run/agentx-dataplane owned by the user snmpd drops to.
#
# Runs from snmpd@<netns>.service ExecStartPre as root, so it must not fail the
# unit when the Debian-snmp user or the vpp group is absent (RHEL, custom hosts).
set -u

dir=/var/run/agentx-dataplane
snmp_user=${SNMP_USER:-Debian-snmp}
snmp_group=${SNMP_GROUP:-vpp}

if ! id "$snmp_user" >/dev/null 2>&1; then
	# snmpd only drops privileges when -u is passed; keep the unit usable
	# either way.
	echo "prepare-agentx-dir: user $snmp_user missing, leaving dir root-owned (0770 root)"
	mkdir -p "$dir"
	chmod 0770 "$dir"
	exit 0
fi

if getent group "$snmp_group" >/dev/null 2>&1; then
	install -d -o "$snmp_user" -g "$snmp_group" -m 0770 "$dir"
else
	echo "prepare-agentx-dir: group $snmp_group missing, using $snmp_user primary group"
	install -d -o "$snmp_user" -m 0770 "$dir"
fi
