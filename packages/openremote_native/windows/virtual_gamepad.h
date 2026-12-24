// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

// A virtual Xbox 360 controller for the remote player's pad. Only
// virtual_gamepad.cpp knows which driver provides it.
#ifndef OPENREMOTE_NATIVE_VIRTUAL_GAMEPAD_H_
#define OPENREMOTE_NATIVE_VIRTUAL_GAMEPAD_H_

#include <flutter/encodable_value.h>

#include <cstdint>
#include <functional>
#include <memory>

namespace openremote_native {

// XInput units: up and right are positive.
struct GamepadReport {
  uint16_t buttons = 0;
  uint8_t left_trigger = 0, right_trigger = 0;
  int16_t left_x = 0, left_y = 0, right_x = 0, right_y = 0;
};

// Unplugged when destroyed, and by Windows if this process dies.
class VirtualGamepad {
 public:
  virtual ~VirtualGamepad() = default;
  virtual bool Update(const GamepadReport& report) = 0;
};

enum class GamepadStatus { kReady, kDriverMissing, kFailed };

// Blocks until Windows has started the controller. [rumble] (low and high
// frequency motor) runs on another thread, never after the destructor.
std::unique_ptr<VirtualGamepad> PlugVirtualGamepad(std::function<void(uint8_t, uint8_t)> rumble,
                                                   GamepadStatus* status);
bool HasGamepadDriver();

// Follows the agent's gamepad-* events on its own thread, so plugging in
// never holds up the mouse and keyboard.
class GamepadLane {
 public:
  using Reply = std::function<void(const flutter::EncodableMap&)>;
  // Installs the driver, then calls back with an error code or nullptr.
  using Install = std::function<void(std::function<void(const char*)>)>;
  GamepadLane(Reply reply, Install install);
  ~GamepadLane();
  GamepadLane(const GamepadLane&) = delete;
  GamepadLane& operator=(const GamepadLane&) = delete;

  void Post(flutter::EncodableMap event);
  // Unplugs soon after; later events are ignored.
  void Stop();

 private:
  struct State;
  static void Run(std::shared_ptr<State> state);
  std::shared_ptr<State> state_;
};

}  // namespace openremote_native

#endif  // OPENREMOTE_NATIVE_VIRTUAL_GAMEPAD_H_
