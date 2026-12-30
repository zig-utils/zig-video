const std = @import("std");
const video = @import("video");

fn writeProbeLine(writer: anytype, info: video.ProbeInfo) !void {
    try writer.print("format={s} width={d} height={d} fps={d}/{d} video_tracks={d} audio_tracks={d} subtitle_tracks={d} sample_rate={d} channels={d} duration_us={d}\n", .{
        @tagName(info.format),
        info.width,
        info.height,
        info.fps_num,
        info.fps_den,
        info.video_tracks,
        info.audio_tracks,
        info.subtitle_tracks,
        info.sample_rate,
        info.audio_channels,
        info.duration_us,
    });
}

fn writeProbeJson(writer: anytype, info: video.ProbeInfo) !void {
    try writer.print(
        "{{\"format\":\"{s}\",\"width\":{d},\"height\":{d},\"fps_num\":{d},\"fps_den\":{d},\"video_tracks\":{d},\"audio_tracks\":{d},\"subtitle_tracks\":{d},\"sample_rate\":{d},\"audio_channels\":{d},\"duration_us\":{d}}}\n",
        .{
            @tagName(info.format),
            info.width,
            info.height,
            info.fps_num,
            info.fps_den,
            info.video_tracks,
            info.audio_tracks,
            info.subtitle_tracks,
            info.sample_rate,
            info.audio_channels,
            info.duration_us,
        },
    );
}

fn writeFormatsList(writer: anytype) !void {
    for (std.enums.values(video.DetectedFormat)) |fmt| {
        if (fmt != .unknown) {
            try writer.print("{s}\n", .{@tagName(fmt)});
        }
    }
}

fn subtitleFormatFromArg(name: []const u8) ?video.subtitle_convert.SubtitleFormat {
    const clean = if (name.len > 0 and name[0] == '.') name[1..] else name;
    if (std.ascii.eqlIgnoreCase(clean, "srt")) return .srt;
    if (std.ascii.eqlIgnoreCase(clean, "vtt") or std.ascii.eqlIgnoreCase(clean, "webvtt")) return .vtt;
    if (std.ascii.eqlIgnoreCase(clean, "ass") or std.ascii.eqlIgnoreCase(clean, "ssa")) return .ass;
    if (std.ascii.eqlIgnoreCase(clean, "ttml") or std.ascii.eqlIgnoreCase(clean, "xml")) return .ttml;
    return null;
}

fn runSubconvert(allocator: std.mem.Allocator, io: std.Io, in_path: []const u8, out_path: []const u8, format_override: ?[]const u8) !usize {
    const target = if (format_override) |fmt|
        subtitleFormatFromArg(fmt) orelse return error.UnsupportedFormat
    else
        subtitleFormatFromArg(std.fs.path.extension(out_path)) orelse return error.UnsupportedFormat;

    const input = try std.Io.Dir.cwd().readFileAlloc(io, in_path, allocator, .limited(32 * 1024 * 1024));
    defer allocator.free(input);

    const converted = try video.convertSubtitle(input, target, allocator);
    defer allocator.free(converted);

    const out_file = try std.Io.Dir.cwd().createFile(io, out_path, .{});
    defer out_file.close(io);
    try out_file.writePositionalAll(io, converted, 0);
    return converted.len;
}

const DecodedRgbFrame = struct {
    width: u32,
    height: u32,
    rgb: []u8,
};

fn freeDecodedFrames(allocator: std.mem.Allocator, frames: *std.ArrayList(DecodedRgbFrame)) void {
    for (frames.items) |f| allocator.free(f.rgb);
    frames.deinit(allocator);
}

fn decodeFramesRgb24(allocator: std.mem.Allocator, bytes: []const u8, max_frames: usize) !std.ArrayList(DecodedRgbFrame) {
    var out: std.ArrayList(DecodedRgbFrame) = .empty;
    errdefer freeDecodedFrames(allocator, &out);

    if (video.isPng(bytes)) {
        var dec = try video.decodePng(allocator, bytes);
        defer dec.deinit();
        const rgb = try dec.toRgb24(allocator);
        errdefer allocator.free(rgb);
        try out.append(allocator, .{ .width = dec.width, .height = dec.height, .rgb = rgb });
        return out;
    }

    const fmt = video.probe.detectFormat(bytes);
    switch (fmt) {
        .mjpeg => {
            var dec = video.MjpegDecoder.init(allocator);
            const rgb = try dec.decodeFrame(bytes);
            errdefer allocator.free(rgb);
            const fi = dec.frame_info orelse return error.InvalidFormat;
            try out.append(allocator, .{ .width = fi.width, .height = fi.height, .rgb = rgb });
        },
        .gif => {
            var reader = try video.GifReader.init(allocator, bytes);
            defer reader.deinit();
            try reader.readFrames();
            const w: u32 = reader.header.width;
            const h: u32 = reader.header.height;
            if (w == 0 or h == 0) return error.InvalidDimensions;
            const frame_bytes = try std.math.mul(usize, try std.math.mul(usize, w, h), 3);
            const canvas = try allocator.alloc(u8, frame_bytes);
            defer allocator.free(canvas);
            @memset(canvas, 0);

            const limit = @min(reader.frames.items.len, max_frames);
            for (0..limit) |idx| {
                try reader.renderFrameRgb24(idx, canvas);
                const rgb = try allocator.dupe(u8, canvas);
                errdefer allocator.free(rgb);
                try out.append(allocator, .{ .width = w, .height = h, .rgb = rgb });
            }
        },
        .avi => {
            var reader = try video.AviReader.init(allocator, bytes);
            defer reader.deinit();
            var pkts = try reader.readPackets(allocator);
            defer pkts.deinit(allocator);
            var dec = video.MjpegDecoder.init(allocator);
            for (pkts.items) |pkt| {
                if (out.items.len >= max_frames) break;
                if (pkt.kind != .video or !video.mjpeg.isJpeg(pkt.data)) continue;
                const rgb = try dec.decodeFrame(pkt.data);
                errdefer allocator.free(rgb);
                const fi = dec.frame_info orelse {
                    allocator.free(rgb);
                    continue;
                };
                try out.append(allocator, .{ .width = fi.width, .height = fi.height, .rgb = rgb });
            }
        },
        else => return error.UnsupportedFormat,
    }
    return out;
}

fn rgb24ToYuv420pPacked(allocator: std.mem.Allocator, rgb: []const u8, width: u32, height: u32) ![]u8 {
    if (width == 0 or height == 0) return error.InvalidDimensions;
    const pixels = try std.math.mul(usize, width, height);
    const chroma_pixels = pixels / 4;
    const total = try std.math.add(usize, pixels, chroma_pixels * 2);
    const yuv = try allocator.alloc(u8, total);
    errdefer allocator.free(yuv);

    const conv = video.yuv_rgb.Conversion.init(.bt709, .limited);
    const y_plane = yuv[0..pixels];
    const u_plane = yuv[pixels .. pixels + chroma_pixels];
    const v_plane = yuv[pixels + chroma_pixels .. total];

    if (((width | height) & 1) == 0) {
        try video.yuv_rgb.encode420(
            rgb,
            width,
            height,
            width * 3,
            .{ y_plane, u_plane, v_plane },
            .{ width, width / 2, width / 2 },
            conv,
        );
        return yuv;
    }

    // Odd-dimension fallback
    const w: usize = width;
    const h: usize = height;
    for (0..h) |y| {
        for (0..w) |x| {
            const o = (y * w + x) * 3;
            y_plane[y * w + x] = conv.luma(rgb[o], rgb[o + 1], rgb[o + 2]);
        }
    }
    const cw = w / 2;
    const ch = h / 2;
    var ci: usize = 0;
    for (0..ch) |cy| {
        for (0..cw) |cx| {
            if (ci >= chroma_pixels) break;
            const o = ((cy * 2) * w + (cx * 2)) * 3;
            const yuv_px = conv.toYuv(rgb[o], rgb[o + 1], rgb[o + 2]);
            u_plane[ci] = yuv_px[1];
            v_plane[ci] = yuv_px[2];
            ci += 1;
        }
    }
    while (ci < chroma_pixels) : (ci += 1) {
        u_plane[ci] = 128;
        v_plane[ci] = 128;
    }
    return yuv;
}

const QualitySummary = struct {
    width: u32,
    height: u32,
    psnr: video.PsnrResult,
    ssim: video.SsimResult,
};

fn runQualityCompare(allocator: std.mem.Allocator, io: std.Io, ref_path: []const u8, dist_path: []const u8) !QualitySummary {
    const ref_bytes = try std.Io.Dir.cwd().readFileAlloc(io, ref_path, allocator, .limited(128 * 1024 * 1024));
    defer allocator.free(ref_bytes);
    const dist_bytes = try std.Io.Dir.cwd().readFileAlloc(io, dist_path, allocator, .limited(128 * 1024 * 1024));
    defer allocator.free(dist_bytes);

    var ref_frames = try decodeFramesRgb24(allocator, ref_bytes, 1);
    defer freeDecodedFrames(allocator, &ref_frames);
    var dist_frames = try decodeFramesRgb24(allocator, dist_bytes, 1);
    defer freeDecodedFrames(allocator, &dist_frames);
    if (ref_frames.items.len == 0 or dist_frames.items.len == 0) return error.NoFrames;

    const rf = ref_frames.items[0];
    const df = dist_frames.items[0];
    if (rf.width != df.width or rf.height != df.height) return error.DimensionMismatch;

    const ref_yuv = try rgb24ToYuv420pPacked(allocator, rf.rgb, rf.width, rf.height);
    defer allocator.free(ref_yuv);
    const dist_yuv = try rgb24ToYuv420pPacked(allocator, df.rgb, df.width, df.height);
    defer allocator.free(dist_yuv);

    const psnr = try video.calculatePsnr(ref_yuv, dist_yuv, rf.width, rf.height, 8);
    const ssim = try video.calculateSsim(ref_yuv, dist_yuv, rf.width, rf.height, allocator);
    return .{ .width = rf.width, .height = rf.height, .psnr = psnr, .ssim = ssim };
}

fn writeJsonFloat(writer: anytype, v: f64) !void {
    if (std.math.isFinite(v)) {
        try writer.print("{d:.4}", .{v});
    } else {
        try writer.writeAll("null");
    }
}

const DetectSummary = struct {
    frame_count: usize,
    black_frames: std.ArrayList(usize),
    scene_cuts: std.ArrayList(usize),

    fn deinit(self: *DetectSummary, allocator: std.mem.Allocator) void {
        self.black_frames.deinit(allocator);
        self.scene_cuts.deinit(allocator);
    }
};

fn runContentDetect(
    allocator: std.mem.Allocator,
    io: std.Io,
    in_path: []const u8,
    check_black: bool,
    check_scenecut: bool,
    black_threshold: f32,
    scenecut_threshold: f32,
) !DetectSummary {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, in_path, allocator, .limited(256 * 1024 * 1024));
    defer allocator.free(bytes);

    var frames = try decodeFramesRgb24(allocator, bytes, 10_000);
    defer freeDecodedFrames(allocator, &frames);

    var summary = DetectSummary{
        .frame_count = frames.items.len,
        .black_frames = .empty,
        .scene_cuts = .empty,
    };
    errdefer summary.deinit(allocator);

    var sc = video.ScenecutDetector.init(allocator, .{
        .threshold = scenecut_threshold,
        .min_scene_length_frames = 1,
        .adaptive_threshold = false,
    });
    defer sc.deinit();

    const conv = video.yuv_rgb.Conversion.init(.bt709, .full);
    for (frames.items, 0..) |f, idx| {
        const pixels = try std.math.mul(usize, f.width, f.height);
        const luma = try allocator.alloc(u8, pixels);
        defer allocator.free(luma);
        for (0..pixels) |p| {
            luma[p] = conv.luma(f.rgb[p * 3], f.rgb[p * 3 + 1], f.rgb[p * 3 + 2]);
        }

        if (check_black) {
            const bf = video.detectBlackFrame(luma, f.width, f.height, .{ .threshold = black_threshold });
            if (bf.is_black) try summary.black_frames.append(allocator, idx);
        }
        if (check_scenecut) {
            if (try sc.processFrame(luma, f.width, f.height)) |_| {
                try summary.scene_cuts.append(allocator, idx);
            }
        }
    }
    return summary;
}

fn parseHdrTransferArg(name: []const u8) ?video.HdrTransfer {
    if (std.ascii.eqlIgnoreCase(name, "pq") or std.ascii.eqlIgnoreCase(name, "st2084")) return .pq;
    if (std.ascii.eqlIgnoreCase(name, "hlg")) return .hlg;
    if (std.ascii.eqlIgnoreCase(name, "linear")) return .linear;
    return null;
}

fn parseColorGamutArg(name: []const u8) ?video.ColorGamut {
    if (std.ascii.eqlIgnoreCase(name, "bt2020") or std.ascii.eqlIgnoreCase(name, "2020")) return .bt2020;
    if (std.ascii.eqlIgnoreCase(name, "p3") or std.ascii.eqlIgnoreCase(name, "dci-p3") or std.ascii.eqlIgnoreCase(name, "dcip3")) return .dci_p3;
    if (std.ascii.eqlIgnoreCase(name, "bt709") or std.ascii.eqlIgnoreCase(name, "709") or std.ascii.eqlIgnoreCase(name, "srgb")) return .bt709;
    return null;
}

fn parseToneMapOpArg(name: []const u8) ?video.ToneMapOperator {
    if (std.ascii.eqlIgnoreCase(name, "bt2390")) return .bt2390;
    if (std.ascii.eqlIgnoreCase(name, "aces")) return .aces;
    if (std.ascii.eqlIgnoreCase(name, "hable")) return .hable;
    if (std.ascii.eqlIgnoreCase(name, "reinhard")) return .reinhard;
    if (std.ascii.eqlIgnoreCase(name, "mobius")) return .mobius;
    return null;
}

fn runToneMap(
    allocator: std.mem.Allocator,
    io: std.Io,
    in_path: []const u8,
    out_path: []const u8,
    cfg: video.ToneMapConfig,
    quality: u8,
) !struct { width: u32, height: u32, bytes: usize } {
    const input = try std.Io.Dir.cwd().readFileAlloc(io, in_path, allocator, .limited(256 * 1024 * 1024));
    defer allocator.free(input);

    const tm = video.ToneMapper.init(cfg);
    var width: u32 = 0;
    var height: u32 = 0;
    var rgba: ?[]u8 = null;
    defer if (rgba) |buf| allocator.free(buf);
    var rgb: ?[]u8 = null;
    defer if (rgb) |buf| allocator.free(buf);

    if (video.isPng(input)) {
        var dec = try video.decodePng(allocator, input);
        defer dec.deinit();
        width = dec.width;
        height = dec.height;
        const buf = try dec.toRgba32(allocator);
        rgba = buf;
        try tm.toneMapRgba8(buf, buf, width, height);
    } else {
        var frames = try decodeFramesRgb24(allocator, input, 1);
        defer freeDecodedFrames(allocator, &frames);
        if (frames.items.len == 0) return error.InvalidFormat;
        width = frames.items[0].width;
        height = frames.items[0].height;
        const buf = try allocator.dupe(u8, frames.items[0].rgb);
        rgb = buf;
        try tm.toneMapRgb24(buf, buf, width, height);
    }

    const ext = std.fs.path.extension(out_path);
    const encoded: []u8 = if (std.ascii.eqlIgnoreCase(ext, ".jpg") or std.ascii.eqlIgnoreCase(ext, ".jpeg")) blk: {
        const rgb_slice: []u8 = if (rgb) |buf| buf else inner: {
            const px = try std.math.mul(usize, width, height);
            const tmp_rgb = try allocator.alloc(u8, try std.math.mul(usize, px, 3));
            const src_rgba = rgba.?;
            for (0..px) |p| {
                tmp_rgb[p * 3] = src_rgba[p * 4];
                tmp_rgb[p * 3 + 1] = src_rgba[p * 4 + 1];
                tmp_rgb[p * 3 + 2] = src_rgba[p * 4 + 2];
            }
            rgb = tmp_rgb;
            break :inner tmp_rgb;
        };
        if (width > std.math.maxInt(u16) or height > std.math.maxInt(u16)) return error.DimensionsTooLarge;
        const enc = video.MjpegEncoder.init(allocator, .{ .quality = quality, .chroma_subsampling = .yuv420 });
        break :blk try enc.encodeRgb24(rgb_slice, @intCast(width), @intCast(height));
    } else if (rgba) |buf|
        try video.encodePngRgba32(allocator, buf, width, height)
    else
        try video.encodePngRgb24(allocator, rgb.?, width, height);
    defer allocator.free(encoded);

    const out_file = try std.Io.Dir.cwd().createFile(io, out_path, .{});
    defer out_file.close(io);
    try out_file.writePositionalAll(io, encoded, 0);
    return .{ .width = width, .height = height, .bytes = encoded.len };
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var stdout_buf: [4096]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(io, &stdout_buf);
    const out = &stdout_w.interface;

    if (args.len < 2 or std.mem.eql(u8, args[1], "-h") or std.mem.eql(u8, args[1], "--help")) {
        try out.print(
            "zig-video {f} (cpu: {s})\nUsage:\n  zig-video probe [--json] <file>\n  zig-video remux <input> <output>\n  zig-video segment <input> <output_dir> [--duration <sec>]\n  zig-video transcode <input> <output> [--width W] [--height H]\n  zig-video thumb <input> <output.png|jpg|bmp> [--width W] [--height H] [--count N] [--grid COLS] [--quality Q]\n  zig-video tonemap <input.png|jpg|gif> <output.png|jpg> [--transfer pq|hlg|linear] [--gamut bt2020|p3|bt709] [--op bt2390|aces|hable|reinhard|mobius] [--source-peak N] [--target-peak N] [--quality Q]\n  zig-video quality <ref.png|jpg|gif> <dist.png|jpg|gif> [--json]\n  zig-video detect <input.gif|avi|png|jpg> [--black] [--scenecut] [--threshold F] [--json]\n  zig-video audio <input.wav|flac> [output.flac|wav] [--gain-db dB] [--normalize-db dBFS] [--lufs-target LUFS] [--resample Hz] [--channels 1|2] [--measure]\n  zig-video subconvert <input> <output> [--format srt|vtt|ass|ttml]\n  zig-video formats\n  zig-video version\n",
            .{ video.version, @tagName(video.cpu.detect()) },
        );
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "version") or std.mem.eql(u8, args[1], "--version") or std.mem.eql(u8, args[1], "-V")) {
        try out.print("zig-video {f} (cpu: {s})\n", .{ video.version, @tagName(video.cpu.detect()) });
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "formats")) {
        try writeFormatsList(out);
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "probe")) {
        var json_mode = false;
        var file_path: ?[]const u8 = null;
        for (args[2..]) |arg| {
            if (std.mem.eql(u8, arg, "--json") or std.mem.eql(u8, arg, "-j")) {
                json_mode = true;
            } else if (file_path == null) {
                file_path = arg;
            }
        }
        const path = file_path orelse {
            try out.writeAll("zig-video probe: missing file path\n");
            try out.flush();
            std.process.exit(2);
        };
        const info = try video.probe.probeFileWithIo(gpa, io, path);
        if (json_mode) {
            try writeProbeJson(out, info);
        } else {
            try writeProbeLine(out, info);
        }
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "remux")) {
        if (args.len < 4) {
            try out.writeAll("zig-video remux: usage: zig-video remux <input> <output>\n");
            try out.flush();
            std.process.exit(2);
        }
        try video.remuxFileWithIo(gpa, io, args[2], args[3], null, .{});
        try out.print("remuxed {s} -> {s}\n", .{ args[2], args[3] });
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "segment")) {
        if (args.len < 4) {
            try out.writeAll("zig-video segment: usage: zig-video segment <input> <output_dir> [--duration <sec>]\n");
            try out.flush();
            std.process.exit(2);
        }
        var target_dur: f64 = 4.0;
        var idx: usize = 4;
        while (idx + 1 < args.len) : (idx += 1) {
            if (std.mem.eql(u8, args[idx], "--duration") or std.mem.eql(u8, args[idx], "-d")) {
                target_dur = try std.fmt.parseFloat(f64, args[idx + 1]);
                idx += 1;
            }
        }
        const summary = try video.segmentFileToDirWithIo(gpa, io, args[2], args[3], .{
            .target_duration_secs = target_dur,
        });
        try out.print("segmented {s} -> {s} (video_segs={d}, audio_segs={d}, duration={d:.2}s, {d} bytes)\n", .{
            args[2],
            args[3],
            summary.video_segments,
            summary.audio_segments,
            summary.total_duration_secs,
            summary.total_bytes,
        });
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "audio")) {
        var in_path: ?[]const u8 = null;
        var out_path: ?[]const u8 = null;
        var gain_db: ?f32 = null;
        var norm_db: ?f32 = null;
        var lufs_target: ?f64 = null;
        var resample_hz: ?u32 = null;
        var target_ch: ?u8 = null;
        var measure_only = false;

        var idx: usize = 2;
        while (idx < args.len) : (idx += 1) {
            const arg = args[idx];
            if (std.mem.eql(u8, arg, "--measure") or std.mem.eql(u8, arg, "--lufs")) {
                measure_only = true;
            } else if ((std.mem.eql(u8, arg, "--gain-db") or std.mem.eql(u8, arg, "--gain")) and idx + 1 < args.len) {
                gain_db = try std.fmt.parseFloat(f32, args[idx + 1]);
                idx += 1;
            } else if (std.mem.eql(u8, arg, "--normalize-db") and idx + 1 < args.len) {
                norm_db = try std.fmt.parseFloat(f32, args[idx + 1]);
                idx += 1;
            } else if (std.mem.eql(u8, arg, "--lufs-target") and idx + 1 < args.len) {
                lufs_target = try std.fmt.parseFloat(f64, args[idx + 1]);
                idx += 1;
            } else if (std.mem.eql(u8, arg, "--resample") and idx + 1 < args.len) {
                resample_hz = try std.fmt.parseInt(u32, args[idx + 1], 10);
                idx += 1;
            } else if (std.mem.eql(u8, arg, "--channels") and idx + 1 < args.len) {
                target_ch = try std.fmt.parseInt(u8, args[idx + 1], 10);
                idx += 1;
            } else if (in_path == null) {
                in_path = arg;
            } else if (out_path == null) {
                out_path = arg;
            }
        }

        const src_path = in_path orelse {
            try out.writeAll("zig-video audio: usage: zig-video audio <input.wav|flac> [output.flac|wav] [--gain-db dB] [--normalize-db dBFS] [--lufs-target LUFS] [--resample Hz] [--channels 1|2] [--measure]\n");
            try out.flush();
            std.process.exit(2);
        };

        var audio = try video.Audio.loadWithIo(gpa, io, src_path);
        defer audio.deinit();

        if (target_ch) |ch| try audio.remixChannels(ch);
        if (resample_hz) |hz| try audio.resample(hz, .medium);
        if (gain_db) |db| try audio.applyGainDb(db);
        if (norm_db) |db| try audio.normalizePeakDb(db);
        if (lufs_target) |lufs| try audio.normalizeLufs(lufs);

        if (measure_only or out_path == null) {
            const res = try audio.measureLoudness();
            try out.print(
                "audio {s}: rate={d}Hz ch={d} samples={d} integrated={d:.2}LUFS short_term={d:.2}LUFS momentary={d:.2}LUFS lra={d:.2}LU true_peak={d:.2}dBTP sample_peak={d:.2}dBFS\n",
                .{
                    src_path,
                    audio.sample_rate,
                    audio.channels,
                    audio.totalSamples(),
                    res.integrated_lufs,
                    res.short_term_lufs,
                    res.momentary_lufs,
                    res.loudness_range,
                    res.true_peak_db,
                    res.sample_peak_db,
                },
            );
        }

        if (out_path) |dst_path| {
            try audio.saveWithIo(io, dst_path);
            try out.print("converted audio {s} -> {s} ({d} Hz, {d} ch, {d} samples)\n", .{
                src_path,
                dst_path,
                audio.sample_rate,
                audio.channels,
                audio.totalSamples(),
            });
        }
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "subconvert")) {
        if (args.len < 4) {
            try out.writeAll("zig-video subconvert: usage: zig-video subconvert <input> <output> [--format srt|vtt|ass|ttml]\n");
            try out.flush();
            std.process.exit(2);
        }
        var fmt_override: ?[]const u8 = null;
        var idx: usize = 4;
        while (idx + 1 < args.len) : (idx += 1) {
            if (std.mem.eql(u8, args[idx], "--format") or std.mem.eql(u8, args[idx], "-f")) {
                fmt_override = args[idx + 1];
                idx += 1;
            }
        }
        const written = try runSubconvert(gpa, io, args[2], args[3], fmt_override);
        try out.print("converted {s} -> {s} ({d} bytes)\n", .{ args[2], args[3], written });
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "transcode")) {
        if (args.len < 4) {
            try out.writeAll("zig-video transcode: usage: zig-video transcode <input> <output> [--width W] [--height H]\n");
            try out.flush();
            std.process.exit(2);
        }
        var width: ?u32 = null;
        var height: ?u32 = null;
        var idx: usize = 4;
        while (idx + 1 < args.len) : (idx += 1) {
            if (std.mem.eql(u8, args[idx], "--width") or std.mem.eql(u8, args[idx], "-w")) {
                width = try std.fmt.parseInt(u32, args[idx + 1], 10);
                idx += 1;
            } else if (std.mem.eql(u8, args[idx], "--height") or std.mem.eql(u8, args[idx], "-h")) {
                height = try std.fmt.parseInt(u32, args[idx + 1], 10);
                idx += 1;
            }
        }
        var pipe = video.ConversionPipeline.initWithIo(gpa, io, .{
            .allocator = gpa,
            .mode = .transcode,
            .input_path = args[2],
            .output_path = args[3],
            .video_encoding = .{
                .codec = "mjpeg",
                .width = width,
                .height = height,
            },
        });
        defer pipe.deinit();
        const res = try pipe.execute();
        try out.print("transcoded {s} -> {s} ({d} frames, {d} bytes)\n", .{
            args[2],
            args[3],
            pipe.frames_processed,
            res.output_size_bytes,
        });
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "thumb")) {
        if (args.len < 4) {
            try out.writeAll("zig-video thumb: usage: zig-video thumb <input> <output.png|jpg|bmp> [--width W] [--height H] [--count N] [--grid COLS] [--quality Q]\n");
            try out.flush();
            std.process.exit(2);
        }
        var max_w: ?u32 = null;
        var max_h: ?u32 = null;
        var count: u32 = 1;
        var grid_cols: ?u32 = null;
        var quality: u8 = 85;
        var idx: usize = 4;
        while (idx + 1 < args.len) : (idx += 1) {
            const flag = args[idx];
            if (std.mem.eql(u8, flag, "--width") or std.mem.eql(u8, flag, "-w")) {
                max_w = try std.fmt.parseInt(u32, args[idx + 1], 10);
                idx += 1;
            } else if (std.mem.eql(u8, flag, "--height") or std.mem.eql(u8, flag, "-h")) {
                max_h = try std.fmt.parseInt(u32, args[idx + 1], 10);
                idx += 1;
            } else if (std.mem.eql(u8, flag, "--count") or std.mem.eql(u8, flag, "-n")) {
                count = try std.fmt.parseInt(u32, args[idx + 1], 10);
                idx += 1;
            } else if (std.mem.eql(u8, flag, "--grid") or std.mem.eql(u8, flag, "-g")) {
                grid_cols = try std.fmt.parseInt(u32, args[idx + 1], 10);
                idx += 1;
            } else if (std.mem.eql(u8, flag, "--quality") or std.mem.eql(u8, flag, "-q")) {
                quality = try std.fmt.parseInt(u8, args[idx + 1], 10);
                idx += 1;
            }
        }
        if (grid_cols != null and count == 1) count = 4;

        const ext = std.fs.path.extension(args[3]);
        const out_fmt: video.ThumbnailFormat = if (std.ascii.eqlIgnoreCase(ext, ".png"))
            .png
        else if (std.ascii.eqlIgnoreCase(ext, ".bmp"))
            .bmp
        else
            .jpeg;

        const input_bytes = try std.Io.Dir.cwd().readFileAlloc(io, args[2], gpa, .limited(256 * 1024 * 1024));
        defer gpa.free(input_bytes);

        var thumbs = try video.extractThumbnailsFromMemory(gpa, input_bytes, count, .{
            .format = out_fmt,
            .quality = quality,
            .max_width = max_w,
            .max_height = max_h,
        });
        defer {
            for (thumbs.items) |*t| t.deinit();
            thumbs.deinit(gpa);
        }
        if (thumbs.items.len == 0) return error.NoFrames;

        const encoded: []u8 = if (grid_cols) |cols| blk: {
            var sheet = try video.createSpriteSheet(thumbs.items, cols, gpa);
            defer sheet.deinit();
            break :blk try sheet.encode(out_fmt, quality);
        } else try thumbs.items[0].encode(out_fmt, quality);
        defer gpa.free(encoded);

        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[3], .data = encoded });
        try out.print("wrote thumbnail {s} -> {s} ({d} frames, {d} bytes)\n", .{
            args[2],
            args[3],
            thumbs.items.len,
            encoded.len,
        });
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "quality")) {
        var json_mode = false;
        var ref_path: ?[]const u8 = null;
        var dist_path: ?[]const u8 = null;
        for (args[2..]) |arg| {
            if (std.mem.eql(u8, arg, "--json") or std.mem.eql(u8, arg, "-j")) {
                json_mode = true;
            } else if (ref_path == null) {
                ref_path = arg;
            } else if (dist_path == null) {
                dist_path = arg;
            }
        }
        const rp = ref_path orelse {
            try out.writeAll("zig-video quality: usage: zig-video quality <ref> <dist> [--json]\n");
            try out.flush();
            std.process.exit(2);
        };
        const dp = dist_path orelse {
            try out.writeAll("zig-video quality: usage: zig-video quality <ref> <dist> [--json]\n");
            try out.flush();
            std.process.exit(2);
        };
        const q = try runQualityCompare(gpa, io, rp, dp);
        const level = video.QualityLevel.fromPsnr(q.psnr.average);
        if (json_mode) {
            try out.print("{{\"width\":{d},\"height\":{d},\"psnr_y\":", .{ q.width, q.height });
            try writeJsonFloat(out, q.psnr.y);
            try out.writeAll(",\"psnr_u\":");
            try writeJsonFloat(out, q.psnr.u);
            try out.writeAll(",\"psnr_v\":");
            try writeJsonFloat(out, q.psnr.v);
            try out.writeAll(",\"psnr_avg\":");
            try writeJsonFloat(out, q.psnr.average);
            try out.print(",\"mse_y\":{d:.4},\"ssim_y\":{d:.6},\"ssim_u\":{d:.6},\"ssim_v\":{d:.6},\"ssim_avg\":{d:.6},\"level\":\"{s}\"}}\n", .{
                q.psnr.mse_y,
                q.ssim.y,
                q.ssim.u,
                q.ssim.v,
                q.ssim.average,
                @tagName(level),
            });
        } else {
            try out.print(
                "quality {d}x{d}: psnr_y={d:.2}dB psnr_avg={d:.2}dB mse_y={d:.4} ssim_y={d:.4} ssim_avg={d:.4} level={s}\n",
                .{ q.width, q.height, q.psnr.y, q.psnr.average, q.psnr.mse_y, q.ssim.y, q.ssim.average, @tagName(level) },
            );
        }
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "detect")) {
        var json_mode = false;
        var only_black = false;
        var only_scenecut = false;
        var black_th: f32 = 32.0;
        var sc_th: f32 = 0.3;
        var in_path: ?[]const u8 = null;

        var idx: usize = 2;
        while (idx < args.len) : (idx += 1) {
            const arg = args[idx];
            if (std.mem.eql(u8, arg, "--json") or std.mem.eql(u8, arg, "-j")) {
                json_mode = true;
            } else if (std.mem.eql(u8, arg, "--black")) {
                only_black = true;
            } else if (std.mem.eql(u8, arg, "--scenecut")) {
                only_scenecut = true;
            } else if (std.mem.eql(u8, arg, "--threshold") and idx + 1 < args.len) {
                const v = try std.fmt.parseFloat(f32, args[idx + 1]);
                if (only_scenecut and !only_black) sc_th = v else black_th = v;
                idx += 1;
            } else if (in_path == null) {
                in_path = arg;
            }
        }
        const path = in_path orelse {
            try out.writeAll("zig-video detect: usage: zig-video detect <input> [--black] [--scenecut] [--threshold F] [--json]\n");
            try out.flush();
            std.process.exit(2);
        };
        const run_black = only_black or !only_scenecut;
        const run_sc = only_scenecut or !only_black;
        var det = try runContentDetect(gpa, io, path, run_black, run_sc, black_th, sc_th);
        defer det.deinit(gpa);

        if (json_mode) {
            try out.print("{{\"frames\":{d},\"black_frames\":[", .{det.frame_count});
            for (det.black_frames.items, 0..) |f_idx, i| {
                if (i > 0) try out.writeByte(',');
                try out.print("{d}", .{f_idx});
            }
            try out.writeAll("],\"scene_cuts\":[");
            for (det.scene_cuts.items, 0..) |f_idx, i| {
                if (i > 0) try out.writeByte(',');
                try out.print("{d}", .{f_idx});
            }
            try out.writeAll("]}\n");
        } else {
            try out.print("detect {s}: frames={d} black_frames={d} scene_cuts={d}\n", .{
                path,
                det.frame_count,
                det.black_frames.items.len,
                det.scene_cuts.items.len,
            });
        }
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "tonemap")) {
        var in_path: ?[]const u8 = null;
        var out_path: ?[]const u8 = null;
        var cfg = video.ToneMapConfig{};
        var quality: u8 = 90;

        var idx: usize = 2;
        while (idx < args.len) : (idx += 1) {
            const arg = args[idx];
            if (std.mem.eql(u8, arg, "--transfer") and idx + 1 < args.len) {
                cfg.transfer = parseHdrTransferArg(args[idx + 1]) orelse return error.InvalidArgument;
                idx += 1;
            } else if (std.mem.eql(u8, arg, "--gamut") and idx + 1 < args.len) {
                cfg.source_gamut = parseColorGamutArg(args[idx + 1]) orelse return error.InvalidArgument;
                idx += 1;
            } else if ((std.mem.eql(u8, arg, "--op") or std.mem.eql(u8, arg, "--operator")) and idx + 1 < args.len) {
                cfg.operator = parseToneMapOpArg(args[idx + 1]) orelse return error.InvalidArgument;
                idx += 1;
            } else if (std.mem.eql(u8, arg, "--source-peak") and idx + 1 < args.len) {
                cfg.source_peak_nits = try std.fmt.parseFloat(f32, args[idx + 1]);
                idx += 1;
            } else if (std.mem.eql(u8, arg, "--target-peak") and idx + 1 < args.len) {
                cfg.target_peak_nits = try std.fmt.parseFloat(f32, args[idx + 1]);
                idx += 1;
            } else if (std.mem.eql(u8, arg, "--quality") and idx + 1 < args.len) {
                quality = try std.fmt.parseInt(u8, args[idx + 1], 10);
                idx += 1;
            } else if (in_path == null) {
                in_path = arg;
            } else if (out_path == null) {
                out_path = arg;
            }
        }
        const ip = in_path orelse {
            try out.writeAll("zig-video tonemap: usage: zig-video tonemap <input> <output.png|jpg> [--transfer pq|hlg|linear] [--gamut bt2020|p3|bt709] [--op bt2390|aces|hable|reinhard|mobius]\n");
            try out.flush();
            std.process.exit(2);
        };
        const op_path = out_path orelse {
            try out.writeAll("zig-video tonemap: usage: zig-video tonemap <input> <output.png|jpg> [--transfer pq|hlg|linear] [--gamut bt2020|p3|bt709] [--op bt2390|aces|hable|reinhard|mobius]\n");
            try out.flush();
            std.process.exit(2);
        };
        const res = try runToneMap(gpa, io, ip, op_path, cfg, quality);
        try out.print("tonemapped {s} -> {s} ({d}x{d}, {s}/{s}/{s}, {d} bytes)\n", .{
            ip,
            op_path,
            res.width,
            res.height,
            @tagName(cfg.transfer),
            @tagName(cfg.source_gamut),
            @tagName(cfg.operator),
            res.bytes,
        });
        try out.flush();
        return;
    }

    try out.print("zig-video {f}: unknown command '{s}'\n", .{ video.version, args[1] });
    try out.flush();
    std.process.exit(2);
}

test "main imports video library cleanly and formats probe output" {
    try std.testing.expect(video.version.major == 0);

    const info = video.ProbeInfo{
        .format = .mp4,
        .width = 1920,
        .height = 1080,
        .fps_num = 30,
        .fps_den = 1,
        .video_tracks = 1,
        .audio_tracks = 1,
        .subtitle_tracks = 0,
        .sample_rate = 48000,
        .audio_channels = 2,
        .duration_us = 10_000_000,
    };

    var line_aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer line_aw.deinit();
    try writeProbeLine(&line_aw.writer, info);
    const line = line_aw.written();
    try std.testing.expect(std.mem.indexOf(u8, line, "format=mp4") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "width=1920") != null);

    var json_aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer json_aw.deinit();
    try writeProbeJson(&json_aw.writer, info);
    const json = json_aw.written();
    try std.testing.expect(std.mem.indexOf(u8, json, "\"format\":\"mp4\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"duration_us\":10000000") != null);

    var fmt_aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer fmt_aw.deinit();
    try writeFormatsList(&fmt_aw.writer);
    try std.testing.expect(std.mem.indexOf(u8, fmt_aw.written(), "mp4\n") != null);

    // Exercise subconvert CLI helper on disk
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(root);
    const srt_path = try std.fs.path.join(allocator, &.{ root, "in.srt" });
    defer allocator.free(srt_path);
    const vtt_path = try std.fs.path.join(allocator, &.{ root, "out.vtt" });
    defer allocator.free(vtt_path);

    {
        const f = try std.Io.Dir.cwd().createFile(io, srt_path, .{});
        defer f.close(io);
        try f.writePositionalAll(io, "1\n00:00:01,000 --> 00:00:02,000\nCLI test\n", 0);
    }
    const n = try runSubconvert(allocator, io, srt_path, vtt_path, null);
    try std.testing.expect(n > 6);
    const vtt_out = try std.Io.Dir.cwd().readFileAlloc(io, vtt_path, allocator, .limited(4096));
    defer allocator.free(vtt_out);
    try std.testing.expect(std.mem.startsWith(u8, vtt_out, "WEBVTT"));

    // Exercise quality (PSNR/SSIM on PNGs) and detect (black frame + scene cut on GIF)
    const ref_png_path = try std.fs.path.join(allocator, &.{ root, "ref.png" });
    defer allocator.free(ref_png_path);
    const dist_png_path = try std.fs.path.join(allocator, &.{ root, "dist.png" });
    defer allocator.free(dist_png_path);
    const det_gif_path = try std.fs.path.join(allocator, &.{ root, "det.gif" });
    defer allocator.free(det_gif_path);

    var rgb_ref: [16 * 16 * 3]u8 = undefined;
    var rgb_dist: [16 * 16 * 3]u8 = undefined;
    var rgb_black: [16 * 16 * 3]u8 = @splat(5);
    for (0..16 * 16) |p| {
        rgb_ref[p * 3] = 180;
        rgb_ref[p * 3 + 1] = 120;
        rgb_ref[p * 3 + 2] = 60;
        rgb_dist[p * 3] = 190;
        rgb_dist[p * 3 + 1] = 120;
        rgb_dist[p * 3 + 2] = 60;
    }
    const png_ref_bytes = try video.encodePngRgb24(allocator, &rgb_ref, 16, 16);
    defer allocator.free(png_ref_bytes);
    const png_dist_bytes = try video.encodePngRgb24(allocator, &rgb_dist, 16, 16);
    defer allocator.free(png_dist_bytes);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = ref_png_path, .data = png_ref_bytes });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = dist_png_path, .data = png_dist_bytes });

    const q_same = try runQualityCompare(allocator, io, ref_png_path, ref_png_path);
    try std.testing.expect(q_same.psnr.isInfinite());
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), q_same.ssim.average, 1e-4);

    const q_diff = try runQualityCompare(allocator, io, ref_png_path, dist_png_path);
    try std.testing.expect(!q_diff.psnr.isInfinite());
    try std.testing.expect(q_diff.psnr.average > 20.0);

    var gw = video.GifWriter.init(allocator, 16, 16);
    defer gw.deinit();
    try gw.addFrame(&rgb_black, 10);
    try gw.addFrame(&rgb_ref, 10);
    const det_gif_bytes = try gw.write();
    defer allocator.free(det_gif_bytes);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = det_gif_path, .data = det_gif_bytes });

    var det = try runContentDetect(allocator, io, det_gif_path, true, true, 32.0, 0.3);
    defer det.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 2), det.frame_count);
    try std.testing.expectEqual(@as(usize, 1), det.black_frames.items.len);
    try std.testing.expectEqual(@as(usize, 0), det.black_frames.items[0]);
    try std.testing.expectEqual(@as(usize, 1), det.scene_cuts.items.len);
    try std.testing.expectEqual(@as(usize, 1), det.scene_cuts.items[0]);

    // Exercise tonemap CLI helper on HDR PNG -> SDR PNG
    const sdr_png_path = try std.fs.path.join(allocator, &.{ root, "sdr.png" });
    defer allocator.free(sdr_png_path);
    const tm_res = try runToneMap(allocator, io, ref_png_path, sdr_png_path, .{
        .transfer = .pq,
        .source_gamut = .bt2020,
        .operator = .bt2390,
        .source_peak_nits = 1000.0,
        .target_peak_nits = 100.0,
    }, 90);
    try std.testing.expectEqual(@as(u32, 16), tm_res.width);
    try std.testing.expectEqual(@as(u32, 16), tm_res.height);
    try std.testing.expect(tm_res.bytes > 30);
    const sdr_bytes = try std.Io.Dir.cwd().readFileAlloc(io, sdr_png_path, allocator, .limited(65536));
    defer allocator.free(sdr_bytes);
    try std.testing.expect(video.isPng(sdr_bytes));
}
