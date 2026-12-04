# VPP SNMP Agent (Go)

Community-maintained Go agent that exposes VPP's interface statistics (IF-MIB) to
Net-SNMP over [AgentX](https://datatracker.ietf.org/doc/html/rfc2257). It periodically polls
VPP and rewrites `ifName`/`ifAlias` the same way the upstream Python agent does, but ships as a
single static binary with no Python or PyInstaller runtime dependency.

Origin: derived from the Python [`vpp-snmp-agent`](https://github.com/pimvanpelt/vpp-snmp-agent)
by Pim van Pelt (BSD-2-Clause); the AgentX client is a Go port of pyagentx by Rayed A.
Alrashed. See `LICENSE`.

## SNMP versions supported

This agent speaks **AgentX to a local SNMP master (snmpd)**, not SNMP to the network. The SNMP
version seen by your NMS is therefore decided by `snmpd`, and all three are supported:

| SNMP version | Works | Notes |
| --- | --- | --- |
| v1 (RFC 1157) | yes | GET/GETNEXT; 32-bit counters only (ifTable columns 10-20) |
| v2c (RFC 1901) | yes, recommended | GETBULK supported, so walks are fast; 64-bit counters via ifXTable (ifHC*) |
| v3 (RFC 3411-3415) | yes | USM auth/priv handled by snmpd; the agent only sees AgentX |

AgentX subagent support: `GET`, `GETNEXT`, `GETBULK` (non-repeaters + max-repetitions),
`PING`, and `OPEN`/`REGISTER`/`CLOSE`. Write PDUs (`SET`, `TESTSET`, ...) are not implemented,
the MIB is read-only.

Example v2c and v3 `snmpd.conf` fragments (auth happens in snmpd, not here):
```
# v2c
rocommunity public 127.0.0.1
doNotLogTCPNon-ENDOFTCPConnections yes

# v3 (add a user, then grant read access)
createUser monitoring SHA "authpass" AES "privpass"
rouser monitoring priv
```
The AgentX socket is separate from the SNMP transport:
```
master  agentx
agentXSocket tcp:localhost:705,unix:/var/agentx-dataplane/master
```

Verify from the host (v2c and v3 examples):
```
snmpwalk -v2c -c public localhost 1.3.6.1.2.1.2.2.1.2
snmpwalk -v3 -l authPriv -u monitoring -a SHA -A authpass -x AES -X privpass localhost 1.3.6.1.2.1.31.1.1.1.6
```

## Requirements

- **VPP** running with the `linux-cp` plugin enabled.
- Read access to `/run/vpp/stats.sock` and read/write access to `/run/vpp/api.sock`. Typically
  done by running the agent as group `vpp` (see `packaging/systemd/vpp-snmp-agent.service`).
- **Net-SNMP** (`apt install snmpd`) configured as AgentX master. Add to `snmpd.conf`:
  ```
  master  agentx
  agentXSocket tcp:localhost:705,unix:/var/agentx-dataplane/master
  ```
  A TCP AgentX socket is preferred so the agent can run unprivileged. The unix socket
  `/var/agentx/master` is root-only.
- **govpp compatibility**: the Go bindings in `go.mod` are generated against a specific VPP
  release (see `go.fd.io/govpp` version). The binary is only expected to work against the
  matching production VPP; backward compatibility with older VPP API releases is not a goal.
  Regenerate bindings when upgrading VPP.

## Installation

Installer (detects arch, verifies sha256, installs to `/usr/sbin`):
```
curl -fsSL https://raw.githubusercontent.com/Santainetwork/vpp-snmp-agent/main/install.sh | sudo sh
```
Pin a version: `sudo VERSION=v0.1.0 sh install.sh`, or set `PREFIX=/usr/local/bin`.

Latest release prebuilds (Linux amd64 + arm64) are published at [GitHub Releases](https://github.com/Santainetwork/vpp-snmp-agent/releases). Download archive matching your server architecture, verify its `.sha256`, then install:
```
VERSION=v0.1.0
ARCH=amd64 # or arm64
curl -LO "https://github.com/Santainetwork/vpp-snmp-agent/releases/download/${VERSION}/vpp-snmp-agent-${VERSION}-linux-${ARCH}.tar.gz"
curl -LO "https://github.com/Santainetwork/vpp-snmp-agent/releases/download/${VERSION}/vpp-snmp-agent-${VERSION}-linux-${ARCH}.tar.gz.sha256"
sha256sum -c "vpp-snmp-agent-${VERSION}-linux-${ARCH}.tar.gz.sha256"
tar -xzf "vpp-snmp-agent-${VERSION}-linux-${ARCH}.tar.gz"
sudo install -m 0755 vpp-snmp-agent /usr/sbin/vpp-snmp-agent
```

Install from source (requires Go 1.26+):

```
go install github.com/santainetwork/vpp-snmp-agent/cmd/vpp-snmp-agent@latest
```

From a checkout:

```
make build              # ./vpp-snmp-agent
make install            # go install into $GOPATH/bin
make test
```

Reproducible build:

```
go build -trimpath -ldflags="-s -w" -o vpp-snmp-agent ./cmd/vpp-snmp-agent
sudo cp vpp-snmp-agent /usr/sbin/
```

Check the installed version:

```
vpp-snmp-agent -version
```

```
vpp-snmp-agent [options]

  -a string   SNMPd agent address, host:port or unix path (default "localhost:705")
  -p string   Poll period, Go duration (default "30s")
  -c string   Optional vppcfg YAML configuration file
  -d          Enable debug logging
  -dd         Enable debug logging for AgentX PDUs
```

Examples:

```
vpp-snmp-agent -a localhost:705 -p 30s
vpp-snmp-agent -a /var/agentx-dataplane/master -p 15s -c /etc/vpp/vpp-snmp-agent.yaml -d
```

## Configuration (optional)

The `-c` flag points at a [vppcfg](https://github.com/pimvanpelt/vppcfg) YAML file. Only the
`interfaces:` block is read; everything else is ignored. See `packaging/vpp-snmp-agent.yaml` for an example.

Without a config file, the agent enumerates all VPP interfaces and sets `ifAlias` equal to
`ifName`. With a config file:

- `ifAlias` is set to the interface `description`.
- `tapNN` interfaces are matched to their PHY via the `lcp` (Linux Control Plane) field:
  `ifName` is rewritten to the LCP host-if (e.g. `tap3` becomes `e0`), and `ifAlias` becomes
  `LCP <phy-ifName>` (e.g. `LCP GigabitEthernet3/0/0.20011 (tap3)`).

## VPP memory and CPU counters

`snmpwalk` on the host shows snmpd's own MIBs (`hrStorage`, `hrProcessorLoad`) which read the
**host** `/proc`. When VPP reserves 11G in hugepages/mmap, the host reports much less free
memory, and those OIDs describe the OS, not VPP. That is not data from this agent.

This agent publishes VPP's own numbers from the stat segment under a private subtree:

| OID | Type | Meaning |
| --- | --- | --- |
| `.1.3.6.1.4.1.8072.9999.1.1.1.0` | Gauge32 | `vectorRate` vectors/s |
| `.1.3.6.1.4.1.8072.9999.1.1.2.0` | Gauge32 | `numWorkerThreads` |
| `.1.3.6.1.4.1.8072.9999.1.1.3.0` | Counter64 | `inputRate` |
| `.1.3.6.1.4.1.8072.9999.1.2.1.0` | Counter64 | `memTotal` (sum of VPP heaps) |
| `.1.3.6.1.4.1.8072.9999.1.2.2.0` | Counter64 | `memUsed` |
| `.1.3.6.1.4.1.8072.9999.1.2.3.0` | Counter64 | `memFree` |
| `.1.3.6.1.4.1.8072.9999.1.2.4.0` | Counter64 | `heapMmapTotal` reserved from the OS |
| `.1.3.6.1.4.1.8072.9999.1.3.1.0` | Gauge32 | `buffersUsed` |
| `.1.3.6.1.4.1.8072.9999.1.3.2.0` | Gauge32 | `buffersCached` |

```
snmpwalk -v2c -c public 127.0.0.1 1.3.6.1.4.1.8072.9999.1
```
Values come from `/mem/*` and `/sys/*` in VPP's stat segment, so `memTotal`/`memUsed` match
`vppctl show memory` rather than `free -m`. CPU *percentage* is not in statseg; `vectorRate` and
`numWorkerThreads` are the VPP-native load signals. Use the host's `hrProcessorLoad` only if you
really want OS CPU.

## Running in production

One command does everything (installs, patches `snmpd.conf`, disables conflicting units, enables
both template units, then verifies that port 705 really listens):
```
curl -fsSL https://raw.githubusercontent.com/Santainetwork/vpp-snmp-agent/main/install.sh |
  sudo NETNS=dataplane sh
```
It is idempotent and backs up `snmpd.conf` before adding `master agentx` /
`agentXSocket tcp:localhost:705`. Skip `NETNS=` to let it detect the namespace (prompts when there
is more than one).

Manual steps, if you prefer packages:

Meant for Ubuntu/Debian, assuming the namespace that holds VPP's linux-cp TAPs already exists
(created by VPP, a VPP startup script, your own unit, or `netns-dataplane.service` below).

Both units are **templates**, so the namespace name is an argument:
`snmpd@<netns>` and `vpp-snmp-agent@<netns>`. Find the name first:
```
ip netns list
```
Then, with `dataplane` as the example namespace:
```
sudo dpkg -i vpp-snmp-agent_<version>_amd64.deb
sudo systemctl daemon-reload
sudo systemctl stop snmpd && sudo systemctl disable snmpd
sudo systemctl enable --now snmpd@dataplane
sudo systemctl enable --now vpp-snmp-agent@dataplane
```
The tarball installer asks (or accepts `NETNS=`) and enables both for you:
```
curl -fsSL https://raw.githubusercontent.com/Santainetwork/vpp-snmp-agent/main/install.sh |
  sudo NETNS=dataplane sh
```

If a namespace genuinely does not exist yet, `packaging/systemd/netns-dataplane.service` is an
example unit you can copy and rename to create one. It is **not** shipped in the package; do not
install it on a host where the namespace already exists.

## Why two units (snmpd@, vpp-snmp-agent@)

VPP's `linux-cp` plugin puts its TAP interfaces inside a network namespace (commonly
`dataplane`), not in the host namespace. Everything that must talk to those interfaces has to be
*inside* that namespace:

| Unit | Namespace | Job |
| --- | --- | --- |
| `snmpd@<netns>` | as given | The SNMP master agent. Brings `lo` up, then listens for SNMP on the dataplane addresses (the ones your NMS can reach through VPP) and for AgentX on `tcp:localhost:705` *inside* that namespace |
| `vpp-snmp-agent@<netns>` | as given | The subagent. Also inside the namespace, so `localhost:705` is that namespace's snmpd, and `/run/vpp/*.sock` (bind-mounted by VPP) is reachable |

If snmpd ran in the host namespace instead, it would only see host interfaces, not the VPP
linux-cp TAPs, and `ifAlias`/`ifName` would never match what VPP sees. That is why the stock
`snmpd` unit is stopped and replaced by `snmpd@<netns>`.

A single-namespace setup is possible with no VPP `linux-cp` and no namespace: then just run
`snmpd` plus `vpp-snmp-agent` in the host namespace (skip both template units, keep
`master agentx` + `agentXSocket tcp:localhost:705` in `snmpd.conf`).

### Troubleshooting

Run the bundled doctor instead of guessing:
```
sudo ./scripts/doctor.sh            # checks every namespace
sudo ./scripts/doctor.sh dataplane  # or one specific namespace
```
It verifies `master agentx`, `agentXSocket tcp:localhost:705`, duplicate `agentaddress` lines,
whether `lo` is up with `127.0.0.1`/`::1` inside the namespace, whether port 705 is actually
listening there, and the ownership of the AgentX socket directory.

If the agent is running but the IF-MIB looks empty, separate the two layers:
```
sudo /usr/sbin/vpp-snmp-agent -dump      # what the agent would serve
snmpwalk -v2c -c public 127.0.0.1 1.3.6.1.2.1.2.2.1.2
```
`-dump` prints one `OID type value` line per varbind, so an empty or short list
means the collector found nothing (VPP API/statseg not visible from that
namespace), while a long list that snmpwalk cannot see means an snmpd view or
community problem.

Debian/Ubuntu restrict the read communities to `view systemonly`, which only
covers `.1.3.6.1.2.1.1` and `.1.3.6.1.2.1.25.1`, so IF-MIB answers
`No Such Object` even though the subagent works. `install.sh` adds a `vppif`
view covering ifTable/ifXView; if you manage snmpd.conf yourself, add:
```
view   vppif  included   .1.3.6.1.2.1.1
view   vppif  included   .1.3.6.1.2.1.2
view   vppif  included   .1.3.6.1.2.1.25
view   vppif  included   .1.3.6.1.2.1.31.1.1
view   vppif  included   .1.3.6.1.4.1.2021
view   vppif  included   .1.3.6.1.4.1.8072.9999.1
rocommunity public default -V vppif
```
`.25` (HOST-RESOURCES) and `.2021` (UCD) are served by snmpd from the OS, which is where disk
usage, CPU load and host memory come from. snmpd honours the **first** matching `rocommunity`
line, so replace an existing `-V systemonly` one rather than appending (`install.sh` does this
for you).

The two failure modes it catches:

- `snmpd: Error opening specified endpoint "127.0.0.1"` — `lo` is down inside the namespace (a
  fresh namespace starts with `lo` DOWN), so snmpd cannot bind. The shipped unit runs
  `ip netns exec <netns> ip link set lo up` first. A duplicate `agentaddress` line produces the
  same message, because the second bind fails with `EADDRINUSE`.
- `vpp-snmp-agent: connect to localhost:705: connection refused` — nothing listens there. Usually
  `/etc/snmp/snmpd.conf` lacks the AgentX socket line. Add:
  ```
  master       agentx
  agentXSocket tcp:localhost:705
  ```
  Without `agentXSocket`, snmpd opens the default unix socket only (`/var/agentx/master`), and the
  agent's TCP connect is refused. The agent logs this once and retries quietly.

## Packaging

Each tagged release publishes prebuilt Linux archives **and** native packages built with
[nfpm](https://nfpm.goreleaser.com):

| Package | Arch | Install |
| --- | --- | --- |
| `vpp-snmp-agent_<version>_<arch>.deb` | amd64, arm64 | `sudo dpkg -i ...deb` |
| `vpp-snmp-agent-<version>-1.<arch>.rpm` | x86_64, aarch64 | `sudo rpm -i ...rpm` |

One-liners for the latest release (`VERSION=v0.3.1`):
```
# Debian/Ubuntu (amd64; use arm64 on ARM)
V=v0.3.1; curl -fsSLO https://github.com/Santainetwork/vpp-snmp-agent/releases/download/$V/vpp-snmp-agent_${V#v}_amd64.deb
sudo dpkg -i vpp-snmp-agent_${V#v}_amd64.deb

# RHEL/Fedora (x86_64; use aarch64 on ARM)
V=v0.3.1; curl -fsSLO https://github.com/Santainetwork/vpp-snmp-agent/releases/download/$V/vpp-snmp-agent-${V#v}-1.x86_64.rpm
sudo rpm -i vpp-snmp-agent-${V#v}-1.x86_64.rpm
```
Per-arch checksums are attached as `SHA256SUMS-amd64` / `SHA256SUMS-arm64`.

Both ship `/usr/sbin/vpp-snmp-agent`, the two template systemd units, and
`/etc/vpp/vpp-snmp-agent.yaml` (marked as a config file, so upgrades keep local edits).
Debian packages depend on `snmpd`. Enable the stack after install:
```
sudo systemctl enable --now snmpd@<netns> vpp-snmp-agent@<netns>
```

Build packages locally: `make package` (requires `nfpm`, `go install github.com/goreleaser/nfpm/v2/cmd/nfpm@latest`).

## Support and contributions

This is a community project: issues and pull requests are welcome at
<https://github.com/Santainetwork/vpp-snmp-agent/issues>. No commercial support or SLA is
implied. Compatible only with the current production VPP release on
[Gerrit](https://gerrit.fd.io/r/q/repo:vpp); backward compatibility is not a goal. Bug reports
against the code are welcome. See `LICENSE`.
