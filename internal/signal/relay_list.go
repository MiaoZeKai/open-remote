// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
)

const relayListFileName = "relay-list.json"

// RelayList modes for the partial-people relay setting in /admin.
//
// The list only decides whether relay is permitted; it never forces relay.
// Whitelist: listed accounts may use relay (TURN available, P2P still allowed),
// everyone else has relay disabled. Blacklist: listed accounts have relay
// disabled, everyone else may use relay. Off keeps the server-wide flags.
const (
	RelayListOff       = ""
	RelayListWhitelist = "whitelist"
	RelayListBlacklist = "blacklist"
)

type RelayList struct {
	Mode  string   `json:"mode"`
	Users []string `json:"users"`
}

// Internal relay decisions derived from the list. These are not stored per
// account; the list mode decides them for each session.
const (
	relayPolicyAllow = "allow"
	relayPolicyOff   = "off"
)

// relayListOverride resolves the current list mode for a session. It returns
// "" when the list is off (so the server-wide switches apply), "allow" when
// relay is permitted (not required) and "off" when relay is forbidden. The
// controlling account is the viewer that initiated the session; accountless
// LAN/code sessions are not listed and take the mode default (whitelist: no
// relay, blacklist: relay allowed).
func (b *broker) relayListOverride(request joinRequest) string {
	if b.config.Accounts == nil {
		return ""
	}
	rl, err := b.config.Accounts.RelayList()
	if err != nil || rl.Mode == RelayListOff {
		return ""
	}
	user := request.viewerIdentity.User
	listed := user != "" && slices.Contains(rl.Users, canonicalUser(user))
	if rl.Mode == RelayListWhitelist {
		if listed {
			return relayPolicyAllow
		}
		return relayPolicyOff
	}
	if listed {
		return relayPolicyOff
	}
	return relayPolicyAllow
}

// RelayList reads the stored partial relay list; a missing file means Off.
func (s *AccountStore) RelayList() (RelayList, error) {
	rl := RelayList{Mode: RelayListOff, Users: []string{}}
	var stored RelayList
	err := readJSON(filepath.Join(s.directory, relayListFileName), &stored)
	if errors.Is(err, os.ErrNotExist) {
		return rl, nil
	}
	if err != nil {
		return rl, err
	}
	switch stored.Mode {
	case RelayListWhitelist, RelayListBlacklist:
	default:
		stored.Mode = RelayListOff
	}
	stored.Users = normalizeRelayListUsers(stored.Users)
	if stored.Users == nil {
		stored.Users = []string{}
	}
	return stored, nil
}

// SetRelayList validates and persists the list and its mode.
func (s *AccountStore) SetRelayList(rl RelayList) error {
	switch rl.Mode {
	case RelayListOff, RelayListWhitelist, RelayListBlacklist:
	default:
		return fmt.Errorf("无效的中继模式")
	}
	users := normalizeRelayListUsers(rl.Users)
	for _, user := range users {
		if !validEmail(user) {
			return fmt.Errorf("无效的账号：%s", user)
		}
		exists, err := s.exists(user)
		if err != nil {
			return err
		}
		if !exists {
			return fmt.Errorf("账号不存在：%s", user)
		}
	}
	if users == nil {
		users = []string{}
	}
	rl.Users = users
	return atomicJSON(filepath.Join(s.directory, relayListFileName), rl)
}

func normalizeRelayListUsers(users []string) []string {
	seen := make(map[string]bool, len(users))
	out := make([]string, 0, len(users))
	for _, raw := range users {
		user := canonicalUser(strings.TrimSpace(raw))
		if user == "" || seen[user] {
			continue
		}
		seen[user] = true
		out = append(out, user)
	}
	sort.Strings(out)
	return out
}
