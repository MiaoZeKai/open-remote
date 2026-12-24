// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

#pragma once

#include "linux_desktop.h"
#include "linux_json.h"
#include "linux_x11_input.h"

#include <cstdint>
#include <mutex>
#include <set>

namespace openremote_linux {

// Wayland/desktop input injection through a single /dev/uinput virtual
// keyboard+mouse device. This replaces portal RemoteDesktop/EIS keyboard and
// pointer input: it works on any compositor (KDE, niri, ...), needs only the
// one udev uaccess rule shared with the gamepad, and reserves room for other
// HID devices through the same uinput/uhid permission set.
class UinputInput final : public DesktopInput {
 public:
  UinputInput() = default;
  ~UinputInput() override { Stop(); }

  UinputInput(const UinputInput&) = delete;
  UinputInput& operator=(const UinputInput&) = delete;

  bool Start(const std::string& display_name = {}) override;
  void Stop() override;
  void SetMonitor(const MonitorInfo& monitor) override;
  void SetEnabled(bool enabled) override;
  void Handle(const JsonObject& input) override;
  void ReleaseAll() override;

 private:
  bool WriteEvent(uint16_t type, uint16_t code, int32_t value);
  void Sync();
  void ReleaseLocked();
  void Key(int keycode, bool down);
  void TypeKeySym(uint32_t keysym);

  std::mutex mu_;
  int fd_ = -1;
  bool ready_ = false;
  bool enabled_ = true;
  MonitorInfo monitor_;
  std::set<int> keys_;
  std::set<int> buttons_;
  bool have_last_ = false;
  double last_x_ = 0.5;
  double last_y_ = 0.5;
  WheelAccumulator wheel_;
};

}  // namespace openremote_linux
