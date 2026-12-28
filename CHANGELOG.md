# Changelog

## 0.1.0

- Initial standalone Pantry release of `zig-video` extracted from Home's video library.
- Zero-dependency pure-Zig video containers (MP4/MOV, WebM/Matroska, FLV, MPEG-TS, Ogg, WAV, AVI, GIF, MXF) with deep media probing and muxing.
- Pure-Zig video/audio bitstream parsers and codecs (H.264/AVC, H.265/HEVC, VP8, VP9, AV1, VVC, MPEG-2, ProRes, Baseline MJPEG encoder/decoder, PCM, AAC, Opus, FLAC, MP3, Vorbis, AC-3, DTS).
- Pure-Zig pixel conversion, scaling, color/HDR/3D LUT, filters, subtitles/captions (SRT, WebVTT, ASS, TTML, CEA-608/708, PGS, VobSub), chapters (MP4/MKV/Ogg), timecode, timeline, RTP/RTMP/HLS/DASH streaming, versioned C99 ABI (`probe`, `yuv420p/rgba`, `scale_rgba`, `mjpeg`, `convert_subtitles`), Bun FFI binding, CLI (`probe --json`, `formats`), benchmarks, and deterministic 29-group parser fuzzer.
