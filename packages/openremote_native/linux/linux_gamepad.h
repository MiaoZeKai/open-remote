// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

#pragma once

#include "linux_json.h"

#include <atomic>
#include <cstdint>
#include <functional>
#include <string>
#include <thread>

namespace openremote_linux {

// Linux virtual gamepad built on /dev/uinput. It exposes the standard
// Xbox-evdev layout (A/B/X/Y, sticks, triggers, d-pad, guide/back/start) so
// SDL, Steam/Proton and most games recognize it as a normal controller.
//
// Pad type is deliberately a parameter and the uinput device identity is
// isolated here: the same worker protocol can later back PlayStation/generic
// pads or a /dev/uhid (Xbox HID) implementation without changing the host
// agent, the phone UI, or the gamepad channel. The udev rule installed with
// the Linux fix package covers /dev/uinput, /dev/uhid, hidraw and evdev so
// those future backends use the same permission set.
class UinputGamepad {
 public:
  // Rumble motors: low = strong/large, high = weak/small, matching hostio.
  using RumbleCallback = std::function<void(uint8_t low, uint8_t high)>;

  explicit UinputGamepad(RumbleCallback rumble = {});
  ~UinputGamepad();
  UinputGamepad(const UinputGamepad&) = delete;
  UinputGamepad& operator=(const UinputGamepad&) = delete;

  // pad_type is "xbox", "playstation" or "generic".
  bool Open(const std::string& pad_type, std::string* error);
  void Close();
  bool Ready() const { return ready_.load(std::memory_order_acquire); }

  // state is a hostio GamepadState JSON object (XInput units: up/right are
  // positive, triggers 0..255, buttons are the XInput button bits).
  void Apply(const JsonObject& state);

 private:
  void RumbleLoop();
  bool WriteEvent(uint16_t type, uint16_t code, int32_t value);
  void SendSync();

  int fd_ = -1;
  std::atomic<bool> ready_{false};
  std::atomic<bool> stop_{false};
  std::thread rumble_thread_;
  RumbleCallback rumble_;
  uint32_t buttons_ = 0;
  int lx_ = 0, ly_ = 0, rx_ = 0, ry_ = 0, lt_ = 0, rt_ = 0;
  int hat_x_ = 0, hat_y_ = 0;
};

}  // namespace openremote_linux
