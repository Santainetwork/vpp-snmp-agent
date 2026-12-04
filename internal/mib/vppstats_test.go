package mib

import "testing"

func TestBuildSystem(t *testing.T) {
	ds := BuildSystem(SystemStats{
		VectorRate: 1000, NumWorkerThreads: 3, InputRate: 42,
		MemTotal: 11 << 30, MemUsed: 9 << 30, MemFree: 2 << 30,
		HeapTotal: 12 << 30, BuffersUsed: 7, BuffersCached: 5,
	})
	const root = "1.3.6.1.4.1.8072.9999.1"
	cases := []struct {
		oid  string
		want any
	}{
		{root + ".2.1.0", uint64(11 << 30)}, // memTotal in bytes
		{root + ".2.2.0", uint64(9 << 30)},
		{root + ".1.2.0", uint32(3)},
	}
	for _, c := range cases {
		v, ok := ds.Get(c.oid)
		if !ok {
			t.Fatalf("missing %s", c.oid)
		}
		if v.Value != c.want {
			t.Fatalf("%s = %v, want %v", c.oid, v.Value, c.want)
		}
	}
}
