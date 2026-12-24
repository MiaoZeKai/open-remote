// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package lan

import (
	"context"
	"encoding/json"
	"net"
	"net/netip"
	"time"

	"github.com/pepedd864/open-remote/internal/devicetools"
)

// A small allowlist, independent of the account API. There are no forwarded
// URLs, filesystem paths, shell commands or port mappings in this protocol.
func service(op string) bool {
	switch op {
	case "profile", "catalog", "restart", "shutdown":
		return true
	}
	return false
}

const maxReply = 512 << 10

type response struct {
	Data json.RawMessage            `json:"data"`
	Wake *devicetools.WakeInterface `json:"wake,omitempty"`
}

func (n *node) handleService(c *wire, p identity, op string) error {
	if !service(op) {
		return errDenied
	}
	id := token()[4:36]
	ch := make(chan json.RawMessage, 1)
	n.mu.Lock()
	if len(n.replies) >= 8 {
		n.mu.Unlock()
		return errDenied
	}
	n.replies[id] = ch
	n.mu.Unlock()
	defer func() { n.mu.Lock(); delete(n.replies, id); n.mu.Unlock() }()
	n.emit(event{"kind": "request", "ref": id, "id": p.ID, "operation": op})
	select {
	case <-n.ctx.Done():
		return n.ctx.Err()
	case <-time.After(45 * time.Second):
		return errDenied
	case result := <-ch:
		if len(result) == 0 || len(result) > maxReply || !n.track(c, p.ID) {
			return errDenied
		}
		reply := response{Data: result}
		if op == "profile" {
			for _, iface := range devicetools.Interfaces() {
				prefix, err := netip.ParsePrefix(iface.Address)
				if err == nil && net.IP(prefix.Addr().AsSlice()).Equal(c.LocalAddr().(*net.TCPAddr).IP) {
					reply.Wake = &iface
					break
				}
			}
		}
		return c.write(reply)
	}
}
func (n *node) call(cmd command) event {
	out := event{"kind": "result", "ref": cmd.Ref, "id": cmd.ID}
	p, ok := n.peer(cmd.ID)
	if !ok {
		return out
	}
	if cmd.Operation == "wake" {
		ctx, cancel := context.WithTimeout(n.ctx, 3*time.Second)
		defer cancel()
		if cmd.Wake.Valid() && devicetools.Wake(ctx, cmd.Wake) == nil {
			out["data"] = event{}
		}
		return out
	}
	if !service(cmd.Operation) {
		return out
	}
	n.mu.Lock()
	address := n.address[p.ID]
	n.mu.Unlock()
	_ = n.dial(address, true, func(c *wire) error {
		if c.pin != p.Pin || !n.track(c, p.ID) {
			return errDenied
		}
		if c.write(hello{Kind: "service", Device: n.self, Target: p.ID, Mode: cmd.Operation}) != nil {
			return errDenied
		}
		// Only an authenticated, requested reply may exceed the SDP size limit.
		c.scan.Buffer(nil, maxReply+1024)
		c.SetReadDeadline(time.Now().Add(48 * time.Second))
		var reply response
		if c.read(&reply) != nil || len(reply.Data) > maxReply || !n.track(c, p.ID) {
			return errDenied
		}
		out["data"] = reply.Data
		if cmd.Operation == "profile" && reply.Wake != nil && reply.Wake.Valid() {
			prefix, _ := netip.ParsePrefix(reply.Wake.Address)
			if net.IP(prefix.Addr().AsSlice()).Equal(c.RemoteAddr().(*net.TCPAddr).IP) {
				out["wake"] = reply.Wake
			}
		}
		return nil
	})
	return out
}
