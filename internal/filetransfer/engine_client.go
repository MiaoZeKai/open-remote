// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package filetransfer

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"time"

	"github.com/pion/webrtc/v4"
)

func (e *PeerEngine) streamFile(
	ctx context.Context,
	txID uint32,
	f *os.File,
	startOffset, totalSize int64,
	onBytes func(delta int, total int64),
) (string, error) {
	hasher := sha256.New()
	if startOffset > 0 {
		if _, err := f.Seek(0, 0); err != nil {
			return "", err
		}
		if _, err := io.CopyN(hasher, f, startOffset); err != nil {
			return "", err
		}
	}
	e.mu.Lock()
	dc := e.data
	e.mu.Unlock()
	if dc == nil {
		return "", fmt.Errorf("文件数据通道未打开")
	}

	buf := make([]byte, ChunkSizeV2)
	frameBuf := make([]byte, 0, DataFrameHeaderSize+ChunkSizeV2)
	sent := startOffset
	for sent < totalSize {
		if ctx.Err() != nil {
			return "", ctx.Err()
		}
		select {
		case <-e.closed:
			return "", fmt.Errorf("连接已关闭")
		default:
		}
		toRead := int(min(int64(ChunkSizeV2), totalSize-sent))
		n, err := io.ReadFull(f, buf[:toRead])
		if err != nil {
			return "", fmt.Errorf("读取文件失败：%w", err)
		}
		if err := e.waitBufferSpace(ctx, dc); err != nil {
			return "", err
		}
		frame := EncodeDataFrame(frameBuf, txID, uint64(sent), buf[:n])
		if err := dc.Send(frame); err != nil {
			return "", fmt.Errorf("发送数据失败：%w", err)
		}
		_, _ = hasher.Write(buf[:n])
		sent += int64(n)
		if onBytes != nil {
			onBytes(n, sent)
		}
	}
	return hex.EncodeToString(hasher.Sum(nil)), nil
}

func (e *PeerEngine) waitBufferSpace(ctx context.Context, dc *webrtc.DataChannel) error {
	if dc.BufferedAmount() <= BufferHighWater {
		return nil
	}
	ticker := time.NewTicker(40 * time.Millisecond)
	defer ticker.Stop()
	for dc.BufferedAmount() > BufferHighWater {
		if dc.ReadyState() != webrtc.DataChannelStateOpen {
			return fmt.Errorf("文件数据通道已中断")
		}
		select {
		case <-e.lowNotify:
		case <-ticker.C:
		case <-e.closed:
			return fmt.Errorf("连接已关闭")
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	return nil
}

// --- Client-side RPC and Transfer methods ---

func (e *PeerEngine) RemoteSysInfo(ctx context.Context) (SysInfo, error) {
	resp, err := e.request(ctx, CtrlMessage{Kind: "sys_info"})
	if err != nil {
		return SysInfo{}, err
	}
	if resp.SysInfo == nil {
		return SysInfo{}, fmt.Errorf("远端未返回系统信息")
	}
	return *resp.SysInfo, nil
}

func (e *PeerEngine) RemoteListDir(ctx context.Context, path string) (ListResult, error) {
	resp, err := e.request(ctx, CtrlMessage{Kind: "list_dir", Path: path})
	if err != nil {
		return ListResult{}, err
	}
	if resp.List == nil {
		return ListResult{}, fmt.Errorf("远端未返回目录内容")
	}
	return *resp.List, nil
}

func (e *PeerEngine) RemoteMakeDir(ctx context.Context, parentPath, name string) (Entry, error) {
	return e.remoteMakeDir(ctx, parentPath, name, "")
}

func (e *PeerEngine) remoteMakeDir(ctx context.Context, parentPath, name, conflict string) (Entry, error) {
	msg := CtrlMessage{Kind: "mkdir", ParentPath: parentPath, Name: name, Conflict: conflict}
	resp, err := e.request(ctx, msg)
	if err != nil {
		return Entry{}, err
	}
	if resp.Entry == nil {
		return Entry{}, fmt.Errorf("远端未返回文件夹信息")
	}
	return *resp.Entry, nil
}

func (e *PeerEngine) RemoteMakeDirTree(ctx context.Context, parentPath string, relDirs []string) error {
	if len(relDirs) == 0 {
		return nil
	}
	const batchSize = 300
	for i := 0; i < len(relDirs); i += batchSize {
		end := min(i+batchSize, len(relDirs))
		if _, err := e.request(ctx, CtrlMessage{
			Kind:       "mkdir_tree",
			ParentPath: parentPath,
			Paths:      relDirs[i:end],
		}); err != nil {
			return err
		}
	}
	return nil
}

func (e *PeerEngine) RemoteRename(ctx context.Context, path, newName string) (Entry, error) {
	resp, err := e.request(ctx, CtrlMessage{Kind: "rename", Path: path, NewName: newName})
	if err != nil {
		return Entry{}, err
	}
	if resp.Entry == nil {
		return Entry{}, fmt.Errorf("远端未返回重命名结果")
	}
	return *resp.Entry, nil
}

func (e *PeerEngine) RemoteDelete(ctx context.Context, paths []string) ([]string, map[string]string, error) {
	resp, err := e.request(ctx, CtrlMessage{Kind: "delete", Paths: paths})
	if err != nil {
		return nil, nil, err
	}
	return resp.Deleted, resp.Failed, nil
}

func (e *PeerEngine) RemoteWalkDir(ctx context.Context, path string) (WalkResult, error) {
	resp, err := e.request(ctx, CtrlMessage{Kind: "walk_dir", Path: path})
	if err != nil {
		return WalkResult{}, err
	}
	if resp.Walk == nil {
		return WalkResult{}, fmt.Errorf("远端未返回目录扫描结果")
	}
	return *resp.Walk, nil
}

type TransferResult struct {
	SavedPath string
	FinalName string
	Skipped   bool
}

// UploadFile streams a single local file to remote destDir/relPath.
// Calling cancel/pause via ctx stops streaming cleanly; pause=true keeps remote .part.
func (e *PeerEngine) UploadFile(
	ctx context.Context,
	taskKey, localPath, destDir, relPath, conflict string,
	resume bool,
	isPaused func() bool,
	onOffset func(offset int64),
	onBytes func(delta int, total int64),
) (TransferResult, error) {
	f, err := os.Open(localPath)
	if err != nil {
		return TransferResult{}, fmt.Errorf("无法打开本地文件：%w", err)
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		return TransferResult{}, fmt.Errorf("所选路径不是有效文件")
	}
	size := fi.Size()
	modTime := fi.ModTime().Unix()

	txID := e.NextTransferID()
	waitCh := make(chan CtrlMessage, 4)
	e.mu.Lock()
	e.txWaiters[txID] = waitCh
	e.mu.Unlock()
	defer func() {
		e.mu.Lock()
		delete(e.txWaiters, txID)
		e.mu.Unlock()
	}()

	if err := e.sendCtrl(CtrlMessage{
		Kind:       "tx_init",
		TransferID: txID,
		TaskKey:    taskKey,
		Direction:  "upload",
		DestDir:    destDir,
		RelPath:    relPath,
		Size:       size,
		ModTime:    modTime,
		Resume:     resume,
		Conflict:   conflict,
	}); err != nil {
		return TransferResult{}, err
	}

	awaitMsg := func(wantKind string) (CtrlMessage, error) {
		for {
			select {
			case msg := <-waitCh:
				if msg.Kind == wantKind {
					return msg, nil
				}
				if msg.Kind == "tx_error" {
					return msg, errors.New(msg.Error)
				}
			case <-e.closed:
				return CtrlMessage{}, fmt.Errorf("连接已关闭")
			case <-ctx.Done():
				return CtrlMessage{}, ctx.Err()
			}
		}
	}

	readyMsg, err := awaitMsg("tx_ready")
	if err != nil {
		if isPaused() {
			_ = e.sendCtrl(CtrlMessage{Kind: "tx_pause", TransferID: txID})
		} else {
			_ = e.sendCtrl(CtrlMessage{Kind: "tx_cancel", TransferID: txID})
		}
		return TransferResult{}, err
	}
	if onOffset != nil {
		onOffset(readyMsg.Offset)
	}

	shaHex, err := e.streamFile(ctx, txID, f, readyMsg.Offset, size, onBytes)
	if err != nil {
		if isPaused() {
			_ = e.sendCtrl(CtrlMessage{Kind: "tx_pause", TransferID: txID})
		} else {
			_ = e.sendCtrl(CtrlMessage{Kind: "tx_cancel", TransferID: txID})
		}
		return TransferResult{}, err
	}

	if err := e.sendCtrl(CtrlMessage{Kind: "tx_finish", TransferID: txID, SHA256: shaHex}); err != nil {
		return TransferResult{}, err
	}
	doneMsg, err := awaitMsg("tx_done")
	if err != nil {
		if isPaused() {
			_ = e.sendCtrl(CtrlMessage{Kind: "tx_pause", TransferID: txID})
		} else {
			_ = e.sendCtrl(CtrlMessage{Kind: "tx_cancel", TransferID: txID})
		}
		return TransferResult{}, err
	}
	return TransferResult{
		SavedPath: doneMsg.SavedPath,
		FinalName: doneMsg.FinalName,
		Skipped:   doneMsg.Skipped,
	}, nil
}

// DownloadFile downloads remotePath to local destDir/relPath with resume support.
func (e *PeerEngine) DownloadFile(
	ctx context.Context,
	taskKey, remotePath, destDir, relPath string,
	expectedSize, expectedModTime int64,
	conflict string,
	resume bool,
	isPaused func() bool,
	onOffset func(offset int64),
	onBytes func(delta int, total int64),
) (TransferResult, error) {
	tryDownload := func(allowResume bool) (TransferResult, bool, error) {
		txID := e.NextTransferID()
		_, offset, err := e.prepareReceiver(txID, taskKey, destDir, relPath, expectedSize, expectedModTime, conflict, allowResume, false, onBytes)
		if err != nil {
			return TransferResult{}, false, err
		}
		waitCh := make(chan CtrlMessage, 4)
		e.mu.Lock()
		e.txWaiters[txID] = waitCh
		e.mu.Unlock()
		defer func() {
			e.mu.Lock()
			delete(e.txWaiters, txID)
			e.mu.Unlock()
		}()
		if onOffset != nil {
			onOffset(offset)
		}

		_, err = e.request(ctx, CtrlMessage{
			Kind:       "tx_pull",
			TransferID: txID,
			RemotePath: remotePath,
			Size:       expectedSize,
			ModTime:    expectedModTime,
			Offset:     offset,
		})
		if err != nil {
			if isPaused() {
				_ = e.sendCtrl(CtrlMessage{Kind: "tx_pause", TransferID: txID})
				e.handleTxPause(txID)
			} else {
				_ = e.sendCtrl(CtrlMessage{Kind: "tx_cancel", TransferID: txID})
				e.handleTxCancel(txID)
			}
			if err.Error() == "stale_resume" && allowResume {
				return TransferResult{}, true, err
			}
			return TransferResult{}, false, err
		}

		for {
			select {
			case msg := <-waitCh:
				if msg.Kind == "tx_done" {
					return TransferResult{
						SavedPath: msg.SavedPath,
						FinalName: msg.FinalName,
						Skipped:   msg.Skipped,
					}, false, nil
				}
				if msg.Kind == "tx_error" {
					_ = e.sendCtrl(CtrlMessage{Kind: "tx_cancel", TransferID: txID})
					e.handleTxCancel(txID)
					return TransferResult{}, false, errors.New(msg.Error)
				}
			case <-e.closed:
				e.handleTxPause(txID)
				return TransferResult{}, false, fmt.Errorf("连接已关闭")
			case <-ctx.Done():
				if isPaused() {
					_ = e.sendCtrl(CtrlMessage{Kind: "tx_pause", TransferID: txID})
					e.handleTxPause(txID)
				} else {
					_ = e.sendCtrl(CtrlMessage{Kind: "tx_cancel", TransferID: txID})
					e.handleTxCancel(txID)
				}
				return TransferResult{}, false, ctx.Err()
			}
		}
	}

	res, retryFresh, err := tryDownload(resume)
	if retryFresh {
		res, _, err = tryDownload(false)
	}
	return res, err
}
