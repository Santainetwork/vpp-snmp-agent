# Configuring snmpd for vpp-snmp-agent

This agent is an AgentX subagent. It does **not** ship or modify `/etc/snmp/snmpd.conf`; that file
is yours. Nothing in the `.deb`, `.rpm` or tarball touches `/etc/snmp`.

You need three things in your existing `snmpd.conf` (or in a file it includes):

1. AgentX master enabled.
2. A TCP AgentX socket the agent can reach (`localhost:705` by default).
3. Read communities whose view covers IF-MIB, plus host storage/CPU if you want those.

## 1 and 2: AgentX master and socket

```
master       agentx
agentXSocket tcp:localhost:705
```

Without an `agentXSocket` line snmpd only opens its default unix socket, and the agent logs
`connect to localhost:705: connection refused`.

A unix socket works too, but it has to be readable by the agent's user:

```
agentXSocket unix:/var/run/agentx-dataplane/master
```
with the agent started as `-a /var/run/agentx-dataplane/master`.

## 3: views

snmpd's stock Debian/Ubuntu config restricts read communities to `view systemonly`, which only
covers `.1.3.6.1.2.1.1` and `.1.3.6.1.2.1.25.1`. IF-MIB then answers `No Such Object` even though
the subagent is registered. Add the subtrees you want to the view your community already uses:

```
view   systemonly  included   .1.3.6.1.2.1.2
view   systemonly  included   .1.3.6.1.2.1.25
view   systemonly  included   .1.3.6.1.2.1.31.1.1
view   systemonly  included   .1.3.6.1.4.1.2021
view   systemonly  included   .1.3.6.1.4.1.8072.9999.1
```

| Subtree | Served by | Content |
| --- | --- | --- |
| `.1.3.6.1.2.1.2` | this agent (VPP) | `ifTable` |
| `.1.3.6.1.2.1.31.1.1` | this agent (VPP) | `ifXTable`, 64-bit counters |
| `.1.3.6.1.2.1.25` | snmpd (OS) | `hrStorage` disks, `hrSystem` |
| `.1.3.6.1.4.1.2021` | snmpd (OS) | UCD: CPU load, host memory, disk IO |
| `.1.3.6.1.4.1.8072.9999.1` | this agent (VPP) | VPP heap memory, buffers, vector rate |

Keep your own community strings; only the view membership changes. snmpd honours the **first**
matching `rocommunity` line, so if you have several, the view of the first one is what applies.

Reload after editing:

```
sudo systemctl reload snmpd@<netns>     # or: kill -HUP $(pidof snmpd)
```

## Verifying

```
# Is the AgentX socket open inside the namespace?
sudo ip netns exec <netns> ss -lnt 'sport = :705'

# Does the agent have data of its own?
sudo /usr/sbin/vpp-snmp-agent -dump | tail -1

# Does snmpd pass it through?
snmpwalk -v2c -c <community> 127.0.0.1 1.3.6.1.2.1.2.2.1.2
snmpwalk -v2c -c <community> 127.0.0.1 1.3.6.1.4.1.8072.9999.1
```

If `-dump` shows varbinds but `snmpwalk` returns `No Such Object`, the view is the problem. If
`-dump` is empty, the agent cannot reach VPP's API or stats socket from that namespace.

`sudo /usr/lib/vpp-snmp-agent/doctor.sh <netns>` checks all of the above in one pass.
