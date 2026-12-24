// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package hostio

import (
	"encoding/json"
	"time"
)

const (
	// GamepadControl is reliable and ordered: plug, unplug, every button
	// change, and the host's replies. GamepadMotion never retransmits.
	GamepadControl = "gamepad-control-v1"
	GamepadMotion  = "gamepad-motion-v1"

	// A held pad is repeated every GamepadRepeat; the host lets go of
	// everything after GamepadStall without a packet.
	GamepadInterval = 8 * time.Millisecond
	GamepadRepeat   = 100 * time.Millisecond
	GamepadStall    = 500 * time.Millisecond

	gamepadMessageLimit = 512
	// GamepadButtons are the XInput button bits (0x0400 is the guide button).
	GamepadButtons = 0xF7FF
)

// GamepadState is the whole pad, in XInput units: sticks up and right are
// positive, triggers run from 0 to 255.
type GamepadState struct {
	Buttons uint32 `json:"buttons,omitempty"`
	LT      uint8  `json:"lt,omitempty"`
	RT      uint8  `json:"rt,omitempty"`
	LX      int16  `json:"lx,omitempty"`
	LY      int16  `json:"ly,omitempty"`
	RX      int16  `json:"rx,omitempty"`
	RY      int16  `json:"ry,omitempty"`
}

func (s GamepadState) Neutral() bool { return s == GamepadState{} }

// WithButtons keeps the sticks and triggers and replaces the buttons.
func (s GamepadState) WithButtons(buttons uint32) GamepadState {
	s.Buttons = buttons
	return s
}

// GamepadMessage travels both ways. PadType names the physical pad; Pad,
// motion and touchpad data are left for later versions, whose extra fields
// this version ignores.
type GamepadMessage struct {
	Kind          string        `json:"kind"`
	Epoch         uint32        `json:"epoch"`
	Pad           uint8         `json:"pad,omitempty"`
	PadType       string        `json:"padType,omitempty"`
	InstallDriver bool          `json:"installDriver,omitempty"`
	Seq           uint32        `json:"seq,omitempty"`
	State         *GamepadState `json:"state,omitempty"`
	Error         string        `json:"error,omitempty"`
	// Rumble motor strengths. Zero stops them.
	Low  uint8 `json:"low,omitempty"`
	High uint8 `json:"high,omitempty"`
}

func ValidGamepadType(kind string) bool {
	switch kind {
	case "xbox", "playstation", "generic":
		return true
	}
	return false
}

func parseGamepad(data []byte) (GamepadMessage, bool) {
	var m GamepadMessage
	if len(data) > gamepadMessageLimit || json.Unmarshal(data, &m) != nil || m.Epoch == 0 || m.Pad != 0 {
		return m, false
	}
	return m, true
}

// ParseGamepadRequest reads a message from the controlling device.
func ParseGamepadRequest(data []byte) (GamepadMessage, bool) {
	m, ok := parseGamepad(data)
	if !ok || m.Error != "" {
		return m, false
	}
	switch m.Kind {
	case "gamepad-connect":
		return m, ValidGamepadType(m.PadType)
	case "gamepad-disconnect":
		return m, true
	case "gamepad-state":
		return m, m.Seq != 0 && m.State != nil && m.State.Buttons&^GamepadButtons == 0
	}
	return m, false
}

// ParseGamepadResult reads a message from the controlled computer.
func ParseGamepadResult(data []byte) (GamepadMessage, bool) {
	m, ok := parseGamepad(data)
	if !ok {
		return m, false
	}
	switch m.Kind {
	case "gamepad-ready", "gamepad-setup", "gamepad-rumble":
		return m, m.Error == ""
	case "gamepad-error":
		switch m.Error {
		case "gamepad-driver-missing", "gamepad-driver-install-failed",
			"gamepad-driver-restart-required", "gamepad-failed":
			return m, true
		}
	}
	return m, false
}
