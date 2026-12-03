package agentx

import (
	"encoding/binary"
	"testing"
)

// buildGetBulk encodes a GETBULK PDU the way a master agent does: header,
// nonRepeaters/maxRepetitions, then the OIDs (each as start+end pair of the
// same OID with include=0).
func buildGetBulk(nonRep, maxRep uint16, oids ...string) []byte {
	payload := make([]byte, 4)
	binary.BigEndian.PutUint16(payload, nonRep)
	binary.BigEndian.PutUint16(payload[2:], maxRep)
	for _, oid := range oids {
		payload = append(payload, encodeOID(oid, false)...)
	}
	header := make([]byte, 20)
	header[0], header[1], header[2] = 1, byte(PDU_GETBULK), 0x10
	binary.BigEndian.PutUint32(header[16:], uint32(len(payload)))
	return append(header, payload...)
}

func TestDecodeGetBulk(t *testing.T) {
	p, err := DecodePDU(buildGetBulk(0, 10, "1.3.6.1.2.1.2.2.1.1", "1.3.6.1.2.1.31.1.1.1.1"))
	if err != nil {
		t.Fatalf("DecodePDU: %v", err)
	}
	if p.Type != PDU_GETBULK || p.MaxRepetitions != 10 || p.NonRepeaters != 0 {
		t.Fatalf("unexpected header: %+v", p)
	}
	if len(p.RangeList) != 2 || p.RangeList[1].StartOID != "1.3.6.1.2.1.31.1.1.1.1" {
		t.Fatalf("unexpected ranges: %+v", p.RangeList)
	}
}

// bulkServe is the GETBULK expansion used by Network.Run, extracted for tests.
func bulkServe(idx []string, data map[string]VarBind, req *PDU) []VarBind {
	var out []VarBind
	nonRep := int(req.NonRepeaters)
	if nonRep > len(req.RangeList) {
		nonRep = len(req.RangeList)
	}
	maxRep := min(int(req.MaxRepetitions), maxBulkRepetitions)
	for _, r := range req.RangeList[:nonRep] {
		if oid := getNextOID(idx, data, r.StartOID, r.EndOID); oid != "" {
			out = append(out, data[oid])
		} else {
			out = append(out, VarBind{Type: TYPE_ENDOFMIBVIEW, Name: r.StartOID})
		}
	}
	repeaters := req.RangeList[nonRep:]
	cursor := make([]string, len(repeaters))
	for i, r := range repeaters {
		cursor[i] = r.StartOID
	}
	for rep := 0; rep < maxRep; rep++ {
		done := true
		for i := range repeaters {
			oid := getNextOID(idx, data, cursor[i], repeaters[i].EndOID)
			if oid == "" {
				out = append(out, VarBind{Type: TYPE_ENDOFMIBVIEW, Name: cursor[i]})
				continue
			}
			done = false
			cursor[i] = oid
			out = append(out, data[oid])
		}
		if done {
			break
		}
	}
	return out
}

func TestBulkWalk(t *testing.T) {
	ds := NewDataSet()
	for i := 1000; i < 1006; i++ {
		ds.Set("1.3.6.1.2.1.2.2.1.1."+itoa(i), "int", int64(i))
	}
	idx, data := ds.Data()
	req := &PDU{Type: PDU_GETBULK, MaxRepetitions: 2, RangeList: []SearchRange{
		{StartOID: "1.3.6.1.2.1.2.2.1.1.1000", EndOID: "1.3.6.1.2.1.2.2.1.1.1000"},
	}}
	got := bulkServe(idx, data, req)
	want := []string{
		"1.3.6.1.2.1.2.2.1.1.1001",
		"1.3.6.1.2.1.2.2.1.1.1002",
	}
	if len(got) != len(want) {
		t.Fatalf("got %d varbinds, want %d: %+v", len(got), len(want), got)
	}
	for i, oid := range want {
		if got[i].Name != oid {
			t.Fatalf("varbind %d = %s, want %s", i, got[i].Name, oid)
		}
	}
}

func itoa(n int) string {
	var b [20]byte
	i := len(b)
	for {
		i--
		b[i] = byte('0' + n%10)
		n /= 10
		if n == 0 {
			return string(b[i:])
		}
	}
}
