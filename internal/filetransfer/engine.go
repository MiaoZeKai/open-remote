// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package filetransfer

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"hash"
	"os"
	"sync"
	"sync/atomic"

	"github.com/pion/webrtc/v4"
)

// PeerEngine runs bidirectional fs-ctrl-v2 and fs-data-v2 messaging over two
// WebRTC DataChannels. Both host and client wrap their PeerConnection with it.
type PeerEngine struct {
	allowHostFS bool

	mu         sync.Mutex
	ctrl       *webrtc.DataChannel
	data       *webrtc.DataChannel
	ctrlReady  chan struct{}
	dataReady  chan struct{}
	closed     chan struct{}
	closeOnce  sync.Once
	ctrlWrite  sync.Mutex
	lowNotify  chan struct{}
	nextReqSeq atomic.Uint64
	nextTxSeq  atomic.Uint32

	waiters         map[string]*ctrlWaiter
	receiverSetup   sync.Mutex
	receivers       map[uint32]*rxTransfer
	pausedReceivers map[string]*rxTransfer
	senders         map[uint32]*txActive
	txWaiters       map[uint32]chan CtrlMessage
}

type ctrlWaiter struct {
	ch   chan CtrlMessage
	list *ListResult
	walk *WalkResult
}

type rxTransfer struct {
	mu            sync.Mutex
	txID          uint32
	taskKey       string
	file          *os.File
	partPath      string
	metaPath      string
	destDir       string
	baseName      string
	size          int64
	startOffset   int64
	written       int64
	modTime       int64
	conflict      string
	sizeKnown     bool
	hasher        hash.Hash
	onBytes       func(delta int, total int64)
	finishPending bool
	finishSHA     string
	finishStop    chan struct{}
}

type txActive struct {
	cancel context.CancelFunc
}

func NewPeerEngine(allowHostFS bool) *PeerEngine {
	return &PeerEngine{
		allowHostFS:     allowHostFS,
		ctrlReady:       make(chan struct{}),
		dataReady:       make(chan struct{}),
		closed:          make(chan struct{}),
		lowNotify:       make(chan struct{}, 1),
		waiters:         make(map[string]*ctrlWaiter),
		receivers:       make(map[uint32]*rxTransfer),
		pausedReceivers: make(map[string]*rxTransfer),
		senders:         make(map[uint32]*txActive),
		txWaiters:       make(map[uint32]chan CtrlMessage),
	}
}

// CreateHostChannels creates fs-ctrl-v2 and fs-data-v2 on the offerer PeerConnection.
func (e *PeerEngine) CreateHostChannels(pc *webrtc.PeerConnection) error {
	ctrl, err := pc.CreateDataChannel(CtrlChannelLabel, nil)
	if err != nil {
		return err
	}
	data, err := pc.CreateDataChannel(DataChannelLabel, nil)
	if err != nil {
		return err
	}
	e.attachCtrl(ctrl)
	e.attachData(data)
	return nil
}

// HandleDataChannel binds an incoming DataChannel on the answerer PeerConnection.
func (e *PeerEngine) HandleDataChannel(dc *webrtc.DataChannel) bool {
	switch dc.Label() {
	case CtrlChannelLabel:
		e.attachCtrl(dc)
		return true
	case DataChannelLabel:
		e.attachData(dc)
		return true
	default:
		return false
	}
}

// WaitReady blocks until both fs-ctrl-v2 and fs-data-v2 are open.
func (e *PeerEngine) WaitReady(ctx context.Context) error {
	for _, ch := range []chan struct{}{e.ctrlReady, e.dataReady} {
		select {
		case <-ch:
		case <-e.closed:
			return fmt.Errorf("文件通道已关闭")
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	return nil
}

// Close discards drafts owned by this session and cancels senders and requests.
func (e *PeerEngine) Close() {
	e.closeOnce.Do(func() {
		close(e.closed)
		e.receiverSetup.Lock()
		defer e.receiverSetup.Unlock()
		e.mu.Lock()
		for _, w := range e.waiters {
			select {
			case w.ch <- CtrlMessage{Error: "连接已关闭"}:
			default:
			}
		}
		clear(e.waiters)
		for _, tw := range e.txWaiters {
			select {
			case tw <- CtrlMessage{Kind: "tx_error", Error: "连接已关闭"}:
			default:
			}
		}
		clear(e.txWaiters)
		for id, s := range e.senders {
			s.cancel()
			delete(e.senders, id)
		}
		receivers := make([]*rxTransfer, 0, len(e.receivers)+len(e.pausedReceivers))
		for _, rx := range e.receivers {
			receivers = append(receivers, rx)
		}
		for _, rx := range e.pausedReceivers {
			receivers = append(receivers, rx)
		}
		clear(e.receivers)
		clear(e.pausedReceivers)
		e.mu.Unlock()

		for _, rx := range receivers {
			rx.stop(false)
		}
	})
}

func (e *PeerEngine) attachCtrl(dc *webrtc.DataChannel) {
	e.mu.Lock()
	e.ctrl = dc
	e.mu.Unlock()
	var readyOnce sync.Once
	dc.OnOpen(func() {
		readyOnce.Do(func() { close(e.ctrlReady) })
	})
	if dc.ReadyState() == webrtc.DataChannelStateOpen {
		readyOnce.Do(func() { close(e.ctrlReady) })
	}
	dc.OnClose(func() { e.Close() })
	dc.OnMessage(func(msg webrtc.DataChannelMessage) {
		if !msg.IsString || len(msg.Data) > MaxCtrlMessageSize {
			return
		}
		var m CtrlMessage
		if json.Unmarshal(msg.Data, &m) != nil {
			return
		}
		e.onCtrlMessage(m)
	})
}

func (e *PeerEngine) attachData(dc *webrtc.DataChannel) {
	e.mu.Lock()
	e.data = dc
	e.mu.Unlock()
	dc.SetBufferedAmountLowThreshold(BufferLowThreshold)
	dc.OnBufferedAmountLow(func() {
		select {
		case e.lowNotify <- struct{}{}:
		default:
		}
	})
	var readyOnce sync.Once
	dc.OnOpen(func() {
		readyOnce.Do(func() { close(e.dataReady) })
	})
	if dc.ReadyState() == webrtc.DataChannelStateOpen {
		readyOnce.Do(func() { close(e.dataReady) })
	}
	dc.OnClose(func() { e.Close() })
	dc.OnMessage(func(msg webrtc.DataChannelMessage) {
		if msg.IsString {
			return
		}
		txID, offset, payload, ok := DecodeDataFrame(msg.Data)
		if !ok {
			return
		}
		e.onDataFrame(txID, offset, payload)
	})
}

func (e *PeerEngine) sendCtrl(msg CtrlMessage) error {
	e.mu.Lock()
	dc := e.ctrl
	e.mu.Unlock()
	if dc == nil || dc.ReadyState() != webrtc.DataChannelStateOpen {
		return fmt.Errorf("文件控制通道未连接")
	}
	body, err := json.Marshal(msg)
	if err != nil {
		return err
	}
	if len(body) > MaxCtrlMessageSize {
		return fmt.Errorf("控制消息超过大小限制")
	}
	e.ctrlWrite.Lock()
	defer e.ctrlWrite.Unlock()
	return dc.SendText(string(body))
}

func (e *PeerEngine) sendCtrlBatched(msgs []CtrlMessage) error {
	e.mu.Lock()
	dc := e.ctrl
	e.mu.Unlock()
	if dc == nil || dc.ReadyState() != webrtc.DataChannelStateOpen {
		return fmt.Errorf("文件控制通道未连接")
	}
	e.ctrlWrite.Lock()
	defer e.ctrlWrite.Unlock()
	for _, msg := range msgs {
		body, err := json.Marshal(msg)
		if err != nil {
			return err
		}
		if err := dc.SendText(string(body)); err != nil {
			return err
		}
	}
	return nil
}

func (e *PeerEngine) nextReqID() string {
	n := e.nextReqSeq.Add(1)
	return fmt.Sprintf("r-%d", n)
}

func (e *PeerEngine) NextTransferID() uint32 {
	for {
		id := e.nextTxSeq.Add(1)
		if id != 0 {
			return id
		}
	}
}

func (e *PeerEngine) request(ctx context.Context, req CtrlMessage) (CtrlMessage, error) {
	if req.ReqID == "" {
		req.ReqID = e.nextReqID()
	}
	w := &ctrlWaiter{ch: make(chan CtrlMessage, 1)}
	e.mu.Lock()
	select {
	case <-e.closed:
		e.mu.Unlock()
		return CtrlMessage{}, fmt.Errorf("连接已关闭")
	default:
	}
	e.waiters[req.ReqID] = w
	e.mu.Unlock()

	cleanup := func() {
		e.mu.Lock()
		delete(e.waiters, req.ReqID)
		e.mu.Unlock()
	}

	if err := e.sendCtrl(req); err != nil {
		cleanup()
		return CtrlMessage{}, err
	}
	select {
	case resp := <-w.ch:
		cleanup()
		if resp.Error != "" {
			return resp, errors.New(resp.Error)
		}
		return resp, nil
	case <-e.closed:
		cleanup()
		return CtrlMessage{}, fmt.Errorf("连接已关闭")
	case <-ctx.Done():
		cleanup()
		return CtrlMessage{}, ctx.Err()
	}
}

func (e *PeerEngine) onCtrlMessage(m CtrlMessage) {
	switch m.Kind {
	case "sys_info_resp", "mkdir_resp", "mkdir_tree_resp", "rename_resp", "delete_resp":
		e.resolveWaiter(m)
	case "tx_pull_resp":
		e.handleTxPullResp(m)
		e.resolveWaiter(m)
	case "list_dir_resp":
		e.accumulateListResp(m)
	case "walk_dir_resp":
		e.accumulateWalkResp(m)
	case "tx_ready", "tx_done", "tx_error":
		e.notifyTxWaiter(m)
	case "tx_init":
		e.handleTxInit(m)
	case "tx_pause":
		e.handleTxPause(m.TransferID)
	case "tx_cancel":
		if m.TransferID != 0 {
			e.handleTxCancel(m.TransferID)
		} else if e.allowHostFS && m.TaskKey != "" {
			e.discardPausedReceiver(m.TaskKey)
		}
	case "tx_finish":
		e.handleTxFinish(m)
	case "sys_info", "list_dir", "mkdir", "mkdir_tree", "rename", "delete", "walk_dir", "tx_pull":
		if !e.allowHostFS {
			return
		}
		go e.handleHostRequest(m)
	}
}

func (e *PeerEngine) resolveWaiter(m CtrlMessage) {
	e.mu.Lock()
	w := e.waiters[m.ReqID]
	e.mu.Unlock()
	if w != nil {
		select {
		case w.ch <- m:
		default:
		}
	}
}

func (e *PeerEngine) accumulateListResp(m CtrlMessage) {
	e.mu.Lock()
	w := e.waiters[m.ReqID]
	if w == nil {
		e.mu.Unlock()
		return
	}
	if m.Error != "" {
		e.mu.Unlock()
		select {
		case w.ch <- m:
		default:
		}
		return
	}
	if m.List != nil {
		if w.list == nil {
			cp := *m.List
			cp.Entries = append([]Entry(nil), m.List.Entries...)
			w.list = &cp
		} else {
			w.list.Entries = append(w.list.Entries, m.List.Entries...)
		}
	}
	done := m.Done || m.List == nil
	var assembled *ListResult
	if done {
		assembled = w.list
	}
	e.mu.Unlock()
	if done {
		m.List = assembled
		select {
		case w.ch <- m:
		default:
		}
	}
}

func (e *PeerEngine) accumulateWalkResp(m CtrlMessage) {
	e.mu.Lock()
	w := e.waiters[m.ReqID]
	if w == nil {
		e.mu.Unlock()
		return
	}
	if m.Error != "" {
		e.mu.Unlock()
		select {
		case w.ch <- m:
		default:
		}
		return
	}
	if m.Walk != nil {
		if w.walk == nil {
			cp := *m.Walk
			cp.Dirs = append([]string(nil), m.Walk.Dirs...)
			cp.Files = append([]WalkFile(nil), m.Walk.Files...)
			w.walk = &cp
		} else {
			w.walk.Dirs = append(w.walk.Dirs, m.Walk.Dirs...)
			w.walk.Files = append(w.walk.Files, m.Walk.Files...)
			w.walk.TotalBytes = m.Walk.TotalBytes
		}
	}
	done := m.Done || m.Walk == nil
	var assembled *WalkResult
	if done {
		assembled = w.walk
	}
	e.mu.Unlock()
	if done {
		m.Walk = assembled
		select {
		case w.ch <- m:
		default:
		}
	}
}

func (e *PeerEngine) notifyTxWaiter(m CtrlMessage) {
	e.mu.Lock()
	ch := e.txWaiters[m.TransferID]
	e.mu.Unlock()
	if ch != nil {
		select {
		case ch <- m:
		default:
		}
	}
}
