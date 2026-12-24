// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

// Generic Wayland host backend built on xdg-desktop-portal RemoteDesktop.
// The portal lets the user pick a monitor in the compositor's own dialog,
// gives us a PipeWire node for frames, and a RemoteDesktop session whose
// NotifyKeyboard*/NotifyPointer* methods inject keyboard/mouse events into
// Wayland-native windows. This is what KDE Plasma and other portal-only
// compositors need; niri keeps its direct wlr-screencopy backend. Gamepads are
// not part of the portal protocol and use the separate uinput backend.

#include "linux_desktop.h"
#include "linux_uinput_input.h"
#include "linux_x11_input.h"

#include <libportal/portal.h>
#include <gtk/gtk.h>
#include <pipewire/pipewire.h>
#include <pipewire/thread-loop.h>
#include <spa/param/video/format-utils.h>
#include <spa/param/video/raw.h>
#include <spa/param/format-utils.h>
#include <spa/pod/builder.h>
#include <spa/buffer/buffer.h>

#include <gio/gio.h>
#include <glib.h>
#include <glib/gstdio.h>
#include <linux/input-event-codes.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

namespace openremote_linux {
namespace {

constexpr const char* kDefaultAppId = "org.openremote.desktop";

bool PortalIntrospectHas(const char* interface_name) {
  GError* error = nullptr;
  GDBusConnection* conn = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (!conn) {
    if (error) g_error_free(error);
    return false;
  }
  GVariant* res = g_dbus_connection_call_sync(
      conn, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
      "org.freedesktop.DBus.Introspectable", "Introspect", nullptr,
      G_VARIANT_TYPE("(s)"), G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, &error);
  bool found = false;
  if (res) {
    const gchar* xml = nullptr;
    g_variant_get(res, "(&s)", &xml);
    found = xml && std::strstr(xml, interface_name) != nullptr;
    g_variant_unref(res);
  } else {
    g_clear_error(&error);
  }
  g_object_unref(conn);
  return found;
}

bool PortalIntrospectHasRemoteDesktop() {
  return PortalIntrospectHas("org.freedesktop.portal.RemoteDesktop");
}

bool PortalIntrospectHasScreenCast() {
  return PortalIntrospectHas("org.freedesktop.portal.ScreenCast");
}

// Whether the backend currently serving RemoteDesktop implements the legacy
// Notify* keyboard/pointer injection methods. KDE/GNOME do; Denial's
// denial-portal only implements SelectDevices/Start/ConnectToEIS (EIS) and has
// no capture stream on RemoteDesktop. If Notify is unavailable we can skip the
// RemoteDesktop consent dialog entirely: capture via ScreenCast and inject
// keyboard/mouse through uinput. Unknown/absent backends keep the old path.
bool PortalRemoteDesktopBackendSupportsNotify() {
  static int cached = -1;
  if (cached >= 0) return cached == 1;
  cached = 1;
  GError* error = nullptr;
  GDBusConnection* conn = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (!conn) {
    if (error) g_error_free(error);
    return true;
  }
  GVariant* names = g_dbus_connection_call_sync(
      conn, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
      "ListNames", nullptr, G_VARIANT_TYPE("(as)"), G_DBUS_CALL_FLAGS_NONE, 2000,
      nullptr, &error);
  if (!names) {
    g_clear_error(&error);
    g_object_unref(conn);
    return true;
  }
  GVariantIter* iter = nullptr;
  g_variant_get(names, "(as)", &iter);
  const gchar* name = nullptr;
  while (iter && g_variant_iter_next(iter, "&s", &name)) {
    if (!g_str_has_prefix(name, "org.freedesktop.impl.portal.desktop.")) continue;
    GError* ierr = nullptr;
    GVariant* res = g_dbus_connection_call_sync(
        conn, name, "/org/freedesktop/portal/desktop",
        "org.freedesktop.DBus.Introspectable", "Introspect", nullptr,
        G_VARIANT_TYPE("(s)"), G_DBUS_CALL_FLAGS_NONE, 1500, nullptr, &ierr);
    if (!res) {
      g_clear_error(&ierr);
      continue;
    }
    const gchar* xml = nullptr;
    g_variant_get(res, "(&s)", &xml);
    if (xml && std::strstr(xml, "org.freedesktop.impl.portal.RemoteDesktop")) {
      cached = std::strstr(xml, "NotifyPointerButton") ? 1 : 0;
      g_variant_unref(res);
      break;
    }
    g_variant_unref(res);
  }
  if (iter) g_variant_iter_free(iter);
  g_variant_unref(names);
  g_object_unref(conn);
  return cached == 1;
}

class PortalSession {
 public:
  static PortalSession& Instance() {
    static PortalSession* instance = new PortalSession();
    return *instance;
  }

  static bool Available() {
    return PortalIntrospectHasRemoteDesktop() || PortalIntrospectHasScreenCast();
  }

  bool EnsureStarted() {
    std::unique_lock<std::mutex> lock(start_mu_);
    if (started_) return true;
    if (start_failed_) return false;
    if (!thread_.joinable()) {
      ctx_ = g_main_context_new();
      loop_ = g_main_loop_new(ctx_, FALSE);
      thread_ = std::thread([this] {
        g_main_context_push_thread_default(ctx_);
        g_main_loop_run(loop_);
      });
    }
    if (!start_pending_) {
      start_pending_ = true;
      g_main_context_invoke(ctx_, [](gpointer data) -> gboolean {
        static_cast<PortalSession*>(data)->StartOnLoop();
        return G_SOURCE_REMOVE;
      }, this);
    }
    start_cv_.wait(lock, [this] { return started_ || start_failed_; });
    return started_;
  }

  XdpSession* Session() const { return session_; }
  bool RemoteHasStreams() const { return remote_has_streams_; }
  bool InputViaUinput() const { return input_via_uinput_; }
  guint32 StreamId() const { return stream_id_; }
  MonitorInfo Monitor() const { return monitor_; }
  int LogicalWidth() const { return logical_w_; }
  int LogicalHeight() const { return logical_h_; }

  bool WaitForFrame(int timeout_ms, bool* layout_changed, bool force) {
    std::unique_lock<std::mutex> lock(frame_mu_);
    if (layout_changed) *layout_changed = false;
    if (failed_ || !started_) return false;
    const bool have_frame = frame_seq_ != 0;
    const bool need_new = !have_frame || (!force && frame_seq_ == last_seq_);
    if (need_new) {
      const auto ready = [this] { return failed_ || frame_seq_ != last_seq_; };
      if (timeout_ms <= 0) {
        frame_cv_.wait(lock, ready);
      } else {
        frame_cv_.wait_for(lock, std::chrono::milliseconds(timeout_ms), ready);
      }
    }
    if (failed_) return false;
    if (frame_seq_ != last_seq_) {
      last_seq_ = frame_seq_;
      return true;
    }
    return have_frame;
  }

  bool CopyFrame(CapturedFrame& out) {
    std::lock_guard<std::mutex> lock(frame_mu_);
    if (frame_seq_ == 0 || frame_w_ <= 0 || frame_h_ <= 0 || frame_.empty()) return false;
    out.width = frame_w_;
    out.height = frame_h_;
    out.stride = frame_w_ * 4;
    out.bgra = frame_;
    out.borrowed = nullptr;
    out.capture_ms = -1;
    return true;
  }

 private:
  PortalSession() = default;

  void RegisterHostApp() {
    static bool registered = false;
    if (registered) return;
    // KDE did not pick up a bare org.freedesktop.host.portal.Registry.Register
    // from this worker, while the GtkApplication path reliably showed the
    // installed desktop file's name. GtkApplication's startup registers the
    // app id with the portal host registry before gtk_init(); keep the app
    // object alive for the process lifetime so the association persists.
    const char* env = std::getenv("OPENREMOTE_PORTAL_APP_ID");
    const char* app_id = (env && *env) ? env : kDefaultAppId;
    g_set_prgname(app_id);
    g_set_application_name("Open Remote");
    GtkApplication* app = gtk_application_new(app_id, G_APPLICATION_NON_UNIQUE);
    if (!app) {
      std::fprintf(stderr, "openremote portal: cannot create GtkApplication for %s\n", app_id);
      return;
    }
    GError* error = nullptr;
    if (!g_application_register(G_APPLICATION(app), nullptr, &error)) {
      std::fprintf(stderr, "openremote portal: gtk app register %s: %s\n", app_id,
                   error ? error->message : "failed");
      if (error) g_error_free(error);
      g_object_unref(app);
      return;
    }
    static GtkApplication* kept = nullptr;
    kept = app;
    (void)kept;
    registered = true;
  }

  void Fail(const std::string& message) {
    {
      std::lock_guard<std::mutex> lock(start_mu_);
      start_failed_ = true;
      error_ = message;
    }
    std::fprintf(stderr, "openremote portal: %s\n", message.c_str());
    start_cv_.notify_all();
  }

  void StartScreenCast() {
    std::fprintf(stderr, "openremote portal: creating ScreenCast session\n");
    xdp_portal_create_screencast_session(
        portal_, XDP_OUTPUT_MONITOR, XDP_SCREENCAST_FLAG_NONE,
        XDP_CURSOR_MODE_EMBEDDED, XDP_PERSIST_MODE_NONE, nullptr, nullptr,
        OnCastCreate, this);
  }

  void StartOnLoop() {
    RegisterHostApp();
    if (!portal_) portal_ = xdp_portal_new();
    const bool has_remote = PortalIntrospectHasRemoteDesktop();
    const bool has_cast = PortalIntrospectHasScreenCast();
    const bool remote_notify = has_remote && PortalRemoteDesktopBackendSupportsNotify();
    // Denial/wlroots split portals: RemoteDesktop only does EIS remote control
    // and has no capture stream; Notify* isn't implemented either. Skip the
    // RemoteDesktop consent dialog entirely and use ScreenCast + uinput, so the
    // user only approves screen sharing once. KDE/GNOME keep RemoteDesktop
    // (single consent for both capture and Notify input).
    if (has_cast && (!has_remote || !remote_notify)) {
      direct_screencast_ = true;
      input_via_uinput_ = true;
      std::fprintf(stderr,
                   "openremote portal: RemoteDesktop Notify/capture unavailable; using ScreenCast capture + uinput input\n");
      StartScreenCast();
      return;
    }
    if (!has_remote) {
      Fail("No usable portal RemoteDesktop or ScreenCast backend");
      return;
    }
    std::fprintf(stderr, "openremote portal: creating RemoteDesktop session (keyboard+pointer+monitor)\n");
    xdp_portal_create_remote_desktop_session(
        portal_,
        static_cast<XdpDeviceType>(XDP_DEVICE_KEYBOARD | XDP_DEVICE_POINTER),
        static_cast<XdpOutputType>(XDP_OUTPUT_MONITOR),
        XDP_REMOTE_DESKTOP_FLAG_NONE,
        static_cast<XdpCursorMode>(XDP_CURSOR_MODE_EMBEDDED),
        nullptr, OnCreate, this);
  }

  static void OnCreate(GObject*, GAsyncResult* result, gpointer data) {
    auto* self = static_cast<PortalSession*>(data);
    GError* error = nullptr;
    XdpSession* session =
        xdp_portal_create_remote_desktop_session_finish(self->portal_, result, &error);
    if (!session) {
      self->Fail(std::string("create session failed: ") + (error ? error->message : "unknown"));
      if (error) g_error_free(error);
      return;
    }
    self->session_ = session;
    xdp_session_start(session, nullptr, nullptr, OnStart, self);
  }

  static void OnStart(GObject*, GAsyncResult* result, gpointer data) {
    auto* self = static_cast<PortalSession*>(data);
    GError* error = nullptr;
    if (!xdp_session_start_finish(self->session_, result, &error)) {
      self->Fail(std::string("start remote desktop failed: ") +
                 (error ? error->message : "unknown"));
      if (error) g_error_free(error);
      return;
    }
    // RemoteDesktop sessions cannot persist (the portal rejects persistent
    // restore), so no token is saved here. The worker keeps this session alive
    // across phone connections and the consent dialog happens at host start
    // via the prewarm worker.
    const XdpDeviceType devices = xdp_session_get_devices(self->session_);
    std::fprintf(stderr,
                 "openremote portal: remote desktop started keyboard=%d pointer=%d\n",
                 (devices & XDP_DEVICE_KEYBOARD) ? 1 : 0,
                 (devices & XDP_DEVICE_POINTER) ? 1 : 0);
    if (self->ParseStreams(self->session_)) {
      self->remote_has_streams_ = true;
      self->FinishCapture(self->session_);
      return;
    }
    // Some portal backends split capture and input: Denial routes
    // RemoteDesktop to denial-portal (EIS remote control only) and ScreenCast
    // to xdg-desktop-portal-wlr. In that case RemoteDesktop starts fine but
    // returns no screen stream; open a ScreenCast session for video while
    // keeping the RemoteDesktop session for keyboard/pointer injection.
    self->input_via_uinput_ = true;
    std::fprintf(stderr,
                 "openremote portal: RemoteDesktop returned no screen stream; falling back to ScreenCast\n");
    self->StartScreenCast();
  }

  static void OnCastCreate(GObject*, GAsyncResult* result, gpointer data) {
    auto* self = static_cast<PortalSession*>(data);
    GError* error = nullptr;
    XdpSession* session =
        xdp_portal_create_screencast_session_finish(self->portal_, result, &error);
    if (!session) {
      self->Fail(std::string("ScreenCast create failed: ") + (error ? error->message : "unknown"));
      if (error) g_error_free(error);
      return;
    }
    self->cast_session_ = session;
    xdp_session_start(session, nullptr, nullptr, OnCastStart, self);
  }

  static void OnCastStart(GObject*, GAsyncResult* result, gpointer data) {
    auto* self = static_cast<PortalSession*>(data);
    GError* error = nullptr;
    if (!xdp_session_start_finish(self->cast_session_, result, &error)) {
      self->Fail(std::string("start ScreenCast failed: ") + (error ? error->message : "unknown"));
      if (error) g_error_free(error);
      return;
    }
    if (!self->ParseStreams(self->cast_session_)) {
      self->Fail("ScreenCast portal returned no usable screen stream");
      return;
    }
    self->input_via_uinput_ = true;
    std::fprintf(stderr, "openremote portal: ScreenCast started (%s capture, uinput input)\n",
                 self->direct_screencast_ ? "direct" : "fallback");
    self->FinishCapture(self->cast_session_);
  }

  void FinishCapture(XdpSession* capture_session) {
    const int fd = xdp_session_open_pipewire_remote(capture_session);
    if (fd < 0) {
      Fail("portal did not provide a PipeWire remote fd");
      return;
    }
    if (!SetupPipeWire(fd)) {
      Fail("failed to connect PipeWire screen stream");
      return;
    }
    {
      std::lock_guard<std::mutex> lock(start_mu_);
      started_ = true;
    }
    start_cv_.notify_all();
  }

  bool ParseStreams(XdpSession* session) {
    GVariant* streams = xdp_session_get_streams(session);
    if (!streams) return false;
    GVariantIter iter;
    g_variant_iter_init(&iter, streams);
    guint32 node = 0;
    GVariant* props = nullptr;
    bool found = false;
    while (g_variant_iter_next(&iter, "(u@a{sv})", &node, &props)) {
      if (!found) {
        found = true;
        stream_id_ = node;
        GVariant* size = g_variant_lookup_value(props, "size", G_VARIANT_TYPE("(ii)"));
        if (size) {
          g_variant_get(size, "(ii)", &monitor_.width, &monitor_.height);
          g_variant_unref(size);
        }
        GVariant* position = g_variant_lookup_value(props, "position", G_VARIANT_TYPE("(ii)"));
        if (position) {
          g_variant_get(position, "(ii)", &monitor_.x, &monitor_.y);
          g_variant_unref(position);
        }
        GVariant* mapping =
            g_variant_lookup_value(props, "mapping_id", G_VARIANT_TYPE_STRING);
        if (mapping) {
          monitor_.name = g_variant_get_string(mapping, nullptr);
          g_variant_unref(mapping);
        }
        GVariant* serial =
            g_variant_lookup_value(props, "pipewire-serial", G_VARIANT_TYPE_UINT64);
        if (serial) {
          g_variant_get(serial, "t", &serial_);
          g_variant_unref(serial);
        }
        logical_w_ = monitor_.width;
        logical_h_ = monitor_.height;
        monitor_.id = std::to_string(stream_id_);
        if (monitor_.name.empty()) monitor_.name = "Portal monitor";
        monitor_.primary = true;
        monitor_.refresh_millihz = 60000;
      }
      g_variant_unref(props);
      if (found) break;
    }
    g_variant_unref(streams);
    return found && monitor_.width > 0 && monitor_.height > 0;
  }

  bool SetupPipeWire(int fd) {
    pw_init(nullptr, nullptr);
    pw_loop_ = pw_thread_loop_new("openremote-portal", nullptr);
    if (!pw_loop_) return false;
    if (pw_thread_loop_start(pw_loop_) < 0) return false;
    pw_thread_loop_lock(pw_loop_);
    pw_context_ = pw_context_new(pw_thread_loop_get_loop(pw_loop_), nullptr, 0);
    if (!pw_context_) {
      pw_thread_loop_unlock(pw_loop_);
      return false;
    }
    pw_core_ = pw_context_connect_fd(pw_context_, fd, nullptr, 0);
    if (!pw_core_) {
      pw_thread_loop_unlock(pw_loop_);
      return false;
    }
    pw_stream_ = pw_stream_new(pw_core_, "openremote-portal-capture", nullptr);
    if (!pw_stream_) {
      pw_thread_loop_unlock(pw_loop_);
      return false;
    }
    static const struct pw_stream_events events = {
        PW_VERSION_STREAM_EVENTS,
        nullptr,          // destroy
        OnStateChanged,   // state_changed
        nullptr,          // control_info
        nullptr,          // io_changed
        OnParamChanged,   // param_changed
        nullptr,          // add_buffer
        nullptr,          // remove_buffer
        OnProcess,        // process
        nullptr,          // drained
        nullptr,          // command
        nullptr,          // trigger_done
    };
    pw_stream_add_listener(pw_stream_, &stream_listener_, &events, this);

    // Do not constrain size or framerate: KWin advertises the physical buffer
    // size (e.g. 3840x2160) and variable framerate even when the portal's
    // logical monitor size is 1920x1080. A fixed 1920x1080@60 request fails
    // with "no more input formats".
    uint8_t buffer[1024];
    struct spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof(buffer));
    struct spa_pod* params[2];
    params[0] = (struct spa_pod*)spa_pod_builder_add_object(
        &builder, SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat,
        SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_video),
        SPA_FORMAT_mediaSubtype, SPA_POD_Id(SPA_MEDIA_SUBTYPE_raw),
        SPA_FORMAT_VIDEO_format, SPA_POD_Id(SPA_VIDEO_FORMAT_BGRx));
    params[1] = (struct spa_pod*)spa_pod_builder_add_object(
        &builder, SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat,
        SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_video),
        SPA_FORMAT_mediaSubtype, SPA_POD_Id(SPA_MEDIA_SUBTYPE_raw),
        SPA_FORMAT_VIDEO_format, SPA_POD_Id(SPA_VIDEO_FORMAT_BGRA));
    const int rc = pw_stream_connect(
        pw_stream_, PW_DIRECTION_INPUT, stream_id_,
        static_cast<pw_stream_flags>(PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS),
        (const struct spa_pod**)params, 2);
    pw_thread_loop_unlock(pw_loop_);
    if (rc < 0) return false;
    std::unique_lock<std::mutex> lock(frame_mu_);
    format_cv_.wait_for(lock, std::chrono::seconds(5), [this] { return format_ready_ || failed_; });
    return !failed_;
  }

  static void OnStateChanged(void* data, enum pw_stream_state old, enum pw_stream_state state,
                             const char* error) {
    auto* self = static_cast<PortalSession*>(data);
    (void)old;
    if (state == PW_STREAM_STATE_ERROR) {
      std::fprintf(stderr, "openremote portal: pipewire stream error: %s\n",
                   error ? error : "unknown");
      {
        std::lock_guard<std::mutex> lock(self->frame_mu_);
        self->failed_ = true;
      }
      self->frame_cv_.notify_all();
      self->format_cv_.notify_all();
    }
  }

  static void OnParamChanged(void* data, uint32_t id, const struct spa_pod* param) {
    auto* self = static_cast<PortalSession*>(data);
    if (id != SPA_PARAM_Format || !param) return;
    struct spa_video_info_raw info {};
    if (spa_format_video_raw_parse(param, &info) < 0) return;
    std::lock_guard<std::mutex> lock(self->frame_mu_);
    self->format_ = info.format;
    if (info.size.width > 0 && info.size.height > 0) {
      self->frame_w_ = info.size.width;
      self->frame_h_ = info.size.height;
      // The video/buffer size can be the physical 4K size while the portal's
      // logical size is the scaled 1080p size. Video follows the buffer;
      // pointer positions use the logical size.
      self->monitor_.width = info.size.width;
      self->monitor_.height = info.size.height;
    }
    self->format_ready_ = true;
    self->format_cv_.notify_all();
  }

  static void OnProcess(void* data) {
    auto* self = static_cast<PortalSession*>(data);
    struct pw_buffer* b = nullptr;
    while ((b = pw_stream_dequeue_buffer(self->pw_stream_))) {
      struct spa_buffer* buf = b->buffer;
      if (buf && buf->n_datas > 0) {
        struct spa_data& d = buf->datas[0];
        if (d.data && d.chunk && d.chunk->size > 0 && d.chunk->stride > 0) {
          std::lock_guard<std::mutex> lock(self->frame_mu_);
          const int width = self->frame_w_;
          const int height = self->frame_h_;
          const int stride = d.chunk->stride;
          const uint32_t offset = d.maxsize ? (d.chunk->offset % d.maxsize) : d.chunk->offset;
          if (width > 0 && height > 0 && stride >= width * 4 &&
              offset + static_cast<size_t>(stride) * height <= d.maxsize) {
            self->frame_.resize(static_cast<size_t>(width) * height * 4);
            const uint8_t* base = static_cast<const uint8_t*>(d.data) + offset;
            for (int y = 0; y < height; ++y) {
              std::memcpy(self->frame_.data() + static_cast<size_t>(y) * width * 4,
                          base + static_cast<size_t>(y) * stride,
                          static_cast<size_t>(width) * 4);
            }
            self->frame_w_ = width;
            self->frame_h_ = height;
            ++self->frame_seq_;
            self->frame_cv_.notify_all();
          }
        }
      }
      pw_stream_queue_buffer(self->pw_stream_, b);
    }
  }

  GMainContext* ctx_ = nullptr;
  GMainLoop* loop_ = nullptr;
  std::thread thread_;
  std::mutex start_mu_;
  std::condition_variable start_cv_;
  bool start_pending_ = false;
  bool started_ = false;
  bool start_failed_ = false;
  std::string error_;

  XdpPortal* portal_ = nullptr;
  XdpSession* session_ = nullptr;
  XdpSession* cast_session_ = nullptr;
  bool remote_has_streams_ = false;
  bool input_via_uinput_ = false;
  bool direct_screencast_ = false;
  guint32 stream_id_ = 0;
  uint64_t serial_ = 0;
  MonitorInfo monitor_;
  int logical_w_ = 0;
  int logical_h_ = 0;

  struct pw_thread_loop* pw_loop_ = nullptr;
  struct pw_context* pw_context_ = nullptr;
  struct pw_core* pw_core_ = nullptr;
  struct pw_stream* pw_stream_ = nullptr;
  struct spa_hook stream_listener_ {};

  std::mutex frame_mu_;
  std::condition_variable frame_cv_;
  std::condition_variable format_cv_;
  std::vector<uint8_t> frame_;
  int frame_w_ = 0;
  int frame_h_ = 0;
  uint64_t frame_seq_ = 0;
  uint64_t last_seq_ = 0;
  bool failed_ = false;
  bool format_ready_ = false;
  enum spa_video_format format_ = SPA_VIDEO_FORMAT_UNKNOWN;
};

class PortalDesktopInput final : public DesktopInput {
 public:
  bool Start(const std::string&) override {
    auto& portal = PortalSession::Instance();
    if (!portal.EnsureStarted()) return false;
    if (portal.InputViaUinput()) {
      auto fallback = std::make_unique<UinputInput>();
      if (!fallback->Start()) {
        std::fprintf(stderr, "openremote portal: uinput input failed\n");
        return false;
      }
      std::lock_guard<std::mutex> lock(mu_);
      fallback->SetMonitor(monitor_);
      fallback->SetEnabled(enabled_);
      uinput_ = std::move(fallback);
      uinput_mode_ = true;
      ready_ = true;
      return true;
    }
    if (!portal.Session()) return false;
    const XdpDeviceType devices = xdp_session_get_devices(portal.Session());
    if ((devices & XDP_DEVICE_KEYBOARD) == 0 || (devices & XDP_DEVICE_POINTER) == 0) {
      std::fprintf(stderr,
                   "openremote portal: remote desktop did not grant keyboard+pointer (devices=0x%x)\n",
                   static_cast<unsigned>(devices));
      return false;
    }
    // Split portal backends (e.g. Denial: RemoteDesktop via denial-portal,
    // ScreenCast via wlr) grant remote control but implement neither the
    // Notify* input methods nor a capture stream on the RemoteDesktop session.
    // Use the same uinput keyboard+mouse device as the gamepad fallback; it
    // works on every compositor that accepts libinput devices and shares the
    // single /dev/uinput udev rule.
    if (!portal.RemoteHasStreams()) {
      auto fallback = std::make_unique<UinputInput>();
      if (!fallback->Start()) {
        std::fprintf(stderr, "openremote portal: uinput input fallback failed\n");
        return false;
      }
      std::lock_guard<std::mutex> lock(mu_);
      fallback->SetMonitor(monitor_);
      fallback->SetEnabled(enabled_);
      uinput_ = std::move(fallback);
      uinput_mode_ = true;
      ready_ = true;
      return true;
    }
    std::lock_guard<std::mutex> lock(mu_);
    ready_ = true;
    return true;
  }

  void Stop() override {
    ReleaseAll();
    std::lock_guard<std::mutex> lock(mu_);
    if (uinput_) {
      uinput_->Stop();
      uinput_.reset();
      uinput_mode_ = false;
    }
    ready_ = false;
    enabled_ = false;
  }

  void SetMonitor(const MonitorInfo& monitor) override {
    std::lock_guard<std::mutex> lock(mu_);
    monitor_ = monitor;
    if (uinput_) uinput_->SetMonitor(monitor);
  }

  void SetEnabled(bool enabled) override {
    std::lock_guard<std::mutex> lock(mu_);
    if (uinput_mode_) {
      if (uinput_) uinput_->SetEnabled(enabled);
      enabled_ = enabled;
      return;
    }
    if (!enabled && enabled_) ReleaseAllLocked();
    enabled_ = enabled;
  }

  void Handle(const JsonObject& ev) override {
    std::lock_guard<std::mutex> lock(mu_);
    if (!ready_) return;
    if (uinput_mode_) {
      if (uinput_) uinput_->Handle(ev);
      return;
    }
    if (!enabled_) return;
    HandleLocked(ev);
  }

  void ReleaseAll() override {
    std::lock_guard<std::mutex> lock(mu_);
    if (uinput_) {
      uinput_->ReleaseAll();
      return;
    }
    ReleaseAllLocked();
  }

 private:
  void ReleaseAllLocked() {
    XdpSession* session = PortalSession::Instance().Session();
    if (session) {
      for (uint32_t key : held_keys_) {
        xdp_session_keyboard_key(session, TRUE, static_cast<int>(key), XDP_KEY_RELEASED);
      }
      for (int button : held_buttons_) {
        xdp_session_pointer_button(session, button, XDP_BUTTON_RELEASED);
      }
    }
    held_keys_.clear();
    held_buttons_.clear();
    wheel_ = WheelAccumulator{};
  }

  void PositionLocked(XdpSession* session, const JsonObject& ev) {
    auto& portal = PortalSession::Instance();
    const double nx = std::clamp(json::Num(ev, "x"), 0.0, 1.0);
    const double ny = std::clamp(json::Num(ev, "y"), 0.0, 1.0);
    const double w = std::max(1, portal.LogicalWidth());
    const double h = std::max(1, portal.LogicalHeight());
    xdp_session_pointer_position(session, portal.StreamId(), nx * w, ny * h);
  }

  void HandleLocked(const JsonObject& ev) {
    XdpSession* session = PortalSession::Instance().Session();
    if (!session) return;
    const std::string kind = json::Str(ev, "kind");
    const bool down = json::Flag(ev, "down");
    if (kind == "release") {
      ReleaseAllLocked();
    } else if (kind == "key") {
      const uint32_t ks = BrowserCodeToX11KeySym(json::Str(ev, "key"));
      if (ks == 0) return;
      if (down) {
        if (held_keys_.insert(ks).second) {
          xdp_session_keyboard_key(session, TRUE, static_cast<int>(ks), XDP_KEY_PRESSED);
        }
      } else if (held_keys_.erase(ks) > 0) {
        xdp_session_keyboard_key(session, TRUE, static_cast<int>(ks), XDP_KEY_RELEASED);
      }
    } else if (kind == "text") {
      for (uint32_t cp : DecodeUtf8(json::Str(ev, "text"))) {
        if (cp == '\r') continue;
        const uint32_t ks = UnicodeCodepointToKeySym(cp);
        if (ks == 0) continue;
        xdp_session_keyboard_key(session, TRUE, static_cast<int>(ks), XDP_KEY_PRESSED);
        xdp_session_keyboard_key(session, TRUE, static_cast<int>(ks), XDP_KEY_RELEASED);
      }
    } else if (kind == "move") {
      PositionLocked(session, ev);
    } else if (kind == "move-relative") {
      const int dx = std::clamp(json::Int(ev, "dx"), -1200, 1200);
      const int dy = std::clamp(json::Int(ev, "dy"), -1200, 1200);
      if (dx != 0 || dy != 0) xdp_session_pointer_motion(session, dx, dy);
    } else if (kind == "click") {
      if (!json::Flag(ev, "atPointer")) PositionLocked(session, ev);
      static const int kButtons[] = {BTN_LEFT, BTN_MIDDLE, BTN_RIGHT, BTN_SIDE, BTN_EXTRA};
      const int index = json::Int(ev, "button");
      if (index < 0 || index >= static_cast<int>(std::size(kButtons))) return;
      const int button = kButtons[index];
      if (down) {
        if (held_buttons_.insert(button).second) {
          xdp_session_pointer_button(session, button, XDP_BUTTON_PRESSED);
        }
      } else if (held_buttons_.erase(button) > 0) {
        xdp_session_pointer_button(session, button, XDP_BUTTON_RELEASED);
      }
    } else if (kind == "wheel") {
      if (!json::Flag(ev, "atPointer")) PositionLocked(session, ev);
      const int dx = std::clamp(json::Int(ev, "dx"), -1200, 1200);
      const int dy = std::clamp(json::Int(ev, "dy"), -1200, 1200);
      const auto [hx, vy] = wheel_.Push(dx, dy);
      // libportal's XdpDiscreteAxis enum is inverted relative to the portal
      // spec (the portal defines 0 = vertical, 1 = horizontal). Pass the spec
      // values directly so vertical wheel scrolling is not sent as horizontal.
      if (vy) xdp_session_pointer_axis_discrete(session, static_cast<XdpDiscreteAxis>(0), vy);
      if (hx) xdp_session_pointer_axis_discrete(session, static_cast<XdpDiscreteAxis>(1), hx);
    }
  }

  std::mutex mu_;
  bool ready_ = false;
  bool enabled_ = false;
  bool uinput_mode_ = false;
  std::unique_ptr<UinputInput> uinput_;
  MonitorInfo monitor_;
  std::set<uint32_t> held_keys_;
  std::set<int> held_buttons_;
  WheelAccumulator wheel_;
};

class PortalDesktopCapture final : public DesktopCapture {
 public:
  bool Open(const std::string&) override { return PortalSession::Instance().EnsureStarted(); }
  bool Probe() override { return PortalSession::Available(); }
  const std::string& capture_name() const override {
    static const std::string name = "portal";
    return name;
  }
  std::vector<MonitorInfo> Monitors() override {
    MonitorInfo monitor = PortalSession::Instance().Monitor();
    if (monitor.width <= 0 || monitor.height <= 0) return {};
    return {monitor};
  }
  bool SelectMonitor(const std::string& id) override {
    return PortalSession::Instance().Monitor().id == id;
  }
  MonitorInfo ActiveMonitor() const override { return PortalSession::Instance().Monitor(); }
  bool WaitForDamage(int timeout_ms, bool* layout_changed, bool draw_cursor,
                     bool force) override {
    (void)draw_cursor;
    return PortalSession::Instance().WaitForFrame(timeout_ms, layout_changed, force);
  }
  bool Grab(CapturedFrame& out_frame, bool draw_cursor) override {
    (void)draw_cursor;
    return PortalSession::Instance().CopyFrame(out_frame);
  }
};


}  // namespace

bool PortalAvailable() { return PortalSession::Available(); }

std::unique_ptr<DesktopCapture> PortalCapture() { return std::make_unique<PortalDesktopCapture>(); }

std::unique_ptr<DesktopInput> PortalInput() { return std::make_unique<PortalDesktopInput>(); }


}  // namespace openremote_linux
