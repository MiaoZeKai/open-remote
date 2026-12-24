// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package filetransfer

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/pepedd864/open-remote/internal/signal"
	"github.com/pepedd864/open-remote/internal/turnrelay"
	"github.com/pion/ice/v4"
	"github.com/pion/webrtc/v4"
)

func newTestPeerPair(t *testing.T, relayOnly bool) (*PeerEngine, *PeerEngine, *webrtc.PeerConnection, *webrtc.PeerConnection) {
	t.Helper()
	var cfg webrtc.Configuration
	if relayOnly {
		secret := "0123456789abcdef0123456789abcdef"
		relay, err := turnrelay.Open(turnrelay.Config{
			Listen:        "127.0.0.1:0",
			RelayBind:     "127.0.0.1",
			PublicIP:      net.ParseIP("127.0.0.1"),
			MinPort:       49300,
			MaxPort:       49320,
			Secret:        secret,
			AllowLoopback: true,
		})
		if err != nil {
			t.Fatalf("turnrelay.Open: %v", err)
		}
		t.Cleanup(func() { _ = relay.Close() })
		user, pass := turnrelay.Credentials(secret, time.Now().Add(time.Minute))
		cfg = webrtc.Configuration{
			ICEServers: []webrtc.ICEServer{{
				URLs:       []string{"turn:" + relay.Addr.String() + "?transport=udp"},
				Username:   user,
				Credential: pass,
			}},
			ICETransportPolicy: webrtc.ICETransportPolicyRelay,
		}
	}

	makePeer := func() *webrtc.PeerConnection {
		se := webrtc.SettingEngine{}
		se.SetIncludeLoopbackCandidate(true)
		se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
		se.SetICEMulticastDNSMode(ice.MulticastDNSModeDisabled)
		se.SetIPFilter(func(ip net.IP) bool { return ip.To4() != nil && ip.IsLoopback() })
		se.SetSCTPMaxMessageSize(SCTPMaxMessage)
		pc, err := webrtc.NewAPI(webrtc.WithSettingEngine(se)).NewPeerConnection(cfg)
		if err != nil {
			t.Fatalf("NewPeerConnection: %v", err)
		}
		t.Cleanup(func() { _ = pc.Close() })
		return pc
	}

	hostPC := makePeer()
	clientPC := makePeer()
	hostEngine := NewPeerEngine(true)
	clientEngine := NewPeerEngine(false)
	t.Cleanup(hostEngine.Close)
	t.Cleanup(clientEngine.Close)

	if err := hostEngine.CreateHostChannels(hostPC); err != nil {
		t.Fatalf("CreateHostChannels: %v", err)
	}
	clientPC.OnDataChannel(func(dc *webrtc.DataChannel) {
		clientEngine.HandleDataChannel(dc)
	})

	offer, err := hostPC.CreateOffer(nil)
	if err != nil {
		t.Fatal(err)
	}
	gatherHost := webrtc.GatheringCompletePromise(hostPC)
	if err := hostPC.SetLocalDescription(offer); err != nil {
		t.Fatal(err)
	}
	<-gatherHost

	if err := clientPC.SetRemoteDescription(*hostPC.LocalDescription()); err != nil {
		t.Fatal(err)
	}
	answer, err := clientPC.CreateAnswer(nil)
	if err != nil {
		t.Fatal(err)
	}
	gatherClient := webrtc.GatheringCompletePromise(clientPC)
	if err := clientPC.SetLocalDescription(answer); err != nil {
		t.Fatal(err)
	}
	<-gatherClient
	if err := hostPC.SetRemoteDescription(*clientPC.LocalDescription()); err != nil {
		t.Fatal(err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := hostEngine.WaitReady(ctx); err != nil {
		t.Fatalf("hostEngine.WaitReady: %v", err)
	}
	if err := clientEngine.WaitReady(ctx); err != nil {
		t.Fatalf("clientEngine.WaitReady: %v", err)
	}
	return hostEngine, clientEngine, hostPC, clientPC
}

func waitTasks(t *testing.T, mgr *TransferManager, timeout time.Duration, pred func([]TaskSnapshot) bool) []TaskSnapshot {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		snaps := mgr.Snapshots()
		if pred(snaps) {
			return snaps
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for transfer tasks; last=%+v", mgr.Snapshots())
	return nil
}

func TestWebRTCBidirectionalTransferAndBrowsingP2PAndRelay(t *testing.T) {
	for _, relayOnly := range []bool{false, true} {
		name := "p2p"
		if relayOnly {
			name = "relay"
		}
		t.Run(name, func(t *testing.T) {
			_, clientEngine, _, clientPC := newTestPeerPair(t, relayOnly)
			if relayOnly {
				pair, err := clientPC.SCTP().Transport().ICETransport().GetSelectedCandidatePair()
				if err != nil || pair == nil || (pair.Local.Typ != webrtc.ICECandidateTypeRelay && pair.Remote.Typ != webrtc.ICECandidateTypeRelay) {
					t.Fatalf("expected relay ICE pair, got %+v err=%v", pair, err)
				}
			}

			ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
			defer cancel()

			localDir := t.TempDir()
			remoteDir := t.TempDir()

			// Remote browse + large batch (600 files > CtrlBatchEntries).
			manyDir := filepath.Join(remoteDir, "many")
			if err := os.Mkdir(manyDir, 0755); err != nil {
				t.Fatal(err)
			}
			for i := 0; i < 550; i++ {
				if err := os.WriteFile(filepath.Join(manyDir, fmt.Sprintf("f-%03d.txt", i)), []byte("x"), 0644); err != nil {
					t.Fatal(err)
				}
			}
			listed, err := clientEngine.RemoteListDir(ctx, manyDir)
			if err != nil || len(listed.Entries) != 550 {
				t.Fatalf("batched RemoteListDir got %d entries err=%v", len(listed.Entries), err)
			}

			// Remote mkdir -> rename -> delete.
			mk, err := clientEngine.RemoteMakeDir(ctx, remoteDir, "Work")
			if err != nil || mk.Name != "Work" {
				t.Fatalf("RemoteMakeDir: %+v err=%v", mk, err)
			}
			rn, err := clientEngine.RemoteRename(ctx, mk.Path, "Projects")
			if err != nil || rn.Name != "Projects" {
				t.Fatalf("RemoteRename: %+v err=%v", rn, err)
			}

			// Upload 6 MiB file + nested folder while concurrently browsing remoteDir.
			bigPayload := make([]byte, 6<<20)
			if _, err := rand.Read(bigPayload); err != nil {
				t.Fatal(err)
			}
			bigSrc := filepath.Join(localDir, "big.bin")
			if err := os.WriteFile(bigSrc, bigPayload, 0644); err != nil {
				t.Fatal(err)
			}
			folderSrc := filepath.Join(localDir, "Bundle")
			if err := os.MkdirAll(filepath.Join(folderSrc, "nested", "empty"), 0755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(folderSrc, "nested", "note.md"), []byte("# OpenRemote\n"), 0644); err != nil {
				t.Fatal(err)
			}

			existingBundle := filepath.Join(rn.Path, "Bundle")
			if err := os.Mkdir(existingBundle, 0755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(existingBundle, "original"), []byte("keep"), 0644); err != nil {
				t.Fatal(err)
			}

			var refreshes []string
			var mu sync.Mutex
			mgr := NewTransferManager(clientEngine, 2, nil, func(side, dir string) {
				mu.Lock()
				refreshes = append(refreshes, side+":"+dir)
				mu.Unlock()
			})
			defer mgr.Close()

			_, err = mgr.Enqueue(TaskDirectionUpload, []EnqueueItem{
				{Path: bigSrc, Name: "big.bin", Size: int64(len(bigPayload))},
				{Path: folderSrc, Name: "Bundle", IsDir: true},
			}, rn.Path, "rename")
			if err != nil {
				t.Fatalf("Enqueue upload: %v", err)
			}

			// Concurrently query remote directory during active data transfer.
			if _, err := clientEngine.RemoteListDir(ctx, rn.Path); err != nil {
				t.Fatalf("concurrent RemoteListDir failed: %v", err)
			}

			waitTasks(t, mgr, 15*time.Second, func(snaps []TaskSnapshot) bool {
				return len(snaps) == 2 && snaps[0].State == TaskStateCompleted && snaps[1].State == TaskStateCompleted
			})

			uploadedBig, err := os.ReadFile(filepath.Join(rn.Path, "big.bin"))
			if err != nil || sha256.Sum256(uploadedBig) != sha256.Sum256(bigPayload) {
				t.Fatalf("uploaded big.bin mismatch err=%v", err)
			}
			if original, err := os.ReadFile(filepath.Join(existingBundle, "original")); err != nil || string(original) != "keep" {
				t.Fatalf("existing folder altered: %q, %v", original, err)
			}
			if _, err := os.Stat(filepath.Join(existingBundle, "nested")); !os.IsNotExist(err) {
				t.Fatalf("existing folder should not be merged: %v", err)
			}
			uploadedBundle := filepath.Join(rn.Path, "Bundle (1)")
			noteGot, err := os.ReadFile(filepath.Join(uploadedBundle, "nested", "note.md"))
			if err != nil || string(noteGot) != "# OpenRemote\n" {
				t.Fatalf("uploaded folder note.md mismatch: %q err=%v", noteGot, err)
			}
			if info, err := os.Stat(filepath.Join(uploadedBundle, "nested", "empty")); err != nil || !info.IsDir() {
				t.Fatalf("empty dir not preserved on upload: %v", err)
			}

			// Download the uploaded folder back to a fresh local directory.
			dlDest := t.TempDir()
			_, err = mgr.Enqueue(TaskDirectionDownload, []EnqueueItem{
				{Path: uploadedBundle, Name: "Bundle (1)", IsDir: true},
				{Path: filepath.Join(rn.Path, "big.bin"), Name: "big.bin", Size: int64(len(bigPayload))},
			}, dlDest, "rename")
			if err != nil {
				t.Fatalf("Enqueue download: %v", err)
			}

			waitTasks(t, mgr, 15*time.Second, func(snaps []TaskSnapshot) bool {
				return len(snaps) == 4 && snaps[2].State == TaskStateCompleted && snaps[3].State == TaskStateCompleted
			})

			dlBig, err := os.ReadFile(filepath.Join(dlDest, "big.bin"))
			if err != nil || !bytes.Equal(dlBig, bigPayload) {
				t.Fatalf("downloaded big.bin mismatch err=%v", err)
			}
			dlNote, err := os.ReadFile(filepath.Join(dlDest, "Bundle (1)", "nested", "note.md"))
			if err != nil || string(dlNote) != "# OpenRemote\n" {
				t.Fatalf("downloaded folder mismatch: %q err=%v", dlNote, err)
			}

			// Delete remote Projects folder.
			del, failed, err := clientEngine.RemoteDelete(ctx, []string{rn.Path})
			if err != nil || len(del) != 1 || len(failed) != 0 {
				t.Fatalf("RemoteDelete failed: del=%v failed=%v err=%v", del, failed, err)
			}

			mu.Lock()
			gotRefreshes := len(refreshes)
			mu.Unlock()
			if gotRefreshes != 4 {
				t.Fatalf("expected 4 refresh callbacks, got %d", gotRefreshes)
			}
		})
	}
}

func TestWebRTCPauseResumeAndCancel(t *testing.T) {
	_, clientEngine, _, _ := newTestPeerPair(t, false)
	localDir := t.TempDir()
	remoteDir := t.TempDir()

	// 12 MiB file to reliably catch mid-transfer pause.
	payload := make([]byte, 12<<20)
	if _, err := rand.Read(payload); err != nil {
		t.Fatal(err)
	}
	src := filepath.Join(localDir, "movie.iso")
	if err := os.WriteFile(src, payload, 0644); err != nil {
		t.Fatal(err)
	}

	mgr := NewTransferManager(clientEngine, 1, nil, nil)
	defer mgr.Close()

	snaps, err := mgr.Enqueue(TaskDirectionUpload, []EnqueueItem{
		{Path: src, Name: "movie.iso", Size: int64(len(payload))},
	}, remoteDir, "rename")
	if err != nil {
		t.Fatal(err)
	}
	txID := snaps[0].ID

	// Wait until some bytes have been transmitted, then pause.
	waitTasks(t, mgr, 10*time.Second, func(s []TaskSnapshot) bool {
		return len(s) == 1 && s[0].State == TaskStateRunning && s[0].TransferredBytes > 0
	})
	mgr.Pause(txID)
	paused := waitTasks(t, mgr, 5*time.Second, func(s []TaskSnapshot) bool {
		return len(s) == 1 && s[0].State == TaskStatePaused
	})
	if paused[0].TransferredBytes == 0 {
		t.Log("paused very early at 0 bytes; resuming anyway")
	}

	// Resume and verify complete integrity.
	mgr.Resume(txID)
	waitTasks(t, mgr, 15*time.Second, func(s []TaskSnapshot) bool {
		return len(s) == 1 && s[0].State == TaskStateCompleted
	})

	got, err := os.ReadFile(filepath.Join(remoteDir, "movie.iso"))
	if err != nil || sha256.Sum256(got) != sha256.Sum256(payload) {
		t.Fatalf("resumed upload corrupted: err=%v", err)
	}

	// Verify no .part / .meta files remain.
	entries, err := os.ReadDir(remoteDir)
	if err != nil || len(entries) != 1 {
		t.Fatalf("unexpected files remaining in remoteDir: %+v err=%v", entries, err)
	}

	// Also test cancel leaves no artifact.
	dlDir := t.TempDir()
	dlSnaps, err := mgr.Enqueue(TaskDirectionDownload, []EnqueueItem{
		{Path: filepath.Join(remoteDir, "movie.iso"), Name: "movie.iso", Size: int64(len(payload))},
	}, dlDir, "rename")
	if err != nil {
		t.Fatal(err)
	}
	dlID := dlSnaps[0].ID
	mgr.Pause(dlID)
	waitTasks(t, mgr, 5*time.Second, func(s []TaskSnapshot) bool {
		for _, it := range s {
			if it.ID == dlID {
				return it.State == TaskStatePaused || it.State == TaskStateCompleted
			}
		}
		return false
	})
	mgr.Cancel(dlID)
	waitTasks(t, mgr, 5*time.Second, func(s []TaskSnapshot) bool {
		for _, it := range s {
			if it.ID == dlID {
				return it.State == TaskStateCancelled || it.State == TaskStateCompleted
			}
		}
		return false
	})
	if rem, _ := os.ReadDir(dlDir); len(rem) > 1 {
		t.Fatalf("cancelled download left temp files: %+v", rem)
	}
	mgr.ClearFinished()
	if len(mgr.Snapshots()) != 0 {
		t.Fatalf("ClearFinished left tasks: %+v", mgr.Snapshots())
	}
}

// Compile-time check for signal package import usage in upcoming session tests.
var _ = signal.ModeControl

func TestCancelPausedReceiveDiscardsDraft(t *testing.T) {
	engine := NewPeerEngine(true)
	defer engine.Close()
	dir := t.TempDir()
	rx, _, err := engine.prepareReceiver(1, "cancel-paused", dir, "file.bin", 1, 0, "rename", false, true, nil)
	if err != nil {
		t.Fatal(err)
	}
	engine.onDataFrame(1, 0, []byte{42})
	engine.handleTxPause(1)
	if _, err := os.Stat(rx.partPath); err != nil {
		t.Fatalf("paused receive lost its draft: %v", err)
	}
	engine.onCtrlMessage(CtrlMessage{Kind: "tx_cancel", TaskKey: "cancel-paused"})
	for _, path := range []string{rx.partPath, rx.metaPath} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatalf("draft remained after cancel: %s: %v", path, err)
		}
	}
}

func TestDownloadPullMetadataOrdering(t *testing.T) {
	payload := bytes.Repeat([]byte("download-order-check-"), 200)
	sum := sha256.Sum256(payload)
	wantSHA := hex.EncodeToString(sum[:])

	setup := func(t *testing.T, expectedSize int64) (*PeerEngine, string, chan CtrlMessage) {
		t.Helper()
		engine := NewPeerEngine(false)
		t.Cleanup(engine.Close)
		dir := t.TempDir()
		if _, _, err := engine.prepareReceiver(1, "pull-order", dir, "download.bin", expectedSize, 0, "rename", false, false, nil); err != nil {
			t.Fatal(err)
		}
		waitCh := make(chan CtrlMessage, 4)
		engine.mu.Lock()
		engine.txWaiters[1] = waitCh
		engine.waiters["r-1"] = &ctrlWaiter{ch: make(chan CtrlMessage, 1)}
		engine.mu.Unlock()
		return engine, dir, waitCh
	}

	awaitDone := func(t *testing.T, waitCh chan CtrlMessage) CtrlMessage {
		t.Helper()
		select {
		case msg := <-waitCh:
			return msg
		case <-time.After(2 * time.Second):
			t.Fatal("timed out waiting for transfer completion")
			return CtrlMessage{}
		}
	}

	t.Run("finish_immediately_after_pull_resp_before_caller_resumes", func(t *testing.T) {
		engine, dir, waitCh := setup(t, 0)
		// On fs-ctrl-v2, tx_pull_resp and tx_finish can be read back-to-back before
		// the DownloadFile goroutine wakes up from e.request.
		engine.onCtrlMessage(CtrlMessage{
			Kind:       "tx_pull_resp",
			ReqID:      "r-1",
			TransferID: 1,
			Size:       int64(len(payload)),
			ModTime:    1700000000,
			Offset:     0,
		})
		engine.onCtrlMessage(CtrlMessage{
			Kind:       "tx_finish",
			TransferID: 1,
			SHA256:     wantSHA,
		})
		engine.onDataFrame(1, 0, payload)

		msg := awaitDone(t, waitCh)
		if msg.Kind != "tx_done" {
			t.Fatalf("got %+v, want tx_done", msg)
		}
		got, err := os.ReadFile(filepath.Join(dir, "download.bin"))
		if err != nil || !bytes.Equal(got, payload) {
			t.Fatalf("downloaded file mismatch: len=%d err=%v", len(got), err)
		}
	})

	t.Run("data_before_pull_resp_when_expected_size_smaller", func(t *testing.T) {
		engine, dir, waitCh := setup(t, 0)
		// fs-data-v2 is a separate SCTP stream and may deliver frames before tx_pull_resp.
		engine.onDataFrame(1, 0, payload)
		engine.onCtrlMessage(CtrlMessage{
			Kind:       "tx_pull_resp",
			ReqID:      "r-1",
			TransferID: 1,
			Size:       int64(len(payload)),
			ModTime:    1700000000,
			Offset:     0,
		})
		engine.onCtrlMessage(CtrlMessage{
			Kind:       "tx_finish",
			TransferID: 1,
			SHA256:     wantSHA,
		})

		msg := awaitDone(t, waitCh)
		if msg.Kind != "tx_done" {
			t.Fatalf("got %+v, want tx_done", msg)
		}
		got, err := os.ReadFile(filepath.Join(dir, "download.bin"))
		if err != nil || !bytes.Equal(got, payload) {
			t.Fatalf("downloaded file mismatch: len=%d err=%v", len(got), err)
		}
	})

	t.Run("shrunk_file_completes_without_waiting_for_caller", func(t *testing.T) {
		engine, dir, waitCh := setup(t, int64(len(payload)*2))
		engine.onDataFrame(1, 0, payload)
		engine.onCtrlMessage(CtrlMessage{
			Kind:       "tx_pull_resp",
			ReqID:      "r-1",
			TransferID: 1,
			Size:       int64(len(payload)),
			ModTime:    1700000000,
			Offset:     0,
		})
		engine.onCtrlMessage(CtrlMessage{
			Kind:       "tx_finish",
			TransferID: 1,
			SHA256:     wantSHA,
		})

		msg := awaitDone(t, waitCh)
		if msg.Kind != "tx_done" {
			t.Fatalf("got %+v, want tx_done", msg)
		}
		got, err := os.ReadFile(filepath.Join(dir, "download.bin"))
		if err != nil || !bytes.Equal(got, payload) {
			t.Fatalf("downloaded file mismatch: len=%d err=%v", len(got), err)
		}
	})

	t.Run("offset_error_notifies_local_waiter", func(t *testing.T) {
		engine, _, waitCh := setup(t, int64(len(payload)))
		engine.onDataFrame(1, 64, payload)
		msg := awaitDone(t, waitCh)
		if msg.Kind != "tx_error" {
			t.Fatalf("got %+v, want tx_error", msg)
		}
	})

	t.Run("invalid_pull_resp_size_rejects_and_cleans_draft", func(t *testing.T) {
		engine, dir, waitCh := setup(t, 0)
		engine.onDataFrame(1, 0, payload)
		engine.onCtrlMessage(CtrlMessage{
			Kind:       "tx_pull_resp",
			ReqID:      "r-1",
			TransferID: 1,
			Size:       int64(len(payload) - 1),
			ModTime:    1700000000,
			Offset:     0,
		})
		msg := awaitDone(t, waitCh)
		if msg.Kind != "tx_error" {
			t.Fatalf("got %+v, want tx_error", msg)
		}
		if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
			t.Fatalf("invalid pull_resp left draft files: %+v err=%v", entries, err)
		}
	})
}

func TestDownloadDataBeforePullRespWebRTC(t *testing.T) {
	makePeer := func() *webrtc.PeerConnection {
		se := webrtc.SettingEngine{}
		se.SetIncludeLoopbackCandidate(true)
		se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
		se.SetICEMulticastDNSMode(ice.MulticastDNSModeDisabled)
		se.SetIPFilter(func(ip net.IP) bool { return ip.To4() != nil && ip.IsLoopback() })
		se.SetSCTPMaxMessageSize(SCTPMaxMessage)
		pc, err := webrtc.NewAPI(webrtc.WithSettingEngine(se)).NewPeerConnection(webrtc.Configuration{})
		if err != nil {
			t.Fatalf("NewPeerConnection: %v", err)
		}
		t.Cleanup(func() { _ = pc.Close() })
		return pc
	}

	hostPC := makePeer()
	clientPC := makePeer()
	clientEngine := NewPeerEngine(false)
	t.Cleanup(clientEngine.Close)

	hostCtrl, err := hostPC.CreateDataChannel(CtrlChannelLabel, nil)
	if err != nil {
		t.Fatal(err)
	}
	hostData, err := hostPC.CreateDataChannel(DataChannelLabel, nil)
	if err != nil {
		t.Fatal(err)
	}
	clientPC.OnDataChannel(func(dc *webrtc.DataChannel) {
		clientEngine.HandleDataChannel(dc)
	})

	payload := bytes.Repeat([]byte("cross-stream-order-"), 4096)
	sum := sha256.Sum256(payload)
	wantSHA := hex.EncodeToString(sum[:])

	hostCtrl.OnMessage(func(msg webrtc.DataChannelMessage) {
		if !msg.IsString {
			return
		}
		var m CtrlMessage
		if json.Unmarshal(msg.Data, &m) != nil || m.Kind != "tx_pull" {
			return
		}
		go func() {
			// Deliver the binary payload on fs-data-v2 BEFORE tx_pull_resp on fs-ctrl-v2.
			var frameBuf []byte
			for off := 0; off < len(payload); off += ChunkSizeV2 {
				end := min(off+ChunkSizeV2, len(payload))
				frameBuf = EncodeDataFrame(frameBuf, m.TransferID, uint64(off), payload[off:end])
				_ = hostData.Send(frameBuf)
			}
			time.Sleep(40 * time.Millisecond)
			resp, _ := json.Marshal(CtrlMessage{
				Kind:       "tx_pull_resp",
				ReqID:      m.ReqID,
				TransferID: m.TransferID,
				Size:       int64(len(payload)),
				ModTime:    1700000000,
				Offset:     0,
			})
			_ = hostCtrl.SendText(string(resp))
			fin, _ := json.Marshal(CtrlMessage{
				Kind:       "tx_finish",
				TransferID: m.TransferID,
				SHA256:     wantSHA,
			})
			_ = hostCtrl.SendText(string(fin))
		}()
	})

	offer, err := hostPC.CreateOffer(nil)
	if err != nil {
		t.Fatal(err)
	}
	gatherHost := webrtc.GatheringCompletePromise(hostPC)
	if err := hostPC.SetLocalDescription(offer); err != nil {
		t.Fatal(err)
	}
	<-gatherHost
	if err := clientPC.SetRemoteDescription(*hostPC.LocalDescription()); err != nil {
		t.Fatal(err)
	}
	answer, err := clientPC.CreateAnswer(nil)
	if err != nil {
		t.Fatal(err)
	}
	gatherClient := webrtc.GatheringCompletePromise(clientPC)
	if err := clientPC.SetLocalDescription(answer); err != nil {
		t.Fatal(err)
	}
	<-gatherClient
	if err := hostPC.SetRemoteDescription(*clientPC.LocalDescription()); err != nil {
		t.Fatal(err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := clientEngine.WaitReady(ctx); err != nil {
		t.Fatal(err)
	}

	destDir := t.TempDir()
	res, err := clientEngine.DownloadFile(ctx, "k-cross", "/remote/download.bin", destDir, "download.bin", 0, 0, "rename", false, func() bool { return false }, nil, nil)
	if err != nil {
		t.Fatalf("DownloadFile failed: %v", err)
	}
	got, err := os.ReadFile(res.SavedPath)
	if err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("downloaded payload mismatch: len=%d err=%v", len(got), err)
	}
}
