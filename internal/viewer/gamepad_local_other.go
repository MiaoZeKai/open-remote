// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

//go:build !linux

package viewer

// startLocalGamepad is Linux-only: Android/iOS read their controllers on the
// app side, and Windows/macOS desktop viewers are intentionally unchanged.
func startLocalGamepad(*viewerSession) func() { return nil }
