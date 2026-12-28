# zig-video

High-performance, zero-dependency pure-Zig video codec, container, filter, color, subtitle, and streaming library with a versioned C99 ABI (`libzig-video`) and zero-copy Bun FFI binding.

## Highlights

- **Pure-Zig Containers, Demuxing & Remuxing**: MP4/MOV/fMP4 (reader with CMAF/fMP4 fragment demuxing, streaming writer, fast-start and fragmented muxer), WebM/Matroska (EBML reader with Cluster/SimpleBlock/lacing demuxing and muxer), FLV (demuxer and muxer), MPEG-TS (reader with PES reassembly and muxer), Ogg (RFC 3533 multi-page packet reader/writer with Opus/FLAC/Vorbis headers and CRC-32), WAV, AVI (demuxer and muxer), GIF (LZW decoder/renderer and median-cut quantized encoder), MXF, deep container probing, and multi-container remuxing across all 7 formats (`MP4`, `MPEG-TS`, `FLV`, `WebM/MKV`, `AVI`, `Ogg` with automatic AVCC/HVCC <-> Annex-B and AAC <-> ADTS framing).
- **Pure-Zig Video & Audio Codecs**: H.264/AVC, H.265/HEVC, VP8, VP9, AV1, VVC, MPEG-2, ProRes/DNxHD, Baseline MJPEG (SIMD DCT/IDCT + Huffman encoder and decoder across 4:4:4/4:2:2/4:2:0), RFC 9639 lossless FLAC encoder and decoder (`FlacWriter` with Levinson-Durbin LPC orders 1..12, partitioned Rice coding, mid-side stereo, and `FlacReader` with WAV <-> FLAC audio I/O), plus PCM, AAC, Opus, MP3, Vorbis, AC-3, and DTS parsers and helpers.
- **Filters, Color, Subtitles & Streaming**: SIMD YUV/RGB pixel format conversion (`decode420`, `encode420`, C ABI RGBA/YUV420p), SIMD bilinear/bicubic + nearest/Lanczos/area scaling, cropping, transforms, LUT/SIMD color adjustments, separable SIMD Gaussian/box blur and convolution, 1D/3D LUTs, HDR10/HDR10+/HLG/Dolby Vision metadata, deinterlacing, denoising, thumbnails, stabilization, SRT/WebVTT/ASS/TTML/CEA-608/CEA-708/PGS/VobSub, SMPTE timecode, NLE timeline (EDL/FCPXML), real JPEG/PPM image-sequence I/O, MJPEG/GIF transcoding pipeline, and HLS v7 + MPEG-DASH CMAF segmenter alongside HLS/DASH/RTMP/RTP packetization.
- **Every Language Surface**: Native Zig module (`video`), versioned C99 ABI (`include/zig_video.h` with probe, SIMD YUV420p/RGBA conversion, RGBA scaling, Baseline MJPEG encode/decode, animated GIF encode/decode, lossless FLAC encode/decode, CMAF directory segmentation, container remux, and subtitle format conversion), Bun FFI (`ts/index.ts`), CLI (`zig-video probe [--json] <file>`, `zig-video remux <in> <out>`, `zig-video segment <in> <out_dir>`, `zig-video transcode <in> <out>`, `zig-video audio <in> <out>`, `zig-video subconvert <in> <out>`, `zig-video formats`, `zig-video version`), and 7-platform Pantry releases.

## Requirements

- Zig `0.17.1`. `pantry install` provides it from `deps.yaml`.
- Bun 1.3.14 or newer, for the TypeScript/FFI binding and its tests.

## Testing

```sh
zig build test --summary all
zig build test -Doptimize=safe
zig build fuzz -Dfuzz-iterations=100000 -Dfuzz-seed=1
zig build lib -Doptimize=fast
bun test ts
zig build bench -- zig-out/bench.json
bun scripts/check-pin.ts
```

## License

MIT
