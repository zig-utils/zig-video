// Pure-Zig HLS v7 and MPEG-DASH CMAF (fMP4) Segmenter
// Packages MP4, fMP4, MPEG-TS, FLV, WebM/MKV, or AVI inputs into
// CMAF initialization segments (init.mp4), media fragments (.m4s),
// HLS v7 playlists (master.m3u8 + media .m3u8), and DASH manifest.mpd.

const std = @import("std");
const Allocator = std.mem.Allocator;
const err = @import("../core/error.zig");
const types = @import("../core/types.zig");
const source_mod = @import("../io/source.zig");
const probe = @import("../util/probe.zig");
const remux = @import("../core/remux.zig");
const mp4 = @import("../containers/mp4.zig");
const mp4_muxer = @import("../containers/mp4_muxer.zig");
const hls = @import("hls.zig");
const dash = @import("dash.zig");

const VideoError = err.VideoError;

pub const SegmenterOptions = struct {
    /// Target segment duration in seconds (clamped to [0.1, 60.0]).
    target_duration_secs: f64 = 4.0,
    /// Filename prefix for video CMAF init and media segments.
    video_prefix: []const u8 = "video",
    /// Filename prefix for audio CMAF init and media segments.
    audio_prefix: []const u8 = "audio",
};

pub const CmafSegment = struct {
    index: u32,
    filename: []u8,
    data: []u8,
    start_dts: u64,
    duration_ticks: u64,
    duration_secs: f64,
    sample_count: u32,

    pub fn deinit(self: *CmafSegment, allocator: Allocator) void {
        allocator.free(self.filename);
        allocator.free(self.data);
    }
};

pub const CmafTrackPackage = struct {
    allocator: Allocator,
    is_video: bool,
    timescale: u32,
    width: u16 = 0,
    height: u16 = 0,
    sample_rate: u32 = 0,
    channels: u8 = 0,
    codecs: []u8,
    bandwidth: u64,
    prefix: []u8,
    init_filename: []u8,
    init_segment: []u8,
    playlist_filename: []u8,
    media_playlist: []u8,
    segments: std.ArrayList(CmafSegment),
    total_duration_secs: f64,

    pub fn deinit(self: *CmafTrackPackage) void {
        self.allocator.free(self.codecs);
        self.allocator.free(self.prefix);
        self.allocator.free(self.init_filename);
        self.allocator.free(self.init_segment);
        self.allocator.free(self.playlist_filename);
        self.allocator.free(self.media_playlist);
        for (self.segments.items) |*s| s.deinit(self.allocator);
        self.segments.deinit(self.allocator);
    }
};

pub const CmafPackage = struct {
    allocator: Allocator,
    video_track: ?CmafTrackPackage = null,
    audio_track: ?CmafTrackPackage = null,
    master_playlist: []u8,
    dash_mpd: []u8,
    total_duration_secs: f64,

    pub fn deinit(self: *CmafPackage) void {
        if (self.video_track) |*vt| vt.deinit();
        if (self.audio_track) |*at| at.deinit();
        self.allocator.free(self.master_playlist);
        self.allocator.free(self.dash_mpd);
    }

    /// Write all CMAF init files, .m4s segments, HLS .m3u8 playlists, and manifest.mpd to `out_dir`.
    pub fn writeToDirWithIo(self: *const CmafPackage, io: std.Io, out_dir: []const u8) !SegmentSummary {
        std.Io.Dir.cwd().createDirPath(io, out_dir) catch return VideoError.WriteError;

        var total_bytes: u64 = 0;
        var video_segs: u32 = 0;
        var audio_segs: u32 = 0;

        if (self.video_track) |*vt| {
            try writeFileInDir(self.allocator, io, out_dir, vt.init_filename, vt.init_segment);
            total_bytes += vt.init_segment.len;
            for (vt.segments.items) |seg| {
                try writeFileInDir(self.allocator, io, out_dir, seg.filename, seg.data);
                total_bytes += seg.data.len;
            }
            try writeFileInDir(self.allocator, io, out_dir, vt.playlist_filename, vt.media_playlist);
            total_bytes += vt.media_playlist.len;
            video_segs = @intCast(vt.segments.items.len);
        }

        if (self.audio_track) |*at| {
            try writeFileInDir(self.allocator, io, out_dir, at.init_filename, at.init_segment);
            total_bytes += at.init_segment.len;
            for (at.segments.items) |seg| {
                try writeFileInDir(self.allocator, io, out_dir, seg.filename, seg.data);
                total_bytes += seg.data.len;
            }
            try writeFileInDir(self.allocator, io, out_dir, at.playlist_filename, at.media_playlist);
            total_bytes += at.media_playlist.len;
            audio_segs = @intCast(at.segments.items.len);
        }

        try writeFileInDir(self.allocator, io, out_dir, "master.m3u8", self.master_playlist);
        total_bytes += self.master_playlist.len;

        try writeFileInDir(self.allocator, io, out_dir, "manifest.mpd", self.dash_mpd);
        total_bytes += self.dash_mpd.len;

        return .{
            .video_segments = video_segs,
            .audio_segments = audio_segs,
            .total_duration_secs = self.total_duration_secs,
            .total_bytes = total_bytes,
        };
    }
};

pub const SegmentSummary = struct {
    video_segments: u32,
    audio_segments: u32,
    total_duration_secs: f64,
    total_bytes: u64,
};

fn writeFileInDir(allocator: Allocator, io: std.Io, dir: []const u8, name: []const u8, bytes: []const u8) !void {
    const full = try std.fs.path.join(allocator, &.{ dir, name });
    defer allocator.free(full);
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full, .data = bytes }) catch return VideoError.WriteError;
}

/// Read an input container from disk and package it into HLS v7 + DASH CMAF files inside `out_dir`.
pub fn segmentFileToDirWithIo(
    allocator: Allocator,
    io: std.Io,
    in_path: []const u8,
    out_dir: []const u8,
    options: SegmenterOptions,
) !SegmentSummary {
    const input = std.Io.Dir.cwd().readFileAlloc(io, in_path, allocator, .limited(512 * 1024 * 1024)) catch |e| switch (e) {
        error.FileNotFound => return VideoError.FileNotFound,
        error.OutOfMemory => return error.OutOfMemory,
        else => return VideoError.ReadError,
    };
    defer allocator.free(input);

    var pkg = try segmentMemory(allocator, input, options);
    defer pkg.deinit();
    return pkg.writeToDirWithIo(io, out_dir);
}

/// Package an in-memory container (MP4, fMP4, MOV, MPEG-TS, FLV, WebM/MKV, AVI)
/// into CMAF init segments, .m4s media fragments, HLS v7 playlists, and a DASH MPD.
pub fn segmentMemory(allocator: Allocator, input: []const u8, options: SegmenterOptions) !CmafPackage {
    if (input.len < 8) return VideoError.TruncatedData;

    const target_secs: f64 = if (std.math.isFinite(options.target_duration_secs))
        std.math.clamp(options.target_duration_secs, 0.1, 60.0)
    else
        4.0;

    // Normalize non-MP4 containers to MP4 via the pure-Zig remuxer first
    const detected = probe.detectFormat(input);
    var remuxed_mp4: ?[]u8 = null;
    defer if (remuxed_mp4) |b| allocator.free(b);

    const mp4_bytes: []const u8 = switch (detected) {
        .mp4, .mov => input,
        .mpegts, .flv, .webm, .matroska, .avi => blk: {
            remuxed_mp4 = try remux.remuxMemory(allocator, input, .mp4, .{});
            break :blk remuxed_mp4.?;
        },
        else => return VideoError.UnsupportedFormat,
    };

    var buf_src = source_mod.BufferSource.init(mp4_bytes);
    var src = buf_src.source();
    var reader = mp4.Mp4Reader.init(allocator, &src);
    defer reader.deinit();
    try reader.parse();

    var video_idx: ?usize = null;
    var audio_idx: ?usize = null;
    for (reader.tracks.items, 0..) |track, i| {
        if (track.info.track_type == .video and video_idx == null and track.sample_table.total_samples > 0) {
            video_idx = i;
        } else if (track.info.track_type == .audio and audio_idx == null and track.sample_table.total_samples > 0) {
            audio_idx = i;
        }
    }
    if (video_idx == null and audio_idx == null) {
        return VideoError.InvalidContainer;
    }

    var video_pkg: ?CmafTrackPackage = null;
    errdefer if (video_pkg) |*vt| vt.deinit();

    var audio_pkg: ?CmafTrackPackage = null;
    errdefer if (audio_pkg) |*at| at.deinit();

    var cut_times: std.ArrayList(f64) = .empty;
    defer cut_times.deinit(allocator);

    if (video_idx) |vi| {
        video_pkg = try segmentTrack(allocator, &reader, vi, true, options.video_prefix, target_secs, null, &cut_times);
    }
    if (audio_idx) |ai| {
        const align_cuts: ?[]const f64 = if (cut_times.items.len > 0) cut_times.items else null;
        audio_pkg = try segmentTrack(allocator, &reader, ai, false, options.audio_prefix, target_secs, align_cuts, null);
    }

    const total_dur: f64 = blk: {
        var d: f64 = 0.0;
        if (video_pkg) |*vt| d = @max(d, vt.total_duration_secs);
        if (audio_pkg) |*at| d = @max(d, at.total_duration_secs);
        break :blk d;
    };

    const master_m3u8 = try buildMasterPlaylist(allocator, if (video_pkg) |*vt| vt else null, if (audio_pkg) |*at| at else null);
    errdefer allocator.free(master_m3u8);

    const dash_mpd = try buildDashMpd(allocator, if (video_pkg) |*vt| vt else null, if (audio_pkg) |*at| at else null, total_dur);
    errdefer allocator.free(dash_mpd);

    return .{
        .allocator = allocator,
        .video_track = video_pkg,
        .audio_track = audio_pkg,
        .master_playlist = master_m3u8,
        .dash_mpd = dash_mpd,
        .total_duration_secs = total_dur,
    };
}

fn getSampleDuration(st: *const mp4.SampleTable, sample_index: u32, fallback_delta: u32) u32 {
    if (sample_index >= st.base_sample_count) {
        const frag_idx: usize = sample_index - st.base_sample_count;
        if (frag_idx < st.fragment_samples.items.len) {
            const d = st.fragment_samples.items[frag_idx].duration;
            return if (d > 0) d else fallback_delta;
        }
    }
    var seen: u64 = 0;
    for (st.time_to_sample.items) |entry| {
        const next_seen = std.math.add(u64, seen, entry.sample_count) catch break;
        if (next_seen > sample_index) {
            return if (entry.sample_delta > 0) entry.sample_delta else fallback_delta;
        }
        seen = next_seen;
    }
    return fallback_delta;
}

fn readDescriptorLen(data: []const u8, pos: *usize) ?usize {
    var length: usize = 0;
    for (0..4) |_| {
        if (pos.* >= data.len) return null;
        const b = data[pos.*];
        pos.* += 1;
        length = (length << 7) | (b & 0x7F);
        if ((b & 0x80) == 0) return length;
    }
    return length;
}

/// Extract raw AudioSpecificConfig bytes from an MP4 `esds` full-box payload if present.
fn extractAudioSpecificConfig(raw: ?[]const u8) ?[]const u8 {
    const cfg = raw orelse return null;
    if (cfg.len < 6) return cfg;
    // Check for full-box version/flags (4 zero bytes) followed by ES_Descriptor tag 0x03
    if (cfg[0] == 0 and cfg[1] == 0 and cfg[2] == 0 and cfg[3] == 0 and cfg[4] == 0x03) {
        var pos: usize = 5;
        _ = readDescriptorLen(cfg, &pos) orelse return null;
        if (pos + 3 > cfg.len) return null;
        const es_flags = cfg[pos + 2];
        pos += 3;
        if ((es_flags & 0x80) != 0) pos += 2; // streamDependenceFlag
        if ((es_flags & 0x40) != 0) {
            if (pos >= cfg.len) return null;
            pos += 1 + cfg[pos]; // URL_Flag
        }
        if ((es_flags & 0x20) != 0) pos += 2; // OCRstreamFlag

        while (pos < cfg.len) {
            const tag = cfg[pos];
            pos += 1;
            const len = readDescriptorLen(cfg, &pos) orelse return null;
            if (len > cfg.len - pos) return null;
            if (tag == 0x04) {
                // DecoderConfigDescriptor: 13-byte header + nested DecoderSpecificInfo (0x05)
                if (len < 13) return null;
                var inner = pos + 13;
                const inner_end = pos + len;
                while (inner < inner_end) {
                    const sub_tag = cfg[inner];
                    inner += 1;
                    const sub_len = readDescriptorLen(cfg, &inner) orelse return null;
                    if (sub_len > inner_end - inner) return null;
                    if (sub_tag == 0x05 and sub_len > 0) {
                        return cfg[inner .. inner + sub_len];
                    }
                    inner += sub_len;
                }
            }
            pos += len;
        }
        return null;
    }
    return cfg;
}

fn formatCodecString(allocator: Allocator, info: mp4.TrackInfo, asc: ?[]const u8) ![]u8 {
    if (info.track_type == .video) {
        return switch (info.video_codec) {
            .h264 => blk: {
                if (info.codec_config) |cfg| {
                    if (cfg.len >= 4) {
                        break :blk try std.fmt.allocPrint(allocator, "avc1.{x:0>2}{x:0>2}{x:0>2}", .{ cfg[1], cfg[2], cfg[3] });
                    }
                }
                break :blk try allocator.dupe(u8, "avc1.4d401f");
            },
            .hevc => try allocator.dupe(u8, "hvc1.1.6.L93.B0"),
            .vp9 => try allocator.dupe(u8, "vp09.00.10.08"),
            .av1 => try allocator.dupe(u8, "av01.0.04M.08"),
            else => try allocator.dupe(u8, "avc1.4d401f"),
        };
    } else {
        return switch (info.audio_codec) {
            .aac => blk: {
                const aot: u8 = if (asc) |c| if (c.len > 0) c[0] >> 3 else 2 else 2;
                break :blk try std.fmt.allocPrint(allocator, "mp4a.40.{d}", .{if (aot == 0) 2 else aot});
            },
            .opus => try allocator.dupe(u8, "opus"),
            .flac => try allocator.dupe(u8, "fLaC"),
            else => try allocator.dupe(u8, "mp4a.40.2"),
        };
    }
}

fn segmentTrack(
    allocator: Allocator,
    reader: *mp4.Mp4Reader,
    track_idx: usize,
    is_video: bool,
    prefix: []const u8,
    target_secs: f64,
    align_cut_times: ?[]const f64,
    out_cut_times: ?*std.ArrayList(f64),
) !CmafTrackPackage {
    const track = reader.getTrack(track_idx) orelse return VideoError.InvalidContainer;
    const info = track.info;
    const st = &track.sample_table;
    const sample_count = st.total_samples;
    if (sample_count == 0 or sample_count > 1_000_000) return VideoError.InvalidContainer;

    const timescale: u32 = if (info.timescale != 0)
        info.timescale
    else if (is_video)
        90_000
    else if (info.sample_rate != 0)
        info.sample_rate
    else
        48_000;
    const fallback_delta: u32 = if (is_video) @max(1, timescale / 30) else 1024;

    const asc = if (!is_video and info.audio_codec == .aac) extractAudioSpecificConfig(info.codec_config) else info.codec_config;
    const frag_ticks: u32 = @intFromFloat(@min(@as(f64, @floatFromInt(std.math.maxInt(u32))), @round(target_secs * @as(f64, @floatFromInt(timescale)))));

    var fmp4 = mp4_muxer.FragmentedMp4Muxer.init(allocator, if (frag_ticks > 0) frag_ticks else timescale);
    defer fmp4.deinit();

    const fmp4_track_id: u32 = if (is_video)
        try fmp4.addVideoTrack(.{
            .width = if (info.width > 0) info.width else 640,
            .height = if (info.height > 0) info.height else 360,
            .codec = if (info.video_codec != .unknown) info.video_codec else .h264,
            .timescale = timescale,
            .codec_config = info.codec_config,
        })
    else
        try fmp4.addAudioTrack(.{
            .sample_rate = if (info.sample_rate > 0) info.sample_rate else timescale,
            .channels = if (info.channels > 0) info.channels else 2,
            .bits_per_sample = if (info.bits_per_sample > 0) info.bits_per_sample else 16,
            .codec = if (info.audio_codec != .unknown) info.audio_codec else .aac,
            .timescale = timescale,
            .codec_config = asc,
        });

    const init_segment = try fmp4.writeInitSegment();
    errdefer allocator.free(init_segment);

    const codecs = try formatCodecString(allocator, info, asc);
    errdefer allocator.free(codecs);

    const prefix_owned = try allocator.dupe(u8, prefix);
    errdefer allocator.free(prefix_owned);

    const init_filename = try std.fmt.allocPrint(allocator, "{s}_init.mp4", .{prefix});
    errdefer allocator.free(init_filename);

    const playlist_filename = try std.fmt.allocPrint(allocator, "{s}.m3u8", .{prefix});
    errdefer allocator.free(playlist_filename);

    var segments: std.ArrayList(CmafSegment) = .empty;
    errdefer {
        for (segments.items) |*s| s.deinit(allocator);
        segments.deinit(allocator);
    }

    // Current segment accumulator
    const OwnedSample = struct {
        buf: []u8,
        sample: mp4_muxer.Sample,
    };
    var cur_samples: std.ArrayList(OwnedSample) = .empty;
    defer {
        for (cur_samples.items) |s| allocator.free(s.buf);
        cur_samples.deinit(allocator);
    }

    var cur_start_dts: u64 = 0;
    var cur_dur_ticks: u64 = 0;
    var cur_mdat_bytes: u64 = 8;
    var total_media_bytes: u64 = 0;
    var total_dur_ticks: u64 = 0;
    var cut_cursor: usize = 0;

    const flushSegment = struct {
        fn run(
            alloc: Allocator,
            mux: *mp4_muxer.FragmentedMp4Muxer,
            tid: u32,
            pfx: []const u8,
            ts: u32,
            segs: *std.ArrayList(CmafSegment),
            accum: *std.ArrayList(OwnedSample),
            start_dts: u64,
            dur_ticks: u64,
            media_bytes: *u64,
            total_ticks: *u64,
        ) !void {
            if (accum.items.len == 0) return;
            const mux_samples = try alloc.alloc(mp4_muxer.Sample, accum.items.len);
            defer alloc.free(mux_samples);
            for (accum.items, 0..) |item, k| mux_samples[k] = item.sample;

            const frag_data = try mux.writeFragment(tid, mux_samples);
            errdefer alloc.free(frag_data);

            const seg_idx: u32 = @intCast(segs.items.len);
            const seg_name = try std.fmt.allocPrint(alloc, "{s}_{d:0>4}.m4s", .{ pfx, seg_idx });
            errdefer alloc.free(seg_name);

            const dur_secs = @as(f64, @floatFromInt(dur_ticks)) / @as(f64, @floatFromInt(ts));
            try segs.append(alloc, .{
                .index = seg_idx,
                .filename = seg_name,
                .data = frag_data,
                .start_dts = start_dts,
                .duration_ticks = dur_ticks,
                .duration_secs = dur_secs,
                .sample_count = @intCast(accum.items.len),
            });

            media_bytes.* += frag_data.len;
            total_ticks.* += dur_ticks;

            for (accum.items) |item| alloc.free(item.buf);
            accum.clearRetainingCapacity();
        }
    }.run;

    const MAX_SAMPLE_BYTES: u32 = 32 * 1024 * 1024;
    for (0..sample_count) |si_usize| {
        const si: u32 = @intCast(si_usize);
        const sz = st.getSampleSize(si) orelse return VideoError.TruncatedData;
        if (sz > MAX_SAMPLE_BYTES) return VideoError.InvalidHeader;

        const dts = st.getSampleDts(si);
        const pts = st.getSamplePts(si);
        const dur = getSampleDuration(st, si, fallback_delta);
        const is_key = if (is_video) st.isSyncSample(si) else true;

        // Check whether to cut a new CMAF segment before appending this sample
        if (cur_samples.items.len > 0) {
            const cur_secs = @as(f64, @floatFromInt(cur_dur_ticks)) / @as(f64, @floatFromInt(timescale));
            const cur_end_secs = @as(f64, @floatFromInt(total_dur_ticks + cur_dur_ticks)) / @as(f64, @floatFromInt(timescale));
            var should_cut = false;

            if (cur_mdat_bytes + sz >= std.math.maxInt(u32) - 4096) {
                should_cut = true;
            } else if (align_cut_times) |cuts| {
                if (cut_cursor < cuts.len and cur_end_secs + 0.001 >= cuts[cut_cursor]) {
                    should_cut = true;
                    cut_cursor += 1;
                }
            } else if (is_key and cur_secs + 0.001 >= target_secs) {
                should_cut = true;
            }

            if (should_cut) {
                try flushSegment(
                    allocator,
                    &fmp4,
                    fmp4_track_id,
                    prefix,
                    timescale,
                    &segments,
                    &cur_samples,
                    cur_start_dts,
                    cur_dur_ticks,
                    &total_media_bytes,
                    &total_dur_ticks,
                );
                if (out_cut_times) |ct| {
                    try ct.append(allocator, @as(f64, @floatFromInt(total_dur_ticks)) / @as(f64, @floatFromInt(timescale)));
                }
                cur_dur_ticks = 0;
                cur_mdat_bytes = 8;
            }
        }

        if (cur_samples.items.len == 0) {
            cur_start_dts = dts;
        }

        const sample_buf = try allocator.alloc(u8, sz);
        errdefer allocator.free(sample_buf);
        const read_n = try reader.readSample(track_idx, si, sample_buf);
        if (read_n != sz) return VideoError.TruncatedData;

        const cto_i64: i64 = @as(i64, @intCast(@min(pts, @as(u64, std.math.maxInt(i64))))) -
            @as(i64, @intCast(@min(dts, @as(u64, std.math.maxInt(i64)))));
        const cto: i32 = @intCast(std.math.clamp(cto_i64, std.math.minInt(i32), std.math.maxInt(i32)));

        try cur_samples.append(allocator, .{
            .buf = sample_buf,
            .sample = .{
                .data = sample_buf,
                .duration = dur,
                .pts = @intCast(@min(pts, @as(u64, std.math.maxInt(i64)))),
                .dts = @intCast(@min(dts, @as(u64, std.math.maxInt(i64)))),
                .is_keyframe = is_key,
                .composition_offset = cto,
            },
        });
        cur_dur_ticks +|= dur;
        cur_mdat_bytes +|= sz;
    }

    // Flush trailing segment
    if (cur_samples.items.len > 0) {
        try flushSegment(
            allocator,
            &fmp4,
            fmp4_track_id,
            prefix,
            timescale,
            &segments,
            &cur_samples,
            cur_start_dts,
            cur_dur_ticks,
            &total_media_bytes,
            &total_dur_ticks,
        );
    }

    const total_secs = @as(f64, @floatFromInt(total_dur_ticks)) / @as(f64, @floatFromInt(timescale));
    const min_bw: u64 = if (is_video) 128_000 else 64_000;
    const calc_bw: u64 = if (total_secs > 0.001)
        @intFromFloat(@min(@as(f64, 1_000_000_000.0), @as(f64, @floatFromInt(total_media_bytes * 8)) / total_secs))
    else
        min_bw;
    const bandwidth = @max(min_bw, calc_bw);

    const media_playlist = try buildMediaPlaylist(allocator, init_filename, segments.items);
    errdefer allocator.free(media_playlist);

    return .{
        .allocator = allocator,
        .is_video = is_video,
        .timescale = timescale,
        .width = if (is_video) (if (info.width > 0) info.width else 640) else 0,
        .height = if (is_video) (if (info.height > 0) info.height else 360) else 0,
        .sample_rate = if (!is_video) (if (info.sample_rate > 0) info.sample_rate else timescale) else 0,
        .channels = if (!is_video) (if (info.channels > 0) info.channels else 2) else 0,
        .codecs = codecs,
        .bandwidth = bandwidth,
        .prefix = prefix_owned,
        .init_filename = init_filename,
        .init_segment = init_segment,
        .playlist_filename = playlist_filename,
        .media_playlist = media_playlist,
        .segments = segments,
        .total_duration_secs = total_secs,
    };
}

fn buildMediaPlaylist(allocator: Allocator, init_filename: []const u8, segments: []const CmafSegment) ![]u8 {
    var max_dur: f64 = 1.0;
    for (segments) |seg| {
        if (seg.duration_secs > max_dur) max_dur = seg.duration_secs;
    }
    const target_dur: u32 = @max(1, @as(u32, @intFromFloat(@ceil(max_dur))));

    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    const w = &aw.writer;

    try w.writeAll("#EXTM3U\n");
    try w.writeAll("#EXT-X-VERSION:7\n");
    try w.print("#EXT-X-TARGETDURATION:{d}\n", .{target_dur});
    try w.writeAll("#EXT-X-MEDIA-SEQUENCE:0\n");
    try w.writeAll("#EXT-X-PLAYLIST-TYPE:VOD\n");
    try w.writeAll("#EXT-X-INDEPENDENT-SEGMENTS\n");
    try w.print("#EXT-X-MAP:URI=\"{s}\"\n", .{init_filename});

    for (segments) |seg| {
        try w.print("#EXTINF:{d:.6},\n{s}\n", .{ seg.duration_secs, seg.filename });
    }
    try w.writeAll("#EXT-X-ENDLIST\n");
    return allocator.dupe(u8, aw.written());
}

fn buildMasterPlaylist(allocator: Allocator, video_track: ?*const CmafTrackPackage, audio_track: ?*const CmafTrackPackage) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    const w = &aw.writer;

    try w.writeAll("#EXTM3U\n");
    try w.writeAll("#EXT-X-VERSION:7\n");
    try w.writeAll("#EXT-X-INDEPENDENT-SEGMENTS\n");

    if (video_track) |vt| {
        if (audio_track) |at| {
            try w.print(
                "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Default\",DEFAULT=YES,AUTOSELECT=YES,URI=\"{s}\"\n",
                .{at.playlist_filename},
            );
            try w.print(
                "#EXT-X-STREAM-INF:BANDWIDTH={d},RESOLUTION={d}x{d},CODECS=\"{s},{s}\",AUDIO=\"audio\"\n{s}\n",
                .{ vt.bandwidth + at.bandwidth, vt.width, vt.height, vt.codecs, at.codecs, vt.playlist_filename },
            );
        } else {
            try w.print(
                "#EXT-X-STREAM-INF:BANDWIDTH={d},RESOLUTION={d}x{d},CODECS=\"{s}\"\n{s}\n",
                .{ vt.bandwidth, vt.width, vt.height, vt.codecs, vt.playlist_filename },
            );
        }
    } else if (audio_track) |at| {
        try w.print(
            "#EXT-X-STREAM-INF:BANDWIDTH={d},CODECS=\"{s}\"\n{s}\n",
            .{ at.bandwidth, at.codecs, at.playlist_filename },
        );
    }

    return allocator.dupe(u8, aw.written());
}

fn buildDashMpd(
    allocator: Allocator,
    video_track: ?*const CmafTrackPackage,
    audio_track: ?*const CmafTrackPackage,
    total_duration_secs: f64,
) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    const w = &aw.writer;

    try w.writeAll("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    try w.print(
        "<MPD xmlns=\"urn:mpeg:dash:schema:mpd:2011\" type=\"static\" mediaPresentationDuration=\"PT{d:.3}S\" minBufferTime=\"PT2.000S\" profiles=\"urn:mpeg:dash:profile:isoff-live:2011\">\n",
        .{total_duration_secs},
    );
    try w.writeAll("  <Period id=\"0\" start=\"PT0S\">\n");

    var as_id: u32 = 1;
    if (video_track) |vt| {
        try w.print(
            "    <AdaptationSet id=\"{d}\" contentType=\"video\" mimeType=\"video/mp4\" codecs=\"{s}\" segmentAlignment=\"true\">\n",
            .{ as_id, vt.codecs },
        );
        try w.print(
            "      <SegmentTemplate timescale=\"{d}\" initialization=\"{s}\" media=\"{s}_$Number%04d$.m4s\" startNumber=\"0\">\n",
            .{ vt.timescale, vt.init_filename, vt.prefix },
        );
        try w.writeAll("        <SegmentTimeline>\n");
        for (vt.segments.items) |seg| {
            try w.print("          <S t=\"{d}\" d=\"{d}\"/>\n", .{ seg.start_dts, seg.duration_ticks });
        }
        try w.writeAll("        </SegmentTimeline>\n");
        try w.writeAll("      </SegmentTemplate>\n");
        try w.print(
            "      <Representation id=\"v0\" bandwidth=\"{d}\" width=\"{d}\" height=\"{d}\" codecs=\"{s}\"/>\n",
            .{ vt.bandwidth, vt.width, vt.height, vt.codecs },
        );
        try w.writeAll("    </AdaptationSet>\n");
        as_id += 1;
    }

    if (audio_track) |at| {
        try w.print(
            "    <AdaptationSet id=\"{d}\" contentType=\"audio\" mimeType=\"audio/mp4\" codecs=\"{s}\" segmentAlignment=\"true\">\n",
            .{ as_id, at.codecs },
        );
        try w.print(
            "      <SegmentTemplate timescale=\"{d}\" initialization=\"{s}\" media=\"{s}_$Number%04d$.m4s\" startNumber=\"0\">\n",
            .{ at.timescale, at.init_filename, at.prefix },
        );
        try w.writeAll("        <SegmentTimeline>\n");
        for (at.segments.items) |seg| {
            try w.print("          <S t=\"{d}\" d=\"{d}\"/>\n", .{ seg.start_dts, seg.duration_ticks });
        }
        try w.writeAll("        </SegmentTimeline>\n");
        try w.writeAll("      </SegmentTemplate>\n");
        try w.print(
            "      <Representation id=\"a0\" bandwidth=\"{d}\" audioSamplingRate=\"{d}\" codecs=\"{s}\"/>\n",
            .{ at.bandwidth, at.sample_rate, at.codecs },
        );
        try w.writeAll("    </AdaptationSet>\n");
    }

    try w.writeAll("  </Period>\n");
    try w.writeAll("</MPD>\n");
    return allocator.dupe(u8, aw.written());
}

// ============================================================================
// Tests
// ============================================================================

test "CMAF segmenter packages dual-track MP4 into valid HLS v7, DASH MPD, and parseable fMP4 segments" {
    const allocator = std.testing.allocator;

    // Build a 2-second H.264 + AAC MP4 with 2 GOPs (30 fps = 60 video frames, keyframes at 0 and 30)
    var mux = mp4_muxer.Mp4Muxer.init(allocator);
    defer mux.deinit();

    const sps = [_]u8{ 0x67, 0x42, 0x00, 0x1E, 0x9A, 0x74, 0x05, 0x01, 0xED, 0x80 };
    const pps = [_]u8{ 0x68, 0xCE, 0x3C, 0x80 };
    const avcc = [_]u8{ 1, 0x42, 0x00, 0x1E, 0xFF, 0xE1, 0x00, @intCast(sps.len) } ++ sps ++ [_]u8{ 1, 0x00, @intCast(pps.len) } ++ pps;

    const vt = try mux.addVideoTrack(.{
        .width = 1280,
        .height = 720,
        .codec = .h264,
        .timescale = 90_000,
        .codec_config = &avcc,
    });
    const at = try mux.addAudioTrack(.{
        .sample_rate = 48_000,
        .channels = 2,
        .codec = .aac,
        .codec_config = &.{ 0x11, 0x90 },
    });

    for (0..60) |fi| {
        const is_key = (fi == 0 or fi == 30);
        const payload = [_]u8{ 0x00, 0x00, 0x00, 0x04, if (is_key) 0x65 else 0x41, 0x88, @intCast(fi), 0x21 };
        const ts: i64 = @intCast(fi * 3000);
        try mux.writeSample(vt, .{
            .data = &payload,
            .duration = 3000,
            .pts = ts,
            .dts = ts,
            .is_keyframe = is_key,
            .composition_offset = 0,
        });
    }
    // ~2 seconds of 48kHz AAC (94 frames * 1024 = 96256 samples)
    for (0..94) |ai| {
        const aac_pkt = [_]u8{ 0x21, 0x10, @intCast(ai & 0xFF), 0x05 };
        const ts: i64 = @intCast(ai * 1024);
        try mux.writeSample(at, .{
            .data = &aac_pkt,
            .duration = 1024,
            .pts = ts,
            .dts = ts,
            .is_keyframe = true,
            .composition_offset = 0,
        });
    }

    const mp4_in = try mux.finalize();
    defer allocator.free(mp4_in);

    var pkg = try segmentMemory(allocator, mp4_in, .{ .target_duration_secs = 1.0 });
    defer pkg.deinit();

    const vpkg = pkg.video_track.?;
    const apkg = pkg.audio_track.?;
    try std.testing.expectEqual(@as(usize, 2), vpkg.segments.items.len);
    try std.testing.expectEqual(@as(usize, 2), apkg.segments.items.len);
    try std.testing.expectEqualStrings("avc1.42001e", vpkg.codecs);
    try std.testing.expectEqualStrings("mp4a.40.2", apkg.codecs);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), vpkg.segments.items[0].duration_secs, 0.01);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), vpkg.segments.items[1].duration_secs, 0.01);

    // Verify HLS master + media playlists parse back via HlsPlaylist
    var master_pl = hls.Playlist.init(allocator);
    defer master_pl.deinit();
    try master_pl.parse(pkg.master_playlist);
    try std.testing.expectEqual(hls.PlaylistType.master, master_pl.playlist_type);
    try std.testing.expectEqual(@as(u8, 7), master_pl.version);
    try std.testing.expectEqual(@as(usize, 1), master_pl.variants.items.len);
    try std.testing.expectEqual(@as(usize, 1), master_pl.renditions.items.len);
    try std.testing.expectEqual(@as(u32, 1280), master_pl.variants.items[0].resolution.?.width);

    var video_pl = hls.Playlist.init(allocator);
    defer video_pl.deinit();
    try video_pl.parse(vpkg.media_playlist);
    try std.testing.expectEqual(hls.PlaylistType.media, video_pl.playlist_type);
    try std.testing.expect(video_pl.end_list);
    try std.testing.expectEqualStrings("video_init.mp4", video_pl.init_map_uri.?);
    try std.testing.expectEqual(@as(usize, 2), video_pl.segments.items.len);
    try std.testing.expectEqualStrings("video_0000.m4s", video_pl.segments.items[0].uri);
    try std.testing.expectEqualStrings("video_0001.m4s", video_pl.segments.items[1].uri);

    // Verify DASH MPD parses back via dash.Manifest
    try std.testing.expect(dash.isDash(pkg.dash_mpd));
    var mpd = dash.Manifest.init(allocator);
    defer mpd.deinit();
    try mpd.parse(pkg.dash_mpd);
    try std.testing.expectEqual(dash.ManifestType.static, mpd.manifest_type);
    try std.testing.expectEqual(@as(usize, 1), mpd.periods.items.len);
    try std.testing.expectEqual(@as(usize, 2), mpd.periods.items[0].adaptation_sets.items.len);

    const v_as = mpd.periods.items[0].adaptation_sets.items[0];
    try std.testing.expectEqual(dash.AdaptationSet.ContentType.video, v_as.content_type.?);
    try std.testing.expectEqualStrings("video_init.mp4", v_as.segment_template.?.initialization.?);
    try std.testing.expectEqual(@as(usize, 2), v_as.segment_template.?.timeline.items.len);

    // Concatenate video init + both .m4s segments and verify Mp4Reader decodes all 60 samples bit-exact!
    var v_concat: std.ArrayList(u8) = .empty;
    defer v_concat.deinit(allocator);
    try v_concat.appendSlice(allocator, vpkg.init_segment);
    for (vpkg.segments.items) |seg| try v_concat.appendSlice(allocator, seg.data);

    var v_buf_src = source_mod.BufferSource.init(v_concat.items);
    var v_src = v_buf_src.source();
    var v_reader = mp4.Mp4Reader.init(allocator, &v_src);
    defer v_reader.deinit();
    try v_reader.parse();
    try std.testing.expectEqual(@as(usize, 1), v_reader.getTrackCount());
    const parsed_vt = v_reader.getTrack(0).?;
    try std.testing.expectEqual(@as(u32, 60), parsed_vt.sample_table.total_samples);
    try std.testing.expect(parsed_vt.sample_table.isSyncSample(0));
    try std.testing.expect(parsed_vt.sample_table.isSyncSample(30));

    var sbuf: [16]u8 = undefined;
    const n30 = try v_reader.readSample(0, 30, &sbuf);
    try std.testing.expectEqual(@as(usize, 8), n30);
    try std.testing.expectEqual(@as(u8, 0x65), sbuf[4]);
    try std.testing.expectEqual(@as(u8, 30), sbuf[6]);
}

test "CMAF segmenter accepts MPEG-TS input and writes complete package to disk" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    // Build MP4 -> remux to MPEG-TS -> segment MPEG-TS to disk
    var mux = mp4_muxer.Mp4Muxer.init(allocator);
    defer mux.deinit();
    const sps = [_]u8{ 0x67, 0x42, 0x00, 0x1E, 0x9A, 0x74, 0x05, 0x01, 0xED, 0x80 };
    const pps = [_]u8{ 0x68, 0xCE, 0x3C, 0x80 };
    const avcc = [_]u8{ 1, 0x42, 0x00, 0x1E, 0xFF, 0xE1, 0x00, @intCast(sps.len) } ++ sps ++ [_]u8{ 1, 0x00, @intCast(pps.len) } ++ pps;
    const vt = try mux.addVideoTrack(.{ .width = 640, .height = 360, .codec = .h264, .timescale = 90_000, .codec_config = &avcc });
    for (0..10) |fi| {
        const payload = [_]u8{ 0x00, 0x00, 0x00, 0x04, if (fi == 0 or fi == 5) 0x65 else 0x41, 0x88, @intCast(fi), 0x01 };
        try mux.writeSample(vt, .{
            .data = &payload,
            .duration = 9000,
            .pts = @intCast(fi * 9000),
            .dts = @intCast(fi * 9000),
            .is_keyframe = (fi == 0 or fi == 5),
            .composition_offset = 0,
        });
    }
    const mp4_in = try mux.finalize();
    defer allocator.free(mp4_in);

    const ts_in = try remux.remuxMemory(allocator, mp4_in, .ts, .{});
    defer allocator.free(ts_in);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(root);
    const ts_path = try std.fs.path.join(allocator, &.{ root, "in.ts" });
    defer allocator.free(ts_path);
    const out_dir = try std.fs.path.join(allocator, &.{ root, "cmaf_out" });
    defer allocator.free(out_dir);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = ts_path, .data = ts_in });

    const summary = try segmentFileToDirWithIo(allocator, io, ts_path, out_dir, .{ .target_duration_secs = 0.5 });
    try std.testing.expect(summary.video_segments >= 1);
    try std.testing.expect(summary.total_bytes > 200);

    const mpd_path = try std.fs.path.join(allocator, &.{ out_dir, "manifest.mpd" });
    defer allocator.free(mpd_path);
    const mpd_bytes = try std.Io.Dir.cwd().readFileAlloc(io, mpd_path, allocator, .limited(65536));
    defer allocator.free(mpd_bytes);
    try std.testing.expect(dash.isDash(mpd_bytes));

    const master_path = try std.fs.path.join(allocator, &.{ out_dir, "master.m3u8" });
    defer allocator.free(master_path);
    const master_bytes = try std.Io.Dir.cwd().readFileAlloc(io, master_path, allocator, .limited(65536));
    defer allocator.free(master_bytes);
    try std.testing.expect(hls.isHls(master_bytes));
}
