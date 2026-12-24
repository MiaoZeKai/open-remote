// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

#include "linux_gamepad.h"

#include <linux/input-event-codes.h>
#include <linux/input.h>
#include <linux/uinput.h>

#include <fcntl.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <utility>

namespace openremote_linux {
namespace {

// XInput button bits as carried by hostio.GamepadState.
constexpr uint32_t kPadUp = 0x0001;
constexpr uint32_t kPadDown = 0x0002;
constexpr uint32_t kPadLeft = 0x0004;
constexpr uint32_t kPadRight = 0x0008;
constexpr uint32_t kPadStart = 0x0010;
constexpr uint32_t kPadBack = 0x0020;
constexpr uint32_t kPadLeftThumb = 0x0040;
constexpr uint32_t kPadRightThumb = 0x0080;
constexpr uint32_t kPadLeftShoulder = 0x0100;
constexpr uint32_t kPadRightShoulder = 0x0200;
constexpr uint32_t kPadGuide = 0x0400;
constexpr uint32_t kPadA = 0x1000;
constexpr uint32_t kPadB = 0x2000;
constexpr uint32_t kPadX = 0x4000;
constexpr uint32_t kPadY = 0x8000;

struct PadButton {
  uint32_t bit;
  uint16_t code;
};

// Xbox-evdev face mapping: the kernel aliases BTN_X to BTN_NORTH and BTN_Y
// to BTN_WEST, which keeps SDL's xpad mapping (x:b2, y:b3) correct.
constexpr PadButton kButtons[] = {
    {kPadA, BTN_SOUTH},       {kPadB, BTN_EAST},
    {kPadX, BTN_NORTH},       {kPadY, BTN_WEST},
    {kPadLeftShoulder, BTN_TL}, {kPadRightShoulder, BTN_TR},
    {kPadBack, BTN_SELECT},   {kPadStart, BTN_START},
    {kPadGuide, BTN_MODE},    {kPadLeftThumb, BTN_THUMBL},
    {kPadRightThumb, BTN_THUMBR},
};

struct PadAxis {
  uint16_t code;
  int minimum;
  int maximum;
};

constexpr PadAxis kAxes[] = {
    {ABS_X, -32768, 32767},     {ABS_Y, -32768, 32767},
    {ABS_RX, -32768, 32767},    {ABS_RY, -32768, 32767},
    {ABS_Z, 0, 255},            {ABS_RZ, 0, 255},
    {ABS_HAT0X, -1, 1},         {ABS_HAT0Y, -1, 1},
};

}  // namespace

UinputGamepad::UinputGamepad(RumbleCallback rumble) : rumble_(std::move(rumble)) {}

UinputGamepad::~UinputGamepad() { Close(); }

bool UinputGamepad::WriteEvent(uint16_t type, uint16_t code, int32_t value) {
  if (fd_ < 0) return false;
  struct input_event ev {};
  ev.type = type;
  ev.code = code;
  ev.value = value;
  ssize_t n;
  do {
    n = ::write(fd_, &ev, sizeof(ev));
  } while (n < 0 && errno == EINTR);
  return n == static_cast<ssize_t>(sizeof(ev));
}

void UinputGamepad::SendSync() { WriteEvent(EV_SYN, SYN_REPORT, 0); }

bool UinputGamepad::Open(const std::string& pad_type, std::string* error) {
  Close();
  const int fd = ::open("/dev/uinput", O_RDWR | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) {
    if (error) {
      *error = std::string("Cannot open /dev/uinput: ") + std::strerror(errno);
    }
    return false;
  }

  const bool xbox = pad_type.empty() || pad_type == "xbox";
  const bool playstation = pad_type == "playstation";
  const uint16_t vendor = xbox ? 0x045e : (playstation ? 0x054c : 0x1234);
  const uint16_t product = xbox ? 0x028e : (playstation ? 0x05c4 : 0x5678);
  const char* name = xbox ? "OpenRemote Virtual Xbox Controller"
                          : (playstation ? "OpenRemote Virtual DualShock 4"
                                         : "OpenRemote Virtual Gamepad");

  auto fail = [&](const char* what) {
    if (error) *error = std::string(what) + ": " + std::strerror(errno);
    ::close(fd);
    return false;
  };

  if (::ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0) return fail("uinput EV_KEY");
  for (const auto& button : kButtons) {
    if (::ioctl(fd, UI_SET_KEYBIT, button.code) < 0) return fail("uinput key bit");
  }
  if (::ioctl(fd, UI_SET_EVBIT, EV_ABS) < 0) return fail("uinput EV_ABS");
  for (const auto& axis : kAxes) {
    if (::ioctl(fd, UI_SET_ABSBIT, axis.code) < 0) return fail("uinput abs bit");
    struct uinput_abs_setup setup {};
    setup.code = axis.code;
    setup.absinfo.minimum = axis.minimum;
    setup.absinfo.maximum = axis.maximum;
    setup.absinfo.value = 0;
    if (::ioctl(fd, UI_ABS_SETUP, &setup) < 0) return fail("uinput abs setup");
  }
  // Rumble is optional: a controller without force feedback still works.
  if (::ioctl(fd, UI_SET_EVBIT, EV_FF) >= 0 &&
      ::ioctl(fd, UI_SET_FFBIT, FF_RUMBLE) >= 0) {
    // enabled
  }

  struct uinput_setup setup {};
  setup.id.bustype = BUS_USB;
  setup.id.vendor = vendor;
  setup.id.product = product;
  setup.id.version = 0x0110;
  // The kernel rejects EV_FF devices with ff_effects_max == 0 at
  // UI_DEV_CREATE (EINVAL); reserve a small effect table for rumble.
  setup.ff_effects_max = 16;
  std::snprintf(setup.name, sizeof(setup.name), "%s", name);
  if (::ioctl(fd, UI_DEV_SETUP, &setup) < 0) return fail("uinput device setup");
  if (::ioctl(fd, UI_DEV_CREATE) < 0) return fail("uinput device create");

  fd_ = fd;
  stop_.store(false, std::memory_order_release);
  buttons_ = 0;
  lx_ = ly_ = rx_ = ry_ = lt_ = rt_ = 0;
  hat_x_ = hat_y_ = 0;
  ready_.store(true, std::memory_order_release);
  rumble_thread_ = std::thread([this] { RumbleLoop(); });
  return true;
}

void UinputGamepad::Close() {
  stop_.store(true, std::memory_order_release);
  if (rumble_thread_.joinable()) rumble_thread_.join();
  ready_.store(false, std::memory_order_release);
  if (fd_ >= 0) {
    ::ioctl(fd_, UI_DEV_DESTROY);
    ::close(fd_);
    fd_ = -1;
  }
  buttons_ = 0;
  lx_ = ly_ = rx_ = ry_ = lt_ = rt_ = 0;
  hat_x_ = hat_y_ = 0;
}

void UinputGamepad::Apply(const JsonObject& state) {
  if (!Ready() || fd_ < 0) return;
  const uint32_t buttons = static_cast<uint32_t>(json::Int(state, "buttons", 0));
  const int lt = std::clamp(json::Int(state, "lt", 0), 0, 255);
  const int rt = std::clamp(json::Int(state, "rt", 0), 0, 255);
  const int lx = std::clamp(json::Int(state, "lx", 0), -32768, 32767);
  const int ly = std::clamp(json::Int(state, "ly", 0), -32768, 32767);
  const int rx = std::clamp(json::Int(state, "rx", 0), -32768, 32767);
  const int ry = std::clamp(json::Int(state, "ry", 0), -32768, 32767);
  const int hat_x = ((buttons & kPadRight) ? 1 : 0) - ((buttons & kPadLeft) ? 1 : 0);
  const int hat_y = ((buttons & kPadDown) ? 1 : 0) - ((buttons & kPadUp) ? 1 : 0);

  bool changed = false;
  for (const auto& button : kButtons) {
    const bool down = (buttons & button.bit) != 0;
    const bool was = (buttons_ & button.bit) != 0;
    if (down == was) continue;
    WriteEvent(EV_KEY, button.code, down ? 1 : 0);
    changed = true;
  }
  buttons_ = buttons;

  // XInput sticks are positive up/right; evdev absolute Y is positive down.
  auto axis = [&](uint16_t code, int value, int& last) {
    if (value == last) return;
    WriteEvent(EV_ABS, code, value);
    last = value;
    changed = true;
  };
  axis(ABS_X, lx, lx_);
  axis(ABS_Y, -ly, ly_);
  axis(ABS_RX, rx, rx_);
  axis(ABS_RY, -ry, ry_);
  axis(ABS_Z, lt, lt_);
  axis(ABS_RZ, rt, rt_);
  axis(ABS_HAT0X, hat_x, hat_x_);
  axis(ABS_HAT0Y, hat_y, hat_y_);
  if (changed) SendSync();
}

void UinputGamepad::RumbleLoop() {
  while (!stop_.load(std::memory_order_acquire)) {
    if (fd_ < 0) break;
    struct pollfd pfd {};
    pfd.fd = fd_;
    pfd.events = POLLIN;
    const int rc = ::poll(&pfd, 1, 100);
    if (rc < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (rc == 0) continue;
    if ((pfd.revents & POLLIN) == 0) break;

    struct input_event ev {};
    const ssize_t n = ::read(fd_, &ev, sizeof(ev));
    if (n != static_cast<ssize_t>(sizeof(ev))) {
      if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
      break;
    }
    if (ev.type != EV_UINPUT || ev.code != UI_FF_UPLOAD) continue;

    struct uinput_ff_upload upload {};
    upload.request_id = static_cast<uint32_t>(ev.value);
    if (::ioctl(fd_, UI_BEGIN_FF_UPLOAD, &upload) < 0) continue;
    if (upload.effect.type == FF_RUMBLE && rumble_) {
      // hostio low = strong/large motor, high = weak/small motor.
      const uint8_t low =
          static_cast<uint8_t>(upload.effect.u.rumble.strong_magnitude >> 8);
      const uint8_t high =
          static_cast<uint8_t>(upload.effect.u.rumble.weak_magnitude >> 8);
      rumble_(low, high);
    }
    ::ioctl(fd_, UI_END_FF_UPLOAD, &upload);
  }
}

}  // namespace openremote_linux
