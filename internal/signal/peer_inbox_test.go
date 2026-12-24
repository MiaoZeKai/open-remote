// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

func TestPeerInboxBuffersTrickleBurst(t *testing.T) {
	b := &broker{connections: make(chan struct{}, 8)}
	gotPeer := make(chan *peer, 1)
	release := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		p, cleanup := b.upgrade(w, r, "")
		if p == nil {
			return
		}
		defer cleanup()
		gotPeer <- p
		select {
		case <-release:
		case <-p.done:
		}
	}))
	defer func() {
		close(release)
		srv.Close()
	}()

	ctx := t.Context()
	wsURL := "ws" + strings.TrimPrefix(srv.URL, "http")
	client, _, err := websocket.Dial(ctx, wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer client.CloseNow()

	p := <-gotPeer
	const burst = 24
	for i := range burst {
		msg := Message{Kind: "candidate", Candidate: "candidate:1 1 udp 1 192.0.2.1 1000 typ host"}
		if i == burst-1 {
			msg.Candidate = "candidate:2 1 udp 1 192.0.2.2 2000 typ host"
		}
		if err := Write(ctx, client, msg); err != nil {
			t.Fatalf("write %d: %v", i, err)
		}
	}
	// Give readLoop time to drain the whole burst while nobody reads p.in yet.
	time.Sleep(50 * time.Millisecond)
	select {
	case <-p.done:
		t.Fatal("peer inbox overflowed and closed connection on trickle candidate burst")
	default:
	}
	for i := range burst {
		select {
		case msg := <-p.in:
			if msg.Kind != "candidate" {
				t.Fatalf("msg %d kind=%q", i, msg.Kind)
			}
		case <-time.After(time.Second):
			t.Fatalf("timed out reading candidate %d/%d", i, burst)
		}
	}
}
