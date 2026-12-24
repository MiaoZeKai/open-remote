// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	sigclient "github.com/pepedd864/open-remote/internal/signal/client"
	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
)

func TestRefusedUpgradeNamesItsReason(t *testing.T) {
	full := &broker{connections: make(chan struct{})}
	for name, tc := range map[string]struct {
		handler http.HandlerFunc
		code    string
		text    string
	}{
		"full": {func(w http.ResponseWriter, r *http.Request) { full.upgrade(w, r, "") }, sigproto.ErrServerFull, "服务器连接数已满，请稍后再试"},
		"proxy": {func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusBadGateway) },
			sigproto.ErrServerUnavailable, "服务器暂时不可用，请稍后再试（HTTP 502）"},
	} {
		t.Run(name, func(t *testing.T) {
			srv := httptest.NewServer(tc.handler)
			defer srv.Close()
			_, err := sigclient.DialAuthorized(t.Context(), srv.URL, "controller", "token")
			var refused *sigclient.ServerError
			if !errors.As(err, &refused) || refused.Code != tc.code || err.Error() != tc.text {
				t.Fatalf("got %v; want %s %q", err, tc.code, tc.text)
			}
		})
	}
}
