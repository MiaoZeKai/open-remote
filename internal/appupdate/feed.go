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
	"errors"
	"io"
	"net/http"
	"time"
)

// Keep both in step with apps/openremote/lib/update_feed.dart.
const feedKey = "FtTtuAe3iF7a6MuVQ0gmmSSure4MQEf5+ib/I1haIEQ="

var feedURLs = []string{
	"https://cnb.cool/openremote-app/open-remote-release/-/git/raw/main/update-feed.signed.json",
	"https://cdn.jsdelivr.net/gh/pepedd864/open-remote-releases@master/.github/update-feed.signed.json",
	"https://fastly.jsdelivr.net/gh/pepedd864/open-remote-releases@master/.github/update-feed.signed.json",
	"https://raw.githubusercontent.com/pepedd864/open-remote-releases/master/.github/update-feed.signed.json",
}

// feedLists reports whether a feed signed with key names this Windows package.
func feedLists(body []byte, key, version, digest string) bool {
	public, err := base64.StdEncoding.DecodeString(key)
	if err != nil || len(public) != ed25519.PublicKeySize {
		return false
	}
	var envelope struct {
		Payload   string `json:"payload"`
		Signature []byte `json:"signature"`
	}
	if json.Unmarshal(body, &envelope) != nil || !ed25519.Verify(public, []byte(envelope.Payload), envelope.Signature) {
		return false
	}
	var feed struct {
		Releases []struct {
			Tag    string `json:"tag_name"`
			Yanked bool   `json:"yanked"`
			Assets []struct {
				Name   string `json:"name"`
				SHA256 string `json:"sha256"`
			} `json:"assets"`
		} `json:"releases"`
	}
	if json.Unmarshal([]byte(envelope.Payload), &feed) != nil {
		return false
	}
	for _, release := range feed.Releases {
		if release.Tag != "v"+version || release.Yanked {
			continue
		}
		for _, asset := range release.Assets {
			if asset.Name == "open-remote-windows-x64.zip" && digest != "" && asset.SHA256 == digest {
				return true
			}
		}
	}
	return false
}

// signedChecksum asks every copy of the signed feed at once. One is enough.
func signedChecksum(ctx context.Context, client *http.Client, urls []string, key, version, digest string) error {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	found := make(chan bool, len(urls))
	for _, url := range urls {
		go func() {
			req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
			if err != nil {
				found <- false
				return
			}
			response, err := client.Do(req)
			if err != nil {
				found <- false
				return
			}
			defer response.Body.Close()
			body, err := io.ReadAll(io.LimitReader(response.Body, 1<<20))
			found <- err == nil && response.StatusCode == http.StatusOK && feedLists(body, key, version, digest)
		}()
	}
	for range urls {
		if <-found {
			return nil
		}
	}
	return errors.New("no signed feed lists this Windows release")
}
