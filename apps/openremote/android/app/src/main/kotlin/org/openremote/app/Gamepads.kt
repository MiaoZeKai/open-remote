// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package org.openremote.app

import android.content.Context
import android.hardware.input.InputManager
import android.os.Build
import android.os.CombinedVibration
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import io.flutter.plugin.common.MethodChannel

/**
 * Reports connected controllers while a remote session is open. Key codes and
 * axes go to Dart unchanged; it decides what each one means.
 */
class Gamepads(private val activity: MainActivity, private val channel: MethodChannel) :
    InputManager.InputDeviceListener {
    private class Pad(val axes: List<Int>) {
        val keys = sortedSetOf<Int>()
        val values = HashMap<Int, Double>()
        var sentAt = 0L
        var pending = false
    }

    private val handler = Handler(Looper.getMainLooper())
    private val input = activity.getSystemService(Context.INPUT_SERVICE) as InputManager
    private val pads = LinkedHashMap<Int, Pad>()
    private var running = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    start()
                    result.success(describe())
                }
                "stop" -> {
                    stop()
                    result.success(null)
                }
                "rumble" -> {
                    rumble(
                        call.argument<String>("id")?.toIntOrNull(),
                        call.argument<Int>("low") ?: 0,
                        call.argument<Int>("high") ?: 0,
                        (call.argument<Int>("milliseconds") ?: 0).toLong(),
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun start() {
        if (!running) {
            running = true
            input.registerInputDeviceListener(this, handler)
            // Otherwise stick movement waits for the next screen frame.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                activity.window.decorView.requestUnbufferedDispatch(InputDevice.SOURCE_CLASS_JOYSTICK)
            }
        }
        scan()
    }

    private fun stop() {
        if (!running) return
        running = false
        input.unregisterInputDeviceListener(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            activity.window.decorView.requestUnbufferedDispatch(InputDevice.SOURCE_CLASS_NONE)
        }
        pads.keys.forEach { rumble(it, 0, 0, 0) }
        pads.clear()
    }

    private fun scan() {
        val found = InputDevice.getDeviceIds().toList().mapNotNull(InputDevice::getDevice).filter(::isPad)
        pads.keys.retainAll(found.map { it.id }.toSet())
        for (device in found) {
            pads.getOrPut(device.id) {
                Pad(device.motionRanges.filter { it.isFromSource(InputDevice.SOURCE_JOYSTICK) }.map { it.axis }.distinct())
            }
        }
    }

    private fun isPad(device: InputDevice): Boolean =
        !device.isVirtual && (device.supportsSource(InputDevice.SOURCE_GAMEPAD) ||
            device.supportsSource(InputDevice.SOURCE_JOYSTICK))

    private fun describe(): List<Map<String, Any>> = pads.mapNotNull { (id, pad) ->
        val device = InputDevice.getDevice(id) ?: return@mapNotNull null
        mapOf(
            "id" to id.toString(),
            "name" to device.name,
            "vendor" to device.vendorId,
            "product" to device.productId,
            "axes" to pad.axes,
        )
    }

    private fun devicesChanged() {
        if (!running) return
        scan()
        channel.invokeMethod("pads", describe())
    }

    override fun onInputDeviceAdded(deviceId: Int) = devicesChanged()
    override fun onInputDeviceRemoved(deviceId: Int) = devicesChanged()
    override fun onInputDeviceChanged(deviceId: Int) {
        // The axes may have changed with the pad's mode.
        pads.remove(deviceId)
        devicesChanged()
    }

    /** True when the event belongs to a controller, so nothing else reacts. */
    fun onKey(event: KeyEvent): Boolean {
        if (!running) return false
        val pad = pads[event.deviceId] ?: return false
        val code = event.keyCode
        val button = KeyEvent.isGamepadButton(code) || code in KeyEvent.KEYCODE_DPAD_UP..KeyEvent.KEYCODE_DPAD_CENTER ||
            code == KeyEvent.KEYCODE_BACK || code == KeyEvent.KEYCODE_UNKNOWN
        // Some pads carry volume or keyboard keys: those keep working.
        if (!button) return false
        if (code == KeyEvent.KEYCODE_UNKNOWN) return true
        val changed = when (event.action) {
            KeyEvent.ACTION_DOWN -> pad.keys.add(code)
            KeyEvent.ACTION_UP -> pad.keys.remove(code)
            else -> false
        }
        if (changed) emit(event.deviceId, pad)
        return true
    }

    fun onMotion(event: MotionEvent): Boolean {
        if (!running || !event.isFromSource(InputDevice.SOURCE_JOYSTICK)) return false
        val pad = pads[event.deviceId] ?: return false
        if (event.actionMasked != MotionEvent.ACTION_MOVE) return true
        var changed = false
        for (axis in pad.axes) {
            val value = event.getAxisValue(axis).toDouble()
            if (pad.values.put(axis, value) != value) changed = true
        }
        if (!changed || pad.pending) return true
        // Fast pads report a thousand times a second; 250 is plenty.
        val wait = pad.sentAt + 4 - SystemClock.uptimeMillis()
        if (wait <= 0) {
            emit(event.deviceId, pad)
        } else {
            pad.pending = true
            handler.postDelayed({
                pad.pending = false
                if (running && pads[event.deviceId] === pad) emit(event.deviceId, pad)
            }, wait)
        }
        return true
    }

    private fun emit(id: Int, pad: Pad) {
        pad.sentAt = SystemClock.uptimeMillis()
        channel.invokeMethod(
            "input",
            mapOf("id" to id.toString(), "keys" to pad.keys.toList(), "axes" to HashMap(pad.values)),
        )
    }

    /** The app is leaving the foreground and will miss the releases. */
    fun releaseAll() {
        for ((id, pad) in pads) {
            rumble(id, 0, 0, 0)
            pad.keys.clear()
            pad.values.clear()
            emit(id, pad)
        }
    }

    private fun rumble(id: Int?, low: Int, high: Int, milliseconds: Long) {
        val device = id?.let(InputDevice::getDevice) ?: return
        val on = milliseconds > 0 && (low > 0 || high > 0)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val manager = device.vibratorManager
                val ids = manager.vibratorIds
                if (ids.size >= 2) {
                    if (!on) return manager.cancel()
                    val both = CombinedVibration.startParallel()
                    if (low > 0) both.addVibrator(ids[0], VibrationEffect.createOneShot(milliseconds, low.coerceIn(1, 255)))
                    if (high > 0) both.addVibrator(ids[1], VibrationEffect.createOneShot(milliseconds, high.coerceIn(1, 255)))
                    return manager.vibrate(both.combine())
                }
            }
            @Suppress("DEPRECATION")
            val vibrator: Vibrator = device.vibrator
            if (!vibrator.hasVibrator()) return
            if (!on) return vibrator.cancel()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val strength = if (vibrator.hasAmplitudeControl()) maxOf(low, high).coerceIn(1, 255)
                else VibrationEffect.DEFAULT_AMPLITUDE
                vibrator.vibrate(VibrationEffect.createOneShot(milliseconds, strength))
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(milliseconds)
            }
        } catch (_: RuntimeException) {
            // The controller was unplugged meanwhile.
        }
    }
}
