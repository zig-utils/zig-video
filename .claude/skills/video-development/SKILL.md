---
name: video-development
description: Develop zig-video — pure-Zig video/audio container demuxers/muxers, H.264/HEVC/VP9/AV1/VVC/MJPEG codecs, pixel/color/HDR/LUT filters, subtitles, and HLS/DASH/RTMP/RTP streaming. Use when editing src/containers/, src/codecs/, src/filters/, src/subtitles/, src/streaming/, src/metadata/, or hardening parsers against untrusted media.
---

# zig-video development

`zig-video` is a zero-dependency, pure-Zig video container, codec, filter,
color, subtitle, and streaming library (Zig `0.17.1`, pinned across
`build.zig.zon`, `deps.yaml`, CI, and `README.md`).

## 1. Architecture map

- Containers & probing: [`src/containers/`](../../../src/containers/) (`mp4.zig`, `mp4_muxer.zig`, `mp4_stream.zig`, `avi.zig`, `flv.zig`, `gif.zig`, `mpegts.zig`, `mxf.zig`, `av_stream.zig`), [`src/util/probe.zig`](../../../src/util/probe.zig), [`src/util/bitstream.zig`](../../../src/util/bitstream.zig)
- Codecs & pro formats: [`src/codecs/`](../../../src/codecs/) (`video/`, `audio/`), [`src/codec/`](../../../src/codec/), [`src/formats/`](../../../src/formats/) (`prores.zig`, `dnxhd.zig`, `dcp.zig`, `imf.zig`)
- Filters, color, HDR & subtitles: [`src/filters/`](../../../src/filters/), [`src/color/lut.zig`](../../../src/color/lut.zig), [`src/hdr/hdr.zig`](../../../src/hdr/hdr.zig), [`src/subtitles/`](../../../src/subtitles/) (`srt.zig`, `vtt.zig`, `ass.zig`, `ttml.zig`, `pgs.zig`, `vobsub.zig`), [`src/captions/`](../../../src/captions/) (`cea608.zig`, `cea708.zig`)
- Streaming & broadcast: [`src/streaming/`](../../../src/streaming/) (`hls.zig`, `dash.zig`, `rtmp.zig`, `rtp.zig`, `rtp_packetizer.zig`), [`src/broadcast/`](../../../src/broadcast/), [`src/metadata/`](../../../src/metadata/)
- Core & memory budgets: [`src/core/`](../../../src/core/) (`budget_allocator.zig`, `capture_*.zig`), [`src/cpu.zig`](../../../src/cpu.zig)

## 2. Hardening invariants (from parser audit history)

All container, bitstream, metadata, and streaming parsers process untrusted
media and must satisfy:
- **Zero OOB reads, integer/float dimension overflows, or panics** on truncated
  or adversarial boxes/NALs/packets/captions (`MP4`, `WebM`, `AVI`, `FLV`,
  `MPEG-TS`, `MXF`, `GIF`, `H.264/HEVC/VP9/AV1/VVC`, `ID3`, `HLS/DASH/RTMP`).
- **Strict ownership symmetry:** Eliminate double-frees and mismatched
  alloc/free pairs (especially across NAL buffers, HLS segments, and FLAC/Ogg
  frames). Verify under `std.testing.allocator` (leak detection) and
  `-Doptimize=safe`.
- **Clamp user parameters** (e.g. MJPEG quality, filter/scale dimensions) before
  allocating frame buffers.

## 3. Core commands

```bash
zig build test --summary all           # module tests + conformance/integration/sink/C tests
zig build test -Dtest-filter=<substr>
zig build test -Doptimize=safe
bun scripts/check-pin.ts
```
