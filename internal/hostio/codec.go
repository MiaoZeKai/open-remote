// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package hostio

import (
	"slices"
	"strings"
)

// Video codec negotiation. The host offers every codec pion knows; the
// viewer appends the ones its native decoder can handle to its answer as a
// session attribute (unknown attributes are ignored by WebRTC), and the host
// checks for common codecs and always provides the H.264 baseline. An
// answer without the attribute (an older viewer) gets H.264.
// Keep the existing attribute name for peers running older clients.
const codecAttribute = "a=x-openremote-codecs:"

// Adaptive application-layer FEC negotiation. Mirrors codecAttribute: the
// viewer appends a=x-openremote-fec:<scheme> to its SDP answer (unknown
// attributes are ignored by older hosts and browsers), and the host opens the
// unordered, zero-retransmit PR-SCTP data channel FECChannel only when both
// sides support the scheme.
const (
	fecAttribute = "a=x-openremote-fec:"
	FECChannel   = "fec-v1"
	FECXOR1      = "xor1"
	FECHeaderLen = 16
	FECVersion   = 1
)

// AdvertiseFEC adds a=x-openremote-fec:<scheme> to a session description after t=.
func AdvertiseFEC(sdp, scheme string) string {
	if scheme == "" {
		return sdp
	}
	line := fecAttribute + scheme + "\r\n"
	if i := strings.Index(sdp, "\nt="); i >= 0 {
		if end := strings.Index(sdp[i+1:], "\n"); end >= 0 {
			at := i + 1 + end + 1
			return sdp[:at] + line + sdp[at:]
		}
	}
	return sdp
}

// AdvertisedFEC reads what AdvertiseFEC added (empty string if absent).
func AdvertisedFEC(sdp string) string {
	for _, line := range strings.Split(sdp, "\n") {
		if rest, ok := strings.CutPrefix(strings.TrimRight(line, "\r"), fecAttribute); ok {
			return strings.TrimSpace(strings.ToLower(rest))
		}
	}
	return ""
}

const (
	CodecH264    = "h264"
	CodecH265    = "h265"
	CodecAV1     = "av1"
	CodecHEVC444 = "h265-444"
	CodecHEVCHDR = "h265-hdr"
)

func IsHEVCColor(codec string) bool     { return codec == CodecHEVC444 || codec == CodecHEVCHDR }
func IsAdvancedColor(codec string) bool { return IsHEVCColor(codec) || IsColorCodec(codec) }

// ParseCodecs reads a comma separated list ("h265,h264"), keeping known
// codecs once each, in order.
func ParseCodecs(list string) []string {
	var codecs []string
	for _, name := range strings.FieldsFunc(strings.ToLower(list), func(r rune) bool { return r == ',' || r == ' ' }) {
		if name != CodecAuto && ValidCodecPreference(name) && !slices.Contains(codecs, name) {
			codecs = append(codecs, name)
		}
	}
	return codecs
}

// AdvertiseCodecs adds [codecs] to a session description, after its t= line.
func AdvertiseCodecs(sdp string, codecs []string) string {
	return advertise(sdp, codecAttribute, codecs)
}

func advertise(sdp, attribute string, codecs []string) string {
	if len(codecs) == 0 {
		return sdp
	}
	line := attribute + strings.Join(codecs, ",") + "\r\n"
	if i := strings.Index(sdp, "\nt="); i >= 0 {
		if end := strings.Index(sdp[i+1:], "\n"); end >= 0 {
			at := i + 1 + end + 1
			return sdp[:at] + line + sdp[at:]
		}
	}
	return sdp
}

// AdvertisedCodecs reads what AdvertiseCodecs added (nil: nothing).
func AdvertisedCodecs(sdp string) []string { return advertised(sdp, codecAttribute) }

func advertised(sdp, attribute string) []string {
	for _, line := range strings.Split(sdp, "\n") {
		if rest, ok := strings.CutPrefix(strings.TrimRight(line, "\r"), attribute); ok {
			return ParseCodecs(rest)
		}
	}
	return nil
}

// softCodecAttribute names the advertised codecs the viewer's machine only
// decodes on the CPU. They stay in codecAttribute, so they remain available by
// hand and older hosts, which ignore this line, behave as before.
const softCodecAttribute = "a=x-openremote-soft-codecs:"

// AdvertiseSoftCodecs adds [codecs] to a session description, after its t= line.
func AdvertiseSoftCodecs(sdp string, codecs []string) string {
	return advertise(sdp, softCodecAttribute, codecs)
}

// AdvertisedSoftCodecs reads what AdvertiseSoftCodecs added (nil: nothing).
func AdvertisedSoftCodecs(sdp string) []string { return advertised(sdp, softCodecAttribute) }

// CompatibleVideoCodecs lists the shared native codecs. H.264 is the
// baseline for legacy viewers that do not advertise a decoder list.
func CompatibleVideoCodecs(host, viewer []string) []string {
	var codecs []string
	for _, codec := range []string{CodecAV1, CodecH265, CodecHEVC444, CodecHEVCHDR} {
		if slices.Contains(host, codec) && slices.Contains(viewer, codec) {
			codecs = append(codecs, codec)
		}
	}
	return append(codecs, CodecH264)
}

const CodecAuto = "auto"
const CodecNormalColor = "normal"

type VideoCodecOption struct {
	Codec    string `json:"codec"`
	Hardware bool   `json:"hardware,omitempty"`
	// Encoders are the host's selectable backends for this codec, best first.
	Encoders []string `json:"encoders,omitempty"`
	// Set by the viewer for its own interface: this machine decodes on the CPU.
	SoftwareDecode bool `json:"softwareDecode,omitempty"`
}

// SplitCodecChoice separates "h264:software" into its codec and encoder
// backend. A plain codec has no backend.
func SplitCodecChoice(choice string) (codec, backend string) {
	codec, backend, _ = strings.Cut(choice, ":")
	return codec, backend
}

// JoinCodecChoice is the reverse of SplitCodecChoice.
func JoinCodecChoice(codec, backend string) string {
	if backend == "" {
		return codec
	}
	return codec + ":" + backend
}

// EncodersFor returns the backends listed for codec, in order.
func EncodersFor(encoders []string, codec string) []string {
	var backends []string
	for _, item := range encoders {
		name, backend := SplitCodecChoice(item)
		if name == codec && ValidEncoderBackend(backend) != "" && !slices.Contains(backends, backend) {
			backends = append(backends, backend)
		}
	}
	return backends
}

func ValidCodecPreference(codec string) bool {
	return codec == CodecAuto || codec == CodecH264 || codec == CodecH265 || codec == CodecAV1 || IsAdvancedColor(codec)
}

func ValidCodecRequest(m QualityMessage) bool {
	return ValidQualityID(m.ID) && ValidEncoderBackend(m.PreferredBackend) == m.PreferredBackend && (m.Kind == "set-codec" && (ValidCodecPreference(m.Preference) || m.Preference == CodecNormalColor) ||
		(m.Kind == "codec-received" || m.Kind == "codec-presented" && IsAdvancedColor(m.Codec)) && ValidCodecPreference(m.Codec) && m.Codec != CodecAuto)
}
