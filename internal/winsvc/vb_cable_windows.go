// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package winsvc

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

const vbCableURL = "https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack46.zip"
const vbCableSHA256 = "bc44e8974191a5a2427d6c979e2dab08dbb09925f3f435dfa2f0ba3e45b6eb90"
const vbCablePackageLimit = 2 << 20

func installVBCable(ctx context.Context) error {
	data, err := downloadVBCable(ctx)
	if err != nil {
		return err
	}
	if len(data) > vbCablePackageLimit || fmt.Sprintf("%x", sha256.Sum256(data)) != vbCableSHA256 {
		return fmt.Errorf("VB-CABLE download did not match the verified package")
	}
	pack, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return err
	}
	dir, err := os.MkdirTemp("", "OpenRemote-VBCable-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	for _, file := range pack.File {
		if !filepath.IsLocal(file.Name) || filepath.Base(file.Name) != file.Name || !file.Mode().IsRegular() {
			return fmt.Errorf("unexpected file in VB-CABLE package: %q", file.Name)
		}
		contents, err := file.Open()
		if err != nil {
			return err
		}
		out, err := os.OpenFile(filepath.Join(dir, file.Name), os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err != nil {
			contents.Close()
			return err
		}
		_, err = io.Copy(out, contents)
		contents.Close()
		closeErr := out.Close()
		if err != nil {
			return err
		}
		if closeErr != nil {
			return closeErr
		}
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	installer := "VBCABLE_Setup_x64.exe"
	if runtime.GOARCH == "386" {
		installer = "VBCABLE_Setup.exe"
	}
	return openVBCableSetup(dir, installer)
}

func downloadVBCable(ctx context.Context) ([]byte, error) {
	systemDir, err := windows.GetSystemDirectory()
	if err != nil {
		return nil, err
	}
	// Use the system curl over HTTP/1.1 for the vendor's ZIP response.
	cmd := exec.CommandContext(ctx, filepath.Join(systemDir, "curl.exe"), "--disable", "--http1.1",
		"--fail", "--silent", "--location", "--proto", "=https", "--proto-redir", "=https",
		"--max-time", "25", "--max-filesize", strconv.Itoa(vbCablePackageLimit), vbCableURL)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW}
	output, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	data, readErr := io.ReadAll(io.LimitReader(output, vbCablePackageLimit+1))
	if readErr != nil || len(data) > vbCablePackageLimit {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		return nil, fmt.Errorf("could not read bounded VB-CABLE download")
	}
	if err := cmd.Wait(); err != nil {
		return nil, fmt.Errorf("download VB-CABLE: %w", err)
	}
	return data, nil
}

// Layout of SHELLEXECUTEINFOW. Only vendor setup programs are elevated.
type shellExecuteInfo struct {
	size, mask                        uint32
	window                            windows.Handle
	verb, file, parameters, directory *uint16
	show                              int32
	instance                          windows.Handle
	idList                            uintptr
	class                             *uint16
	key                               windows.Handle
	hotkey                            uint32
	icon, process                     windows.Handle
}

func openVBCableSetup(dir, installer string) error {
	exitCode, err := runElevated(filepath.Join(dir, installer), "", dir)
	if err != nil {
		return fmt.Errorf("VB-CABLE Setup: %w", err)
	}
	if exitCode != 0 {
		return fmt.Errorf("VB-CABLE Setup exited with code %d", exitCode)
	}
	return nil
}

// runElevated asks Windows to run a program as administrator, waits for it
// and returns its exit code.
func runElevated(path, args, dir string) (uint32, error) {
	file, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, err
	}
	workingDir, err := windows.UTF16PtrFromString(dir)
	if err != nil {
		return 0, err
	}
	verb, _ := windows.UTF16PtrFromString("runas")
	info := shellExecuteInfo{mask: 0x40 | 0x100, verb: verb, file: file, directory: workingDir, show: 1}
	if args != "" {
		if info.parameters, err = windows.UTF16PtrFromString(args); err != nil {
			return 0, err
		}
	}
	info.size = uint32(unsafe.Sizeof(info))
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	ole := windows.NewLazySystemDLL("ole32.dll")
	initialized, _, _ := ole.NewProc("CoInitializeEx").Call(0, 2) // STA
	if int32(initialized) >= 0 {
		defer ole.NewProc("CoUninitialize").Call()
	}
	opened, _, err := windows.NewLazySystemDLL("shell32.dll").NewProc("ShellExecuteExW").Call(uintptr(unsafe.Pointer(&info)))
	if opened == 0 {
		return 0, fmt.Errorf("open: %w", err)
	}
	if info.process == 0 {
		return 0, fmt.Errorf("no process handle")
	}
	defer windows.CloseHandle(info.process)
	if _, err := windows.WaitForSingleObject(info.process, windows.INFINITE); err != nil {
		return 0, err
	}
	var exitCode uint32
	err = windows.GetExitCodeProcess(info.process, &exitCode)
	return exitCode, err
}
