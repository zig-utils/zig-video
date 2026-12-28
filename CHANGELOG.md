# Changelog

## Unreleased

- Added pure-Zig packet demuxers for WebM/Matroska (`Cluster`/`SimpleBlock`/`BlockGroup` + Xiph/fixed/EBML lacing), MPEG-TS (multi-packet PES reassembly with PTS/DTS), and AVI (`idx1` + `movi` scan), plus RGB24 frame rendering on `GifReader`.
- Implemented end-to-end pure-Zig container remuxing (`remuxMemory` / `remuxFileWithIo`) across MP4, MPEG-TS, FLV, WebM/MKV, and AVI with automatic AVCC/HVCC <-> Annex-B NAL and raw AAC <-> ADTS adaptation.
- Wired real JPEG/PPM image-sequence I/O (`ImageSequenceSource`/`ImageSequenceSink`) and real MJPEG/GIF transcoding with optional scaling in `ConversionPipeline`.
- Expanded CLI (`remux`, `transcode`, `subconvert`), C99 ABI + Bun FFI (`remux`, `encodeGif`, `decodeGifFrame`), and benchmarks (WebM demux, MPEG-TS PES demux, MP4->TS remux).
- Added fragmented MP4 (fMP4/CMAF) demuxing (`mvex`/`trex`/`moof`/`traf`/`tfhd`/`tfdt`/`trun` v0/v1) to `Mp4Reader` and `remuxMemory`.
- Implemented RFC 9639 pure-Zig FLAC audio frame decoding (`CONSTANT`, `VERBATIM`, `FIXED`, `LPC`, Rice/Rice2 partitions, wasted bits, stereo channel decorrelation, CRC-8/CRC-16) in `FlacReader`.
- Vectorized MJPEG 8x8 DCT/IDCT (`@Vector(8, f32)` + DC-only fast path), YUV420p->RGB24 decoding (`@Vector(8, i32)`), and RGBA bilinear scaling (`@Vector(4, f32)` + precomputed X-table).

## 0.1.0

- Initial standalone Pantry release of `zig-video` extracted from Home's video library.
- Zero-dependency pure-Zig video containers (MP4/MOV, WebM/Matroska, FLV, MPEG-TS, Ogg, WAV, AVI, GIF, MXF) with deep media probing and muxing.
- Pure-Zig video/audio bitstream parsers and codecs (H.264/AVC, H.265/HEVC, VP8, VP9, AV1, VVC, MPEG-2, ProRes, Baseline MJPEG encoder/decoder, PCM, AAC, Opus, FLAC, MP3, Vorbis, AC-3, DTS).
- Pure-Zig pixel conversion, scaling, color/HDR/3D LUT, filters, subtitles/captions (SRT, WebVTT, ASS, TTML, CEA-608/708, PGS, VobSub), chapters (MP4/MKV/Ogg), timecode, timeline, RTP/RTMP/HLS/DASH streaming, versioned C99 ABI (`probe`, `yuv420p/rgba`, `scale_rgba`, `mjpeg`, `convert_subtitles`), Bun FFI binding, CLI (`probe --json`, `formats`), benchmarks, and deterministic 29-group parser fuzzer.
