// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
)

func TestWithoutTURNStripsTURN(t *testing.T) {
	in := []ICEServer{
		{URLs: []string{"stun:stun.example:3478", "turn:turn.example:3478?transport=udp"}, Username: "u", Credential: "c"},
		{URLs: []string{"turns:turn.example:5349"}},
		{URLs: []string{"stun:other.example:3478"}},
	}
	out := withoutTURN(in)
	if len(out) != 2 {
		t.Fatalf("expected 2 servers, got %d: %#v", len(out), out)
	}
	if len(out[0].URLs) != 1 || out[0].URLs[0] != "stun:stun.example:3478" {
		t.Fatalf("first server = %#v", out[0])
	}
	if out[0].Username != "" || out[0].Credential != "" {
		t.Fatalf("TURN credentials leaked: %#v", out[0])
	}
	if len(out[1].URLs) != 1 || out[1].URLs[0] != "stun:other.example:3478" {
		t.Fatalf("second server = %#v", out[1])
	}
}

func TestRelayListStore(t *testing.T) {
	store := accountsForTest(t)
	a := Credentials{User: "a@example.com", Password: "test password 001"}
	b := Credentials{User: "b@example.com", Password: "test password 001"}
	if err := store.register(a); err != nil {
		t.Fatal(err)
	}
	if err := store.register(b); err != nil {
		t.Fatal(err)
	}
	rl, err := store.RelayList()
	if err != nil {
		t.Fatal(err)
	}
	if rl.Mode != RelayListOff || len(rl.Users) != 0 {
		t.Fatalf("default list = %+v", rl)
	}
	if err := store.SetRelayList(RelayList{Mode: RelayListWhitelist, Users: []string{"B@example.com", "a@example.com", "b@example.com"}}); err != nil {
		t.Fatal(err)
	}
	rl, err = store.RelayList()
	if err != nil {
		t.Fatal(err)
	}
	if rl.Mode != RelayListWhitelist || len(rl.Users) != 2 || rl.Users[0] != "a@example.com" || rl.Users[1] != "b@example.com" {
		t.Fatalf("stored list = %+v", rl)
	}
	if err := store.SetRelayList(RelayList{Mode: RelayListBlacklist, Users: nil}); err != nil {
		t.Fatal(err)
	}
	if rl, _ = store.RelayList(); rl.Mode != RelayListBlacklist || len(rl.Users) != 0 {
		t.Fatalf("empty blacklist = %+v", rl)
	}
	if err := store.SetRelayList(RelayList{Mode: "bogus"}); err == nil {
		t.Fatal("invalid mode accepted")
	}
	if err := store.SetRelayList(RelayList{Mode: RelayListWhitelist, Users: []string{"missing@example.com"}}); err == nil {
		t.Fatal("missing account accepted")
	}
}

func TestAdminRelayListEndpoint(t *testing.T) {
	store := accountsForTest(t)
	creds := Credentials{User: "relay-wl@example.com", Password: "test password 001"}
	if err := store.register(creds); err != nil {
		t.Fatal(err)
	}
	_, b := newServer(ServerConfig{Accounts: store})
	req := httptest.NewRequest("PUT", "/admin/api/relay-list", strings.NewReader(`{"mode":"blacklist","users":["relay-wl@example.com"]}`))
	w := httptest.NewRecorder()
	b.adminRelayListSet(w, req, identity{User: "admin@example.com"})
	if w.Code != 200 {
		t.Fatalf("PUT status %d body %s", w.Code, w.Body.String())
	}
	get := httptest.NewRecorder()
	b.adminRelayListGet(get, httptest.NewRequest("GET", "/admin/api/relay-list", nil), identity{User: "admin@example.com"})
	if get.Code != 200 || !strings.Contains(get.Body.String(), `"mode":"blacklist"`) || !strings.Contains(get.Body.String(), `"relay-wl@example.com"`) {
		t.Fatalf("GET status %d body %s", get.Code, get.Body.String())
	}
	bad := httptest.NewRecorder()
	b.adminRelayListSet(bad, httptest.NewRequest("PUT", "/admin/api/relay-list", strings.NewReader(`{"mode":"bogus"}`)), identity{User: "admin@example.com"})
	if bad.Code != 400 {
		t.Fatalf("invalid mode status %d body %s", bad.Code, bad.Body.String())
	}
	bad = httptest.NewRecorder()
	b.adminRelayListSet(bad, httptest.NewRequest("PUT", "/admin/api/relay-list", strings.NewReader(`{"mode":"whitelist","users":["missing@example.com"]}`)), identity{User: "admin@example.com"})
	if bad.Code != 400 {
		t.Fatalf("unknown account status %d body %s", bad.Code, bad.Body.String())
	}
	// Saving must be filterable in the audit log, not just visible unfiltered.
	found := false
	for _, kind := range auditTypes {
		if kind == "admin_relay_list" {
			found = true
			break
		}
	}
	if !found {
		t.Fatal("admin_relay_list missing from auditTypes")
	}
}

func TestRelayListPolicy(t *testing.T) {
	for _, test := range []struct {
		name        string
		relayOnly   bool
		relayOff    bool
		viewerRelay bool
		mode        string
		listed      bool
		noTURN      bool
		wantForce   bool
		wantTURN    bool
		wantErr     bool
	}{
		// Off: existing server-wide switches.
		{"fallback relay-off strips TURN", false, true, false, "", false, false, false, false, false},
		{"fallback relay-only forces relay", true, false, false, "", false, false, true, true, false},
		{"fallback relay-only rejects missing TURN", true, false, false, "", false, true, false, false, true},
		// Whitelist: listed accounts may relay (not forced); unlisted are denied.
		{"whitelist listed allows relay without forcing", false, false, false, RelayListWhitelist, true, false, false, true, false},
		{"whitelist listed overrides relay-off without forcing", false, true, false, RelayListWhitelist, true, false, false, true, false},
		{"whitelist listed overrides global relay-only without forcing", true, false, false, RelayListWhitelist, true, false, false, true, false},
		{"whitelist listed honors explicit relay request", false, false, true, RelayListWhitelist, true, false, true, true, false},
		{"whitelist listed rejects missing TURN when relay requested", false, false, true, RelayListWhitelist, true, true, false, false, true},
		{"whitelist unlisted denied over relay-only", true, false, false, RelayListWhitelist, false, false, false, false, false},
		{"whitelist unlisted rejects relay request", false, false, true, RelayListWhitelist, false, false, false, false, true},
		// Blacklist: listed accounts are denied; unlisted may relay (not forced).
		{"blacklist listed denies over relay-only", true, false, false, RelayListBlacklist, true, false, false, false, false},
		{"blacklist listed rejects relay request", false, false, true, RelayListBlacklist, true, false, false, false, true},
		{"blacklist unlisted allows relay without forcing", false, false, false, RelayListBlacklist, false, false, false, true, false},
		{"blacklist unlisted overrides relay-off without forcing", false, true, false, RelayListBlacklist, false, false, false, true, false},
		{"blacklist unlisted overrides global relay-only without forcing", true, false, false, RelayListBlacklist, false, false, false, true, false},
		{"blacklist unlisted honors explicit relay request", true, false, true, RelayListBlacklist, false, false, true, true, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			store := accountsForTest(t)
			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			defer cancel()
			ice := func(time.Time) []ICEServer {
				if test.noTURN {
					return []ICEServer{{URLs: []string{"stun:127.0.0.1:3478"}}}
				}
				return []ICEServer{
					{URLs: []string{"stun:127.0.0.1:3478"}},
					{URLs: []string{"turn:127.0.0.1:3478?transport=udp"}, Username: "u", Credential: "p"},
				}
			}
			handler := NewServer(ServerConfig{Accounts: store, RelayOnly: test.relayOnly, RelayDisabled: test.relayOff, IssueICE: ice})
			var handlers sync.WaitGroup
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				handlers.Add(1)
				defer handlers.Done()
				handler.ServeHTTP(w, r)
			}))
			var conns []*websocket.Conn
			t.Cleanup(func() {
				for _, conn := range conns {
					conn.CloseNow()
				}
				server.Close()
				handlers.Wait()
			})
			credentials := Credentials{User: "relay-test@example.com", Password: "test password 001"}
			phone := seedAccountSession(t, store, server.URL, credentials)
			if test.mode != "" {
				if !test.listed {
					if err := store.register(Credentials{User: "other@example.com", Password: "test password 001"}); err != nil {
						t.Fatal(err)
					}
				}
				users := []string{"other@example.com"}
				if test.listed {
					users = []string{credentials.User}
				}
				if err := store.SetRelayList(RelayList{Mode: test.mode, Users: users}); err != nil {
					t.Fatal(err)
				}
			}
			hostID := strings.Repeat("b", 32)
			var desktop AccountSession
			accountRequest(t, server.URL, "POST", "/api/accounts/login", "", Credentials{User: credentials.User, Password: credentials.Password, Device: &sigproto.LoginDevice{ID: hostID, Name: "Desktop", Platform: "linux"}}, 200, &desktop)
			dial := func(role, token string) *websocket.Conn {
				conn, err := DialAuthorized(ctx, server.URL, role, token)
				if err != nil {
					t.Fatal(err)
				}
				conns = append(conns, conn)
				return conn
			}
			send := func(conn *websocket.Conn, msg Message) {
				t.Helper()
				if err := Write(ctx, conn, msg); err != nil {
					t.Fatal(err)
				}
			}
			read := func(conn *websocket.Conn, kind string) Message {
				t.Helper()
				msg, err := Read(ctx, conn)
				if err != nil || msg.Kind != kind {
					t.Fatalf("got %+v, expected %q: %v", msg, kind, err)
				}
				return msg
			}
			phoneDevice := Device{ID: strings.Repeat("a", 32), Name: "Phone", Platform: "android"}
			hostDevice := Device{ID: hostID, Name: "Desktop", Platform: "linux", Accepts: true, AppVersion: "0.4.0"}
			presence := dial("account/presence", phone.Token)
			send(presence, Message{Kind: "register", Device: &phoneDevice})
			read(presence, "ready")
			desktopPresence := dial("account/presence", desktop.Token)
			appDevice := hostDevice
			appDevice.Accepts = false
			send(desktopPresence, Message{Kind: "register", Device: &appDevice})
			read(desktopPresence, "ready")
			host := dial("account/host", desktop.Token)
			send(host, Message{Kind: "register", Device: &hostDevice})
			read(host, "ready")

			viewer := dial("controller", phone.Token)
			send(viewer, Message{Kind: "join", Target: hostID, Source: phoneDevice.ID, Mode: ModeControl, RelayOnly: test.viewerRelay})
			read(viewer, "waiting")
			read(host, "request")
			send(host, Message{Kind: "approval", Mode: ModeControl})
			if test.wantErr {
				for _, peer := range []*websocket.Conn{viewer, host} {
					response, err := Read(ctx, peer)
					if err != nil || response.Kind != "error" {
						t.Fatalf("wanted relay denial, got %+v, %v", response, err)
					}
				}
				return
			}
			hostAccepted := read(host, "accepted")
			viewerAccepted := read(viewer, "accepted")
			for name, accepted := range map[string]Message{"host": hostAccepted, "viewer": viewerAccepted} {
				if accepted.RelayOnly != test.wantForce {
					t.Fatalf("%s RelayOnly = %v, want %v", name, accepted.RelayOnly, test.wantForce)
				}
				if got := sigproto.HasTURN(accepted.ICEServers); got != test.wantTURN {
					t.Fatalf("%s HasTURN = %v, want %v: %+v", name, got, test.wantTURN, accepted.ICEServers)
				}
			}
		})
	}
}
