// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package appupdate

import (
	"context"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestSignedChecksum(t *testing.T) {
	public, private, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	key, digest := base64.StdEncoding.EncodeToString(public), strings.Repeat("ab", 32)
	payload := `{"serial":1,"releases":[{"tag_name":"v0.4.0","assets":[{"name":"open-remote-windows-x64.zip","sha256":"` + digest + `"},{"name":"open-remote-android.apk","sha256":"` + strings.Repeat("cd", 32) + `"}]},{"tag_name":"v0.3.9","yanked":true,"assets":[{"name":"open-remote-windows-x64.zip","sha256":"` + digest + `"}]}]}`
	signed, err := json.Marshal(map[string]any{"payload": payload, "signature": ed25519.Sign(private, []byte(payload))})
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/good":
			w.Write(signed)
		case "/changed":
			w.Write([]byte(strings.Replace(string(signed), "v0.4.0", "v0.5.0", 1)))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	for _, test := range []struct {
		name, path, version, digest string
		ok                          bool
	}{
		{"listed", "/good", "0.4.0", digest, true},
		{"other version", "/good", "0.4.1", digest, false},
		{"other package", "/good", "0.4.0", strings.Repeat("cd", 32), false},
		{"withdrawn", "/good", "0.3.9", digest, false},
		{"changed", "/changed", "0.5.0", digest, false},
	} {
		urls := []string{server.URL + "/missing", server.URL + test.path}
		err := signedChecksum(context.Background(), server.Client(), urls, key, test.version, test.digest)
		if (err == nil) != test.ok {
			t.Errorf("%s: %v", test.name, err)
		}
	}
	if feedLists(signed, feedKey, "0.4.0", digest) {
		t.Error("accepted a feed signed with another key")
	}
}
