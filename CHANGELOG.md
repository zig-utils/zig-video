# Changelog

## Unreleased

- Added pure-Zig packet demuxers for WebM/Matroska (`Cluster`/`SimpleBlock`/`BlockGroup` + Xiph/fixed/EBML lacing), MPEG-TS (multi-packet PES reassembly with PTS/DTS), and AVI (`idx1` + `movi` scan), plus RGB24 frame rendering on `GifReader`.
- Implemented end-to-end pure-Zig container remuxing (`remuxMemory` / `remuxFileWithIo`) across MP4, MPEG-TS, FLV, WebM/MKV, and AVI with automatic AVCC/HVCC <-> Annex-B NAL and raw AAC <-> ADTS adaptation.
- Wired real JPEG/PPM image-sequence I/O (`ImageSequenceSource`/`ImageSequenceSink`) and real MJPEG/GIF transcoding with optional scaling in `ConversionPipeline`.
- Expanded CLI (`remux`, `transcode`, `subconvert`), C99 ABI + Bun FFI (`remux`, `encodeGif`, `decodeGifFrame`), and benchmarks (WebM demux, MPEG-TS PES demux, MP4->TS remux).
- Added fragmented MP4 (fMP4/CMAF) demuxing (`mvex`/`trex`/`moof`/`traf`/`tfhd`/`tfdt`/`trun` v0/v1) to `Mp4Reader` and `remuxMemory`.
- Implemented RFC 9639 pure-Zig FLAC audio frame decoding (`CONSTANT`, `VERBATIM`, `FIXED`, `LPC`, Rice/Rice2 partitions, wasted bits, stereo channel decorrelation, CRC-8/CRC-16) in `FlacReader`.
- Vectorized MJPEG 8x8 DCT/IDCT (`@Vector(8, f32)` + DC-only fast path), YUV420p->RGB24 decoding (`@Vector(8, i32)`), RGB24->YUV420p encoding (`@Vector(8, i32)` + vector deinterleave shuffles), C ABI RGBA <-> YUV420p conversions, and RGBA bilinear scaling (`@Vector(4, f32)` + precomputed X-table).
- Implemented RFC 9639 lossless pure-Zig FLAC encoder (`FlacWriter` with `CONSTANT`/`VERBATIM`/`FIXED` orders 0..4, Rice/Rice2 coding, mid-side stereo, CRC-8/CRC-16, and `STREAMINFO` MD5), wired WAV <-> FLAC support into `Audio.load`/`save` and `zig-video audio`, and added FLAC encode/decode benchmarks.
- Implemented pure-Zig HLS v7 and MPEG-DASH CMAF segmenter (`segmentMemory` / `segmentFileToDirWithIo` + `zig-video segment`) emitting CMAF init + `.m4s` fragments, `#EXT-X-MAP` playlists, and `manifest.mpd` with `<SegmentTimeline>`, plus `#EXT-X-MAP` parsing in `HlsPlaylist` and fuzzer coverage.
- Added Hann-windowed Levinson-Durbin LPC prediction (orders 1..12) and partitioned Rice coding (up to 16 partitions) to `FlacWriter`, plus C99 ABI and Bun FFI APIs for lossless FLAC encode/decode (`encodeFlacI16`, `decodeFlacI16`) and CMAF segmentation (`segmentCmafToDir`).
- Vectorized `ScaleFilter.scaleBicubic` (`@Vector(4, f32)` with precomputed 4-tap Catmull-Rom table), `ColorFilter` (256-entry composed LUT fast path + `@Vector(4, f32)` saturation), and `ConvolutionFilter`/`BlurFilter` (`@Vector(4, f32)` 2D + exact separable RGBA box/Gaussian blur), with new filter benchmarks.
- Implemented RFC 3533 multi-page Ogg packet reassembly (`OggReader.readPackets`) and arbitrary-size packet writing (`OggWriter.writePacket`), fixed a `u8` segment-count overflow in `readPageHeader`, added Opus/FLAC Ogg header helpers, and wired `.ogg` demuxing/muxing into `remuxMemory`, C ABI remux, and the fuzzer.
- Added Audio DSP methods (`measureLoudness`, `applyGainDb`, `normalizePeakDb`, `normalizeLufs`, `resample`, `remixChannels`) and `zig-video audio` CLI DSP/metering flags, plus C99 ABI and Bun FFI ITU-R BS.1770 LUFS loudness measurement (`measureLoudnessI16`).
- Vectorized `ScaleFilter.scaleLanczos` (precomputed 6-tap table + `@Vector(4, f32)` RGBA) and `scaleArea` (`@Vector(4, f32)`), fixed a barycentric weighting bug in 3D LUT `tetraInterp`, and added precomputed-coordinate SIMD 3D LUT grading (`LutProcessor.apply3D_rgba_u8` / `apply3D_u8`) with benchmarks.
- Implemented a zero-dependency pure-Zig RFC 2083 PNG encoder/decoder (`src/containers/png.zig`, self-contained RFC 1950/1951 Zlib/DEFLATE/INFLATE) and wired video thumbnail/sprite-sheet extraction (`extractThumbnailsFromMemory`, PNG/JPEG/BMP encoding, `zig-video thumb` CLI, and fuzzer coverage).
- Added C99 ABI and Bun FFI APIs for lossless PNG encode/decode (`encodePng`, `decodePng`), 3D `.cube` LUT RGBA grading (`applyCubeLutRgba`), and video thumbnail PNG extraction (`extractThumbnailPng`).
- Added lossless PNG support to `ImageSequenceSource`, `ImageSequenceSink` (preserving RGBA32 alpha), and `ConversionPipeline` (PNG <-> GIF / MJPEG / AVI transcoding).
- Vectorized PSNR (`@Vector(16, u8)`/`u32`), zero-allocation 8x8 SIMD SSIM (`@Vector(8, u32)`), SIMD black-frame and frame-difference detection, and SIMD `ColorSpaceConverter` (`yuv_rgb` delegation plus RGBA32/BGRA32/BGR24 <-> YUV420p/NV12/NV21) with new benchmarks.
- Upgraded `src/containers/png.zig` with 32K hash-chain LZ77 + 1-step lazy matching, precomputed Fixed Huffman tables, chunked Adler-32, 5-filter adaptive scanline selection (`None`/`Sub`/`Up`/`Average`/`Paeth`), 16-bit channel decoding, and `tRNS` transparency support, plus PNG encode/decode benchmarks.
- Vectorized scene-cut detection (reusable edge buffers, SIMD Sobel, pixel/edge diff, 16x16 SAD), SIMD deinterlace (`bob`/`blend`/`linear`), and SIMD audio visualization (`WaveformGenerator`/`SpectrogramGenerator` direct `renderPng` and `AudioMeter`), with scenecut and deinterlace benchmarks.
- Added PSNR, SSIM, and black-frame analysis APIs to C99 ABI and Bun FFI (`calculatePsnrYuv420p`, `calculateSsimYuv420p`, `detectBlackFrame`) and `zig-video quality` / `zig-video detect` CLI commands.

## 0.1.0

- Initial standalone Pantry release of `zig-video` extracted from Home's video library.
- Zero-dependency pure-Zig video containers (MP4/MOV, WebM/Matroska, FLV, MPEG-TS, Ogg, WAV, AVI, GIF, MXF) with deep media probing and muxing.
- Pure-Zig video/audio bitstream parsers and codecs (H.264/AVC, H.265/HEVC, VP8, VP9, AV1, VVC, MPEG-2, ProRes, Baseline MJPEG encoder/decoder, PCM, AAC, Opus, FLAC, MP3, Vorbis, AC-3, DTS).
- Pure-Zig pixel conversion, scaling, color/HDR/3D LUT, filters, subtitles/captions (SRT, WebVTT, ASS, TTML, CEA-608/708, PGS, VobSub), chapters (MP4/MKV/Ogg), timecode, timeline, RTP/RTMP/HLS/DASH streaming, versioned C99 ABI (`probe`, `yuv420p/rgba`, `scale_rgba`, `mjpeg`, `convert_subtitles`), Bun FFI binding, CLI (`probe --json`, `formats`), benchmarks, and deterministic 29-group parser fuzzer.
