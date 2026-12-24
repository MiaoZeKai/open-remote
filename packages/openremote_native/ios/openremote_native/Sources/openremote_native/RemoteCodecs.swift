// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import VideoToolbox

enum RemoteCodecs {
  static var canDecodeHEVC: Bool {
    VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
  }

  /// "codec:hardware" for what this device decodes in hardware.
  static var decoders: [String] {
    (canDecodeHEVC ? ["h265:hardware"] : [])
      + (VTIsHardwareDecodeSupported(kCMVideoCodecType_H264) ? ["h264:hardware"] : [])
      + (AV1VideoDecoder.supported ? ["av1:hardware"] : [])
  }

  static func argument(hevc: Bool) -> String {
    hevc ? "h265,h264" : "h264"
  }
}
