// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package winsvc

import (
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"golang.org/x/sys/windows"
)

// Nefarius' signed installer, shipped unmodified next to the app. See
// packages/openremote_native/windows/vigem/README.md.
const (
	viGEmBusInstaller = "ViGEmBus_1.22.0_x64_x86_arm64.exe"
	viGEmBusSHA256    = "89220a7865076b342892f98865f3499fb7c4cfd673159e89d352c360fd014c6a"
)

// installViGEmBus runs the installer elevated: Windows shows its publisher
// and asks first. Nothing runs unless the file is the one we shipped.
func installViGEmBus(path string) error {
	file, err := lockVerified(path, viGEmBusSHA256)
	if err != nil {
		return err
	}
	defer file.Close()
	code, err := runElevated(path, "/qn /norestart", filepath.Dir(path))
	if err != nil {
		return fmt.Errorf("ViGEmBus setup: %w", err)
	}
	switch code {
	case 0, uint32(windows.ERROR_SUCCESS_REBOOT_REQUIRED), uint32(windows.ERROR_SUCCESS_REBOOT_INITIATED):
		return nil // the caller looks for the device, and asks for a restart without it
	}
	return fmt.Errorf("ViGEmBus setup exited with code %d", code)
}

// lockVerified opens path so that nobody can change or replace it while it is
// open, then checks its contents.
func lockVerified(path, digest string) (*os.File, error) {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	handle, err := windows.CreateFile(name, windows.GENERIC_READ, windows.FILE_SHARE_READ, nil,
		windows.OPEN_EXISTING, windows.FILE_ATTRIBUTE_NORMAL, 0)
	if err != nil {
		return nil, err
	}
	file := os.NewFile(uintptr(handle), path)
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		file.Close()
		return nil, err
	}
	if fmt.Sprintf("%x", hash.Sum(nil)) != digest {
		file.Close()
		return nil, fmt.Errorf("%s is not the verified file", filepath.Base(path))
	}
	return file, nil
}
