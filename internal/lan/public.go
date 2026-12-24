// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package lan

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"net"
	"net/netip"
	"time"
)

// Some schools and companies use public addresses inside their own network.
// Nothing tells such a subnet from the rest of the internet, so a host answers
// public addresses only while the user allows it, and a stranger must present
// the one-time ticket from the pairing code before learning anything.

const (
	ticketLife      = 5 * time.Minute
	publicPending   = 8 // unauthenticated connections in total
	publicPerHost   = 3
	publicRejects   = 60 // per address and minute
	publicRejectAge = time.Minute
)

var reservedNets = func() (nets []netip.Prefix) {
	for _, s := range []string{
		"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "192.88.99.0/24",
		"198.18.0.0/15", // proxy software hands these out as fake addresses
		"198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4",
	} {
		nets = append(nets, netip.MustParsePrefix(s))
	}
	return
}()

func publicAddress(ip net.IP) bool {
	addr, ok := netip.AddrFromSlice(ip.To4())
	if !ok || !addr.IsGlobalUnicast() || addr.IsPrivate() {
		return false
	}
	for _, reserved := range reservedNets {
		if reserved.Contains(addr) {
			return false
		}
	}
	return true
}

type rejects struct {
	count int
	since time.Time
}

// publicGate is guarded by node.mu.
type publicGate struct {
	allowed  bool
	codeOpen bool
	ticket   string
	expires  time.Time
	inbound  map[net.Conn]string // every accepted public connection
	pending  map[string]int      // unauthenticated, by address
	waiting  int
	rejected map[string]rejects
}

// enterPublic admits a connection from a public address. The caller must call
// known once the peer is authenticated, and leave when the connection ends.
func (n *node) enterPublic(c net.Conn, ip string) (known func(), leave func(ok bool), admitted bool) {
	n.mu.Lock()
	defer n.mu.Unlock()
	g := &n.public
	r := g.rejected[ip]
	if time.Since(r.since) >= publicRejectAge {
		delete(g.rejected, ip)
		r = rejects{}
	}
	if !g.allowed || r.count >= publicRejects || g.waiting >= publicPending || g.pending[ip] >= publicPerHost {
		return nil, nil, false
	}
	g.inbound[c] = ip
	g.pending[ip]++
	g.waiting++
	waiting := true
	settle := func() {
		if !waiting {
			return
		}
		waiting = false
		g.waiting--
		if g.pending[ip]--; g.pending[ip] == 0 {
			delete(g.pending, ip)
		}
	}
	return func() { n.mu.Lock(); settle(); n.mu.Unlock() }, func(ok bool) {
		n.mu.Lock()
		defer n.mu.Unlock()
		settle()
		delete(g.inbound, c)
		if ok {
			return
		}
		for host, old := range g.rejected {
			if time.Since(old.since) >= publicRejectAge {
				delete(g.rejected, host)
			}
		}
		r := g.rejected[ip]
		if r.count == 0 {
			r.since = time.Now()
		}
		r.count++
		if r.count > 1 || len(g.rejected) < 4096 {
			g.rejected[ip] = r
		}
	}, true
}

// allowPublic closes every public connection when the user withdraws access.
func (n *node) allowPublic(allow bool) {
	n.mu.Lock()
	n.public.allowed = allow
	if !allow {
		n.public.ticket = ""
		for c := range n.public.inbound {
			c.Close()
		}
	}
	n.mu.Unlock()
	n.issueTicket()
}

// showCode tracks whether the pairing code is on screen. A copied link keeps
// working after the code closes, until its ticket expires.
func (n *node) showCode(open bool) {
	n.mu.Lock()
	n.public.codeOpen = open
	if open {
		// Opening the pairing address shows that the user wants to pair.
		clear(n.refused)
	}
	n.mu.Unlock()
	n.issueTicket()
}

func (n *node) issueTicket() {
	n.mu.Lock()
	g := &n.public
	if !g.allowed || !g.codeOpen {
		n.mu.Unlock()
		return
	}
	secret := make([]byte, 32)
	rand.Read(secret)
	g.ticket, g.expires = hex.EncodeToString(secret), time.Now().Add(ticketLife)
	e := event{"kind": "ticket", "ticket": g.ticket, "pin": n.self.Pin}
	n.mu.Unlock()
	n.emit(e)
}

func (n *node) checkTicket(value string, spend bool) bool {
	n.mu.Lock()
	g := &n.public
	ok := g.allowed && g.ticket != "" && time.Now().Before(g.expires) &&
		subtle.ConstantTimeCompare([]byte(value), []byte(g.ticket)) == 1
	if ok && spend {
		g.ticket = ""
	}
	n.mu.Unlock()
	if ok && spend {
		n.issueTicket()
	}
	return ok
}

// publicTarget reports whether address lies outside every local or routed
// network. Such a host must prove an identity that is already known.
func (n *node) publicTarget(address string) bool {
	a, err := netip.ParseAddrPort(address)
	if err != nil {
		return false
	}
	ip := net.IP(a.Addr().AsSlice())
	return !n.allowed(ip) && !n.routable(ip) && n.internet(ip)
}

func (n *node) pairedPin(pin string) bool {
	n.mu.Lock()
	defer n.mu.Unlock()
	for _, p := range n.peers {
		if p.Pin == pin {
			return true
		}
	}
	return false
}
