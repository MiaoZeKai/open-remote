// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package agent

import (
	"encoding/json"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pepedd864/open-remote/internal/hostio"
	"github.com/pion/webrtc/v4"
)

// hostGamepad plugs one virtual pad on this computer and keeps it in step
// with the controller's. Buttons come from the reliable channel in order, so
// a short tap is never lost; sticks and triggers follow the newest sequence
// number from either channel.
type hostGamepad struct {
	emit  func(Event)
	reply func(hostio.GamepadMessage) error
	stall time.Duration

	mu       sync.Mutex
	last     uint32 // newest epoch ever accepted
	epoch    uint32 // 0: unplugged
	setup    bool
	ready    bool
	fenced   bool // the link is recovering
	stalled  bool // released after silence
	seq      uint32
	floor    uint32 // buttons at or before this were superseded by a stall
	state    hostio.GamepadState
	sent     hostio.GamepadState
	watchdog *time.Timer
	control  rateWindow
	motion   rateWindow
}

func newHostGamepad(emit func(Event), reply func(hostio.GamepadMessage) error) *hostGamepad {
	return &hostGamepad{emit: emit, reply: reply, stall: hostio.GamepadStall,
		control: rateWindow{max: 300}, motion: rateWindow{max: 250}}
}

func bindGamepad(pc *webrtc.PeerConnection, events *eventWriter, active *atomic.Pointer[webrtc.PeerConnection]) (*hostGamepad, error) {
	control, err := pc.CreateDataChannel(hostio.GamepadControl, nil)
	if err != nil {
		return nil, err
	}
	ordered, retries := false, uint16(0)
	motion, err := pc.CreateDataChannel(hostio.GamepadMotion, &webrtc.DataChannelInit{Ordered: &ordered, MaxRetransmits: &retries})
	if err != nil {
		return nil, err
	}
	g := newHostGamepad(
		func(e Event) { events.sendPeerEvent(e, pc, active) },
		func(m hostio.GamepadMessage) error {
			payload, err := json.Marshal(m)
			if err != nil {
				return err
			}
			return control.SendText(string(payload))
		})
	receive := func(reliable bool) func(webrtc.DataChannelMessage) {
		return func(data webrtc.DataChannelMessage) {
			if !data.IsString || active.Load() != pc {
				return
			}
			if m, ok := hostio.ParseGamepadRequest(data.Data); ok {
				g.request(m, reliable)
			}
		}
	}
	control.OnMessage(receive(true))
	motion.OnMessage(receive(false))
	control.OnClose(g.stop)
	motion.OnClose(g.stop)
	return g, nil
}

func (g *hostGamepad) request(m hostio.GamepadMessage, reliable bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	switch {
	case m.Kind == "gamepad-state":
		g.updateLocked(m, reliable)
	case !reliable:
	case m.Kind == "gamepad-disconnect":
		if m.Epoch == g.epoch {
			g.stopLocked()
		}
	case m.Kind == "gamepad-connect":
		if m.Epoch <= g.last || !g.control.allow() {
			return
		}
		g.stopLocked()
		g.last, g.epoch, g.setup = m.Epoch, m.Epoch, m.InstallDriver
		g.emit(Event{Kind: "gamepad-connect", Epoch: m.Epoch, PadType: m.PadType, InstallDriver: m.InstallDriver})
	}
}

func (g *hostGamepad) updateLocked(m hostio.GamepadMessage, reliable bool) {
	if m.Epoch != g.epoch {
		return
	}
	next, newer := *m.State, m.Seq > g.seq
	if reliable {
		if m.Seq <= g.floor {
			return
		}
		if !g.control.allow() {
			// Over the limit nothing new is pressed, but letting go works.
			next.Buttons &= g.state.Buttons
		}
		if !newer {
			next = g.state.WithButtons(next.Buttons)
		}
	} else {
		if !newer || !g.motion.allow() {
			return
		}
		if g.stalled {
			g.floor = m.Seq
		} else {
			next.Buttons = g.state.Buttons
		}
	}
	g.seq = max(g.seq, m.Seq)
	g.state, g.stalled = next, false
	g.applyLocked()
	if g.watchdog != nil {
		g.watchdog.Stop()
		g.watchdog = nil
	}
	if !g.state.Neutral() {
		epoch, seq := g.epoch, g.seq
		g.watchdog = time.AfterFunc(g.stall, func() { g.expire(epoch, seq) })
	}
}

func (g *hostGamepad) expire(epoch, seq uint32) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.epoch == epoch && g.seq == seq && !g.state.Neutral() {
		g.releaseLocked()
	}
}

func (g *hostGamepad) releaseLocked() {
	g.state, g.stalled = hostio.GamepadState{}, true
	g.applyLocked()
}

func (g *hostGamepad) applyLocked() {
	if !g.ready || g.fenced && !g.state.Neutral() || g.state == g.sent {
		return
	}
	state := g.state
	g.sent = state
	g.emit(Event{Kind: "gamepad-state", Epoch: g.epoch, Gamepad: &state})
}

// fence lets go of everything while the link recovers. The pad stays plugged
// so a game does not lose its controller.
func (g *hostGamepad) fence(recovering bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.fenced = recovering
	if recovering {
		g.releaseLocked()
	} else {
		g.applyLocked()
	}
}

func (g *hostGamepad) result(data []byte) {
	m, ok := hostio.ParseGamepadResult(data)
	if !ok {
		return
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	if m.Epoch != g.epoch {
		return
	}
	switch m.Kind {
	case "gamepad-setup":
		if !g.setup || g.ready {
			return
		}
		g.setup = false
	case "gamepad-ready":
		if g.ready {
			return
		}
		g.ready = true
	case "gamepad-rumble":
		if !g.ready || g.fenced && (m.Low != 0 || m.High != 0) {
			return
		}
	}
	err := g.reply(m)
	if m.Kind == "gamepad-error" || err != nil && m.Kind != "gamepad-rumble" {
		g.stopLocked()
		return
	}
	g.applyLocked()
}

func (g *hostGamepad) stop() {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.stopLocked()
}

func (g *hostGamepad) stopLocked() {
	if g.watchdog != nil {
		g.watchdog.Stop()
		g.watchdog = nil
	}
	if g.epoch != 0 {
		// Unplugging also releases whatever was held.
		g.emit(Event{Kind: "gamepad-disconnect", Epoch: g.epoch})
	}
	g.epoch, g.setup, g.ready, g.stalled = 0, false, false, false
	g.seq, g.floor = 0, 0
	g.state, g.sent = hostio.GamepadState{}, hostio.GamepadState{}
}
