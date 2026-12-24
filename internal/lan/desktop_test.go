// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package lan

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/pepedd864/open-remote/internal/signal/proto"
)

func TestOnlyTrustedPeersSeeDesktopOccupancy(t *testing.T) {
	a, b := fixtureFor(t, "a"), fixtureFor(t, "b")
	b.reportUsage("lan")
	probe := func(want string) {
		t.Helper()
		if err := a.discover(command{Kind: "probe", Address: b.address}); err != nil {
			t.Fatal(err)
		}
		if got := a.event(t, "seen")["usage"]; got != want {
			t.Fatalf("got %v, expected %v", got, want)
		}
	}
	probe("")
	pairFixtures(t, a, b, true)
	probe("lan")
	b.reportUsage("account")
	probe("account")
	b.reportUsage("")
	probe("")
	b.forget(a.self.ID)
	b.reportUsage("lan")
	probe("")
}

func TestDesktopHandoff(t *testing.T) {
	for _, name := range []string{"account", "deny", "view-only", "auto", "canceled", "revoked", "in-progress"} {
		t.Run(name, func(t *testing.T) {
			a, b := fixtureFor(t, "a"), fixtureFor(t, "b")
			pairFixtures(t, a, b, true)
			old := &desktopSession{ready: name != "in-progress", replace: make(chan struct{}), done: make(chan struct{})}
			b.mu.Lock()
			b.desktop = old
			b.usage = "lan"
			if name == "account" {
				b.usage = "account"
			}
			b.automatic[a.self.ID] = name == "auto"
			b.mu.Unlock()
			responses := make(chan string, 1)
			ack := make(chan struct{})
			finished := make(chan struct{})
			go func() {
				defer close(finished)
				_ = a.dial(b.address, false, func(c *wire) error {
					if err := c.write(hello{Kind: "session", Device: a.self, Target: b.self.ID, Mode: proto.ModeControl, Profile: "balanced"}); err != nil {
						return err
					}
					var m message
					if err := c.read(&m); err != nil {
						return err
					}
					responses <- m.Kind
					if m.Kind == "handoff" {
						select {
						case <-ack:
						case <-t.Context().Done():
							return nil
						}
						if name == "canceled" {
							return nil
						}
						return c.write(message{Kind: "handoff-ready"})
					}
					return nil
				})
			}()
			expect := func(kind string) {
				t.Helper()
				select {
				case got := <-responses:
					if got != kind {
						t.Fatal(got, kind)
					}
				case <-time.After(4 * time.Second):
					t.Fatal("no viewer reply", kind)
				}
			}
			if name == "account" || name == "in-progress" {
				expect("busy")
			} else {
				if name != "auto" {
					e := b.event(t, "handoff")
					if e["id"] != a.self.ID || e["mode"] != "control" {
						t.Fatal("unbound approval")
					}
					b.mu.Lock()
					reply := b.replies[e["ref"].(string)]
					b.mu.Unlock()
					answer := "view"
					if name == "deny" {
						answer = "deny"
					}
					data, _ := json.Marshal(event{"mode": answer})
					reply <- data
				}
				if name == "deny" {
					expect("denied")
				} else {
					expect("handoff")
					select {
					case <-old.replace:
						t.Fatal("replaced before viewer acknowledgment")
					default:
					}
					if name == "revoked" {
						b.forget(a.self.ID)
					}
					close(ack)
				}
			}
			select {
			case <-finished:
			case <-time.After(4 * time.Second):
				t.Fatal("viewer did not finish")
			}
			if name == "view-only" || name == "auto" {
				select {
				case <-old.replace:
				case <-time.After(time.Second):
					t.Fatal("no release")
				}
				b.mu.Lock()
				if b.desktop != old || !b.switching {
					t.Error("new owner started before old owner left")
				}
				b.mu.Unlock()
				b.releaseDesktop(old)
				if b.event(t, "prepare")["role"] != "host" {
					t.Error("wrong worker")
				}
			} else {
				select {
				case <-old.replace:
					t.Fatal("a denied or stale request interrupted the session")
				case <-time.After(50 * time.Millisecond):
				}
			}
		})
	}
}
