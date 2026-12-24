// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

#include "virtual_gamepad.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <winioctl.h>
#include <initguid.h>
#include <setupapi.h>

#include <ViGEm/km/BusShared.h>

#include <chrono>
#include <condition_variable>
#include <deque>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "remote_json.h"

namespace openremote_native {
namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;

EncodableValue V(const char* s) { return EncodableValue(s); }

struct Handle {
  HANDLE value = nullptr;
  Handle() = default;
  explicit Handle(HANDLE h) : value(h) {}
  ~Handle() { Reset(); }
  Handle(const Handle&) = delete;
  Handle& operator=(const Handle&) = delete;
  explicit operator bool() const { return value && value != INVALID_HANDLE_VALUE; }
  void Reset(HANDLE next = nullptr) {
    if (*this) ::CloseHandle(value);
    value = next;
  }
};

constexpr DWORD kRequestTimeout = 5000;

// One overlapped request to the bus. The buffer must outlive the request, so
// a cancelled one is always waited for.
bool Request(HANDLE bus, DWORD code, void* data, DWORD size, bool reply = false, HANDLE cancel = nullptr) {
  Handle done(::CreateEventW(nullptr, TRUE, FALSE, nullptr));
  if (!done) return false;
  OVERLAPPED overlapped{};
  overlapped.hEvent = done.value;
  DWORD transferred = 0;
  if (!::DeviceIoControl(bus, code, data, size, reply ? data : nullptr, reply ? size : 0, &transferred,
                         &overlapped)) {
    if (::GetLastError() != ERROR_IO_PENDING) return false;
    const HANDLE events[] = {done.value, cancel};
    if (::WaitForMultipleObjects(cancel ? 2 : 1, events, FALSE, cancel ? INFINITE : kRequestTimeout) !=
        WAIT_OBJECT_0) {
      ::CancelIoEx(bus, &overlapped);
    }
  }
  return ::GetOverlappedResult(bus, &overlapped, &transferred, TRUE) != 0;
}

// The first ViGEmBus device that speaks our version. [present] tells a
// missing driver from one that refused us.
void OpenBus(Handle* bus, bool* present) {
  *present = false;
  const HDEVINFO devices = ::SetupDiGetClassDevsW(&GUID_DEVINTERFACE_BUSENUM_VIGEM, nullptr, nullptr,
                                                  DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
  if (devices == INVALID_HANDLE_VALUE) return;
  SP_DEVICE_INTERFACE_DATA item{sizeof(item)};
  for (DWORD i = 0;
       !*bus && ::SetupDiEnumDeviceInterfaces(devices, nullptr, &GUID_DEVINTERFACE_BUSENUM_VIGEM, i, &item); ++i) {
    DWORD size = 0;
    ::SetupDiGetDeviceInterfaceDetailW(devices, &item, nullptr, 0, &size, nullptr);
    if (size < sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W)) continue;
    std::vector<uint8_t> storage(size);
    auto* detail = reinterpret_cast<SP_DEVICE_INTERFACE_DETAIL_DATA_W*>(storage.data());
    detail->cbSize = sizeof(*detail);
    if (!::SetupDiGetDeviceInterfaceDetailW(devices, &item, detail, size, nullptr, nullptr)) continue;
    *present = true;
    bus->Reset(::CreateFileW(detail->DevicePath, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                             nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OVERLAPPED, nullptr));
    if (!*bus) continue;
    VIGEM_CHECK_VERSION version;
    VIGEM_CHECK_VERSION_INIT(&version, VIGEM_COMMON_VERSION);
    if (!Request(bus->value, IOCTL_VIGEM_CHECK_VERSION, &version, version.Size)) bus->Reset();
  }
  ::SetupDiDestroyDeviceInfoList(devices);
}

class ViGEmGamepad : public VirtualGamepad {
 public:
  explicit ViGEmGamepad(std::function<void(uint8_t, uint8_t)> rumble) : rumble_(std::move(rumble)) {}

  ~ViGEmGamepad() override {
    if (stop_) ::SetEvent(stop_.value);
    if (listener_.joinable()) listener_.join();
    if (serial_) {
      VIGEM_UNPLUG_TARGET unplug;
      VIGEM_UNPLUG_TARGET_INIT(&unplug, serial_);
      Request(bus_.value, IOCTL_VIGEM_UNPLUG_TARGET, &unplug, unplug.Size);
    }
  }

  GamepadStatus Plug() {
    bool present = false;
    OpenBus(&bus_, &present);
    if (!bus_) return present ? GamepadStatus::kFailed : GamepadStatus::kDriverMissing;
    // The driver has no "next free slot": other programs may hold some.
    for (ULONG serial = 1; serial <= 16 && !serial_; ++serial) {
      VIGEM_PLUGIN_TARGET plugin;
      VIGEM_PLUGIN_TARGET_INIT(&plugin, serial, Xbox360Wired);
      plugin.VendorId = 0x045E;
      plugin.ProductId = 0x028E;
      if (Request(bus_.value, IOCTL_VIGEM_PLUGIN_TARGET, &plugin, plugin.Size)) serial_ = serial;
    }
    if (!serial_) return GamepadStatus::kFailed;
    VIGEM_WAIT_DEVICE_READY ready;
    VIGEM_WAIT_DEVICE_READY_INIT(&ready, serial_);
    if (!Request(bus_.value, IOCTL_VIGEM_WAIT_DEVICE_READY, &ready, ready.Size)) return GamepadStatus::kFailed;
    stop_.Reset(::CreateEventW(nullptr, TRUE, FALSE, nullptr));
    if (stop_) listener_ = std::thread([this] { Listen(); });
    return GamepadStatus::kReady;
  }

  bool Update(const GamepadReport& report) override {
    XUSB_SUBMIT_REPORT submit;
    XUSB_SUBMIT_REPORT_INIT(&submit, serial_);
    submit.Report.wButtons = report.buttons;
    submit.Report.bLeftTrigger = report.left_trigger;
    submit.Report.bRightTrigger = report.right_trigger;
    submit.Report.sThumbLX = report.left_x;
    submit.Report.sThumbLY = report.left_y;
    submit.Report.sThumbRX = report.right_x;
    submit.Report.sThumbRY = report.right_y;
    return Request(bus_.value, IOCTL_XUSB_SUBMIT_REPORT, &submit, submit.Size);
  }

 private:
  void Listen() {
    int failures = 0;
    while (::WaitForSingleObject(stop_.value, 0) != WAIT_OBJECT_0) {
      XUSB_REQUEST_NOTIFICATION notice;
      XUSB_REQUEST_NOTIFICATION_INIT(&notice, serial_);
      if (Request(bus_.value, IOCTL_XUSB_REQUEST_NOTIFICATION, &notice, notice.Size, true, stop_.value)) {
        failures = 0;
        rumble_(notice.LargeMotor, notice.SmallMotor);
      } else if (++failures >= 20 || ::WaitForSingleObject(stop_.value, 50) == WAIT_OBJECT_0) {
        return;
      }
    }
  }

  std::function<void(uint8_t, uint8_t)> rumble_;
  Handle bus_;
  Handle stop_;
  ULONG serial_ = 0;
  std::thread listener_;
};

int64_t Epoch(const EncodableMap& event) { return static_cast<int64_t>(json::Num(event, "epoch")); }

GamepadReport Report(const EncodableMap& pad) {
  GamepadReport r;
  r.buttons = static_cast<uint16_t>(json::Num(pad, "buttons"));
  r.left_trigger = static_cast<uint8_t>(json::Num(pad, "lt"));
  r.right_trigger = static_cast<uint8_t>(json::Num(pad, "rt"));
  r.left_x = static_cast<int16_t>(json::Num(pad, "lx"));
  r.left_y = static_cast<int16_t>(json::Num(pad, "ly"));
  r.right_x = static_cast<int16_t>(json::Num(pad, "rx"));
  r.right_y = static_cast<int16_t>(json::Num(pad, "ry"));
  return r;
}

}  // namespace

std::unique_ptr<VirtualGamepad> PlugVirtualGamepad(std::function<void(uint8_t, uint8_t)> rumble,
                                                   GamepadStatus* status) {
  auto pad = std::make_unique<ViGEmGamepad>(std::move(rumble));
  *status = pad->Plug();
  if (*status != GamepadStatus::kReady) return nullptr;
  return pad;
}

bool HasGamepadDriver() {
  Handle bus;
  bool present = false;
  OpenBus(&bus, &present);
  return static_cast<bool>(bus);
}

struct GamepadLane::State {
  Reply reply;
  Install install;
  std::mutex mutex;
  std::condition_variable wake;
  std::deque<EncodableMap> events;
  bool stopping = false;
  std::optional<std::pair<uint8_t, uint8_t>> rumble;  // not sent yet

  void Post(EncodableMap event) {
    std::lock_guard<std::mutex> lock(mutex);
    if (stopping) return;
    events.push_back(std::move(event));
    wake.notify_one();
  }
};

GamepadLane::GamepadLane(Reply reply, Install install) : state_(std::make_shared<State>()) {
  state_->reply = std::move(reply);
  state_->install = std::move(install);
  std::thread([state = state_] { Run(state); }).detach();
}

GamepadLane::~GamepadLane() { Stop(); }

void GamepadLane::Post(EncodableMap event) { state_->Post(std::move(event)); }

void GamepadLane::Stop() {
  std::lock_guard<std::mutex> lock(state_->mutex);
  state_->stopping = true;
  state_->wake.notify_one();
}

void GamepadLane::Run(std::shared_ptr<State> state) {
  std::unique_ptr<VirtualGamepad> pad;
  int64_t epoch = 0;
  std::pair<uint8_t, uint8_t> motors{0, 0};
  const auto reply = [&](const char* kind, const char* error = nullptr) {
    EncodableMap message{{V("kind"), V(kind)}, {V("epoch"), EncodableValue(epoch)}};
    if (error) message[V("error")] = V(error);
    state->reply(message);
  };
  const auto fail = [&](const char* error) {
    pad.reset();
    reply("gamepad-error", error);
    epoch = 0;
  };
  const auto plug = [&](bool install) {
    GamepadStatus status = GamepadStatus::kFailed;
    {
      std::lock_guard<std::mutex> lock(state->mutex);
      state->rumble.reset();
    }
    motors = {0, 0};
    // The pad joins its listener before Run lets go of the state.
    pad = PlugVirtualGamepad(
        [raw = state.get()](uint8_t low, uint8_t high) {
          std::lock_guard<std::mutex> lock(raw->mutex);
          raw->rumble = std::make_pair(low, high);
          raw->wake.notify_one();
        },
        &status);
    if (status == GamepadStatus::kReady) {
      reply("gamepad-ready");
    } else if (status == GamepadStatus::kDriverMissing && install) {
      reply("gamepad-setup");
      state->install([weak = std::weak_ptr<State>(state), epoch](const char* error) {
        if (auto self = weak.lock()) {
          EncodableMap done{{V("kind"), V("gamepad-installed")}, {V("epoch"), EncodableValue(epoch)}};
          if (error) done[V("error")] = V(error);
          self->Post(std::move(done));
        }
      });
    } else {
      fail(status == GamepadStatus::kDriverMissing ? "gamepad-driver-missing" : "gamepad-failed");
    }
  };

  while (true) {
    std::optional<EncodableMap> event;
    {
      std::unique_lock<std::mutex> lock(state->mutex);
      const auto ready = [&] { return state->stopping || !state->events.empty() || state->rumble; };
      // A running motor is repeated: the phone stops by itself otherwise.
      if (motors.first || motors.second) {
        if (!state->wake.wait_for(lock, std::chrono::milliseconds(500), ready)) state->rumble = motors;
      } else {
        state->wake.wait(lock, ready);
      }
      if (state->stopping) break;
      if (!state->events.empty()) {
        event = std::move(state->events.front());
        state->events.pop_front();
      } else {
        motors = *state->rumble;
        state->rumble.reset();
      }
    }
    if (!event) {
      if (pad) {
        state->reply({{V("kind"), V("gamepad-rumble")},
                      {V("epoch"), EncodableValue(epoch)},
                      {V("low"), EncodableValue(static_cast<int32_t>(motors.first))},
                      {V("high"), EncodableValue(static_cast<int32_t>(motors.second))}});
      }
      continue;
    }
    const std::string kind = json::Str(*event, "kind");
    const int64_t target = Epoch(*event);
    if (kind == "gamepad-connect") {
      pad.reset();
      epoch = target;
      plug(json::Bool(*event, "installDriver"));
    } else if (target != epoch || epoch == 0) {
      continue;
    } else if (kind == "gamepad-disconnect") {
      pad.reset();
      epoch = 0;
      motors = {0, 0};
    } else if (kind == "gamepad-installed") {
      const std::string error = json::Str(*event, "error");
      if (error.empty()) plug(false);
      else fail(error.c_str());
    } else if (kind == "gamepad-state" && pad) {
      const auto* values = json::Map(*event, "gamepad");
      if (values && !pad->Update(Report(*values))) fail("gamepad-failed");
    }
  }
  pad.reset();
}

}  // namespace openremote_native
