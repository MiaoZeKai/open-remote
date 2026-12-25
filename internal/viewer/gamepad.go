// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package viewer

import (
	"encoding/json"
	"sync"
	"time"

	"github.com/pepedd864/open-remote/internal/hostio"
	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
	"github.com/pion/webrtc/v4"
)

// gamepadSender paces one pad: buttons go out at once on the reliable
// channel, sticks at most every GamepadInterval on the other one, and a held
// pad is repeated so the host can tell holding still from a dead link.
type gamepadSender struct {
	send     func(m hostio.GamepadMessage, reliable bool) bool
	interval time.Duration
	repeat   time.Duration

	mu     sync.Mutex
	epoch  uint32
	last   uint32
	seq    uint32
	online bool
	state  hostio.GamepadState
	sent   hostio.GamepadState
	sentAt time.Time
	timer  *time.Timer
}

func newGamepadSender(send func(hostio.GamepadMessage, bool) bool) *gamepadSender {
	return &gamepadSender{send: send, interval: hostio.GamepadInterval, repeat: hostio.GamepadRepeat}
}

func (g *gamepadSender) connect(epoch uint32, padType string, install bool) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	if epoch <= g.last || !hostio.ValidGamepadType(padType) || !g.online ||
		!g.send(hostio.GamepadMessage{Kind: "gamepad-connect", Epoch: epoch, PadType: padType, InstallDriver: install}, true) {
		return false
	}
	g.stopTimer()
	g.last, g.epoch, g.seq = epoch, epoch, 0
	g.state, g.sent = hostio.GamepadState{}, hostio.GamepadState{}
	return true
}

func (g *gamepadSender) disconnect(epoch uint32) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if epoch == 0 || epoch != g.epoch {
		return
	}
	g.stopTimer()
	g.epoch = 0
	g.send(hostio.GamepadMessage{Kind: "gamepad-disconnect", Epoch: epoch}, true)
}

func (g *gamepadSender) update(epoch uint32, state hostio.GamepadState) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if epoch == 0 || epoch != g.epoch || state.Buttons&^hostio.GamepadButtons != 0 {
		return
	}
	g.state = state
	g.flush(false)
}

// setOnline stops sending while the link is down. Coming back repeats the
// current state reliably, because the host let go of everything.
func (g *gamepadSender) setOnline(online bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.online == online {
		return
	}
	g.online = online
	g.stopTimer()
	if online && g.epoch != 0 {
		g.flush(true)
	}
}

func (g *gamepadSender) flush(force bool) {
	if g.epoch == 0 || !g.online {
		return
	}
	since := time.Since(g.sentAt)
	changed := g.state != g.sent
	reliable := force || g.state.Buttons != g.sent.Buttons || changed && g.state.Neutral()
	wait := g.repeat
	switch {
	case reliable, changed && since >= g.interval, !g.state.Neutral() && since >= g.repeat:
		g.seq++
		state := g.state
		if g.send(hostio.GamepadMessage{Kind: "gamepad-state", Epoch: g.epoch, Seq: g.seq, State: &state}, reliable) {
			g.sent = state
		} else if reliable {
			wait = g.interval // try again soon: a release must arrive
		}
		g.sentAt = time.Now()
	case changed:
		wait = g.interval - since
	default:
		wait = g.repeat - since
	}
	g.stopTimer()
	if g.state != g.sent || !g.state.Neutral() {
		epoch := g.epoch
		g.timer = time.AfterFunc(max(wait, time.Millisecond), func() {
			g.mu.Lock()
			defer g.mu.Unlock()
			if g.epoch == epoch {
				g.flush(false)
			}
		})
	}
}

func (g *gamepadSender) stopTimer() {
	if g.timer != nil {
		g.timer.Stop()
		g.timer = nil
	}
}

func (g *gamepadSender) close() {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.stopTimer()
	g.epoch, g.online = 0, false
}

func (s *viewerSession) bindGamepadControl(peer *webrtc.PeerConnection, dc *webrtc.DataChannel) {
	dc.OnMessage(func(data webrtc.DataChannelMessage) {
		if !data.IsString {
			return
		}
		if m, ok := hostio.ParseGamepadResult(data.Data); ok {
			s.mediaOutput.withActive(peer, func() {
				s.out.event(Event{Kind: m.Kind, Epoch: m.Epoch, Error: m.Error, Low: m.Low, High: m.High})
			})
		}
	})
}

func (s *viewerSession) maybeEmitGamepadAvailable() {
	if s.gamepad != nil || !s.isConnected {
		return
	}
	control, motion := s.channels[hostio.GamepadControl], s.channels[hostio.GamepadMotion]
	if control == nil || motion == nil || control.ReadyState() != webrtc.DataChannelStateOpen || motion.ReadyState() != webrtc.DataChannelStateOpen {
		return
	}
	s.gamepad = newGamepadSender(func(m hostio.GamepadMessage, reliable bool) bool {
		dc := motion
		if reliable {
			dc = control
		} else if dc.BufferedAmount() > 2048 {
			return false
		}
		payload, err := json.Marshal(m)
		return err == nil && dc.SendText(string(payload)) == nil
	})
	s.gamepad.setOnline(true)
	if s.localGamepadStop == nil {
		if stop := startLocalGamepad(s); stop != nil {
			s.localGamepadStop = stop
		}
	}
	s.out.event(Event{Kind: "gamepad-available"})
}

func (s *viewerSession) setGamepadOnline(online bool) {
	if s.gamepad != nil {
		s.gamepad.setOnline(online)
	}
}

func (s *viewerSession) handleGamepadCommand(cmd Command) {
	if s.accepted.Mode != sigproto.ModeControl {
		return
	}
	switch cmd.Kind {
	case "gamepad-connect":
		if s.gamepad == nil || !s.gamepad.connect(cmd.Epoch, cmd.PadType, cmd.InstallDriver) {
			s.out.event(Event{Kind: "gamepad-error", Epoch: cmd.Epoch, Error: "gamepad-link-unavailable"})
		}
	case "gamepad-state":
		if s.gamepad != nil && cmd.Gamepad != nil {
			s.gamepad.update(cmd.Epoch, *cmd.Gamepad)
		}
	case "gamepad-disconnect":
		if s.gamepad != nil {
			s.gamepad.disconnect(cmd.Epoch)
		}
	}
}
