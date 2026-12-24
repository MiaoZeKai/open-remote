// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import CoreHaptics
import Flutter
import GameController
import UIKit

/// Reports connected controllers while a remote session is open. iOS already
/// knows every supported pad's layout; the buttons use Android's key codes and
/// axis numbers, so Dart handles both platforms the same way.
final class Gamepads {
  private enum Axis {
    static let x = 0, y = 1, z = 11, rz = 14, leftTrigger = 17, rightTrigger = 18
  }

  private final class Pad {
    let id: String
    let controller: GCController
    var pending = false
    var engine: CHHapticEngine?
    var player: CHHapticPatternPlayer?

    init(id: String, controller: GCController) {
      self.id = id
      self.controller = controller
    }
  }

  private let channel: FlutterMethodChannel
  private var observers: [NSObjectProtocol] = []
  private var pads: [Pad] = []
  private var nextId = 0

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "openremote/gamepad", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "start":
        self.start()
        result(self.describe())
      case "stop":
        self.stop()
        result(nil)
      case "rumble":
        if let args = call.arguments as? [String: Any], let pad = self.pads.first(where: { $0.id == args["id"] as? String }) {
          self.rumble(
            pad, low: args["low"] as? Int ?? 0, high: args["high"] as? Int ?? 0,
            seconds: Double(args["milliseconds"] as? Int ?? 0) / 1000)
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func start() {
    if observers.isEmpty {
      let center = NotificationCenter.default
      for name in [Notification.Name.GCControllerDidConnect, Notification.Name.GCControllerDidDisconnect] {
        observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          guard let self else { return }
          self.scan()
          self.channel.invokeMethod("pads", arguments: self.describe())
        })
      }
      // Releases are not reported in the background.
      observers.append(center.addObserver(
        forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        guard let self else { return }
        self.pads.forEach(self.emit)
      })
    }
    scan()
  }

  private func stop() {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    pads.forEach(detach)
    pads = []
  }

  private func scan() {
    let found = GCController.controllers().filter { $0.extendedGamepad != nil }
    pads.filter { pad in !found.contains { $0 === pad.controller } }.forEach(detach)
    pads.removeAll { pad in !found.contains { $0 === pad.controller } }
    for controller in found where !pads.contains(where: { $0.controller === controller }) {
      nextId += 1
      let pad = Pad(id: "gc-\(nextId)", controller: controller)
      pads.append(pad)
      guard let gamepad = controller.extendedGamepad else { continue }
      // Share, Home and Menu belong to the game during a session.
      for button in [gamepad.buttonHome, gamepad.buttonOptions, gamepad.buttonMenu] {
        button?.preferredSystemGestureState = .disabled
      }
      gamepad.valueChangedHandler = { [weak self, weak pad] _, _ in
        // Called once per changed element: send the whole report once.
        guard let self, let pad, !pad.pending else { return }
        pad.pending = true
        DispatchQueue.main.async {
          pad.pending = false
          self.emit(pad)
        }
      }
    }
  }

  private func detach(_ pad: Pad) {
    pad.controller.extendedGamepad?.valueChangedHandler = nil
    if let gamepad = pad.controller.extendedGamepad {
      for button in [gamepad.buttonHome, gamepad.buttonOptions, gamepad.buttonMenu] {
        button?.preferredSystemGestureState = .enabled
      }
    }
    pad.engine?.stop()
    pad.engine = nil
    pad.player = nil
  }

  private func describe() -> [[String: Any]] {
    pads.map { pad in
      let category = pad.controller.productCategory
      let type: String
      if category.contains("Xbox") {
        type = "xbox"
      } else if category.contains("Dual") {
        type = "playstation"
      } else {
        type = "generic"
      }
      let name = pad.controller.vendorName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return [
        "id": pad.id,
        "name": name.isEmpty ? category : name,
        "type": type,
        "axes": [Axis.x, Axis.y, Axis.z, Axis.rz, Axis.leftTrigger, Axis.rightTrigger],
      ]
    }
  }

  private func emit(_ pad: Pad) {
    guard pads.contains(where: { $0 === pad }), let g = pad.controller.extendedGamepad else { return }
    let buttons: [(GCControllerButtonInput?, Int)] = [
      (g.buttonA, 96), (g.buttonB, 97), (g.buttonX, 99), (g.buttonY, 100),
      (g.leftShoulder, 102), (g.rightShoulder, 103),
      (g.leftThumbstickButton, 106), (g.rightThumbstickButton, 107),
      (g.buttonMenu, 108), (g.buttonOptions, 109), (g.buttonHome, 110),
      (g.dpad.up, 19), (g.dpad.down, 20), (g.dpad.left, 21), (g.dpad.right, 22),
    ]
    channel.invokeMethod("input", arguments: [
      "id": pad.id,
      "keys": buttons.compactMap { $0.0?.isPressed == true ? $0.1 : nil },
      // Android's sticks point down, iOS's point up.
      "axes": [
        Axis.x: Double(g.leftThumbstick.xAxis.value), Axis.y: Double(-g.leftThumbstick.yAxis.value),
        Axis.z: Double(g.rightThumbstick.xAxis.value), Axis.rz: Double(-g.rightThumbstick.yAxis.value),
        Axis.leftTrigger: Double(g.leftTrigger.value), Axis.rightTrigger: Double(g.rightTrigger.value),
      ],
    ] as [String: Any])
  }

  private func rumble(_ pad: Pad, low: Int, high: Int, seconds: Double) {
    try? pad.player?.stop(atTime: CHHapticTimeImmediate)
    pad.player = nil
    guard seconds > 0, low > 0 || high > 0 else { return }
    do {
      if pad.engine == nil {
        guard let engine = pad.controller.haptics?.createEngine(withLocality: .default) else { return }
        engine.resetHandler = { [weak pad] in
          DispatchQueue.main.async { pad?.engine = nil }
        }
        engine.stoppedHandler = { [weak pad] _ in
          DispatchQueue.main.async { pad?.engine = nil }
        }
        try engine.start()
        pad.engine = engine
      }
      // Low is the heavy motor, high the sharp one.
      let events = [(low, Float(0.1)), (high, Float(0.9))].filter { $0.0 > 0 }.map { strength, sharpness in
        CHHapticEvent(
          eventType: .hapticContinuous,
          parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(strength) / 255),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
          ],
          relativeTime: 0, duration: seconds)
      }
      pad.player = try pad.engine?.makePlayer(with: CHHapticPattern(events: events, parameters: []))
      try pad.player?.start(atTime: CHHapticTimeImmediate)
    } catch {
      pad.engine = nil
      pad.player = nil
    }
  }
}
