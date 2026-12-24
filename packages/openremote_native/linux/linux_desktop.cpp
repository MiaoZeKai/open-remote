// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

#include "linux_desktop.h"
#include "linux_x11_capture.h"
#include "linux_x11_input.h"

#include <cstdlib>
#include <string_view>

namespace openremote_linux {

#ifdef OPENREMOTE_PORTAL
std::unique_ptr<DesktopCapture> PortalCapture();
std::unique_ptr<DesktopInput> PortalInput();
bool PortalAvailable();
#endif

bool IsWaylandSession() {
  const char* type = std::getenv("XDG_SESSION_TYPE");
  if (type && std::string_view(type) == "x11") return false;
  const char* socket = std::getenv("WAYLAND_DISPLAY");
  return (type && std::string_view(type) == "wayland") || (socket && *socket);
}

std::unique_ptr<DesktopCapture> CreateCapture() {
  if (!IsWaylandSession()) return std::make_unique<X11Capture>();
#ifdef OPENREMOTE_PORTAL
  if (PortalAvailable()) return PortalCapture();
#endif
  // XWayland cannot capture the compositor's desktop. Wayland hosts need the
  // portal RemoteDesktop/ScreenCast backend for capture.
  return nullptr;
}

std::unique_ptr<DesktopInput> CreateInput() {
  // X11 keeps XTest. Portal compositors (KDE Plasma etc.) use the portal
  // RemoteDesktop session for keyboard/mouse injection into Wayland-native
  // windows. Gamepads are not covered by the portal protocol and always use
  // the separate uinput backend in the worker.
  if (!IsWaylandSession()) return std::make_unique<X11Input>();
#ifdef OPENREMOTE_PORTAL
  if (PortalAvailable()) return PortalInput();
#endif
  return nullptr;
}

}  // namespace openremote_linux
