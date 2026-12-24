// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package viewer

import (
	"context"
	"strings"
	"time"

	"github.com/coder/websocket"
	"github.com/pepedd864/open-remote/internal/rtc"
	sigclient "github.com/pepedd864/open-remote/internal/signal/client"
	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
)

// Socket ownership and all SDP operations stay on the session loop. Each
// socket has its own inbox so an EOF from the previous route cannot end the
// new session.
func (s *viewerSession) listen(ws *websocket.Conn) {
	incoming := make(chan sigproto.Message, 4)
	s.signals = incoming
	go func() {
		defer close(incoming)
		for {
			msg, err := sigclient.Read(s.ctx, ws)
			if err != nil {
				if websocket.CloseStatus(err) == websocket.StatusNormalClosure {
					s.remoteEnded.Store(true)
				}
				return
			}
			lost := lostPath(msg)
			if msg.Kind == "end" && !lost {
				s.endReason.Store(endError(msg))
				s.remoteEnded.Store(true)
			}
			select {
			case incoming <- msg:
			case <-s.ctx.Done():
				return
			}
			if lost {
				// The close frame that follows must not read as a hang-up.
				return
			}
		}
	}()
}

// lostPath reports an end caused by the host's recovery timeout. A phone
// frozen in the background reads it on waking, long after the fact.
func lostPath(msg sigproto.Message) bool {
	return msg.Kind == "end" && msg.ErrorCode == sigproto.ErrRecoveryFailed
}

// endError explains an end that the other side or the server decided. It is nil
// when no reason came along, as from an older host or server.
func endError(msg sigproto.Message) *signalingError {
	text := map[string]string{
		sigproto.ErrHostClosed:       "对方已结束远程控制",
		sigproto.ErrHostFailed:       "被控端出错：" + msg.Error,
		sigproto.ErrHostDisconnected: "被控端已断开，可能是关机、断网或退出了 OpenRemote",
		sigproto.ErrTakenOver:        "已有另一台设备接管控制",
		sigproto.ErrAdminEnded:       "管理员已结束这次连接",
		sigproto.ErrSessionLimit:     "已达到单次连接的最长时间",
		sigproto.ErrAuthInvalidated:  "账号登录已失效",
	}[msg.ErrorCode]
	if text == "" {
		return nil
	}
	return &signalingError{code: msg.ErrorCode, message: text}
}

// errDirectOnly replaces the generic failures when the server has no relay.
var errDirectOnly = &signalingError{code: sigproto.ErrRelayDisabled, message: sigproto.DirectOnlyFailure}

// run prefers the reason given by the other side to the transport error that
// its teardown causes here.
func (s *viewerSession) run() error {
	err := s.loop()
	if reason := s.endReason.Load(); reason != nil && s.ctx.Err() == nil {
		// The server or the host may give up a moment earlier.
		if !s.startupConnected && sigproto.DirectOnly(s.accepted) &&
			(strings.Contains(reason.message, "直连或中继路径") || strings.Contains(reason.message, sigproto.DirectOnlyFailure)) {
			return errDirectOnly
		}
		return reason
	}
	return err
}

type mobileHandoff struct {
	socket                *websocket.Conn
	token, target, source string
	watch                 *time.Ticker
	alternate, network    uint64
	warmed                uint64
	lastPackets           uint32
	quietSince            time.Time
}

func (s *viewerSession) watchAlternate(handle uint64) {
	h := s.mobile
	if h == nil {
		return
	}
	h.alternate = handle
	h.warmed = 0
	h.quietSince = time.Time{}
	if h.watch != nil {
		h.watch.Stop()
		s.watchPath = nil
	}
	if handle != 0 && handle != h.network {
		h.watch = time.NewTicker(100 * time.Millisecond)
		s.watchPath = h.watch.C
	}
}

// A static desktop is not evidence of a route change. Only warm DNS/TCP,
// once per quiet period, on an alternate network reported by Android.
// No account credentials or media are sent until it becomes the default.
func (s *viewerSession) checkPath(now time.Time) {
	h := s.mobile
	if !s.isConnected || h.alternate == 0 || h.alternate == h.network {
		return
	}
	pair, ok := s.pc.SCTP().Transport().ICETransport().GetSelectedCandidatePairStats()
	if ok && h.shouldWarm(now, pair.PacketsReceived) {
		s.stage("handoff_silent_prepare")
		sigclient.PreconnectWiFi(s.ctx, s.origin, h.alternate)
	}
}

func (h *mobileHandoff) shouldWarm(now time.Time, packets uint32) bool {
	if packets != h.lastPackets || h.quietSince.IsZero() {
		h.lastPackets, h.quietSince = packets, now
		h.warmed = 0
		return false
	}
	if now.Sub(h.quietSince) < 400*time.Millisecond || h.warmed == h.alternate {
		return false
	}
	h.warmed = h.alternate
	return true
}

func (s *viewerSession) closeMobile() {
	h := s.mobile
	if h == nil {
		return
	}
	if h.watch != nil {
		h.watch.Stop()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Millisecond)
	defer cancel()
	_ = sigclient.Write(ctx, h.socket, sigproto.Message{Kind: "end"})
	h.socket.CloseNow()
}

func (s *viewerSession) migrate(network uint64) error {
	h := s.mobile
	if network != 0 && network == h.network {
		return nil
	}
	s.stage("network_callback")
	if s.recovery.Pending() {
		s.stage("handoff_pending_change")
		return s.rejoinError()
	}
	// A delayed batch belongs to the initial ICE credentials and route.
	s.initial = initialCandidates{}
	s.watchAlternate(0)
	s.recovery.Begin()
	if s.isConnected {
		s.isConnected = false
		s.setGamepadOnline(false)
		s.out.event(Event{Kind: "state", State: "recovering"})
	}
	// Gather candidates (including TURN allocations) on the new default route
	// while the authenticated WebSocket is being established.
	ctx, cancel := context.WithTimeout(s.ctx, 2200*time.Millisecond)
	defer cancel()
	ready := make(chan *websocket.Conn)
	go func() {
		ws, _ := sigclient.DialHandoff(ctx, s.origin, h.token, network, s.stage)
		select {
		case ready <- ws:
		case <-ctx.Done():
			if ws != nil {
				ws.CloseNow()
			}
		}
	}()
	s.stage("handoff_gather")
	phase := "handoff_offer_failed"
	err := s.recovery.OfferVia(ctx, s.pc, func(offer sigproto.Message) error {
		phase = "handoff_dial_failed"
		s.stage("handoff_gathered")
		var ws *websocket.Conn
		select {
		case ws = <-ready:
		case <-ctx.Done():
			return ctx.Err()
		}
		if ws == nil {
			return rtc.ErrSignaling
		}
		phase = "handoff_send_failed"
		join := sigproto.Message{Kind: "join", ResumeID: s.accepted.ResumeID, Generation: offer.Generation - 1,
			Mode: s.accepted.Mode, Source: h.source, Target: h.target}
		if sigclient.Write(ctx, ws, join) != nil || sigclient.Write(ctx, ws, offer) != nil {
			ws.CloseNow()
			return rtc.ErrSignaling
		}
		phase = "handoff_ack_failed"
		ack, err := sigclient.Read(ctx, ws)
		if err != nil || ack.Kind != "resumed" || ack.Generation != join.Generation {
			ws.CloseNow()
			return rtc.ErrSignaling
		}
		h.socket.CloseNow()
		h.socket, h.network = ws, network
		s.listen(ws)
		s.stage("handoff_resumed")
		return nil
	})
	if err != nil {
		if ctx.Err() == context.DeadlineExceeded {
			s.stage("handoff_deadline")
		}
		s.stage(phase)
		s.stage("handoff_fallback")
		return s.rejoinError()
	}
	// The new authenticated socket supersedes any EOF/default-route timer
	// from the previous path. ICE now owns recovery until Connected or Timeout.
	s.legacyRejoin = nil
	return nil
}
