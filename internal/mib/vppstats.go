package mib

import (
	"fmt"

	"github.com/santainetwork/vpp-snmp-agent/internal/agentx"
)

// VPP system gauges, exposed as a private enterprise subtree so they never
// collide with the host's memory/CPU MIBs served by snmpd itself.
//
//	.1.3.6.1.4.1.8072.9999.1.1.1.0  vectorRate        (gauge32)
//	.1.3.6.1.4.1.8072.9999.1.1.2.0  numWorkerThreads  (gauge32)
//	.1.3.6.1.4.1.8072.9999.1.1.3.0  inputRate         (counter64)
//	.1.3.6.1.4.1.8072.9999.1.2.1.0  memTotal          (counter64, bytes)
//	.1.3.6.1.4.1.8072.9999.1.2.2.0  memUsed           (counter64, bytes)
//	.1.3.6.1.4.1.8072.9999.1.2.3.0  memFree           (counter64, bytes)
//	.1.3.6.1.4.1.8072.9999.1.2.4.0  heapMmapTotal     (counter64, bytes)
//	.1.3.6.1.4.1.8072.9999.1.3.1.0  buffersUsed       (gauge32)
//	.1.3.6.1.4.1.8072.9999.1.3.2.0  buffersCached     (gauge32)
//
// Every value is reported by VPP's own stat segment, so it describes the VPP
// process and not the host OS. That is what an operator wants when VPP memory
// is 11G in `vppctl show memory` while the host shows 2G free.
const vppSystemRoot = "1.3.6.1.4.1.8072.9999.1"

// SystemStats mirrors vpp.SystemSnapshot without importing that package.
type SystemStats struct {
	VectorRate       uint64
	NumWorkerThreads uint64
	InputRate        uint64
	MemTotal         uint64
	MemUsed          uint64
	MemFree          uint64
	HeapTotal        uint64
	BuffersUsed      uint64
	BuffersCached    uint64
}

// BuildSystem renders the VPP system subtree.
func BuildSystem(s SystemStats) *agentx.DataSet {
	ds := agentx.NewDataSet()
	set := func(col string, t string, v any) {
		ds.Set(fmt.Sprintf("%s.%s.0", vppSystemRoot, col), t, v)
	}
	set("1.1", "gauge32", u32(s.VectorRate))
	set("1.2", "gauge32", u32(s.NumWorkerThreads))
	set("1.3", "u64", s.InputRate)
	set("2.1", "u64", s.MemTotal)
	set("2.2", "u64", s.MemUsed)
	set("2.3", "u64", s.MemFree)
	set("2.4", "u64", s.HeapTotal)
	set("3.1", "gauge32", u32(s.BuffersUsed))
	set("3.2", "gauge32", u32(s.BuffersCached))
	return ds
}
