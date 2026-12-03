package agentx

import (
	"bytes"
	"log"
	"strings"
	"testing"
	"time"
)

func TestLogThrottled(t *testing.T) {
	var buf bytes.Buffer
	log.SetOutput(&buf)
	defer log.SetOutput(nil)

	a := &Agent{}
	// Same message repeated: one line. Alternating messages (the real reconnect
	// loop) must not spam either, hence the time window.
	for i := 0; i < 5; i++ {
		a.logThrottled("connect failed")
	}
	if got := strings.Count(buf.String(), "\n"); got != 1 {
		t.Fatalf("repeated message wrote %d lines, want 1: %q", got, buf.String())
	}

	// A changed message is always reported.
	a.logThrottled("session open")
	if got := strings.Count(buf.String(), "\n"); got != 2 {
		t.Fatalf("changed message wrote %d lines, want 2", got)
	}

	// Same message again after the window elapsed is reported again.
	a.mu.Lock()
	a.lastMsgAt = time.Now().Add(-6 * time.Minute)
	a.mu.Unlock()
	a.logThrottled("session open")
	if got := strings.Count(buf.String(), "\n"); got != 3 {
		t.Fatalf("post-window message wrote %d lines, want 3", got)
	}
}
