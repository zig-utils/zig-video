//! Pure-Zig media container detection and deep probing.
//! Parses container headers from memory or files without external dependencies.

const std = @import("std");
const types = @import("../core/types.zig");
const err = @import("../core/error.zig");
const source_mod = @import("../io/source.zig");
const mp4 = @import("../containers/mp4.zig");
const mp4_muxer_mod = @import("../containers/mp4_muxer.zig");
const webm = @import("../containers/webm.zig");
const flv = @import("../containers/flv.zig");
const mpegts = @import("../containers/mpegts.zig");
const ogg = @import("../containers/ogg.zig");
const wav = @import("../containers/wav.zig");
const avi = @import("../containers/avi.zig");
const gif = @import("../containers/gif.zig");
const mxf = @import("../containers/mxf.zig");
const mjpeg = @import("../codecs/video/mjpeg.zig");

pub const VideoError = err.VideoError;

pub const DetectedFormat = enum(u32) {
    unknown = 0,
    mp4 = 1,
    mov = 2,
    webm = 3,
    matroska = 4,
    flv = 5,
    mpegts = 6,
    ogg = 7,
    wav = 8,
    avi = 9,
    gif = 10,
    mxf = 11,
    mjpeg = 12,
};

pub const ProbeInfo = struct {
    format: DetectedFormat = .unknown,
    duration_us: u64 = 0,
    width: u32 = 0,
    height: u32 = 0,
    fps_num: u32 = 0,
    fps_den: u32 = 0,
    sample_rate: u32 = 0,
    audio_channels: u16 = 0,
    video_tracks: u16 = 0,
    audio_tracks: u16 = 0,
    subtitle_tracks: u16 = 0,
    video_codec: types.VideoCodec = .unknown,
    audio_codec: types.AudioCodec = .unknown,
};

/// Detect media container format from magic bytes.
pub fn detectFormat(data: []const u8) DetectedFormat {
    if (data.len >= 12 and std.mem.eql(u8, data[4..8], "ftyp")) {
        const brand = data[8..12];
        if (std.mem.eql(u8, brand, "qt  ") or std.mem.eql(u8, brand, "qtif")) {
            return .mov;
        }
        return .mp4;
    }

    if (data.len >= 4 and data[0] == 0x1A and data[1] == 0x45 and data[2] == 0xDF and data[3] == 0xA3) {
        const head = data[0..@min(data.len, 128)];
        if (std.mem.indexOf(u8, head, "webm") != null) return .webm;
        return .matroska;
    }

    if (data.len >= 9 and std.mem.eql(u8, data[0..3], "FLV")) {
        return .flv;
    }

    if (data.len >= 12 and std.mem.eql(u8, data[0..4], "RIFF") and std.mem.eql(u8, data[8..12], "AVI ")) {
        return .avi;
    }

    if (wav.isWav(data)) {
        return .wav;
    }

    if (ogg.isOgg(data)) {
        return .ogg;
    }

    if (gif.isGif(data)) {
        return .gif;
    }

    if (mxf.isValidMxf(data)) {
        return .mxf;
    }

    if (mpegts.isMpegTs(data)) {
        return .mpegts;
    }

    if (mjpeg.isJpeg(data)) {
        return .mjpeg;
    }

    return .unknown;
}

/// Probe media container metadata and track geometry from memory bytes.
pub fn probeMemory(allocator: std.mem.Allocator, data: []const u8) !ProbeInfo {
    if (data.len == 0) return VideoError.InvalidHeader;

    const fmt = detectFormat(data);
    var info = ProbeInfo{ .format = fmt };

    switch (fmt) {
        .mp4, .mov => try probeMp4(allocator, data, &info),
        .webm, .matroska => try probeWebm(allocator, data, &info),
        .flv => try probeFlv(allocator, data, &info),
        .mpegts => try probeMpegTs(allocator, data, &info),
        .ogg => try probeOgg(allocator, data, &info),
        .wav => try probeWav(allocator, data, &info),
        .avi => try probeAvi(allocator, data, &info),
        .gif => try probeGif(allocator, data, &info),
        .mxf => try probeMxf(allocator, data, &info),
        .mjpeg => try probeMjpeg(data, &info),
        .unknown => return VideoError.UnsupportedFormat,
    }

    return info;
}

/// Probe media container from a filesystem path using the default I/O context.
pub fn probeFile(allocator: std.mem.Allocator, path: []const u8) !ProbeInfo {
    return probeFileWithIo(allocator, std.Io.Threaded.global_single_threaded.io(), path);
}

/// Probe media container from a filesystem path using the caller's I/O context.
pub fn probeFileWithIo(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !ProbeInfo {
    const data = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(256 * 1024 * 1024)) catch |e| switch (e) {
        error.FileNotFound => return VideoError.FileNotFound,
        else => return VideoError.ReadError,
    };
    defer allocator.free(data);
    return probeMemory(allocator, data);
}

fn probeMp4(allocator: std.mem.Allocator, data: []const u8, info: *ProbeInfo) !void {
    var buf_src = source_mod.BufferSource.init(data);
    var src = buf_src.source();
    var reader = mp4.Mp4Reader.init(allocator, &src);
    defer reader.deinit();
    try reader.parse();

    if (reader.timescale > 0 and reader.duration > 0) {
        const dur_us: u128 = (@as(u128, reader.duration) * 1_000_000) / reader.timescale;
        info.duration_us = @intCast(@min(dur_us, std.math.maxInt(u64)));
    }

    for (reader.tracks.items) |track| {
        switch (track.info.track_type) {
            .video => {
                info.video_tracks += 1;
                if (info.width == 0) {
                    info.width = track.info.width;
                    info.height = track.info.height;
                    info.video_codec = track.info.video_codec;
                    if (track.info.timescale > 0 and track.sample_table.total_samples > 0 and track.info.duration > 0) {
                        const num: u64 = @as(u64, track.sample_table.total_samples) * track.info.timescale;
                        if (num <= std.math.maxInt(u32) and track.info.duration <= std.math.maxInt(u32)) {
                            info.fps_num = @intCast(num);
                            info.fps_den = @intCast(track.info.duration);
                        }
                    }
                }
            },
            .audio => {
                info.audio_tracks += 1;
                if (info.sample_rate == 0) {
                    info.sample_rate = track.info.sample_rate;
                    info.audio_channels = track.info.channels;
                    info.audio_codec = track.info.audio_codec;
                }
            },
            .subtitle => info.subtitle_tracks += 1,
            else => {},
        }
    }
}

fn probeWebm(allocator: std.mem.Allocator, data: []const u8, info: *ProbeInfo) !void {
    var reader = try webm.WebmReader.init(allocator, data);
    defer reader.deinit();

    if (reader.getDuration()) |dur_s| {
        const dur_us_f = dur_s * 1_000_000.0;
        if (dur_us_f > 0.0 and std.math.isFinite(dur_us_f)) {
            if (dur_us_f >= @as(f64, @floatFromInt(std.math.maxInt(u64)))) {
                info.duration_us = std.math.maxInt(u64);
            } else {
                info.duration_us = @intFromFloat(dur_us_f);
            }
        }
    }

    for (reader.tracks.items) |track| {
        switch (track.track_type) {
            .video => {
                info.video_tracks += 1;
                if (info.width == 0) {
                    if (track.video) |v| {
                        info.width = v.pixel_width;
                        info.height = v.pixel_height;
                    }
                    info.video_codec = mapWebmVideoCodec(track.codec_id);
                }
            },
            .audio => {
                info.audio_tracks += 1;
                if (info.sample_rate == 0) {
                    if (track.audio) |a| {
                        if (std.math.isFinite(a.sampling_frequency) and a.sampling_frequency > 0.0 and
                            a.sampling_frequency <= @as(f64, @floatFromInt(std.math.maxInt(u32))))
                        {
                            info.sample_rate = @intFromFloat(a.sampling_frequency);
                        }
                        info.audio_channels = a.channels;
                    }
                    info.audio_codec = mapWebmAudioCodec(track.codec_id);
                }
            },
            .subtitle => info.subtitle_tracks += 1,
            else => {},
        }
    }
}

fn mapWebmVideoCodec(codec_id: []const u8) types.VideoCodec {
    if (std.mem.eql(u8, codec_id, webm.CodecId.V_VP8)) return .vp8;
    if (std.mem.eql(u8, codec_id, webm.CodecId.V_VP9)) return .vp9;
    if (std.mem.eql(u8, codec_id, webm.CodecId.V_AV1)) return .av1;
    if (std.mem.eql(u8, codec_id, "V_MPEG4/ISO/AVC")) return .h264;
    if (std.mem.eql(u8, codec_id, "V_MPEGH/ISO/HEVC")) return .hevc;
    return .unknown;
}

fn mapWebmAudioCodec(codec_id: []const u8) types.AudioCodec {
    if (std.mem.eql(u8, codec_id, webm.CodecId.A_OPUS)) return .opus;
    if (std.mem.eql(u8, codec_id, webm.CodecId.A_VORBIS)) return .vorbis;
    if (std.mem.eql(u8, codec_id, webm.CodecId.A_AAC)) return .aac;
    if (std.mem.eql(u8, codec_id, webm.CodecId.A_FLAC)) return .flac;
    if (std.mem.eql(u8, codec_id, "A_MPEG/L3")) return .mp3;
    return .unknown;
}

fn probeFlv(allocator: std.mem.Allocator, data: []const u8, info: *ProbeInfo) !void {
    var demuxer = flv.FlvDemuxer.init(data, allocator) orelse return VideoError.InvalidHeader;
    defer demuxer.deinit();

    if (demuxer.header.has_video) info.video_tracks = 1;
    if (demuxer.header.has_audio) info.audio_tracks = 1;

    var max_ts_ms: u32 = 0;
    while (demuxer.readNextTag()) |tag| {
        if (tag.timestamp > max_ts_ms) max_ts_ms = tag.timestamp;
        switch (tag.tag_type) {
            .video => {
                if (info.video_codec == .unknown) {
                    if (flv.FlvVideoData.parse(tag.data)) |vd| {
                        info.video_codec = switch (vd.codec) {
                            .avc => .h264,
                            .hevc => .hevc,
                            else => .unknown,
                        };
                    }
                }
            },
            .audio => {
                if (info.audio_codec == .unknown) {
                    if (flv.FlvAudioData.parse(tag.data)) |ad| {
                        info.sample_rate = ad.getSampleRateHz();
                        info.audio_channels = if (ad.channels == 1) 2 else 1;
                        info.audio_codec = switch (ad.codec) {
                            .aac => .aac,
                            .mp3, .mp3_8k => .mp3,
                            .linear_pcm_platform, .linear_pcm_le => .pcm,
                            else => .unknown,
                        };
                    }
                }
            },
            else => {},
        }
    }
    info.duration_us = @as(u64, max_ts_ms) * 1000;
}

fn probeMpegTs(allocator: std.mem.Allocator, data: []const u8, info: *ProbeInfo) !void {
    var reader = try mpegts.TsReader.init(data, allocator);
    defer reader.deinit();
    reader.parseTables() catch {};

    var it = reader.pmts.valueIterator();
    while (it.next()) |pmt| {
        for (pmt.streams.items) |stream| {
            if (stream.stream_type.isVideo()) {
                info.video_tracks += 1;
                if (info.video_codec == .unknown) {
                    info.video_codec = switch (stream.stream_type) {
                        .h264 => .h264,
                        .h265 => .hevc,
                        .mpeg2_video => .mpeg2,
                        else => .unknown,
                    };
                }
            } else if (stream.stream_type.isAudio()) {
                info.audio_tracks += 1;
                if (info.audio_codec == .unknown) {
                    info.audio_codec = switch (stream.stream_type) {
                        .aac, .aac_latm => .aac,
                        .mpeg1_audio, .mpeg2_audio => .mp3,
                        .ac3 => .ac3,
                        .dolby_digital_plus, .dolby_digital_plus_atmos => .eac3,
                        .dts, .dts_hd, .dts_hd_master => .dts,
                        else => .unknown,
                    };
                }
            }
        }
    }
}

fn probeOgg(allocator: std.mem.Allocator, data: []const u8, info: *ProbeInfo) !void {
    var reader = try ogg.OggReader.init(allocator, data);
    defer reader.deinit();

    for (reader.streams.items) |stream| {
        switch (stream.stream_type) {
            .vorbis => {
                info.audio_tracks += 1;
                info.audio_codec = .vorbis;
            },
            .opus => {
                info.audio_tracks += 1;
                info.audio_codec = .opus;
                info.sample_rate = 48_000;
            },
            .flac => {
                info.audio_tracks += 1;
                info.audio_codec = .flac;
            },
            .theora => {
                info.video_tracks += 1;
            },
            else => {},
        }
    }
}

fn probeWav(allocator: std.mem.Allocator, data: []const u8, info: *ProbeInfo) !void {
    var reader = try wav.WavReader.fromMemory(allocator, data);
    defer reader.deinit();

    info.audio_tracks = 1;
    info.sample_rate = reader.header.sample_rate;
    info.audio_channels = reader.header.channels;
    info.audio_codec = switch (reader.header.format_code) {
        6 => .alaw,
        7 => .ulaw,
        else => .pcm,
    };
    const total = reader.header.getTotalSamples();
    if (reader.header.sample_rate > 0) {
        const dur_us: u128 = (@as(u128, total) * 1_000_000) / reader.header.sample_rate;
        info.duration_us = @intCast(@min(dur_us, std.math.maxInt(u64)));
    }
}

fn probeAvi(allocator: std.mem.Allocator, data: []const u8, info: *ProbeInfo) !void {
    var reader = try avi.AviReader.init(allocator, data);
    defer reader.deinit();

    info.video_tracks = @intCast(@min(reader.video_streams.items.len, std.math.maxInt(u16)));
    info.audio_tracks = @intCast(@min(reader.audio_streams.items.len, std.math.maxInt(u16)));

    if (reader.main_header) |mh| {
        info.width = mh.width;
        info.height = mh.height;
        info.duration_us = @as(u64, mh.total_frames) * @as(u64, mh.microsec_per_frame);
        if (mh.microsec_per_frame > 0) {
            info.fps_num = 1_000_000;
            info.fps_den = mh.microsec_per_frame;
        }
    }

    if (reader.video_streams.items.len > 0) {
        const vf = reader.video_streams.items[0].format;
        if (info.width == 0 and vf.width > 0) info.width = @intCast(vf.width);
        if (info.height == 0 and vf.height != 0) info.height = @intCast(@abs(vf.height));
        if (std.mem.eql(u8, &vf.compression, "H264") or std.mem.eql(u8, &vf.compression, "avc1")) {
            info.video_codec = .h264;
        } else if (std.mem.eql(u8, &vf.compression, "MJPG")) {
            info.video_codec = .mjpeg;
        }
    }

    if (reader.audio_streams.items.len > 0) {
        const af = reader.audio_streams.items[0].format;
        info.sample_rate = af.samples_per_sec;
        info.audio_channels = af.channels;
        info.audio_codec = switch (af.format_tag) {
            1 => .pcm,
            0x0055 => .mp3,
            0x00FF => .aac,
            else => .unknown,
        };
    }
}

fn probeGif(allocator: std.mem.Allocator, data: []const u8, info: *ProbeInfo) !void {
    var reader = try gif.GifReader.init(allocator, data);
    defer reader.deinit();

    info.video_tracks = 1;
    info.width = reader.header.width;
    info.height = reader.header.height;
}

fn probeMxf(allocator: std.mem.Allocator, data: []const u8, info: *ProbeInfo) !void {
    var demuxer = mxf.MxfDemuxer.init(data, allocator) orelse return VideoError.InvalidHeader;
    defer demuxer.deinit();

    if (demuxer.metadata) |meta| {
        for (meta.tracks) |track| {
            switch (track.essence_type) {
                .audio_pcm, .audio_aes3 => info.audio_tracks += 1,
                .unknown => {},
                else => info.video_tracks += 1,
            }
        }
    }
}

fn probeMjpeg(data: []const u8, info: *ProbeInfo) !void {
    const frame_info = mjpeg.MjpegParser.parseFrameInfo(data) catch return VideoError.InvalidHeader;
    info.video_tracks = 1;
    info.video_codec = .mjpeg;
    info.width = frame_info.width;
    info.height = frame_info.height;
}

test "probeMemory probes muxed MP4, FLV, and WAV containers" {
    const allocator = std.testing.allocator;

    // 1. Mux a minimal MP4 and probe it
    var muxer = mp4_muxer_mod.Mp4Muxer.init(allocator);
    defer muxer.deinit();
    const vid = try muxer.addVideoTrack(.{
        .width = 640,
        .height = 360,
        .codec = .h264,
        .timescale = 90_000,
    });
    try muxer.writeSample(vid, .{
        .data = &.{ 0x00, 0x00, 0x00, 0x02, 0x65, 0x88 },
        .duration = 3000,
        .pts = 0,
        .dts = 0,
        .is_keyframe = true,
        .composition_offset = 0,
    });
    const mp4_bytes = try muxer.finalize();
    defer allocator.free(mp4_bytes);

    const mp4_info = try probeMemory(allocator, mp4_bytes);
    try std.testing.expectEqual(DetectedFormat.mp4, mp4_info.format);
    try std.testing.expectEqual(@as(u32, 640), mp4_info.width);
    try std.testing.expectEqual(@as(u32, 360), mp4_info.height);
    try std.testing.expectEqual(@as(u16, 1), mp4_info.video_tracks);

    // 2. Mux a minimal FLV and probe it
    var flv_mux = flv.FlvMuxer.init(allocator, true, true);
    defer flv_mux.deinit();
    try flv_mux.writeVideoTag(.keyframe, .avc, 40, &.{ 0x01, 0x02 }, 0);
    try flv_mux.writeAudioTag(.aac, .rate_44100, 1, 1, 40, &.{ 0x11, 0x90 }, 0);

    const flv_info = try probeMemory(allocator, flv_mux.getData());
    try std.testing.expectEqual(DetectedFormat.flv, flv_info.format);
    try std.testing.expectEqual(types.VideoCodec.h264, flv_info.video_codec);
    try std.testing.expectEqual(types.AudioCodec.aac, flv_info.audio_codec);
    try std.testing.expectEqual(@as(u64, 40_000), flv_info.duration_us);

    // 3. Mux a minimal WAV and probe it
    var wav_w = try wav.WavWriter.init(allocator, 2, 48_000, .s16le);
    defer wav_w.deinit();
    const zeros: [192]u8 = @splat(0);
    try wav_w.writeSamples(&zeros);
    const wav_info = try probeMemory(allocator, try wav_w.getData());
    try std.testing.expectEqual(DetectedFormat.wav, wav_info.format);
    try std.testing.expectEqual(@as(u32, 48_000), wav_info.sample_rate);
    try std.testing.expectEqual(@as(u16, 2), wav_info.audio_channels);
    try std.testing.expectEqual(@as(u64, 1_000), wav_info.duration_us);
}
