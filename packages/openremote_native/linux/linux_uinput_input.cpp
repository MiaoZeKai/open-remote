// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

#include "linux_uinput_input.h"

#include <X11/keysym.h>

#include <linux/input-event-codes.h>
#include <linux/input.h>
#include <linux/uinput.h>

#include <fcntl.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <iterator>
#include <cstdio>
#include <cstring>
#include <utility>

namespace openremote_linux {
namespace {

// keysym -> (Linux evdev key code, needs shift). US layout, matching the
// browser key names produced by the viewer. The text path covers dead keys
// and non-ASCII by mapping Unicode to its X11 keysym first.
struct KeySymMapping {
  int keycode;
  bool shift;
};

bool KeySymToKey(uint32_t ks, int* keycode, bool* shift) {
  auto set = [&](int code, bool sh = false) {
    *keycode = code;
    *shift = sh;
    return true;
  };
  if (ks >= XK_a && ks <= XK_z) return set(KEY_A + (ks - XK_a));
  if (ks >= XK_A && ks <= XK_Z) return set(KEY_A + (ks - XK_A), true);
  if (ks >= XK_0 && ks <= XK_9) return set(KEY_0 + (ks - XK_0));
  switch (ks) {
    case XK_Return:
      return set(KEY_ENTER);
    case XK_Escape:
      return set(KEY_ESC);
    case XK_BackSpace:
      return set(KEY_BACKSPACE);
    case XK_Tab:
      return set(KEY_TAB);
    case XK_space:
      return set(KEY_SPACE);
    case XK_Caps_Lock:
      return set(KEY_CAPSLOCK);
    case XK_Shift_L:
      return set(KEY_LEFTSHIFT);
    case XK_Shift_R:
      return set(KEY_RIGHTSHIFT);
    case XK_Control_L:
      return set(KEY_LEFTCTRL);
    case XK_Control_R:
      return set(KEY_RIGHTCTRL);
    case XK_Alt_L:
      return set(KEY_LEFTALT);
    case XK_Alt_R:
      return set(KEY_RIGHTALT);
    case XK_Super_L:
      return set(KEY_LEFTMETA);
    case XK_Super_R:
      return set(KEY_RIGHTMETA);
    case XK_Left:
      return set(KEY_LEFT);
    case XK_Right:
      return set(KEY_RIGHT);
    case XK_Up:
      return set(KEY_UP);
    case XK_Down:
      return set(KEY_DOWN);
    case XK_Home:
      return set(KEY_HOME);
    case XK_End:
      return set(KEY_END);
    case XK_Page_Up:
      return set(KEY_PAGEUP);
    case XK_Page_Down:
      return set(KEY_PAGEDOWN);
    case XK_Insert:
      return set(KEY_INSERT);
    case XK_Delete:
      return set(KEY_DELETE);
    case XK_minus:
      return set(KEY_MINUS);
    case XK_underscore:
      return set(KEY_MINUS, true);
    case XK_equal:
      return set(KEY_EQUAL);
    case XK_plus:
      return set(KEY_EQUAL, true);
    case XK_bracketleft:
      return set(KEY_LEFTBRACE);
    case XK_braceleft:
      return set(KEY_LEFTBRACE, true);
    case XK_bracketright:
      return set(KEY_RIGHTBRACE);
    case XK_braceright:
      return set(KEY_RIGHTBRACE, true);
    case XK_backslash:
      return set(KEY_BACKSLASH);
    case XK_bar:
      return set(KEY_BACKSLASH, true);
    case XK_semicolon:
      return set(KEY_SEMICOLON);
    case XK_colon:
      return set(KEY_SEMICOLON, true);
    case XK_apostrophe:
      return set(KEY_APOSTROPHE);
    case XK_quotedbl:
      return set(KEY_APOSTROPHE, true);
    case XK_grave:
      return set(KEY_GRAVE);
    case XK_asciitilde:
      return set(KEY_GRAVE, true);
    case XK_comma:
      return set(KEY_COMMA);
    case XK_less:
      return set(KEY_COMMA, true);
    case XK_period:
      return set(KEY_DOT);
    case XK_greater:
      return set(KEY_DOT, true);
    case XK_slash:
      return set(KEY_SLASH);
    case XK_question:
      return set(KEY_SLASH, true);
    case XK_exclam:
      return set(KEY_1, true);
    case XK_at:
      return set(KEY_2, true);
    case XK_numbersign:
      return set(KEY_3, true);
    case XK_dollar:
      return set(KEY_4, true);
    case XK_percent:
      return set(KEY_5, true);
    case XK_asciicircum:
      return set(KEY_6, true);
    case XK_ampersand:
      return set(KEY_7, true);
    case XK_asterisk:
      return set(KEY_8, true);
    case XK_parenleft:
      return set(KEY_9, true);
    case XK_parenright:
      return set(KEY_0, true);
    default:
      break;
  }
  if (ks >= XK_F1 && ks <= XK_F12) return set(KEY_F1 + (ks - XK_F1));
  return false;
}

}  // namespace

bool UinputInput::WriteEvent(uint16_t type, uint16_t code, int32_t value) {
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

void UinputInput::Sync() { WriteEvent(EV_SYN, SYN_REPORT, 0); }

void UinputInput::Key(int keycode, bool down) {
  if (keycode <= 0) return;
  const bool was = keys_.count(keycode) != 0;
  if (down == was) return;
  if (down) keys_.insert(keycode);
  else keys_.erase(keycode);
  WriteEvent(EV_KEY, static_cast<uint16_t>(keycode), down ? 1 : 0);
  Sync();
}

void UinputInput::TypeKeySym(uint32_t keysym) {
  int keycode = 0;
  bool shift = false;
  if (!KeySymToKey(keysym, &keycode, &shift)) return;
  const bool shift_held = keys_.count(KEY_LEFTSHIFT) != 0 || keys_.count(KEY_RIGHTSHIFT) != 0;
  if (shift && !shift_held) Key(KEY_LEFTSHIFT, true);
  Key(keycode, true);
  Key(keycode, false);
  if (shift && !shift_held) Key(KEY_LEFTSHIFT, false);
}

void UinputInput::ReleaseLocked() {
  for (int keycode : keys_) WriteEvent(EV_KEY, static_cast<uint16_t>(keycode), 0);
  keys_.clear();
  for (int button : buttons_) WriteEvent(EV_KEY, static_cast<uint16_t>(button), 0);
  buttons_.clear();
  Sync();
}

bool UinputInput::Start(const std::string&) {
  Stop();
  std::lock_guard<std::mutex> lock(mu_);
  const int fd = ::open("/dev/uinput", O_RDWR | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) {
    std::fprintf(stderr, "uinput input: cannot open /dev/uinput: %s\n", std::strerror(errno));
    return false;
  }
  auto fail = [&](const char* what) {
    std::fprintf(stderr, "uinput input: %s: %s\n", what, std::strerror(errno));
    ::close(fd);
    return false;
  };
  if (::ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0) return fail("EV_KEY");
  if (::ioctl(fd, UI_SET_EVBIT, EV_REL) < 0) return fail("EV_REL");
  // Deliberately no EV_ABS: a combined keyboard+mouse device with ABS_X/Y is
  // classified as a tablet by libinput and ignored when it lacks tablet
  // resolution. A relative pointer + keyboard is universally accepted.
  // Enable exactly the keys/buttons we emit. Enabling the whole KEY range
  // would also enable BTN_TOOL_PEN/BTN_TOUCH, which makes libinput classify
  // this keyboard+mouse device as a tablet and ignore it ("missing tablet
  // capabilities: resolution").
  static const int kKeys[] = {
      KEY_A, KEY_B, KEY_C, KEY_D, KEY_E, KEY_F, KEY_G, KEY_H, KEY_I, KEY_J,
      KEY_K, KEY_L, KEY_M, KEY_N, KEY_O, KEY_P, KEY_Q, KEY_R, KEY_S, KEY_T,
      KEY_U, KEY_V, KEY_W, KEY_X, KEY_Y, KEY_Z,
      KEY_0, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9,
      KEY_ENTER, KEY_ESC, KEY_BACKSPACE, KEY_TAB, KEY_SPACE, KEY_CAPSLOCK,
      KEY_LEFTSHIFT, KEY_RIGHTSHIFT, KEY_LEFTCTRL, KEY_RIGHTCTRL,
      KEY_LEFTALT, KEY_RIGHTALT, KEY_LEFTMETA, KEY_RIGHTMETA,
      KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN, KEY_HOME, KEY_END,
      KEY_PAGEUP, KEY_PAGEDOWN, KEY_INSERT, KEY_DELETE,
      KEY_MINUS, KEY_EQUAL, KEY_LEFTBRACE, KEY_RIGHTBRACE, KEY_BACKSLASH,
      KEY_SEMICOLON, KEY_APOSTROPHE, KEY_GRAVE, KEY_COMMA, KEY_DOT, KEY_SLASH,
      KEY_F1, KEY_F2, KEY_F3, KEY_F4, KEY_F5, KEY_F6,
      KEY_F7, KEY_F8, KEY_F9, KEY_F10, KEY_F11, KEY_F12,
  };
  for (int code : kKeys) {
    if (::ioctl(fd, UI_SET_KEYBIT, code) < 0) return fail("key bit");
  }
  for (int code : {BTN_LEFT, BTN_MIDDLE, BTN_RIGHT, BTN_SIDE, BTN_EXTRA}) {
    if (::ioctl(fd, UI_SET_KEYBIT, code) < 0) return fail("button bit");
  }
  for (int axis : {REL_X, REL_Y, REL_WHEEL, REL_HWHEEL}) {
    if (::ioctl(fd, UI_SET_RELBIT, axis) < 0) return fail("rel bit");
  }
  struct uinput_setup setup {};
  setup.id.bustype = BUS_USB;
  setup.id.vendor = 0x1234;
  setup.id.product = 0x5678;
  setup.id.version = 0x0110;
  std::snprintf(setup.name, sizeof(setup.name), "OpenRemote Virtual Keyboard and Mouse");
  if (::ioctl(fd, UI_DEV_SETUP, &setup) < 0) return fail("device setup");
  if (::ioctl(fd, UI_DEV_CREATE) < 0) return fail("device create");
  fd_ = fd;
  ready_ = true;
  enabled_ = true;
  keys_.clear();
  buttons_.clear();
  have_last_ = false;
  last_x_ = last_y_ = 0.5;
  return true;
}

void UinputInput::Stop() {
  std::lock_guard<std::mutex> lock(mu_);
  ready_ = false;
  if (fd_ >= 0) {
    ::ioctl(fd_, UI_DEV_DESTROY);
    ::close(fd_);
    fd_ = -1;
  }
  keys_.clear();
  buttons_.clear();
}

void UinputInput::SetMonitor(const MonitorInfo& monitor) {
  std::lock_guard<std::mutex> lock(mu_);
  monitor_ = monitor;
}

void UinputInput::SetEnabled(bool enabled) {
  std::lock_guard<std::mutex> lock(mu_);
  enabled_ = enabled;
  if (!enabled) ReleaseLocked();
}

void UinputInput::ReleaseAll() {
  std::lock_guard<std::mutex> lock(mu_);
  ReleaseLocked();
}

void UinputInput::Handle(const JsonObject& ev) {
  std::lock_guard<std::mutex> lock(mu_);
  if (!ready_ || !enabled_ || fd_ < 0) return;
  const std::string kind = json::Str(ev, "kind");
  const bool down = json::Flag(ev, "down");
  auto delta = [&](const char* key) { return std::clamp(json::Int(ev, key), -1200, 1200); };
  if (kind == "key") {
    int keycode = 0;
    bool shift = false;
    if (!KeySymToKey(BrowserCodeToX11KeySym(json::Str(ev, "key")), &keycode, &shift)) return;
    Key(keycode, down);
  } else if (kind == "text") {
    for (uint32_t cp : DecodeUtf8(json::Str(ev, "text"))) {
      if (cp == '\r') continue;
      TypeKeySym(UnicodeCodepointToKeySym(cp));
    }
  } else if (kind == "move") {
    // The viewer sends normalized absolute coordinates. The virtual mouse is
    // a relative pointer, so translate the movement into REL deltas.
    const double x = std::clamp(json::Num(ev, "x"), 0.0, 1.0);
    const double y = std::clamp(json::Num(ev, "y"), 0.0, 1.0);
    if (have_last_) {
      const double w = monitor_.width > 0 ? monitor_.width : 1920;
      const double h = monitor_.height > 0 ? monitor_.height : 1080;
      const int dx = static_cast<int>(std::lround((x - last_x_) * w));
      const int dy = static_cast<int>(std::lround((y - last_y_) * h));
      if (dx || dy) {
        WriteEvent(EV_REL, REL_X, dx * 2);
        WriteEvent(EV_REL, REL_Y, dy * 2);
        Sync();
      }
    }
    last_x_ = x;
    last_y_ = y;
    have_last_ = true;
  } else if (kind == "move-relative") {
    WriteEvent(EV_REL, REL_X, delta("dx"));
    WriteEvent(EV_REL, REL_Y, delta("dy"));
    Sync();
  } else if (kind == "click") {
    static const int codes[] = {BTN_LEFT, BTN_MIDDLE, BTN_RIGHT, BTN_SIDE, BTN_EXTRA};
    const int index = json::Int(ev, "button");
    if (index < 0 || index >= static_cast<int>(std::size(codes))) return;
    const int button = codes[index];
    if (down) buttons_.insert(button);
    else buttons_.erase(button);
    WriteEvent(EV_KEY, static_cast<uint16_t>(button), down ? 1 : 0);
    Sync();
  } else if (kind == "wheel") {
    auto [x, y] = wheel_.Push(delta("dx"), delta("dy"));
    if (y) WriteEvent(EV_REL, REL_WHEEL, y);
    if (x) WriteEvent(EV_REL, REL_HWHEEL, x);
    if (x || y) Sync();
  }
}

}  // namespace openremote_linux
