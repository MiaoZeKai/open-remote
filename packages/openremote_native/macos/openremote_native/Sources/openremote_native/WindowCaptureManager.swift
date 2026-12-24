// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Captures individual macOS windows via ScreenCaptureKit (`desktopIndependentWindow`,
/// temporarily switching to a display-scoped window filter when a popup overflows the
/// main window) and encodes with VideoToolbox (H.265 preferred, H.264 fallback) on
/// `RemoteFrame.windowVideo` slots 1..8.
@available(macOS 12.3, *)
final class WindowCaptureManager {
  private final class Lane: NSObject, SCStreamOutput, SCStreamDelegate {
    // SCStreamConfiguration.backgroundColor is `assign` (unretained), so keep
    // this black CGColor alive for the process lifetime instead of passing a temporary.
    private static let opaqueBlackCGColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

    let slot: UInt8
    let epoch: UInt32
    let windowID: CGWindowID
    let prefix: Data
    let writer: RemoteFrameWriter
    let work: CaptureWork
    var queue: DispatchQueue { work.queue }

    var pid: pid_t = 0
    var appName: String = "App"
    var title: String = ""
    var logicalSize = CGSize.zero
    var scale: Double = 2.0
    var minimized = false
    var locked = false
    var limitWidth: Int
    var limitHeight: Int
    var fps: Int
    var bitrate: Int
    var preferredCodec: String
    private var actualCodec: String = "h264"

    private var stream: SCStream?
    private var filter: SCContentFilter?
    private var config: SCStreamConfiguration?
    private var encoder: VideoEncoder?
    private var videoSize = (0, 0)
    private var lastImage: CVPixelBuffer?
    private var popups: [(frame: CGRect, image: CGImage)] = []
    private var popupSignature = ""
    private var mainRect = CGRect.zero
    private var expandedMode = false
    private var expandedCanvasRect = CGRect.zero
    private let canvasLock = NSLock()
    private var sharedCanvasRect: CGRect?
    private var stopped = false
    private var receivedAnyFrame = false
    private var settled = 0
    private var monitorTimer: Timer?
    private var popupTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var completeFrames = 0
    private let outputLock = NSLock()
    private var encodedFrames = 0
    private var statsAt = DispatchTime.now()
    private var captureTiming = CaptureTiming()
    private var frameSampler = SourceFrameSampler()
    private let machTimebase: mach_timebase_info_data_t = {
      var info = mach_timebase_info_data_t()
      mach_timebase_info(&info)
      return info
    }()

    init(slot: UInt8, epoch: UInt32, windowID: CGWindowID, limitWidth: Int, limitHeight: Int,
         fps: Int, bitrate: Int, codec: String, writer: RemoteFrameWriter) {
      self.slot = slot
      self.epoch = epoch
      self.windowID = windowID
      self.limitWidth = limitWidth > 0 ? min(max(limitWidth, 320), 7680) : 7680
      self.limitHeight = limitHeight > 0 ? min(max(limitHeight, 240), 7680) : 4320
      self.fps = min(max(fps, 15), 240)
      self.bitrate = max(300_000, bitrate)
      self.preferredCodec = codec == "h265" ? "h265" : "h264"
      self.writer = writer
      self.work = CaptureWork(DispatchQueue(label: "org.openremote.app.window.\(slot)", qos: .userInteractive))
      var wireEpoch = epoch.bigEndian
      var header = Data([slot])
      withUnsafeBytes(of: &wireEpoch) { header.append(contentsOf: $0) }
      self.prefix = header
      super.init()
    }

    func activeCanvasRect() -> CGRect? {
      canvasLock.lock()
      defer { canvasLock.unlock() }
      return sharedCanvasRect
    }

    private func setSharedCanvasRect(_ rect: CGRect?) {
      canvasLock.lock()
      sharedCanvasRect = rect
      canvasLock.unlock()
    }

    private func openEncoder(width: Int, height: Int) throws -> VideoEncoder {
      let sendFn: (Data) -> Bool = { [weak self] data in
        guard let self, !self.stopped else { return false }
        self.outputLock.lock()
        self.encodedFrames += 1
        self.outputLock.unlock()
        return self.writer.send(RemoteFrame.windowVideo, self.prefix + data)
      }
      if preferredCodec == "h265" {
        if let hevcEnc = try? VideoEncoder(codec: "h265", width: width, height: height, fps: fps, bitrate: bitrate, requireHardware: true, output: sendFn) {
          actualCodec = "h265"
          return hevcEnc
        }
      }
      if let h264Hw = try? VideoEncoder(codec: "h264", width: width, height: height, fps: fps, bitrate: bitrate, requireHardware: true, output: sendFn) {
        actualCodec = "h264"
        return h264Hw
      }
      actualCodec = "h264"
      return try VideoEncoder(codec: "h264", width: width, height: height, fps: fps, bitrate: bitrate, requireHardware: false, output: sendFn)
    }

    @MainActor
    func start() {
      startTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.startStream()
      }
    }

    @MainActor
    private func startStream() async {
      guard !stopped else { return }
      if RemoteWindowCatalog.isScreenLocked() {
        locked = true
        setSharedCanvasRect(nil)
        sendState()
        startMonitor()
        return
      }
      locked = false
      let info = RemoteWindowCatalog.windowBounds(windowID)
      guard info.exists else {
        sendWorker(["event": "closed", "reason": "closed"])
        return
      }
      pid = info.pid
      appName = RemoteWindowCatalog.appName(for: pid)
      title = info.title
      mainRect = info.frame
      logicalSize = info.frame.size
      scale = RemoteWindowCatalog.backingScale(for: info.frame)
      minimized = RemoteWindowCatalog.isMinimized(pid: pid, windowID: windowID)
      expandedMode = false
      expandedCanvasRect = .zero
      setSharedCanvasRect(mainRect)

      if minimized {
        setSharedCanvasRect(nil)
        sendState()
        startMonitor()
        return
      }

      do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard !stopped else { return }
        guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
          sendWorker(["event": "error", "error": "无法找到目标窗口"])
          return
        }
        if let t = scWindow.title, !t.isEmpty { title = t }
        if let app = scWindow.owningApplication?.applicationName, !app.isEmpty { appName = app }
        mainRect = scWindow.frame
        logicalSize = scWindow.frame.size
        setSharedCanvasRect(mainRect)
        let contentFilter = SCContentFilter(desktopIndependentWindow: scWindow)
        if #available(macOS 14.0, *) {
          scale = Double(max(1.0, contentFilter.pointPixelScale))
        }
        let targetDims = encodedDimensions(logical: logicalSize, scale: scale)
        let cfg = makeConfig(width: targetDims.0, height: targetDims.1, sourceRect: nil)
        let enc = try openEncoder(width: targetDims.0, height: targetDims.1)
        queue.sync {
          self.encoder = enc
          self.videoSize = targetDims
          self.lastImage = nil
          self.settled = 0
        }
        self.filter = contentFilter
        self.config = cfg
        let capture = SCStream(filter: contentFilter, configuration: cfg, delegate: self)
        self.stream = capture
        try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await capture.startCapture()
        guard !stopped else {
          try? await capture.stopCapture()
          return
        }
        sendState(encoderName: enc.name)
        startMonitor()
        scheduleStaticFirstFrame(filter: contentFilter, config: cfg)
      } catch {
        if !stopped {
          sendWorker(["event": "error", "error": "窗口采集启动失败：\(error.localizedDescription)"])
        }
      }
    }

    private func encodedDimensions(logical: CGSize, scale: Double) -> (Int, Int) {
      let rawW = max(128, Int((logical.width * scale).rounded()))
      let rawH = max(128, Int((logical.height * scale).rounded()))
      let portrait = rawH > rawW
      let boxW = portrait ? min(limitWidth, limitHeight) : max(limitWidth, limitHeight)
      let boxH = portrait ? max(limitWidth, limitHeight) : min(limitWidth, limitHeight)
      let capW = min(boxW, 3840)
      let capH = min(boxH, portrait ? 3840 : 2160)
      return ScreenStreamer.fit(rawW, rawH, limitWidth: max(320, capW), limitHeight: max(240, capH))
    }

    private func makeConfig(width: Int, height: Int, sourceRect: CGRect?) -> SCStreamConfiguration {
      let cfg = SCStreamConfiguration()
      cfg.width = width
      cfg.height = height
      // SCK composites child windows natively from 14.2. Feed the same
      // bi-planar surfaces as the desktop directly into VideoToolbox.
      if #available(macOS 14.2, *) {
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
      } else {
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
      }
      cfg.useStandardColor()
      cfg.scalesToFit = true
      cfg.showsCursor = false
      cfg.queueDepth = 3
      cfg.backgroundColor = Self.opaqueBlackCGColor
      // As on the desktop, avoid filtering jittered full-rate compositor frames.
      var display = CGMainDisplayID()
      var count: UInt32 = 0
      let center = CGPoint(x: mainRect.midX, y: mainRect.midY)
      let found = CGGetDisplaysWithPoint(center, 1, &display, &count) == .success && count > 0
      let refresh = found ? ScreenStreamer.displayRefresh(display) : nil
      cfg.minimumFrameInterval = ScreenStreamer.minimumInterval(fps: fps, refresh: refresh)
      if let sourceRect {
        cfg.sourceRect = sourceRect
      }
      if #available(macOS 14.0, *) {
        if sourceRect == nil {
          cfg.ignoreShadowsSingleWindow = true
          cfg.ignoreGlobalClipSingleWindow = true
        }
        // Keep transparent corners/vibrant titlebar edges backed by black backgroundColor
        // rather than shouldBeOpaque=true (which fills semi-transparent areas with white).
        cfg.shouldBeOpaque = false
      }
      if #available(macOS 14.2, *) {
        cfg.includeChildWindows = true
      }
      return cfg
    }

    private func makeScreenshotConfig(width: Int, height: Int, sourceRect: CGRect?) -> SCStreamConfiguration {
      let cfg = SCStreamConfiguration()
      cfg.width = width
      cfg.height = height
      cfg.pixelFormat = kCVPixelFormatType_32BGRA
      cfg.useStandardColor()
      cfg.scalesToFit = true
      cfg.showsCursor = false
      cfg.backgroundColor = Self.opaqueBlackCGColor
      if let sourceRect { cfg.sourceRect = sourceRect }
      if #available(macOS 14.0, *) {
        if sourceRect == nil {
          cfg.ignoreShadowsSingleWindow = true
          cfg.ignoreGlobalClipSingleWindow = true
        }
        cfg.shouldBeOpaque = false
      }
      if #available(macOS 14.2, *) {
        cfg.includeChildWindows = true
      }
      return cfg
    }

    private func scheduleStaticFirstFrame(filter: SCContentFilter, config: SCStreamConfiguration) {
      guard #available(macOS 14.0, *) else { return }
      let shotCfg = makeScreenshotConfig(width: config.width, height: config.height, sourceRect: nil)
      for delayNs in [UInt64(180_000_000), UInt64(650_000_000)] {
        Task { @MainActor [weak self] in
          try? await Task.sleep(nanoseconds: delayNs)
          guard let self, !self.stopped, !self.receivedAnyFrame else { return }
          if let cgImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: shotCfg),
             let buffer = Self.pixelBuffer(from: cgImage, width: shotCfg.width, height: shotCfg.height) {
            self.queue.async { [weak self] in
              guard let self, !self.stopped, !self.receivedAnyFrame else { return }
              self.lastImage = buffer
              self.encoder?.requestKeyframe()
              self.encodeCurrent(buffer, source: nil)
            }
          }
        }
      }
    }

    @MainActor
    private func captureStaticFrameNow() {
      guard #available(macOS 14.0, *), !stopped, !minimized, !locked,
            let filter, let config else { return }
      let shotCfg = makeScreenshotConfig(
        width: config.width,
        height: config.height,
        sourceRect: expandedMode ? config.sourceRect : nil
      )
      Task { @MainActor [weak self] in
        guard let self, !self.stopped else { return }
        if let cgImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: shotCfg),
           let buffer = Self.pixelBuffer(from: cgImage, width: shotCfg.width, height: shotCfg.height) {
          self.queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.lastImage = buffer
            self.encoder?.requestKeyframe()
            self.encodeCurrent(buffer, source: nil)
          }
        }
      }
    }

    @MainActor
    private func startMonitor() {
      monitorTimer?.invalidate()
      monitorTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
        Task { @MainActor in self?.monitorTick() }
      }
    }

    @MainActor
    func kickPopupScan() {
      guard !stopped, !minimized, !locked else { return }
      for delayNs in [UInt64(50_000_000), UInt64(160_000_000)] {
        Task { @MainActor [weak self] in
          try? await Task.sleep(nanoseconds: delayNs)
          self?.refreshPopups()
        }
      }
    }

    @MainActor
    func resize(width: Int, height: Int) {
      guard !stopped else { return }
      if let actual = RemoteWindowCatalog.resizeWindow(windowID: windowID, pid: pid, width: width, height: height) {
        logicalSize = actual
        Task { @MainActor [weak self] in
          try? await Task.sleep(nanoseconds: 40_000_000)
          self?.monitorTick()
        }
      }
    }

    @MainActor
    func focus() {
      guard !stopped else { return }
      _ = RemoteWindowCatalog.raiseWindow(windowID: windowID, pid: pid)
      if minimized {
        Task { @MainActor [weak self] in
          try? await Task.sleep(nanoseconds: 80_000_000)
          self?.monitorTick()
        }
      }
    }

    func setBitrate(_ rate: Int) {
      bitrate = max(300_000, rate)
      work.async { [weak self] in
        guard let self, !self.stopped else { return }
        self.encoder?.setBitrate(self.bitrate)
      }
    }

    func requestKeyframe() {
      work.async { [weak self] in
        guard let self, !self.stopped else { return }
        self.encoder?.requestKeyframe()
        if let image = self.lastImage {
          self.encodeCurrent(image, source: nil)
        } else {
          Task { @MainActor [weak self] in self?.captureStaticFrameNow() }
        }
      }
    }

    @MainActor
    private func monitorTick() {
      guard !stopped else { return }
      let nowLocked = RemoteWindowCatalog.isScreenLocked()
      if nowLocked != locked {
        locked = nowLocked
        if locked {
          expandedMode = false
          expandedCanvasRect = .zero
          setSharedCanvasRect(nil)
          sendState()
          Task { @MainActor [weak self] in await self?.teardownStreamOnly() }
        } else {
          Task { @MainActor [weak self] in await self?.startStream() }
        }
        return
      }
      if locked { return }

      let info = RemoteWindowCatalog.windowBounds(windowID)
      if !info.exists {
        sendWorker(["event": "closed", "reason": "closed"])
        Task { @MainActor in await self.stop() }
        return
      }
      let nowMinimized = RemoteWindowCatalog.isMinimized(pid: pid, windowID: windowID)
      if nowMinimized != minimized {
        minimized = nowMinimized
        if minimized {
          expandedMode = false
          expandedCanvasRect = .zero
          setSharedCanvasRect(nil)
          sendState()
          Task { @MainActor [weak self] in await self?.teardownStreamOnly() }
        } else {
          sendState()
          Task { @MainActor [weak self] in await self?.startStream() }
        }
        return
      }
      if minimized { return }

      let newScale: Double
      if #available(macOS 14.0, *), let filter {
        newScale = Double(max(1.0, filter.pointPixelScale))
      } else {
        newScale = RemoteWindowCatalog.backingScale(for: info.frame)
      }
      let titleChanged = !info.title.isEmpty && info.title != title
      if titleChanged { title = info.title }
      let sizeChanged = abs(info.frame.width - logicalSize.width) >= 1.5 ||
        abs(info.frame.height - logicalSize.height) >= 1.5 ||
        abs(newScale - scale) >= 0.05
      mainRect = info.frame
      if !expandedMode {
        setSharedCanvasRect(mainRect)
      }
      if sizeChanged {
        logicalSize = info.frame.size
        scale = newScale
        if !expandedMode {
          updateResolution()
        }
      } else if titleChanged {
        sendState()
      }
      refreshPopups()
    }

    @MainActor
    func updateFormat(limitWidth: Int, limitHeight: Int, fps: Int, codec: String?) {
      guard !stopped else { return }
      let nextW = limitWidth > 0 ? min(max(limitWidth, 320), 7680) : self.limitWidth
      let nextH = limitHeight > 0 ? min(max(limitHeight, 240), 7680) : self.limitHeight
      let nextFPS = fps > 0 ? min(max(fps, 15), 240) : self.fps
      let nextCodec = (codec == "h265" || codec == "h264") ? codec! : self.preferredCodec
      let changed = nextW != self.limitWidth || nextH != self.limitHeight ||
        nextFPS != self.fps || nextCodec != self.preferredCodec
      guard changed else { return }
      let fpsChanged = nextFPS != self.fps
      let codecChanged = nextCodec != self.preferredCodec
      self.limitWidth = nextW
      self.limitHeight = nextH
      self.fps = nextFPS
      self.preferredCodec = nextCodec
      guard let stream, !minimized, !locked else { return }
      let activeLogical = expandedMode ? expandedCanvasRect.size : logicalSize
      let dims = encodedDimensions(logical: activeLogical, scale: scale)
      let activeSourceRect = expandedMode ? config?.sourceRect : nil
      let nextConfig = makeConfig(width: dims.0, height: dims.1, sourceRect: activeSourceRect)
      let needNewEncoder = dims != videoSize || codecChanged
      Task { @MainActor [weak self] in
        guard let self, !self.stopped else { return }
        do {
          if needNewEncoder {
            let nextEnc = try self.openEncoder(width: dims.0, height: dims.1)
            try await stream.updateConfiguration(nextConfig)
            guard !self.stopped else { return }
            self.config = nextConfig
            self.queue.async {
              self.encoder?.drain()
              self.encoder = nextEnc
              self.videoSize = dims
              self.lastImage = nil
              self.settled = 0
            }
            self.sendState(encoderName: nextEnc.name)
          } else if fpsChanged {
            try await stream.updateConfiguration(nextConfig)
            guard !self.stopped else { return }
            self.config = nextConfig
            self.queue.async {
              _ = self.encoder?.setExpectedFrameRate(nextFPS)
            }
          }
        } catch {
          // Next monitor tick will recover if resolution still differs.
        }
      }
    }

    @MainActor
    private func updateResolution() {
      guard let stream, !stopped else { return }
      let dims = encodedDimensions(logical: logicalSize, scale: scale)
      if dims == videoSize {
        sendState()
        return
      }
      let nextConfig = makeConfig(width: dims.0, height: dims.1, sourceRect: nil)
      Task { @MainActor [weak self] in
        guard let self, !self.stopped else { return }
        do {
          let nextEnc = try self.openEncoder(width: dims.0, height: dims.1)
          try await stream.updateConfiguration(nextConfig)
          guard !self.stopped else { return }
          self.config = nextConfig
          self.queue.async {
            self.encoder?.drain()
            self.encoder = nextEnc
            self.videoSize = dims
            self.lastImage = nil
            self.settled = 0
          }
          self.sendState(encoderName: nextEnc.name)
        } catch {
          // Next monitor tick will retry if size still differs.
        }
      }
    }

    private static func computeExpandedCanvas(mainRect: CGRect, popups: [RemoteWindowCatalog.PopupWindowInfo], displayFrame: CGRect) -> CGRect {
      var union = mainRect
      let maxMargin: CGFloat = 640
      let allowed = mainRect.insetBy(dx: -maxMargin, dy: -maxMargin).intersection(displayFrame)
      guard !allowed.isNull else { return mainRect }
      for popup in popups {
        let clamped = popup.frame.intersection(allowed)
        if !clamped.isNull && clamped.width > 1 && clamped.height > 1 {
          union = union.union(clamped)
        }
      }
      let finalRect = union.intersection(displayFrame)
      if finalRect.isNull || finalRect.width > 3840 || finalRect.height > 2160 {
        return mainRect
      }
      return finalRect
    }

    @MainActor
    private func refreshPopups() {
      guard !stopped, !minimized, !locked, popupTask == nil else { return }
      let found = RemoteWindowCatalog.affiliatedPopups(pid: pid, excluding: windowID, near: mainRect)
      let rectNow = mainRect
      let scaleNow = scale
      let sig = found.map { "\($0.windowID):\(Int($0.frame.minX)),\(Int($0.frame.minY)),\(Int($0.frame.width)),\(Int($0.frame.height))" }.joined(separator: ";")

      // Determine whether any affiliated popup extends beyond the main window frame.
      let overflows = found.contains { p in
        p.frame.minX < rectNow.minX - 2 || p.frame.minY < rectNow.minY - 2 ||
          p.frame.maxX > rectNow.maxX + 2 || p.frame.maxY > rectNow.maxY + 2
      }

      if !overflows && expandedMode {
        // Revert from temporary expanded display filter back to desktopIndependentWindow.
        popupSignature = ""
        popupTask = Task { @MainActor [weak self] in
          defer { self?.popupTask = nil }
          await self?.revertToSingleWindowFilter()
        }
        return
      }

      if overflows {
        if sig == popupSignature && expandedMode { return }
        popupSignature = sig
        popupTask = Task { @MainActor [weak self] in
          defer { self?.popupTask = nil }
          await self?.applyExpandedPopupFilter(popups: found, mainRect: rectNow, scale: scaleNow)
        }
        return
      }

      // In-bounds popups:
      // On macOS 14.2+, SCStreamConfiguration.includeChildWindows = true already renders
      // NSMenu (layer >= 100) and child windows cleanly in the GPU stream; never re-draw them
      // via SCScreenshotManager (which caused double-draw/ghosting on macOS 15).
      let overlayCandidates: [RemoteWindowCatalog.PopupWindowInfo]
      if #available(macOS 14.2, *) {
        overlayCandidates = []
      } else {
        overlayCandidates = found
      }

      if overlayCandidates.isEmpty {
        if !popupSignature.isEmpty {
          popupSignature = ""
          queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.popups.removeAll()
            if let image = self.lastImage { self.encodeCurrent(image, source: nil) }
          }
        }
        return
      }

      guard #available(macOS 14.0, *) else { return }
      if sig == popupSignature { return }
      popupTask = Task { @MainActor [weak self] in
        defer { self?.popupTask = nil }
        guard let self, !self.stopped else { return }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
          return
        }
        var captured: [(frame: CGRect, image: CGImage)] = []
        for popup in overlayCandidates {
          guard let scPopup = content.windows.first(where: { $0.windowID == popup.windowID }) else { continue }
          let pFilter = SCContentFilter(desktopIndependentWindow: scPopup)
          let pCfg = SCStreamConfiguration()
          pCfg.width = max(2, Int((popup.frame.width * scaleNow).rounded()))
          pCfg.height = max(2, Int((popup.frame.height * scaleNow).rounded()))
          pCfg.pixelFormat = kCVPixelFormatType_32BGRA
          pCfg.useStandardColor()
          pCfg.showsCursor = false
          pCfg.ignoreShadowsSingleWindow = true
          pCfg.ignoreGlobalClipSingleWindow = true
          pCfg.shouldBeOpaque = popup.layer >= 100
          if let cg = try? await SCScreenshotManager.captureImage(contentFilter: pFilter, configuration: pCfg) {
            captured.append((popup.frame, cg))
          }
        }
        self.popupSignature = sig
        self.queue.async { [weak self] in
          guard let self, !self.stopped else { return }
          self.mainRect = rectNow
          self.popups = captured
          if let image = self.lastImage {
            self.encodeCurrent(image, source: nil)
          }
        }
      }
    }

    @MainActor
    private func applyExpandedPopupFilter(popups found: [RemoteWindowCatalog.PopupWindowInfo], mainRect: CGRect, scale: Double) async {
      guard let stream, !stopped else { return }
      guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return }
      guard !stopped else { return }
      guard let scMain = content.windows.first(where: { $0.windowID == windowID }) else { return }
      let center = CGPoint(x: mainRect.midX, y: mainRect.midY)
      guard let scDisplay = content.displays.first(where: { $0.frame.contains(center) }) ?? content.displays.first else { return }
      let popupIDs = Set(found.map { $0.windowID })
      let scPopups = content.windows.filter { popupIDs.contains($0.windowID) }
      guard !scPopups.isEmpty else { return }

      let canvas = Self.computeExpandedCanvas(mainRect: mainRect, popups: found, displayFrame: scDisplay.frame)
      guard canvas.width > mainRect.width + 1 || canvas.height > mainRect.height + 1 else { return }

      let sourceRect = CGRect(
        x: canvas.minX - scDisplay.frame.minX,
        y: canvas.minY - scDisplay.frame.minY,
        width: canvas.width,
        height: canvas.height
      )
      let dims = encodedDimensions(logical: canvas.size, scale: scale)
      let nextFilter = SCContentFilter(display: scDisplay, including: [scMain] + scPopups)
      let nextConfig = makeConfig(width: dims.0, height: dims.1, sourceRect: sourceRect)
      do {
        let nextEnc = try openEncoder(width: dims.0, height: dims.1)
        try await stream.updateContentFilter(nextFilter)
        try await stream.updateConfiguration(nextConfig)
        guard !stopped else { return }
        filter = nextFilter
        config = nextConfig
        expandedMode = true
        expandedCanvasRect = canvas
        setSharedCanvasRect(canvas)
        queue.async {
          self.encoder?.drain()
          self.encoder = nextEnc
          self.videoSize = dims
          self.lastImage = nil
          self.popups.removeAll()
          self.settled = 0
        }
        sendState(encoderName: nextEnc.name)
      } catch {
        // Keep current filter if SCK update fails transiently.
      }
    }

    @MainActor
    private func revertToSingleWindowFilter() async {
      guard let stream, !stopped else { return }
      guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return }
      guard !stopped else { return }
      guard let scMain = content.windows.first(where: { $0.windowID == windowID }) else { return }
      let nextFilter = SCContentFilter(desktopIndependentWindow: scMain)
      let dims = encodedDimensions(logical: logicalSize, scale: scale)
      let nextConfig = makeConfig(width: dims.0, height: dims.1, sourceRect: nil)
      do {
        let nextEnc = try openEncoder(width: dims.0, height: dims.1)
        try await stream.updateContentFilter(nextFilter)
        try await stream.updateConfiguration(nextConfig)
        guard !stopped else { return }
        filter = nextFilter
        config = nextConfig
        expandedMode = false
        expandedCanvasRect = .zero
        setSharedCanvasRect(mainRect)
        queue.async {
          self.encoder?.drain()
          self.encoder = nextEnc
          self.videoSize = dims
          self.lastImage = nil
          self.popups.removeAll()
          self.settled = 0
        }
        sendState(encoderName: nextEnc.name)
      } catch {
        // Next monitor tick will retry.
      }
    }

    private func encodeCurrent(_ image: CVPixelBuffer, source: SourceFrameStamp?) {
      guard !stopped, CVPixelBufferGetWidth(image) == videoSize.0, CVPixelBufferGetHeight(image) == videoSize.1 else {
        return
      }
      if popups.isEmpty {
        encoder?.encode(image, source: source)
      } else if let composited = composite(base: image, baseRect: mainRect, popups: popups) {
        encoder?.encode(composited, source: source)
      } else {
        encoder?.encode(image, source: source)
      }
    }

    private func composite(base: CVPixelBuffer, baseRect: CGRect, popups: [(frame: CGRect, image: CGImage)]) -> CVPixelBuffer? {
      let width = CVPixelBufferGetWidth(base)
      let height = CVPixelBufferGetHeight(base)
      guard CVPixelBufferGetPixelFormatType(base) == kCVPixelFormatType_32BGRA,
            width > 0, height > 0, baseRect.width > 0, baseRect.height > 0 else { return nil }
      var outBuffer: CVPixelBuffer?
      let attrs: [String: Any] = [
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
      ]
      guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &outBuffer) == kCVReturnSuccess,
            let dst = outBuffer else { return nil }

      CVPixelBufferLockBaseAddress(base, .readOnly)
      CVPixelBufferLockBaseAddress(dst, [])
      defer {
        CVPixelBufferUnlockBaseAddress(dst, [])
        CVPixelBufferUnlockBaseAddress(base, .readOnly)
      }
      guard let srcPtr = CVPixelBufferGetBaseAddress(base), let dstPtr = CVPixelBufferGetBaseAddress(dst) else { return nil }
      let srcStride = CVPixelBufferGetBytesPerRow(base)
      let dstStride = CVPixelBufferGetBytesPerRow(dst)
      let copyBytes = min(srcStride, dstStride)
      for row in 0..<height {
        memcpy(dstPtr.advanced(by: row * dstStride), srcPtr.advanced(by: row * srcStride), copyBytes)
      }

      let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
      guard let ctx = CGContext(data: dstPtr, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: dstStride, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: bitmapInfo) else { return dst }
      let scaleX = Double(width) / baseRect.width
      let scaleY = Double(height) / baseRect.height
      for popup in popups {
        let relX = (popup.frame.minX - baseRect.minX) * scaleX
        let relTop = (popup.frame.minY - baseRect.minY) * scaleY
        let drawW = popup.frame.width * scaleX
        let drawH = popup.frame.height * scaleY
        let cgY = Double(height) - relTop - drawH
        ctx.draw(popup.image, in: CGRect(x: relX, y: cgY, width: drawW, height: drawH))
      }
      return dst
    }

    private static func pixelBuffer(from image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
      var outBuffer: CVPixelBuffer?
      let attrs: [String: Any] = [
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
      ]
      guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &outBuffer) == kCVReturnSuccess,
            let dst = outBuffer else { return nil }
      CVPixelBufferLockBaseAddress(dst, [])
      defer { CVPixelBufferUnlockBaseAddress(dst, []) }
      guard let ptr = CVPixelBufferGetBaseAddress(dst) else { return nil }
      let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
      guard let ctx = CGContext(data: ptr, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(dst),
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo) else { return nil }
      ctx.setFillColor(Self.opaqueBlackCGColor)
      ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return dst
    }

    private static let resizeContext = CIContext(options: [.useSoftwareRenderer: false])

    private static func resizePixelBuffer(_ source: CVPixelBuffer, width: Int, height: Int) -> CVPixelBuffer? {
      let srcW = CVPixelBufferGetWidth(source)
      let srcH = CVPixelBufferGetHeight(source)
      guard srcW > 0, srcH > 0, width >= 2, height >= 2 else { return nil }
      var outBuffer: CVPixelBuffer?
      let attrs: [String: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        kCVPixelBufferMetalCompatibilityKey as String: true,
      ]
      guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &outBuffer) == kCVReturnSuccess,
            let dst = outBuffer else { return nil }
      let ci = CIImage(cvPixelBuffer: source)
      let scaled = ci.transformed(by: CGAffineTransform(
        scaleX: CGFloat(width) / CGFloat(srcW),
        y: CGFloat(height) / CGFloat(srcH)
      ))
      resizeContext.render(scaled, to: dst)
      return dst
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
      guard type == .screen, sample.isValid, !stopped else { return }
      work.run()
      let received = mach_absolute_time()
      let wallUs = Date().timeIntervalSince1970 * 1_000_000
      let afterWall = mach_absolute_time()
      guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let raw = attachments.first?[.status] as? Int else { return }
      if raw == SCFrameStatus.complete.rawValue, var image = sample.imageBuffer {
        let dims = (CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image))
        if dims != videoSize {
          guard dims.0 >= 16, dims.1 >= 16 else { return }
          let evenDims = (max(2, dims.0 & ~1), max(2, dims.1 & ~1))
          if evenDims != videoSize, let nextEnc = try? openEncoder(width: evenDims.0, height: evenDims.1) {
            encoder?.drain()
            encoder = nextEnc
            videoSize = evenDims
            lastImage = nil
            settled = 0
            let encName = nextEnc.name
            DispatchQueue.main.async { [weak self] in self?.sendState(encoderName: encName) }
          }
          if dims != videoSize {
            guard let resized = Self.resizePixelBuffer(image, width: videoSize.0, height: videoSize.1) else { return }
            image = resized
          }
        }
        completeFrames += 1
        receivedAnyFrame = true
        let shown = attachments.first?[.displayTime] as? UInt64 ?? 0
        captureTiming.add(display: shown, received: received, numer: machTimebase.numer, denom: machTimebase.denom)
        let source = frameSampler.sample(display: shown, received: received, afterWall: afterWall,
                                         numer: machTimebase.numer, denom: machTimebase.denom, wallUs: Int64(wallUs))
        lastImage = image
        settled = 0
        encodeCurrent(image, source: source)
        reportStatsIfDue()
      } else if raw == SCFrameStatus.idle.rawValue, settled < 4, let image = lastImage {
        settled += 1
        encodeCurrent(image, source: nil)
      }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
      MainThreadWatchdog.shared.capture("failed", code: (error as NSError).code)
      DispatchQueue.main.async { [weak self] in
        guard let self, !self.stopped, self.stream === stream else { return }
        if RemoteWindowCatalog.isScreenLocked() {
          self.locked = true
          self.setSharedCanvasRect(nil)
          self.sendState()
          return
        }
        let info = RemoteWindowCatalog.windowBounds(self.windowID)
        if !info.exists {
          self.sendWorker(["event": "closed", "reason": "closed"])
        } else if RemoteWindowCatalog.isMinimized(pid: self.pid, windowID: self.windowID) {
          self.minimized = true
          self.sendState()
        } else {
          self.sendWorker(["event": "error", "error": error.localizedDescription])
        }
      }
    }

    private func reportStatsIfDue() {
      let now = DispatchTime.now()
      guard now >= statsAt + .seconds(1) else { return }
      let seconds = Double(now.uptimeNanoseconds - statsAt.uptimeNanoseconds) / 1e9
      statsAt = now
      outputLock.lock()
      let encoded = encodedFrames
      encodedFrames = 0
      outputLock.unlock()
      let captured = completeFrames
      completeFrames = 0
      let captureMs = captureTiming.takeAverage(now: mach_absolute_time(), numer: machTimebase.numer, denom: machTimebase.denom)
      let encodeStats = encoder?.takeEncodeStats()
      var payload: [String: Any] = [
        "event": "stats",
        "captureFps": Double(captured) / seconds,
        "encodeFps": Double(encoded) / seconds,
        "codec": actualCodec,
        "capture": "ScreenCaptureKit Window (GPU)",
        "encoder": encoder?.name ?? "unavailable",
      ]
      if let captureMs { payload["captureMs"] = captureMs }
      if let encodeStats { payload["encodeMs"] = encodeStats.average }
      sendWorker(payload)
    }

    private func sendState(encoderName: String? = nil) {
      let w = max(120, Int(logicalSize.width.rounded()))
      let h = max(80, Int(logicalSize.height.rounded()))
      let cw = expandedMode ? max(w, Int(expandedCanvasRect.width.rounded())) : w
      let ch = expandedMode ? max(h, Int(expandedCanvasRect.height.rounded())) : h
      let cx = expandedMode ? max(0, Int((mainRect.minX - expandedCanvasRect.minX).rounded())) : 0
      let cy = expandedMode ? max(0, Int((mainRect.minY - expandedCanvasRect.minY).rounded())) : 0
      let stateStr = locked ? "locked" : (minimized ? "minimized" : "streaming")
      var payload: [String: Any] = [
        "event": "state",
        "pid": Int(pid),
        "appName": appName,
        "title": title,
        "width": w,
        "height": h,
        "canvasWidth": cw,
        "canvasHeight": ch,
        "contentX": cx,
        "contentY": cy,
        "scale": scale,
        "minimized": minimized,
        "state": stateStr,
        "codec": actualCodec,
        "capture": "ScreenCaptureKit Window (GPU)",
      ]
      if let name = encoderName ?? encoder?.name { payload["encoder"] = name }
      sendWorker(payload)
    }

    private func sendWorker(_ fields: [String: Any]) {
      var payload = fields
      payload["kind"] = "window-worker"
      payload["slot"] = Int(slot)
      payload["epoch"] = epoch
      payload["windowId"] = UInt64(windowID)
      writer.sendWindowControlJSON(payload)
    }

    @MainActor
    private func teardownStreamOnly() async {
      let old = stream
      stream = nil
      filter = nil
      config = nil
      if let old {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          let gate = CaptureStopGate(continuation)
          DispatchQueue.main.asyncAfter(deadline: .now() + 1) { gate.resume() }
          old.stopCapture { _ in gate.resume() }
        }
      }
      await withCheckedContinuation { continuation in
        queue.async {
          self.encoder?.drain()
          self.encoder = nil
          self.lastImage = nil
          self.popups.removeAll()
          continuation.resume()
        }
      }
    }

    @MainActor
    func stop() async {
      guard !stopped else { return }
      stopped = true
      setSharedCanvasRect(nil)
      startTask?.cancel()
      popupTask?.cancel()
      monitorTimer?.invalidate()
      monitorTimer = nil
      await teardownStreamOnly()
    }
  }

  private let lanesLock = NSLock()
  private var lanes: [UInt8: Lane] = [:]
  private var stopping: Task<Void, Never>?

  @MainActor
  func listWindows(id: String, knownIcons: Set<String> = [], writer: RemoteFrameWriter) {
    Task { @MainActor in
      let (windows, icons) = await RemoteWindowCatalog.enumerate(knownIcons: knownIcons)
      writer.sendWindowControlJSON(["kind": "window-list", "id": id, "windows": windows])
      if !icons.isEmpty {
        var batch: [String: String] = [:]
        var batchBytes = 0
        for (k, v) in icons {
          let entryBytes = k.utf8.count + v.utf8.count + 16
          if !batch.isEmpty && batchBytes + entryBytes > 24_000 {
            writer.sendWindowControlJSON(["kind": "window-icons", "id": id, "icons": batch])
            batch.removeAll()
            batchBytes = 0
          }
          batch[k] = v
          batchBytes += entryBytes
        }
        if !batch.isEmpty {
          writer.sendWindowControlJSON(["kind": "window-icons", "id": id, "icons": batch])
        }
      }
    }
  }

  @MainActor
  func start(slot: UInt8, epoch: UInt32, windowID: CGWindowID, limitWidth: Int = 7680, limitHeight: Int = 4320,
             fps: Int, bitrate: Int, codec: String = "h264", writer: RemoteFrameWriter) {
    guard (1...8).contains(slot), epoch != 0, windowID != 0 else { return }
    lanesLock.lock()
    let existing = lanes.removeValue(forKey: slot)
    lanesLock.unlock()
    if let existing {
      let prior = stopping
      stopping = Task { @MainActor in
        await prior?.value
        await existing.stop()
      }
    }
    let lane = Lane(slot: slot, epoch: epoch, windowID: windowID, limitWidth: limitWidth, limitHeight: limitHeight,
                    fps: fps, bitrate: bitrate, codec: codec, writer: writer)
    lanesLock.lock()
    lanes[slot] = lane
    lanesLock.unlock()
    lane.start()
  }

  @MainActor
  func updateFormat(slot: UInt8, epoch: UInt32, limitWidth: Int, limitHeight: Int, fps: Int, codec: String?) {
    lanesLock.lock()
    let lane = lanes[slot]
    lanesLock.unlock()
    guard let lane, lane.epoch == epoch else { return }
    lane.updateFormat(limitWidth: limitWidth, limitHeight: limitHeight, fps: fps, codec: codec)
  }

  @MainActor
  func stop(slot: UInt8? = nil, epoch: UInt32? = nil) {
    lanesLock.lock()
    let snapshot = Array(lanes)
    lanesLock.unlock()
    for (s, lane) in snapshot where (slot == nil || slot == s) && (epoch == nil || epoch == lane.epoch) {
      lanesLock.lock()
      lanes.removeValue(forKey: s)
      lanesLock.unlock()
      let prior = stopping
      stopping = Task { @MainActor in
        await prior?.value
        await lane.stop()
      }
    }
  }

  func drain() async { await stopping?.value }

  func rate(slot: UInt8, epoch: UInt32, bitrate: Int) {
    lanesLock.lock()
    let lane = lanes[slot]
    lanesLock.unlock()
    guard let lane, lane.epoch == epoch else { return }
    lane.setBitrate(bitrate)
  }

  func keyframe(slot: UInt8) {
    lanesLock.lock()
    let lane = lanes[slot]
    lanesLock.unlock()
    lane?.requestKeyframe()
  }

  @MainActor
  func resize(slot: UInt8, epoch: UInt32, width: Int, height: Int) {
    lanesLock.lock()
    let lane = lanes[slot]
    lanesLock.unlock()
    guard let lane, lane.epoch == epoch else { return }
    lane.resize(width: width, height: height)
  }

  @MainActor
  func focus(slot: UInt8, epoch: UInt32) {
    lanesLock.lock()
    let lane = lanes[slot]
    lanesLock.unlock()
    guard let lane, lane.epoch == epoch else { return }
    lane.focus()
  }

  @MainActor
  func notifyWindowInteraction(windowID: CGWindowID) {
    lanesLock.lock()
    let snapshot = Array(lanes.values)
    lanesLock.unlock()
    for lane in snapshot where lane.windowID == windowID {
      lane.kickPopupScan()
    }
  }

  func activeCanvasRect(for windowID: CGWindowID) -> CGRect? {
    lanesLock.lock()
    let snapshot = Array(lanes.values)
    lanesLock.unlock()
    for lane in snapshot where lane.windowID == windowID {
      if let rect = lane.activeCanvasRect() { return rect }
    }
    return nil
  }

  func pid(for windowID: CGWindowID) -> pid_t {
    lanesLock.lock()
    let snapshot = Array(lanes.values)
    lanesLock.unlock()
    if let lane = snapshot.first(where: { $0.windowID == windowID }), lane.pid > 0 {
      return lane.pid
    }
    return RemoteWindowCatalog.windowBounds(windowID).pid
  }
}
