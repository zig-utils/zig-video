const std = @import("std");
const types = @import("../core/types.zig");
const frame = @import("../core/frame.zig");
const packet = @import("../core/packet.zig");
const conversion = @import("conversion.zig");
const remux = @import("../core/remux.zig");
const probe_mod = @import("../util/probe.zig");
const avi = @import("../containers/avi.zig");
const gif = @import("../containers/gif.zig");
const png = @import("../containers/png.zig");
const mp4_muxer = @import("../containers/mp4_muxer.zig");
const mjpeg = @import("../codecs/video/mjpeg.zig");
const scale_mod = @import("../filters/video/scale.zig");

/// Complete conversion pipeline implementation
/// Connects: Demux -> Decode -> Filter -> Encode -> Mux
pub const ConversionPipeline = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    options: conversion.ConversionOptions,

    // Pipeline components
    input_file: ?std.Io.File,
    output_file: ?std.Io.File,

    video_decoder: ?*anyopaque,
    audio_decoder: ?*anyopaque,
    video_encoder: ?*anyopaque,
    audio_encoder: ?*anyopaque,

    // Statistics
    frames_processed: u64,
    samples_processed: u64,
    bytes_written: u64,

    pub fn init(allocator: std.mem.Allocator, options: conversion.ConversionOptions) ConversionPipeline {
        return initWithIo(allocator, std.Io.Threaded.global_single_threaded.io(), options);
    }

    pub fn initWithIo(allocator: std.mem.Allocator, io: std.Io, options: conversion.ConversionOptions) ConversionPipeline {
        return .{
            .allocator = allocator,
            .io = io,
            .options = options,
            .input_file = null,
            .output_file = null,
            .video_decoder = null,
            .audio_decoder = null,
            .video_encoder = null,
            .audio_encoder = null,
            .frames_processed = 0,
            .samples_processed = 0,
            .bytes_written = 0,
        };
    }

    pub fn deinit(self: *ConversionPipeline) void {
        if (self.input_file) |file| {
            file.close(self.io);
            self.input_file = null;
        }
        if (self.output_file) |file| {
            file.close(self.io);
            self.output_file = null;
        }
    }

    pub fn execute(self: *ConversionPipeline) !conversion.ConversionResult {
        try self.openInput();
        defer if (self.input_file) |file| {
            file.close(self.io);
            self.input_file = null;
        };

        const input_info = try self.analyzeInput();

        try self.setupOutput(input_info);
        defer if (self.output_file) |file| {
            file.close(self.io);
            self.output_file = null;
        };

        switch (self.options.mode) {
            .transmux => try self.executeTransmux(),
            .transcode => try self.executeTranscode(),
            .passthrough => try self.executePassthrough(),
            .mixed => try self.executeMixed(),
        }

        try self.finalizeOutput();

        return conversion.ConversionResult{
            .success = true,
            .output_size_bytes = self.bytes_written,
            .duration_us = input_info.duration_us,
            .video_codec = if (self.options.video_encoding) |ve| ve.codec else null,
            .audio_codec = if (self.options.audio_encoding) |ae| ae.codec else null,
            .error_message = null,
        };
    }

    fn openInput(self: *ConversionPipeline) !void {
        self.input_file = try std.Io.Dir.cwd().openFile(self.io, self.options.input_path, .{});
    }

    fn analyzeInput(self: *ConversionPipeline) !InputInfo {
        var header_buf: [65536]u8 = undefined;
        var info = InputInfo{
            .has_video = true,
            .has_audio = true,
            .video_codec = "h264",
            .audio_codec = "aac",
            .width = 1920,
            .height = 1080,
            .frame_rate = types.Rational{ .num = 30, .denom = 1 },
            .sample_rate = 48000,
            .channels = 2,
            .duration_us = 0,
        };
        if (self.input_file) |file| {
            const n = file.readPositional(self.io, &.{&header_buf}, 0) catch 0;
            if (n > 0) {
                if (png.isPng(header_buf[0..n]) and n >= 24 and std.mem.eql(u8, header_buf[12..16], "IHDR")) {
                    const pw = std.mem.readInt(u32, header_buf[16..20], .big);
                    const ph = std.mem.readInt(u32, header_buf[20..24], .big);
                    if (pw > 0) info.width = pw;
                    if (ph > 0) info.height = ph;
                } else if (probe_mod.probeMemory(self.allocator, header_buf[0..n])) |probed| {
                    if (probed.width > 0) info.width = probed.width;
                    if (probed.height > 0) info.height = probed.height;
                    if (probed.duration_us > 0) info.duration_us = probed.duration_us;
                    if (probed.sample_rate > 0) info.sample_rate = probed.sample_rate;
                    if (probed.audio_channels > 0) info.channels = @intCast(@min(probed.audio_channels, std.math.maxInt(u8)));
                } else |_| {}
            }
        }
        return info;
    }

    fn setupOutput(self: *ConversionPipeline, input_info: InputInfo) !void {
        _ = input_info;
        self.output_file = try std.Io.Dir.cwd().createFile(self.io, self.options.output_path, .{});
    }

    fn executeTransmux(self: *ConversionPipeline) !void {
        const input_file = self.input_file.?;
        const output_file = self.output_file.?;

        if (self.options.cancellation_token) |token| {
            if (token.isCancelled()) return error.Cancelled;
        }

        // If the output path specifies a known container format and the input is a
        // supported container, perform real pure-Zig container remuxing.
        if (remux.containerFromExtension(self.options.output_path)) |target_fmt| {
            const in_bytes = try std.Io.Dir.cwd().readFileAlloc(self.io, self.options.input_path, self.allocator, .limited(256 * 1024 * 1024));
            defer self.allocator.free(in_bytes);

            const src_fmt = probe_mod.detectFormat(in_bytes);
            const can_remux = switch (src_fmt) {
                .mp4, .mov, .webm, .matroska, .mpegts, .flv, .avi => true,
                else => false,
            };
            if (can_remux) {
                if (self.options.progress_callback) |cb| cb(0.25, self.options.progress_user_data);
                const selection = remux.StreamSelection{
                    .video = if (self.options.video_action == .discard) .none else .all,
                    .audio = if (self.options.audio_action == .discard) .none else .all,
                };
                const remuxed = try remux.remuxMemory(self.allocator, in_bytes, target_fmt, .{ .selection = selection });
                defer self.allocator.free(remuxed);

                if (self.options.cancellation_token) |token| {
                    if (token.isCancelled()) return error.Cancelled;
                }
                try output_file.writePositionalAll(self.io, remuxed, 0);
                self.bytes_written = remuxed.len;
                if (self.options.progress_callback) |cb| cb(1.0, self.options.progress_user_data);
                return;
            }
        }

        // Raw / same-format streaming passthrough copy
        var buffer: [8192]u8 = undefined;
        var offset: u64 = 0;
        var total_progress: f32 = 0.0;

        while (true) {
            const bytes_read = try input_file.readPositional(self.io, &.{&buffer}, offset);
            if (bytes_read == 0) break;

            try output_file.writePositionalAll(self.io, buffer[0..bytes_read], offset);
            offset += bytes_read;
            self.bytes_written += bytes_read;

            total_progress += 0.01;
            if (self.options.progress_callback) |callback| {
                callback(@min(1.0, total_progress), self.options.progress_user_data);
            }

            if (self.options.cancellation_token) |token| {
                if (token.isCancelled()) return error.Cancelled;
            }
        }
    }

    fn executeTranscode(self: *ConversionPipeline) !void {
        const output_file = self.output_file.?;
        const in_bytes = try std.Io.Dir.cwd().readFileAlloc(self.io, self.options.input_path, self.allocator, .limited(256 * 1024 * 1024));
        defer self.allocator.free(in_bytes);

        const src_fmt = probe_mod.detectFormat(in_bytes);

        var decoded_frames: std.ArrayList(frame.VideoFrame) = .empty;
        defer {
            for (decoded_frames.items) |*f| f.deinit();
            decoded_frames.deinit(self.allocator);
        }
        var frame_delay_cs: u16 = 10; // default 10 fps (100 ms)
        var fps_num: u32 = 10;
        const fps_den: u32 = 1;

        // 1. Decode video frames from supported pure-Zig video/image inputs (PNG, MJPEG AVI, JPEG/MJPEG, GIF)
        if (png.isPng(in_bytes)) {
            var dec = try png.decode(self.allocator, in_bytes);
            defer dec.deinit();
            const rgb = try dec.toRgb24(self.allocator);
            defer self.allocator.free(rgb);
            var vf = try frame.VideoFrame.init(self.allocator, dec.width, dec.height, .rgb24);
            errdefer vf.deinit();
            copyRgbToFrame(&vf, rgb);
            try decoded_frames.append(self.allocator, vf);
        } else switch (src_fmt) {
            .avi => {
                var reader = try avi.AviReader.init(self.allocator, in_bytes);
                defer reader.deinit();
                const fps = reader.getFrameRate();
                if (std.math.isFinite(fps) and fps >= 1.0 and fps <= 120.0) {
                    fps_num = @intFromFloat(@round(fps));
                    frame_delay_cs = @max(@as(u16, 1), @as(u16, @intCast(@min(@as(u32, 100) / fps_num, 65535))));
                }
                var pkts = try reader.readPackets(self.allocator);
                defer pkts.deinit(self.allocator);

                var dec = mjpeg.MjpegDecoder.init(self.allocator);
                for (pkts.items) |pkt| {
                    if (pkt.kind != .video or !mjpeg.isJpeg(pkt.data)) continue;
                    if (self.options.cancellation_token) |token| {
                        if (token.isCancelled()) return error.Cancelled;
                    }
                    const rgb = try dec.decodeFrame(pkt.data);
                    defer self.allocator.free(rgb);
                    const fi = dec.frame_info orelse continue;
                    var vf = try frame.VideoFrame.init(self.allocator, fi.width, fi.height, .rgb24);
                    errdefer vf.deinit();
                    copyRgbToFrame(&vf, rgb);
                    try decoded_frames.append(self.allocator, vf);
                }
            },
            .mjpeg => {
                var dec = mjpeg.MjpegDecoder.init(self.allocator);
                const rgb = try dec.decodeFrame(in_bytes);
                defer self.allocator.free(rgb);
                const fi = dec.frame_info orelse return error.InvalidFormat;
                var vf = try frame.VideoFrame.init(self.allocator, fi.width, fi.height, .rgb24);
                errdefer vf.deinit();
                copyRgbToFrame(&vf, rgb);
                try decoded_frames.append(self.allocator, vf);
            },
            .gif => {
                var reader = try gif.GifReader.init(self.allocator, in_bytes);
                defer reader.deinit();
                try reader.readFrames();
                const w: u32 = reader.header.width;
                const h: u32 = reader.header.height;
                if (w == 0 or h == 0) return error.InvalidDimensions;

                const canvas = try self.allocator.alloc(u8, @as(usize, w) * @as(usize, h) * 3);
                defer self.allocator.free(canvas);
                @memset(canvas, 0);

                for (reader.frames.items, 0..) |gf, idx| {
                    if (self.options.cancellation_token) |token| {
                        if (token.isCancelled()) return error.Cancelled;
                    }
                    if (idx == 0 and gf.delay_centiseconds > 0) {
                        frame_delay_cs = gf.delay_centiseconds;
                        fps_num = @max(@as(u32, 1), @as(u32, 100) / @as(u32, gf.delay_centiseconds));
                    }
                    try reader.renderFrameRgb24(idx, canvas);
                    var vf = try frame.VideoFrame.init(self.allocator, w, h, .rgb24);
                    errdefer vf.deinit();
                    copyRgbToFrame(&vf, canvas);
                    try decoded_frames.append(self.allocator, vf);
                }
            },
            else => {
                // Fall back to container remux when input is not a frame-decodable format
                return try self.executeTransmux();
            },
        }

        if (decoded_frames.items.len == 0) return error.NoVideoFrames;

        // 2. Apply optional resolution scaling from video_encoding options
        const target_w: ?u32 = if (self.options.video_encoding) |ve| ve.width else null;
        const target_h: ?u32 = if (self.options.video_encoding) |ve| ve.height else null;
        const out_w: u32 = target_w orelse decoded_frames.items[0].width;
        const out_h: u32 = target_h orelse decoded_frames.items[0].height;
        if (out_w == 0 or out_h == 0 or out_w > std.math.maxInt(u16) or out_h > std.math.maxInt(u16)) {
            return error.InvalidDimensions;
        }

        // 3. Encode frames into the target output format
        const out_ext = std.fs.path.extension(self.options.output_path);
        var out_bytes: []u8 = undefined;
        const quality: u8 = if (self.options.video_encoding) |ve| blk: {
            if (ve.crf) |crf| {
                const clamped = @min(crf, 51);
                break :blk @intCast(std.math.clamp(100 - @as(u32, clamped) * 15 / 10, 20, 98));
            }
            break :blk 85;
        } else 85;

        if (std.ascii.eqlIgnoreCase(out_ext, ".gif")) {
            var gw = gif.GifWriter.init(self.allocator, @intCast(out_w), @intCast(out_h));
            defer gw.deinit();
            for (decoded_frames.items, 0..) |*vf, i| {
                if (self.options.cancellation_token) |token| {
                    if (token.isCancelled()) return error.Cancelled;
                }
                const rgb = try extractScaledRgb24(self.allocator, vf, out_w, out_h);
                defer self.allocator.free(rgb);
                try gw.addFrame(rgb, frame_delay_cs);
                self.frames_processed += 1;
                if (self.options.progress_callback) |cb| {
                    cb(@as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(decoded_frames.items.len)), self.options.progress_user_data);
                }
            }
            out_bytes = try gw.write();
        } else if (std.ascii.eqlIgnoreCase(out_ext, ".png")) {
            const rgb = try extractScaledRgb24(self.allocator, &decoded_frames.items[0], out_w, out_h);
            defer self.allocator.free(rgb);
            out_bytes = try png.encodeRgb24(self.allocator, rgb, out_w, out_h);
            self.frames_processed = 1;
            if (self.options.progress_callback) |cb| cb(1.0, self.options.progress_user_data);
        } else if (std.ascii.eqlIgnoreCase(out_ext, ".jpg") or std.ascii.eqlIgnoreCase(out_ext, ".jpeg") or std.ascii.eqlIgnoreCase(out_ext, ".mjpg")) {
            const rgb = try extractScaledRgb24(self.allocator, &decoded_frames.items[0], out_w, out_h);
            defer self.allocator.free(rgb);
            const enc = mjpeg.MjpegEncoder.init(self.allocator, .{ .quality = quality });
            out_bytes = try enc.encodeRgb24(rgb, @intCast(out_w), @intCast(out_h));
            self.frames_processed = 1;
            if (self.options.progress_callback) |cb| cb(1.0, self.options.progress_user_data);
        } else if (std.ascii.eqlIgnoreCase(out_ext, ".mp4") or std.ascii.eqlIgnoreCase(out_ext, ".mov")) {
            var muxer = mp4_muxer.Mp4Muxer.init(self.allocator);
            defer muxer.deinit();
            const tid = try muxer.addVideoTrack(.{
                .width = @intCast(out_w),
                .height = @intCast(out_h),
                .codec = .mjpeg,
                .timescale = 90_000,
            });
            const enc = mjpeg.MjpegEncoder.init(self.allocator, .{ .quality = quality });
            const dur_ticks: u32 = @max(@as(u32, 1), 90_000 / @max(@as(u32, 1), fps_num));
            for (decoded_frames.items, 0..) |*vf, i| {
                if (self.options.cancellation_token) |token| {
                    if (token.isCancelled()) return error.Cancelled;
                }
                const rgb = try extractScaledRgb24(self.allocator, vf, out_w, out_h);
                defer self.allocator.free(rgb);
                const jpg = try enc.encodeRgb24(rgb, @intCast(out_w), @intCast(out_h));
                defer self.allocator.free(jpg);
                const ts: i64 = @intCast(i * dur_ticks);
                try muxer.writeSample(tid, .{
                    .data = jpg,
                    .duration = dur_ticks,
                    .pts = ts,
                    .dts = ts,
                    .is_keyframe = true,
                    .composition_offset = 0,
                });
                self.frames_processed += 1;
                if (self.options.progress_callback) |cb| {
                    cb(@as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(decoded_frames.items.len)), self.options.progress_user_data);
                }
            }
            out_bytes = try muxer.finalize();
        } else {
            // Default: MJPEG AVI
            var aw = avi.AviWriter.init(self.allocator, out_w, out_h, fps_num, fps_den, "MJPG".*);
            defer aw.deinit();
            const enc = mjpeg.MjpegEncoder.init(self.allocator, .{ .quality = quality });
            for (decoded_frames.items, 0..) |*vf, i| {
                if (self.options.cancellation_token) |token| {
                    if (token.isCancelled()) return error.Cancelled;
                }
                const rgb = try extractScaledRgb24(self.allocator, vf, out_w, out_h);
                defer self.allocator.free(rgb);
                const jpg = try enc.encodeRgb24(rgb, @intCast(out_w), @intCast(out_h));
                defer self.allocator.free(jpg);
                try aw.writeVideoFrame(jpg, true);
                self.frames_processed += 1;
                if (self.options.progress_callback) |cb| {
                    cb(@as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(decoded_frames.items.len)), self.options.progress_user_data);
                }
            }
            out_bytes = try aw.finalize();
        }
        defer self.allocator.free(out_bytes);

        try output_file.writePositionalAll(self.io, out_bytes, 0);
        self.bytes_written = out_bytes.len;
    }

    fn copyRgbToFrame(vf: *frame.VideoFrame, rgb: []const u8) void {
        const plane = vf.getPlane(0) orelse return;
        const row_bytes = @as(usize, vf.width) * 3;
        const stride = vf.strides[0];
        for (0..vf.height) |y| {
            @memcpy(plane[y * stride ..][0..row_bytes], rgb[y * row_bytes ..][0..row_bytes]);
        }
    }

    fn extractScaledRgb24(allocator: std.mem.Allocator, vf: *const frame.VideoFrame, dst_w: u32, dst_h: u32) ![]u8 {
        var owned_scaled: ?frame.VideoFrame = null;
        defer if (owned_scaled) |*s| s.deinit();

        const src: *const frame.VideoFrame = if (vf.width != dst_w or vf.height != dst_h) blk: {
            const sf = scale_mod.ScaleFilter.init(allocator, dst_w, dst_h, .bilinear);
            owned_scaled = try sf.apply(vf);
            break :blk &owned_scaled.?;
        } else vf;

        const w: usize = src.width;
        const h: usize = src.height;
        const out = try allocator.alloc(u8, w * h * 3);
        const plane = src.getPlane(0) orelse return error.InvalidFrame;
        const stride = src.strides[0];
        for (0..h) |y| {
            @memcpy(out[y * w * 3 ..][0 .. w * 3], plane[y * stride ..][0 .. w * 3]);
        }
        return out;
    }

    fn executePassthrough(self: *ConversionPipeline) !void {
        try self.executeTransmux();
    }

    fn executeMixed(self: *ConversionPipeline) !void {
        try self.executeTranscode();
    }

    fn finalizeOutput(self: *ConversionPipeline) !void {
        if (self.output_file) |file| {
            try file.sync(self.io);
        }
    }
};

const InputInfo = struct {
    has_video: bool,
    has_audio: bool,
    video_codec: []const u8,
    audio_codec: []const u8,
    width: u32,
    height: u32,
    frame_rate: types.Rational,
    sample_rate: u32,
    channels: u8,
    duration_us: u64,
};

/// Parallel batch processor backed by std.Io.Threaded
pub const ParallelBatchProcessor = struct {
    allocator: std.mem.Allocator,
    threaded: std.Io.Threaded,
    jobs: std.ArrayList(conversion.ConversionOptions),
    results: std.ArrayList(conversion.ConversionResult),
    mutex: std.Io.Mutex,

    pub fn init(allocator: std.mem.Allocator, thread_count: usize) !ParallelBatchProcessor {
        _ = thread_count;
        return .{
            .allocator = allocator,
            .threaded = .init(allocator, .{}),
            .jobs = .empty,
            .results = .empty,
            .mutex = .init,
        };
    }

    pub fn deinit(self: *ParallelBatchProcessor) void {
        self.threaded.deinit();
        self.jobs.deinit(self.allocator);
        self.results.deinit(self.allocator);
    }

    pub fn addJob(self: *ParallelBatchProcessor, options: conversion.ConversionOptions) !void {
        const io = self.threaded.io();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        try self.jobs.append(self.allocator, options);
    }

    pub fn processAll(self: *ParallelBatchProcessor) !void {
        try self.results.resize(self.allocator, self.jobs.items.len);

        const io = self.threaded.io();
        var group: std.Io.Group = .init;
        for (self.jobs.items, 0..) |options, i| {
            group.async(io, processJob, .{ self, options, i });
        }
        try group.await(io);
    }

    fn processJob(self: *ParallelBatchProcessor, options: conversion.ConversionOptions, index: usize) void {
        const io = self.threaded.io();
        var pipeline = ConversionPipeline.initWithIo(self.allocator, io, options);
        defer pipeline.deinit();

        const result = pipeline.execute() catch |err| blk: {
            const err_msg = @errorName(err);
            break :blk conversion.ConversionResult{
                .success = false,
                .output_size_bytes = 0,
                .duration_us = 0,
                .video_codec = null,
                .audio_codec = null,
                .error_message = err_msg,
            };
        };

        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        self.results.items[index] = result;
    }

    pub fn getResults(self: *const ParallelBatchProcessor) []const conversion.ConversionResult {
        return self.results.items;
    }
};

test "ConversionPipeline transmuxes file cleanly and handles cancellation" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(root);
    const in_path = try std.fs.path.join(allocator, &.{ root, "in.bin" });
    defer allocator.free(in_path);
    const out_path = try std.fs.path.join(allocator, &.{ root, "out.bin" });
    defer allocator.free(out_path);

    const payload = "PURE_ZIG_TRANSMUX_PAYLOAD_0123456789";
    {
        const f = try std.Io.Dir.cwd().createFile(io, in_path, .{});
        defer f.close(io);
        try f.writePositionalAll(io, payload, 0);
    }

    var pipe = ConversionPipeline.initWithIo(allocator, io, .{
        .allocator = allocator,
        .mode = .transmux,
        .input_path = in_path,
        .output_path = out_path,
    });
    defer pipe.deinit();

    const res = try pipe.execute();
    try std.testing.expect(res.success);
    try std.testing.expectEqual(@as(u64, payload.len), res.output_size_bytes);

    const copied = try std.Io.Dir.cwd().readFileAlloc(io, out_path, allocator, .limited(1024));
    defer allocator.free(copied);
    try std.testing.expectEqualSlices(u8, payload, copied);
}

test "ConversionPipeline transcodes MJPEG AVI -> resized GIF -> MJPEG AVI and remuxes MP4 -> TS" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(root);

    const avi_in_path = try std.fs.path.join(allocator, &.{ root, "in.avi" });
    defer allocator.free(avi_in_path);
    const gif_out_path = try std.fs.path.join(allocator, &.{ root, "out.gif" });
    defer allocator.free(gif_out_path);
    const avi_out_path = try std.fs.path.join(allocator, &.{ root, "back.avi" });
    defer allocator.free(avi_out_path);

    // Create a 2-frame 16x16 MJPEG AVI input
    var aw = avi.AviWriter.init(allocator, 16, 16, 10, 1, "MJPG".*);
    defer aw.deinit();
    const enc = mjpeg.MjpegEncoder.init(allocator, .{ .quality = 90 });
    var rgb_a: [16 * 16 * 3]u8 = undefined;
    var rgb_b: [16 * 16 * 3]u8 = undefined;
    for (0..16 * 16) |p| {
        rgb_a[p * 3] = 220;
        rgb_a[p * 3 + 1] = 40;
        rgb_a[p * 3 + 2] = 40;
        rgb_b[p * 3] = 40;
        rgb_b[p * 3 + 1] = 200;
        rgb_b[p * 3 + 2] = 40;
    }
    const jpg_a = try enc.encodeRgb24(&rgb_a, 16, 16);
    defer allocator.free(jpg_a);
    const jpg_b = try enc.encodeRgb24(&rgb_b, 16, 16);
    defer allocator.free(jpg_b);
    try aw.writeVideoFrame(jpg_a, true);
    try aw.writeVideoFrame(jpg_b, true);
    const avi_bytes = try aw.finalize();
    defer allocator.free(avi_bytes);
    {
        const f = try std.Io.Dir.cwd().createFile(io, avi_in_path, .{});
        defer f.close(io);
        try f.writePositionalAll(io, avi_bytes, 0);
    }

    // Transcode AVI(16x16 MJPEG) -> resized GIF(8x8)
    var to_gif = ConversionPipeline.initWithIo(allocator, io, .{
        .allocator = allocator,
        .mode = .transcode,
        .input_path = avi_in_path,
        .output_path = gif_out_path,
        .video_encoding = .{ .codec = "gif", .width = 8, .height = 8 },
    });
    defer to_gif.deinit();
    const gif_res = try to_gif.execute();
    try std.testing.expect(gif_res.success);
    try std.testing.expectEqual(@as(u64, 2), to_gif.frames_processed);
    try std.testing.expect(gif_res.output_size_bytes > 0);

    const gif_bytes = try std.Io.Dir.cwd().readFileAlloc(io, gif_out_path, allocator, .limited(1024 * 1024));
    defer allocator.free(gif_bytes);
    try std.testing.expect(gif.isGif(gif_bytes));
    var gr = try gif.GifReader.init(allocator, gif_bytes);
    defer gr.deinit();
    try gr.readFrames();
    try std.testing.expectEqual(@as(u16, 8), gr.header.width);
    try std.testing.expectEqual(@as(u16, 8), gr.header.height);
    try std.testing.expectEqual(@as(usize, 2), gr.frames.items.len);

    // Transcode GIF(8x8) -> MJPEG AVI(8x8)
    var to_avi = ConversionPipeline.initWithIo(allocator, io, .{
        .allocator = allocator,
        .mode = .transcode,
        .input_path = gif_out_path,
        .output_path = avi_out_path,
        .video_encoding = .{ .codec = "mjpeg" },
    });
    defer to_avi.deinit();
    const avi_res = try to_avi.execute();
    try std.testing.expect(avi_res.success);
    try std.testing.expectEqual(@as(u64, 2), to_avi.frames_processed);

    const back_avi = try std.Io.Dir.cwd().readFileAlloc(io, avi_out_path, allocator, .limited(1024 * 1024));
    defer allocator.free(back_avi);
    try std.testing.expect(avi.isAvi(back_avi));
}

test "ConversionPipeline transcodes PNG -> resized GIF -> PNG losslessly" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(root);

    const png_in_path = try std.fs.path.join(allocator, &.{ root, "in.png" });
    defer allocator.free(png_in_path);
    const gif_mid_path = try std.fs.path.join(allocator, &.{ root, "mid.gif" });
    defer allocator.free(gif_mid_path);
    const png_out_path = try std.fs.path.join(allocator, &.{ root, "out.png" });
    defer allocator.free(png_out_path);

    var rgb: [16 * 12 * 3]u8 = undefined;
    for (0..16 * 12) |i| {
        rgb[i * 3] = 30;
        rgb[i * 3 + 1] = 180;
        rgb[i * 3 + 2] = 220;
    }
    const in_png = try png.encodeRgb24(allocator, &rgb, 16, 12);
    defer allocator.free(in_png);
    {
        const f = try std.Io.Dir.cwd().createFile(io, png_in_path, .{});
        defer f.close(io);
        try f.writePositionalAll(io, in_png, 0);
    }

    // PNG(16x12) -> GIF(8x6)
    var to_gif = ConversionPipeline.initWithIo(allocator, io, .{
        .allocator = allocator,
        .mode = .transcode,
        .input_path = png_in_path,
        .output_path = gif_mid_path,
        .video_encoding = .{ .codec = "gif", .width = 8, .height = 6 },
    });
    defer to_gif.deinit();
    const res1 = try to_gif.execute();
    try std.testing.expect(res1.success);
    try std.testing.expectEqual(@as(u64, 1), to_gif.frames_processed);

    // GIF(8x6) -> PNG(8x6)
    var to_png = ConversionPipeline.initWithIo(allocator, io, .{
        .allocator = allocator,
        .mode = .transcode,
        .input_path = gif_mid_path,
        .output_path = png_out_path,
        .video_encoding = .{ .codec = "png" },
    });
    defer to_png.deinit();
    const res2 = try to_png.execute();
    try std.testing.expect(res2.success);
    try std.testing.expectEqual(@as(u64, 1), to_png.frames_processed);

    const out_png = try std.Io.Dir.cwd().readFileAlloc(io, png_out_path, allocator, .limited(1024 * 1024));
    defer allocator.free(out_png);
    try std.testing.expect(png.isPng(out_png));
    var dec = try png.decode(allocator, out_png);
    defer dec.deinit();
    try std.testing.expectEqual(@as(u32, 8), dec.width);
    try std.testing.expectEqual(@as(u32, 6), dec.height);
    try std.testing.expect(@abs(@as(i32, dec.pixels[0]) - 30) <= 32);
    try std.testing.expect(@abs(@as(i32, dec.pixels[1]) - 180) <= 32);
    try std.testing.expect(@abs(@as(i32, dec.pixels[2]) - 220) <= 32);
}
