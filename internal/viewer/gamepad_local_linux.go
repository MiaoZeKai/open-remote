// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

//go:build linux

package viewer

import (
	"encoding/binary"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
	"unsafe"

	"github.com/pepedd864/open-remote/internal/hostio"
	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
	"golang.org/x/sys/unix"
)

// XInput button bits used by hostio.GamepadState and both native host
// backends (Linux uinput and Windows ViGEm).
const (
	xPadUp            = 0x0001
	xPadDown          = 0x0002
	xPadLeft          = 0x0004
	xPadRight         = 0x0008
	xPadStart         = 0x0010
	xPadBack          = 0x0020
	xPadLeftThumb     = 0x0040
	xPadRightThumb    = 0x0080
	xPadLeftShoulder  = 0x0100
	xPadRightShoulder = 0x0200
	xPadGuide         = 0x0400
	xPadA             = 0x1000
	xPadB             = 0x2000
	xPadX             = 0x4000
	xPadY             = 0x8000
)

// Linux input event codes (linux/input-event-codes.h). Kept local so the
// viewer does not depend on kernel headers being installed on the build host.
const (
	evSyn = 0x00
	evKey = 0x01
	evAbs = 0x03

	synReport = 0x00

	absX     = 0x00
	absY     = 0x01
	absZ     = 0x02
	absRX    = 0x03
	absRY    = 0x04
	absRZ    = 0x05
	absGas   = 0x09
	absBrake = 0x0a
	absHat0X = 0x10
	absHat0Y = 0x11

	btnJoystick = 0x120
	btnSouth    = 0x130
	btnEast     = 0x131
	btnNorth    = 0x133
	btnWest     = 0x134
	btnTL       = 0x136
	btnTR       = 0x137
	btnTL2      = 0x138
	btnTR2      = 0x139
	btnSelect   = 0x13a
	btnStart    = 0x13b
	btnMode     = 0x13c
	btnThumbL   = 0x13d
	btnThumbR   = 0x13e
	btnDpadUp   = 0x220
	btnDpadDown = 0x221
	btnDpadL    = 0x222
	btnDpadR    = 0x223
)

var localPadKeys = map[uint16]uint32{
	btnSouth:    xPadA,
	btnEast:     xPadB,
	btnNorth:    xPadX,
	btnWest:     xPadY,
	btnTL:       xPadLeftShoulder,
	btnTR:       xPadRightShoulder,
	btnSelect:   xPadBack,
	btnStart:    xPadStart,
	btnMode:     xPadGuide,
	btnThumbL:   xPadLeftThumb,
	btnThumbR:   xPadRightThumb,
	btnDpadUp:   xPadUp,
	btnDpadDown: xPadDown,
	btnDpadL:    xPadLeft,
	btnDpadR:    xPadRight,
}

type localAxisRole uint8

const (
	roleLX localAxisRole = iota
	roleLY
	roleRX
	roleRY
	roleLT
	roleRT
	roleHatX
	roleHatY
)

type localAxisRange struct {
	min, max int32
}

// localGamepad reads one physical Linux controller from evdev. The desktop
// viewer already runs this Go helper, so reading the controller here keeps
// the Flutter session window and Windows/macOS untouched.
type localGamepad struct {
	fd      int
	name    string
	padType string

	roles  map[uint16]localAxisRole
	ranges map[uint16]localAxisRange
	raw    map[uint16]int32
	keys   map[uint16]bool
	btnLT  bool
	btnRT  bool

	state hostio.GamepadState
}

func startLocalGamepad(s *viewerSession) func() {
	if s == nil || s.gamepad == nil || s.accepted.Mode != sigproto.ModeControl {
		return nil
	}
	stop := make(chan struct{})
	done := make(chan struct{})
	go func() {
		defer close(done)
		runLocalGamepad(s, stop)
	}()
	var once sync.Once
	return func() {
		once.Do(func() {
			close(stop)
			<-done
		})
	}
}

func runLocalGamepad(s *viewerSession, stop <-chan struct{}) {
	var epoch uint32
	var pad *localGamepad
	defer func() {
		if pad != nil {
			if epoch != 0 {
				s.gamepad.disconnect(epoch)
			}
			pad.close()
		}
	}()
	for {
		select {
		case <-stop:
			return
		default:
		}
		if pad == nil {
			pad = openLocalGamepad()
			if pad == nil {
				select {
				case <-stop:
					return
				case <-time.After(400 * time.Millisecond):
					continue
				}
			}
			epoch++
			if !s.gamepad.connect(epoch, pad.padType, false) {
				pad.close()
				pad = nil
				select {
				case <-stop:
					return
				case <-time.After(400 * time.Millisecond):
					continue
				}
			}
			s.out.event(Event{Kind: "gamepad-local", GamepadName: pad.name})
			s.gamepad.update(epoch, pad.state)
		}
		gone, changed := pad.poll(150 * time.Millisecond)
		if gone {
			s.out.event(Event{Kind: "gamepad-local"})
			s.gamepad.disconnect(epoch)
			pad.close()
			pad = nil
			epoch = 0
			continue
		}
		if changed {
			s.gamepad.update(epoch, pad.state)
		}
	}
}

func (p *localGamepad) close() {
	if p != nil && p.fd >= 0 {
		_ = unix.Close(p.fd)
		p.fd = -1
	}
}

// poll waits up to timeout for events and rebuilds the XInput state on each
// SYN_REPORT. It reports gone when the kernel removed the device.
func (p *localGamepad) poll(timeout time.Duration) (gone bool, changed bool) {
	fds := []unix.PollFd{{Fd: int32(p.fd), Events: unix.POLLIN}}
	n, err := unix.Poll(fds, int(timeout/time.Millisecond))
	if err != nil {
		if err == unix.EINTR {
			return false, false
		}
		return true, false
	}
	if n == 0 {
		return false, false
	}
	if fds[0].Revents&(unix.POLLERR|unix.POLLHUP|unix.POLLNVAL) != 0 {
		return true, false
	}
	buf := make([]byte, 24*64)
	syn := false
	for {
		nread, rerr := unix.Read(p.fd, buf)
		if rerr != nil {
			if rerr == unix.EAGAIN || rerr == unix.EWOULDBLOCK || rerr == unix.EINTR {
				break
			}
			return true, false
		}
		if nread == 0 {
			return true, false
		}
		for off := 0; off+24 <= nread; off += 24 {
			typ := binary.LittleEndian.Uint16(buf[off+16:])
			code := binary.LittleEndian.Uint16(buf[off+18:])
			value := int32(binary.LittleEndian.Uint32(buf[off+20:]))
			if typ == evKey {
				if _, ok := localPadKeys[code]; ok {
					p.keys[code] = value != 0
				} else if code == btnTL2 {
					p.btnLT = value != 0
				} else if code == btnTR2 {
					p.btnRT = value != 0
				}
			} else if typ == evAbs {
				if _, ok := p.roles[code]; ok {
					p.raw[code] = value
				}
			} else if typ == evSyn && code == synReport {
				syn = true
			}
		}
		if nread < len(buf) {
			break
		}
	}
	if !syn {
		return false, false
	}
	next := p.recompute()
	if next == p.state {
		return false, false
	}
	p.state = next
	return false, true
}

func (p *localGamepad) recompute() hostio.GamepadState {
	var st hostio.GamepadState
	buttons := uint32(0)
	for code, down := range p.keys {
		if down {
			buttons |= localPadKeys[code]
		}
	}
	hatX, hatY := int32(0), int32(0)
	for code, role := range p.roles {
		value := p.raw[code]
		r := p.ranges[code]
		switch role {
		case roleLX:
			st.LX = stickValue(r, value)
		case roleLY:
			st.LY = -stickValue(r, value)
		case roleRX:
			st.RX = stickValue(r, value)
		case roleRY:
			st.RY = -stickValue(r, value)
		case roleLT:
			st.LT = triggerValue(r, value)
		case roleRT:
			st.RT = triggerValue(r, value)
		case roleHatX:
			hatX = clampAxis(value, -1, 1)
		case roleHatY:
			hatY = clampAxis(value, -1, 1)
		}
	}
	dpad := uint32(0)
	if hatY < 0 {
		dpad |= xPadUp
	} else if hatY > 0 {
		dpad |= xPadDown
	}
	if hatX < 0 {
		dpad |= xPadLeft
	} else if hatX > 0 {
		dpad |= xPadRight
	}
	st.Buttons = buttons | dpad
	if p.btnLT {
		st.LT = 255
	}
	if p.btnRT {
		st.RT = 255
	}
	return st
}

func clampAxis(v, lo, hi int32) int32 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

func stickValue(r localAxisRange, v int32) int16 {
	if r.max <= r.min {
		return 0
	}
	// Pads that report 0..255 rest at 128, not 127.5. Put the centre on the
	// integer rest value and use the larger half-range so both ends reach
	// full deflection without a constant 1% offset at rest.
	center := (r.min + r.max + 1) / 2
	half := (r.max - r.min) / 2
	if half <= 0 {
		return 0
	}
	norm := float64(v-center) / float64(half)
	norm = math.Max(-1, math.Min(1, norm))
	return int16(math.Round(norm * 32767))
}

func triggerValue(r localAxisRange, v int32) uint8 {
	if r.max <= r.min {
		return 0
	}
	norm := float64(v-r.min) / float64(r.max-r.min)
	norm = math.Max(0, math.Min(1, norm))
	return uint8(math.Round(norm * 255))
}

func hasBit(bits []byte, code uint16) bool {
	idx := int(code) / 8
	if idx >= len(bits) {
		return false
	}
	return bits[idx]&(1<<(uint(code)%8)) != 0
}

// ioctlReadRequest builds _IOC(_IOC_READ, 'E', nr, size).
func ioctlReadRequest(nr, size uint) uintptr {
	const iocRead = 2
	return uintptr((iocRead << 30) | (size << 16) | (uint('E') << 8) | nr)
}

func evdevIoctl(fd int, req uintptr, buf []byte) error {
	if len(buf) == 0 {
		return nil
	}
	_, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), req, uintptr(unsafe.Pointer(&buf[0])))
	if errno != 0 {
		return errno
	}
	return nil
}

func openLocalGamepad() *localGamepad {
	entries, err := os.ReadDir("/dev/input")
	if err != nil {
		return nil
	}
	paths := make([]string, 0, 16)
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), "event") {
			paths = append(paths, filepath.Join("/dev/input", entry.Name()))
		}
	}
	sort.Strings(paths)
	for _, path := range paths {
		if pad := openEvdevGamepad(path); pad != nil {
			return pad
		}
	}
	return nil
}

func openEvdevGamepad(path string) *localGamepad {
	fd, err := unix.Open(path, unix.O_RDONLY|unix.O_NONBLOCK|unix.O_CLOEXEC, 0)
	if err != nil {
		return nil
	}
	fail := func() *localGamepad {
		_ = unix.Close(fd)
		return nil
	}

	nameBuf := make([]byte, 256)
	if err := evdevIoctl(fd, ioctlReadRequest(0x06, uint(len(nameBuf))), nameBuf); err != nil {
		return fail()
	}
	name := cString(nameBuf)
	if name == "" || strings.Contains(name, "OpenRemote") {
		return fail()
	}
	physBuf := make([]byte, 256)
	if err := evdevIoctl(fd, ioctlReadRequest(0x07, uint(len(physBuf))), physBuf); err == nil {
		if strings.Contains(strings.ToLower(cString(physBuf)), "openremote") {
			return fail()
		}
	}

	idBuf := make([]byte, 8)
	if err := evdevIoctl(fd, ioctlReadRequest(0x02, uint(len(idBuf))), idBuf); err != nil {
		return fail()
	}
	vendor := binary.LittleEndian.Uint16(idBuf[2:4])

	allEv := make([]byte, 8)
	if err := evdevIoctl(fd, ioctlReadRequest(0x20+0, uint(len(allEv))), allEv); err != nil {
		return fail()
	}
	if !hasBit(allEv, evKey) || !hasBit(allEv, evAbs) {
		return fail()
	}
	keyBits := make([]byte, 128)
	if err := evdevIoctl(fd, ioctlReadRequest(0x20+evKey, uint(len(keyBits))), keyBits); err != nil {
		return fail()
	}
	absBits := make([]byte, 64)
	if err := evdevIoctl(fd, ioctlReadRequest(0x20+evAbs, uint(len(absBits))), absBits); err != nil {
		return fail()
	}

	isPad := false
	for code := uint16(btnJoystick); code <= uint16(btnThumbR); code++ {
		if hasBit(keyBits, code) {
			isPad = true
			break
		}
	}
	if !isPad || !hasBit(absBits, absX) || !hasBit(absBits, absY) {
		return fail()
	}

	hasAbs := func(code uint16) bool { return hasBit(absBits, code) }
	roles := map[uint16]localAxisRole{}
	add := func(code uint16, role localAxisRole) {
		if hasAbs(code) {
			roles[code] = role
		}
	}
	hasRX := hasAbs(absRX) && hasAbs(absRY)
	hasZRZ := hasAbs(absZ) || hasAbs(absRZ)
	hasTriggers := hasAbs(absGas) || hasAbs(absBrake)

	add(absX, roleLX)
	add(absY, roleLY)
	if hasRX {
		add(absRX, roleRX)
		add(absRY, roleRY)
	}
	if hasZRZ {
		switch {
		case hasRX:
			add(absZ, roleLT)
			add(absRZ, roleRT)
		case hasTriggers:
			// Generic pads such as the Zikway HID report the right stick on
			// Z/RZ and the triggers on GAS/BRAKE.
			add(absZ, roleRX)
			add(absRZ, roleRY)
		default:
			add(absZ, roleLT)
			add(absRZ, roleRT)
		}
	}
	if hasTriggers && !(hasRX && hasZRZ) {
		add(absBrake, roleLT)
		add(absGas, roleRT)
	}
	add(absHat0X, roleHatX)
	add(absHat0Y, roleHatY)
	if len(roles) == 0 {
		return fail()
	}

	pad := &localGamepad{
		fd:     fd,
		name:   name,
		roles:  roles,
		ranges: map[uint16]localAxisRange{},
		raw:    map[uint16]int32{},
		keys:   map[uint16]bool{},
	}
	switch vendor {
	case 0x045e:
		pad.padType = "xbox"
	case 0x054c:
		pad.padType = "playstation"
	default:
		pad.padType = "generic"
	}

	for code := range roles {
		info := make([]byte, 24)
		if err := evdevIoctl(fd, ioctlReadRequest(0x40+uint(code), uint(len(info))), info); err != nil {
			return fail()
		}
		value := int32(binary.LittleEndian.Uint32(info[0:4]))
		minimum := int32(binary.LittleEndian.Uint32(info[4:8]))
		maximum := int32(binary.LittleEndian.Uint32(info[8:12]))
		pad.raw[code] = value
		pad.ranges[code] = localAxisRange{min: minimum, max: maximum}
	}
	keyState := make([]byte, 128)
	if err := evdevIoctl(fd, ioctlReadRequest(0x18, uint(len(keyState))), keyState); err == nil {
		for code := range localPadKeys {
			if hasBit(keyState, code) {
				pad.keys[code] = true
			}
		}
		if hasBit(keyState, btnTL2) {
			pad.btnLT = true
		}
		if hasBit(keyState, btnTR2) {
			pad.btnRT = true
		}
	}
	pad.state = pad.recompute()
	return pad
}

func cString(buf []byte) string {
	for i, b := range buf {
		if b == 0 {
			return string(buf[:i])
		}
	}
	return string(buf)
}
