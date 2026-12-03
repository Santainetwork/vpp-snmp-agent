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

## Running in production

Meant for Ubuntu/Debian. Install snmpd, copy the unit files, then disable the default snmpd
and bring up the dataplane namespace stack:

```
sudo cp packaging/systemd/vpp-snmp-agent.service /usr/lib/systemd/system/
sudo cp packaging/systemd/snmpd-dataplane.service /usr/lib/systemd/system/
sudo cp packaging/systemd/netns-dataplane.service /usr/lib/systemd/system/
sudo cp packaging/vpp-snmp-agent.yaml /etc/vpp/vpp-snmp-agent.yaml
sudo systemctl daemon-reload
sudo systemctl stop snmpd && sudo systemctl disable snmpd
# Only if nothing else already created /var/run/netns/dataplane:
sudo systemctl enable --now netns-dataplane
sudo systemctl enable --now snmpd-dataplane
sudo systemctl enable --now vpp-snmp-agent
```

## Why three units (netns-dataplane, snmpd-dataplane, vpp-snmp-agent)

VPP's `linux-cp` plugin puts its TAP interfaces inside a dedicated network namespace (here
`dataplane`), not in the host namespace. Everything that must talk to those interfaces has to be
*inside* that namespace:

| Unit | Namespace | Job |
| --- | --- | --- |
| `netns-dataplane` | creates `dataplane` | Creates/keeps the namespace alive via `PrivateNetwork=yes`, then bind-mounts it to `/var/run/netns/dataplane` so other units can join it |
| `snmpd-dataplane` | `dataplane` | The SNMP master agent. Listens for SNMP on the dataplane addresses (the ones your NMS can reach through VPP) and listens for AgentX on `tcp:localhost:705` *inside* that namespace |
| `vpp-snmp-agent` | `dataplane` | The subagent. Also inside the namespace, so `localhost:705` is the dataplane snmpd, and `/run/vpp/*.sock` (bind-mounted by VPP) is reachable |

If snmpd ran in the host namespace instead, it would only see host interfaces, not the VPP
linux-cp TAPs, and `ifAlias`/`ifName` would never match what VPP sees. That is why the stock
`snmpd` unit is stopped and replaced by `snmpd-dataplane`.

A single-namespace setup is possible with no VPP `linux-cp` and no namespace: then just run
`snmpd` plus `vpp-snmp-agent` in the host namespace (skip `netns-dataplane` and
`snmpd-dataplane`, keep `master agentx` + `agentXSocket tcp:localhost:705` in `snmpd.conf`).

### If the namespace already exists

`netns-dataplane.service` is **opt-in and non-destructive**: it has
`ConditionPathExists=!/var/run/netns/dataplane`, so when `/var/run/netns/dataplane` already
exists (created by VPP, a VPP startup script, or another unit) the unit is skipped and the
existing namespace is used as-is. It also has no `ExecStop`, so `systemctl stop` never deletes
a namespace other services are using.

`snmpd-dataplane.service` and `vpp-snmp-agent.service` both carry
`ConditionPathExists=/var/run/netns/dataplane`, so they simply do not start if no namespace is
present instead of failing or creating one.

Check what you have before installing:
```
ip netns list                      # is 'dataplane' there?
readlink /var/run/netns/dataplane  # is it a mountpoint/bind of some pid?
systemctl status netns-dataplane vpp-snmp-agent 2>&1 | head
```
If the namespace exists and is managed elsewhere, install the package and just enable the two
units that matter:
```
sudo systemctl enable --now snmpd-dataplane vpp-snmp-agent
```
Only enable `netns-dataplane` on hosts where nothing else creates the namespace.

If your namespace is *not* named `dataplane`, override the namespace per drop-in instead of
editing units (which the package would overwrite on upgrade):
```
sudo systemctl edit snmpd-dataplane vpp-snmp-agent
# [Service]
# NetworkNamespacePath=/var/run/netns/<your-ns>
```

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

Both ship `/usr/sbin/vpp-snmp-agent`, the three systemd units, and
`/etc/vpp/vpp-snmp-agent.yaml` (marked as a config file, so upgrades keep local edits).
Debian packages depend on `snmpd`. Enable the stack after install:
```
sudo systemctl enable --now netns-dataplane snmpd-dataplane vpp-snmp-agent
```

Build packages locally: `make package` (requires `nfpm`, `go install github.com/goreleaser/nfpm/v2/cmd/nfpm@latest`).

## Support and contributions

This is a community project: issues and pull requests are welcome at
<https://github.com/Santainetwork/vpp-snmp-agent/issues>. No commercial support or SLA is
implied. Compatible only with the current production VPP release on
[Gerrit](https://gerrit.fd.io/r/q/repo:vpp); backward compatibility is not a goal. Bug reports
against the code are welcome. See `LICENSE`.
