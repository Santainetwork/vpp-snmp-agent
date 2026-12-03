package agentx

import (
	"bytes"
	"log"
	"strings"
	"testing"
)

func TestLogOnceDedup(t *testing.T) {
	var buf bytes.Buffer
	log.SetOutput(&buf)
	defer log.SetOutput(nil)

	a := &Agent{}
	for _, m := range []string{"a", "a", "a", "b", "b"} {
		a.logOnce(m)
	}
	if got := strings.Count(buf.String(), "\n"); got != 2 {
		t.Fatalf("logOnce wrote %d lines, want 2: %q", got, buf.String())
	}
}
