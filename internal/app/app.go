// Package app wires the AgentX server, VPP inventory/stats collectors and the
// IF-MIB renderer into the long-running poll loop that replaced the Python daemon.
package app

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"sync"
	"time"

	"github.com/santainetwork/vpp-snmp-agent/internal/agentx"
	"github.com/santainetwork/vpp-snmp-agent/internal/mib"
	"github.com/santainetwork/vpp-snmp-agent/internal/vpp"
)

// Options configures a new App.
type Options struct {
	AgentAddress string        // snmpd AgentX socket: "localhost:705" or "/var/agentx/master"
	PollPeriod   time.Duration // VPP re-poll interval
	ConfigPath   string        // optional vppcfg YAML
	Debug        bool          // verbose logging
	AgentXDebug  bool          // PDU-level logging
	// DumpOnly prints the collected dataset and exits, without touching
	// AgentX. Useful to tell "agent has no data" from "snmpd view hides it".
	DumpOnly bool
}

const (
	ifTableOID  = "1.3.6.1.2.1.2.2.1"
	ifXTableOID = "1.3.6.1.2.1.31.1.1.1"
	// vppSystemOID carries VPP-only gauges (memory, workers, vector rate),
	// read from the stat segment instead of the host.
	vppSystemOID = "1.3.6.1.4.1.8072.9999.1"
)

type App struct {
	opts   Options
	log    *slog.Logger
	mu     sync.Mutex
	cfg    mib.Config
	vpp    *vpp.Client
	agent  *agentx.Agent
	ctx    context.Context
	cancel context.CancelFunc
	wg     sync.WaitGroup

	// lastPollErr throttles VPP error logging: a down VPP would otherwise log
	// once per poll period forever.
	lastPollErr string
	lastPollLog time.Time
}

// New creates the app: loads YAML, connects to VPP API + statseg, prepares AgentX.
func New(opts Options) (*App, error) {
	if opts.AgentAddress == "" {
		opts.AgentAddress = "localhost:705"
	}
	if opts.PollPeriod <= 0 {
		opts.PollPeriod = 30 * time.Second
	}
	logger := slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{
		Level: levelFor(opts.Debug),
	}))

	cfg, err := mib.LoadConfig(opts.ConfigPath)
	if err != nil {
		// Same as the Python agent: an unreadable optional config is not fatal,
		// the agent just serves ifAlias == ifName.
		logger.Warn("config not loaded, continuing without it",
			"path", opts.ConfigPath, "err", err)
	} else if opts.ConfigPath != "" {
		logger.Info("loaded vppcfg", "path", opts.ConfigPath)
	}

	ctx, cancel := context.WithCancel(context.Background())
	client := vpp.NewClient(vpp.Options{Logger: logger, PollPeriod: opts.PollPeriod})
	if err := client.Connect(ctx); err != nil {
		// Do not exit: VPP may still be starting, or the sockets may appear
		// later. update() retries every poll period and the agent keeps
		// serving the last dataset meanwhile.
		logger.Warn("vpp not reachable yet, will retry", "err", err)
	}

	a := &App{
		opts: opts, log: logger, cfg: cfg,
		vpp: client, ctx: ctx, cancel: cancel,
	}
	a.agent = agentx.NewAgent(opts.AgentAddress, opts.PollPeriod, opts.AgentXDebug,
		a.setup, a.update)
	a.agent.SetConnectHint(agentxHint(opts.AgentAddress))
	return a, nil
}

// agentxHint turns the opaque "connection refused" into something actionable.
func agentxHint(addr string) string {
	return fmt.Sprintf(
		"waiting for the AgentX master on %s. Ensure snmpd is running in the same "+
			"namespace and /etc/snmp/snmpd.conf contains:\n"+
			"    master       agentx\n"+
			"    agentXSocket tcp:%s\n"+
			"then: sudo systemctl restart snmpd\n"+
			"diagnose with: sudo /usr/lib/vpp-snmp-agent/doctor.sh",
		addr, addr)
}

func levelFor(debug bool) slog.Level {
	if debug {
		return slog.LevelDebug
	}
	return slog.LevelInfo
}

// Dump prints every OID/value the agent would serve, then returns. The output
// is one "OID type value" line per varbind, sorted by OID.
func (a *App) Dump() error {
	ds := a.update()
	if ds == nil {
		return fmt.Errorf("no data collected (VPP API/statseg unreachable?)")
	}
	oids, data := ds.Data()
	for _, oid := range oids {
		v := data[oid]
		fmt.Printf("%s %d %v\n", oid, v.Type, v.Value)
	}
	fmt.Printf("# %d varbinds\n", len(oids))
	return nil
}

// Run blocks: it registers IF-MIB subtrees, primes the dataset, then serves AgentX
// GET/GETNEXT while re-polling VPP on the configured period.
func (a *App) Run() error {
	a.log.Info("starting", "agentx", a.opts.AgentAddress, "period", a.opts.PollPeriod)
	return a.agent.Run()
}

// Stop terminates the poll loop and releases VPP + AgentX resources.
func (a *App) Stop() {
	a.cancel()
	a.agent.Stop()
	a.vpp.Disconnect()
	a.wg.Wait()
}

// setup runs once from agentx.Agent before the serving loop starts.
func (a *App) setup() bool {
	a.agent.Register(ifTableOID, ifXTableOID, vppSystemOID)
	return true
}

// update is invoked periodically; it returns nil when VPP is unreachable so the
// agent keeps serving the last good dataset (Python behaviour).
func (a *App) update() *agentx.DataSet {
	snap, err := a.snapshot()
	if err != nil {
		a.logPollErr(err)
		return nil
	}
	a.muLock(func() { a.lastPollErr, a.lastPollLog = "", time.Time{} })

	ds := mib.Build(snap)
	if sys, err := a.vpp.System(a.ctx); err == nil {
		ds.Merge(mib.BuildSystem(mib.SystemStats{
			VectorRate:       sys.VectorRate,
			NumWorkerThreads: sys.NumWorkerThreads,
			InputRate:        sys.InputRate,
			MemTotal:         sys.MemTotal,
			MemUsed:          sys.MemUsed,
			MemFree:          sys.MemFree,
			HeapTotal:        sys.HeapTotal,
			BuffersUsed:      sys.BuffersUsed,
			BuffersCached:    sys.BuffersCached,
		}))
	} else {
		a.logPollErr(err)
	}
	return ds
}

// muLock guards the throttling fields; AgentX calls update from its own loop.
func (a *App) muLock(fn func()) {
	a.mu.Lock()
	fn()
	a.mu.Unlock()
}

// logPollErr logs a VPP error once, then again only every 5 minutes or when the
// message changes.
func (a *App) logPollErr(err error) {
	msg := err.Error()
	a.mu.Lock()
	quiet := msg == a.lastPollErr && time.Since(a.lastPollLog) < 5*time.Minute
	a.lastPollErr, a.lastPollLog = msg, time.Now()
	a.mu.Unlock()
	if !quiet {
		a.log.Error("vpp poll failed", "err", msg)
	}
}

func (a *App) snapshot() (mib.Snapshot, error) {
	ctx, cancel := context.WithTimeout(a.ctx, 5*time.Second)
	defer cancel()

	ifaces, err := a.vpp.Interfaces(ctx)
	if err != nil {
		return mib.Snapshot{}, err
	}
	pairs, _ := a.vpp.LCPPairs(ctx)
	names, counters, err := a.vpp.InterfaceCounters(ctx)
	if err != nil {
		return mib.Snapshot{}, err
	}
	return mib.Snapshot{
		Names:    names,
		Counters: counters,
		Ifaces:   ifaces,
		LCPPairs: pairs,
		Config:   a.cfg,
	}, nil
}
