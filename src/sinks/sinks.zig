const std = @import("std");
const types = @import("../core/types.zig");
const frame = @import("../core/frame.zig");
const packet = @import("../core/packet.zig");
const mjpeg = @import("../codecs/video/mjpeg.zig");
const png = @import("../containers/png.zig");
const interop = @import("../interop/interop.zig");

/// Video sink interface
pub const VideoSink = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        writeFrame: *const fn (ptr: *anyopaque, video_frame: frame.VideoFrame) anyerror!void,
        flush: *const fn (ptr: *anyopaque) anyerror!void,
        deinit: *const fn (ptr: *anyopaque) void,
    };

    pub fn writeFrame(self: VideoSink, video_frame: frame.VideoFrame) !void {
        return self.vtable.writeFrame(self.ptr, video_frame);
    }

    pub fn flush(self: VideoSink) !void {
        return self.vtable.flush(self.ptr);
    }

    pub fn deinit(self: VideoSink) void {
        self.vtable.deinit(self.ptr);
    }
};

/// Audio sink interface
pub const AudioSink = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        writeSamples: *const fn (ptr: *anyopaque, audio_frame: frame.AudioFrame) anyerror!void,
        flush: *const fn (ptr: *anyopaque) anyerror!void,
        deinit: *const fn (ptr: *anyopaque) void,
    };

    pub fn writeSamples(self: AudioSink, audio_frame: frame.AudioFrame) !void {
        return self.vtable.writeSamples(self.ptr, audio_frame);
    }

    pub fn flush(self: AudioSink) !void {
        return self.vtable.flush(self.ptr);
    }

    pub fn deinit(self: AudioSink) void {
        self.vtable.deinit(self.ptr);
    }
};

/// Video frame sink (collect decoded frames)
pub const VideoFrameSink = struct {
    allocator: std.mem.Allocator,
    frames: std.ArrayList(frame.VideoFrame),

    pub fn init(allocator: std.mem.Allocator) VideoFrameSink {
        return .{
            .allocator = allocator,
            .frames = .empty,
        };
    }

    pub fn deinit(self: *VideoFrameSink) void {
        self.frames.deinit(self.allocator);
    }

    pub fn asVideoSink(self: *VideoFrameSink) VideoSink {
        return VideoSink{
            .ptr = self,
            .vtable = &.{
                .writeFrame = writeFrameImpl,
                .flush = flushImpl,
                .deinit = deinitImpl,
            },
        };
    }

    pub fn getFrames(self: *const VideoFrameSink) []const frame.VideoFrame {
        return self.frames.items;
    }

    pub fn getFrame(self: *const VideoFrameSink, index: usize) ?frame.VideoFrame {
        if (index < self.frames.items.len) {
            return self.frames.items[index];
        }
        return null;
    }

    fn writeFrameImpl(ptr: *anyopaque, video_frame: frame.VideoFrame) !void {
        const self: *VideoFrameSink = @ptrCast(@alignCast(ptr));
        try self.frames.append(self.allocator, video_frame);
    }

    fn flushImpl(ptr: *anyopaque) !void {
        _ = ptr;
        // Nothing to flush
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *VideoFrameSink = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// Image sequence sink (export frames as real PNG, JPEG, or PPM image files)
pub const ImageSequenceSink = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    output_pattern: []const u8, // prefix, writes "{output_pattern}_{frame:04}.{image_format}"
    image_format: []const u8, // "png", "jpg", "jpeg", "ppm"
    frame_count: u32,
    quality: u8, // 1-100 for JPEG

    pub fn init(allocator: std.mem.Allocator, output_pattern: []const u8, image_format: []const u8) ImageSequenceSink {
        return initWithIo(allocator, std.Io.Threaded.global_single_threaded.io(), output_pattern, image_format);
    }

    pub fn initWithIo(allocator: std.mem.Allocator, io: std.Io, output_pattern: []const u8, image_format: []const u8) ImageSequenceSink {
        return .{
            .allocator = allocator,
            .io = io,
            .output_pattern = output_pattern,
            .image_format = image_format,
            .frame_count = 0,
            .quality = 90,
        };
    }

    pub fn deinit(self: *ImageSequenceSink) void {
        _ = self;
    }

    pub fn asVideoSink(self: *ImageSequenceSink) VideoSink {
        return VideoSink{
            .ptr = self,
            .vtable = &.{
                .writeFrame = writeFrameImpl,
                .flush = flushImpl,
                .deinit = deinitImpl,
            },
        };
    }

    fn frameToRgb24(allocator: std.mem.Allocator, vf: *const frame.VideoFrame) ![]u8 {
        if (vf.width == 0 or vf.height == 0) return error.InvalidDimensions;
        const w: usize = vf.width;
        const h: usize = vf.height;
        const total = try std.math.mul(usize, try std.math.mul(usize, w, h), 3);
        const rgb = try allocator.alloc(u8, total);
        errdefer allocator.free(rgb);

        const plane0 = vf.getPlane(0) orelse return error.InvalidFrame;
        const stride = vf.strides[0];

        switch (vf.format) {
            .rgb24 => {
                for (0..h) |y| {
                    const row = y * stride;
                    if (row + w * 3 > plane0.len) return error.InvalidFrame;
                    @memcpy(rgb[y * w * 3 ..][0 .. w * 3], plane0[row..][0 .. w * 3]);
                }
            },
            .bgr24 => {
                for (0..h) |y| {
                    for (0..w) |x| {
                        const s = y * stride + x * 3;
                        const d = (y * w + x) * 3;
                        if (s + 2 >= plane0.len) return error.InvalidFrame;
                        rgb[d] = plane0[s + 2];
                        rgb[d + 1] = plane0[s + 1];
                        rgb[d + 2] = plane0[s];
                    }
                }
            },
            .rgba32 => {
                for (0..h) |y| {
                    for (0..w) |x| {
                        const s = y * stride + x * 4;
                        const d = (y * w + x) * 3;
                        if (s + 3 >= plane0.len) return error.InvalidFrame;
                        rgb[d] = plane0[s];
                        rgb[d + 1] = plane0[s + 1];
                        rgb[d + 2] = plane0[s + 2];
                    }
                }
            },
            .bgra32 => {
                for (0..h) |y| {
                    for (0..w) |x| {
                        const s = y * stride + x * 4;
                        const d = (y * w + x) * 3;
                        if (s + 3 >= plane0.len) return error.InvalidFrame;
                        rgb[d] = plane0[s + 2];
                        rgb[d + 1] = plane0[s + 1];
                        rgb[d + 2] = plane0[s];
                    }
                }
            },
            .gray8 => {
                for (0..h) |y| {
                    for (0..w) |x| {
                        const s = y * stride + x;
                        const d = (y * w + x) * 3;
                        if (s >= plane0.len) return error.InvalidFrame;
                        const g = plane0[s];
                        rgb[d] = g;
                        rgb[d + 1] = g;
                        rgb[d + 2] = g;
                    }
                }
            },
            else => {
                var img = try interop.videoFrameToImage(allocator, vf);
                defer img.deinit();
                const bpp: usize = switch (img.format) {
                    .rgb24, .bgr24 => 3,
                    .rgba32, .bgra32 => 4,
                    .gray8 => 1,
                    .gray16 => 2,
                    .rgb48 => 6,
                    .rgba64 => 8,
                };
                for (0..h) |y| {
                    for (0..w) |x| {
                        const s = y * img.stride + x * bpp;
                        const d = (y * w + x) * 3;
                        if (s + 2 >= img.data.len) return error.InvalidFrame;
                        rgb[d] = img.data[s];
                        rgb[d + 1] = img.data[s + 1];
                        rgb[d + 2] = img.data[s + 2];
                    }
                }
            },
        }
        return rgb;
    }

    fn writeFrameImpl(ptr: *anyopaque, video_frame: frame.VideoFrame) !void {
        const self: *ImageSequenceSink = @ptrCast(@alignCast(ptr));
        if (video_frame.width == 0 or video_frame.height == 0) return error.InvalidDimensions;

        const filename = try std.fmt.allocPrint(self.allocator, "{s}_{d:0>4}.{s}", .{
            self.output_pattern,
            self.frame_count,
            self.image_format,
        });
        defer self.allocator.free(filename);

        var file_bytes: []u8 = undefined;
        if (std.ascii.eqlIgnoreCase(self.image_format, "png")) {
            if (video_frame.format == .rgba32) {
                const plane0 = video_frame.getPlane(0) orelse return error.InvalidFrame;
                const w: usize = video_frame.width;
                const h: usize = video_frame.height;
                const row_bytes = try std.math.mul(usize, w, 4);
                const total = try std.math.mul(usize, row_bytes, h);
                const rgba = try self.allocator.alloc(u8, total);
                defer self.allocator.free(rgba);
                const stride = video_frame.strides[0];
                for (0..h) |y| {
                    const row = y * stride;
                    if (row + row_bytes > plane0.len) return error.InvalidFrame;
                    @memcpy(rgba[y * row_bytes ..][0..row_bytes], plane0[row..][0..row_bytes]);
                }
                file_bytes = try png.encodeRgba32(self.allocator, rgba, video_frame.width, video_frame.height);
            } else {
                const rgb = try frameToRgb24(self.allocator, &video_frame);
                defer self.allocator.free(rgb);
                file_bytes = try png.encodeRgb24(self.allocator, rgb, video_frame.width, video_frame.height);
            }
        } else if (std.ascii.eqlIgnoreCase(self.image_format, "ppm")) {
            const rgb = try frameToRgb24(self.allocator, &video_frame);
            defer self.allocator.free(rgb);
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(self.allocator);
            var hdr_buf: [64]u8 = undefined;
            const hdr = try std.fmt.bufPrint(&hdr_buf, "P6\n{d} {d}\n255\n", .{ video_frame.width, video_frame.height });
            try out.appendSlice(self.allocator, hdr);
            try out.appendSlice(self.allocator, rgb);
            file_bytes = try out.toOwnedSlice(self.allocator);
        } else {
            if (video_frame.width > std.math.maxInt(u16) or video_frame.height > std.math.maxInt(u16)) {
                return error.InvalidDimensions;
            }
            const rgb = try frameToRgb24(self.allocator, &video_frame);
            defer self.allocator.free(rgb);
            const enc = mjpeg.MjpegEncoder.init(self.allocator, .{
                .quality = std.math.clamp(self.quality, 1, 100),
            });
            file_bytes = try enc.encodeRgb24(rgb, @intCast(video_frame.width), @intCast(video_frame.height));
        }
        defer self.allocator.free(file_bytes);

        const f = try std.Io.Dir.cwd().createFile(self.io, filename, .{});
        defer f.close(self.io);
        try f.writePositionalAll(self.io, file_bytes, 0);

        self.frame_count += 1;
    }

    fn flushImpl(ptr: *anyopaque) !void {
        _ = ptr;
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *ImageSequenceSink = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// Encoded packet sink (get raw encoded packets)
pub const EncodedPacketSink = struct {
    allocator: std.mem.Allocator,
    packets: std.ArrayList(packet.Packet),

    pub fn init(allocator: std.mem.Allocator) EncodedPacketSink {
        return .{
            .allocator = allocator,
            .packets = .empty,
        };
    }

    pub fn deinit(self: *EncodedPacketSink) void {
        self.packets.deinit(self.allocator);
    }

    pub fn writePacket(self: *EncodedPacketSink, pkt: packet.Packet) !void {
        try self.packets.append(self.allocator, pkt);
    }

    pub fn getPackets(self: *const EncodedPacketSink) []const packet.Packet {
        return self.packets.items;
    }

    pub fn getPacket(self: *const EncodedPacketSink, index: usize) ?packet.Packet {
        if (index < self.packets.items.len) {
            return self.packets.items[index];
        }
        return null;
    }
};

/// Audio sample sink (collect decoded samples)
pub const AudioSampleSink = struct {
    allocator: std.mem.Allocator,
    samples: std.ArrayList(f32),
    sample_rate: u32,
    channels: u8,

    pub fn init(allocator: std.mem.Allocator, sample_rate: u32, channels: u8) AudioSampleSink {
        return .{
            .allocator = allocator,
            .samples = .empty,
            .sample_rate = sample_rate,
            .channels = channels,
        };
    }

    pub fn deinit(self: *AudioSampleSink) void {
        self.samples.deinit(self.allocator);
    }

    pub fn asAudioSink(self: *AudioSampleSink) AudioSink {
        return AudioSink{
            .ptr = self,
            .vtable = &.{
                .writeSamples = writeSamplesImpl,
                .flush = flushImpl,
                .deinit = deinitImpl,
            },
        };
    }

    pub fn getSamples(self: *const AudioSampleSink) []const f32 {
        return self.samples.items;
    }

    pub fn getFrameCount(self: *const AudioSampleSink) usize {
        if (self.channels == 0) return 0;
        return self.samples.items.len / self.channels;
    }

    pub fn getDuration(self: *const AudioSampleSink) u64 {
        if (self.sample_rate == 0) return 0;
        const frame_count = self.getFrameCount();
        const us = (@as(u128, frame_count) * 1_000_000) / self.sample_rate;
        return @intCast(@min(us, std.math.maxInt(u64)));
    }

    fn writeSamplesImpl(ptr: *anyopaque, audio_frame: frame.AudioFrame) !void {
        const self: *AudioSampleSink = @ptrCast(@alignCast(ptr));

        // Extract all samples from audio frame as f32
        const num_samples = audio_frame.num_samples;
        const channels = audio_frame.channels;

        // Reserve space for new samples
        const total_new_samples = std.math.mul(usize, @as(usize, num_samples), @as(usize, channels)) catch return error.OutOfMemory;
        const target_len = std.math.add(usize, self.samples.items.len, total_new_samples) catch return error.OutOfMemory;
        try self.samples.ensureTotalCapacity(self.allocator, target_len);

        // Extract samples and append to buffer (interleaved format)
        for (0..num_samples) |sample_idx| {
            for (0..channels) |ch| {
                const sample = audio_frame.getSampleF32(@intCast(ch), @intCast(sample_idx)) orelse 0.0;
                try self.samples.append(self.allocator, sample);
            }
        }
    }

    fn flushImpl(ptr: *anyopaque) !void {
        _ = ptr;
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *AudioSampleSink = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// Waveform sink (generate waveform visualization data)
pub const WaveformSink = struct {
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
    window_size: usize, // Samples per waveform point
    peaks: std.ArrayList(WaveformPoint),

    pub const WaveformPoint = struct {
        min: f32,
        max: f32,
        rms: f32,
    };

    pub fn init(allocator: std.mem.Allocator, sample_rate: u32, channels: u8, window_size: usize) WaveformSink {
        return .{
            .allocator = allocator,
            .sample_rate = sample_rate,
            .channels = channels,
            .window_size = window_size,
            .peaks = .empty,
        };
    }

    pub fn deinit(self: *WaveformSink) void {
        self.peaks.deinit(self.allocator);
    }

    pub fn asAudioSink(self: *WaveformSink) AudioSink {
        return AudioSink{
            .ptr = self,
            .vtable = &.{
                .writeSamples = writeSamplesImpl,
                .flush = flushImpl,
                .deinit = deinitImpl,
            },
        };
    }

    pub fn getPeaks(self: *const WaveformSink) []const WaveformPoint {
        return self.peaks.items;
    }

    fn writeSamplesImpl(ptr: *anyopaque, audio_frame: frame.AudioFrame) !void {
        const self: *WaveformSink = @ptrCast(@alignCast(ptr));

        const num_samples = audio_frame.num_samples;
        const channels = audio_frame.channels;

        // Process samples in windows to generate waveform points
        var sample_idx: usize = 0;
        while (sample_idx < num_samples) {
            const window_end = @min(sample_idx +| self.window_size, num_samples);
            const window_samples = window_end - sample_idx;

            if (window_samples == 0) break;

            var min_val: f32 = 1.0;
            var max_val: f32 = -1.0;
            var sum_squares: f32 = 0.0;
            var count: usize = 0;

            // Calculate min, max, and RMS for this window across all channels
            for (sample_idx..window_end) |i| {
                for (0..channels) |ch| {
                    const sample = audio_frame.getSampleF32(@intCast(ch), @intCast(i)) orelse 0.0;

                    min_val = @min(min_val, sample);
                    max_val = @max(max_val, sample);
                    sum_squares += sample * sample;
                    count += 1;
                }
            }

            // Calculate RMS
            const rms = if (count > 0)
                @sqrt(sum_squares / @as(f32, @floatFromInt(count)))
            else
                0.0;

            // Add waveform point
            try self.peaks.append(self.allocator, .{
                .min = min_val,
                .max = max_val,
                .rms = rms,
            });

            sample_idx = window_end;
        }
    }

    fn flushImpl(ptr: *anyopaque) !void {
        _ = ptr;
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *WaveformSink = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// Null sink (discard all data, for analysis/benchmarking)
pub const NullSink = struct {
    frame_count: u64,
    sample_count: u64,

    pub fn init() NullSink {
        return .{
            .frame_count = 0,
            .sample_count = 0,
        };
    }

    pub fn deinit(self: *NullSink) void {
        _ = self;
    }

    pub fn asVideoSink(self: *NullSink) VideoSink {
        return VideoSink{
            .ptr = self,
            .vtable = &.{
                .writeFrame = writeFrameImpl,
                .flush = flushImpl,
                .deinit = deinitImpl,
            },
        };
    }

    pub fn asAudioSink(self: *NullSink) AudioSink {
        return AudioSink{
            .ptr = self,
            .vtable = &.{
                .writeSamples = writeSamplesImpl,
                .flush = flushAudioImpl,
                .deinit = deinitAudioImpl,
            },
        };
    }

    pub fn getFrameCount(self: *const NullSink) u64 {
        return self.frame_count;
    }

    pub fn getSampleCount(self: *const NullSink) u64 {
        return self.sample_count;
    }

    fn writeFrameImpl(ptr: *anyopaque, video_frame: frame.VideoFrame) !void {
        const self: *NullSink = @ptrCast(@alignCast(ptr));
        _ = video_frame;
        self.frame_count += 1;
    }

    fn writeSamplesImpl(ptr: *anyopaque, audio_frame: frame.AudioFrame) !void {
        const self: *NullSink = @ptrCast(@alignCast(ptr));
        _ = audio_frame;
        self.sample_count += 1;
    }

    fn flushImpl(ptr: *anyopaque) !void {
        _ = ptr;
    }

    fn flushAudioImpl(ptr: *anyopaque) !void {
        _ = ptr;
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *NullSink = @ptrCast(@alignCast(ptr));
        self.deinit();
    }

    fn deinitAudioImpl(ptr: *anyopaque) void {
        const self: *NullSink = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// File sink (write to file)
pub const FileSink = struct {
    allocator: std.mem.Allocator,
    file: ?std.Io.File,
    io: std.Io,
    bytes_written: u64,

    pub fn init(allocator: std.mem.Allocator, path: []const u8) !FileSink {
        return initWithIo(allocator, std.Io.Threaded.global_single_threaded.io(), path);
    }

    /// The supplied I/O interface must remain valid until `deinit` closes the file.
    pub fn initWithIo(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !FileSink {
        const file = try std.Io.Dir.cwd().createFile(io, path, .{});
        return .{
            .allocator = allocator,
            .file = file,
            .io = io,
            .bytes_written = 0,
        };
    }

    pub fn deinit(self: *FileSink) void {
        if (self.file) |file| file.close(self.io);
        self.file = null;
    }

    pub fn write(self: *FileSink, data: []const u8) !void {
        const file = self.file orelse return error.NotOpen;
        const next = std.math.add(u64, self.bytes_written, @intCast(data.len)) catch return error.FileTooBig;
        try file.writePositionalAll(self.io, data, self.bytes_written);
        self.bytes_written = next;
    }

    pub fn getBytesWritten(self: *const FileSink) u64 {
        return self.bytes_written;
    }
};

/// Memory buffer sink (write to growable buffer)
pub const BufferSink = struct {
    allocator: std.mem.Allocator,
    buffer: std.ArrayList(u8),

    pub fn init(allocator: std.mem.Allocator) BufferSink {
        return .{
            .allocator = allocator,
            .buffer = .empty,
        };
    }

    pub fn deinit(self: *BufferSink) void {
        self.buffer.deinit(self.allocator);
    }

    pub fn write(self: *BufferSink, data: []const u8) !void {
        try self.buffer.appendSlice(self.allocator, data);
    }

    pub fn getBuffer(self: *const BufferSink) []const u8 {
        return self.buffer.items;
    }

    pub fn getSize(self: *const BufferSink) usize {
        return self.buffer.items.len;
    }

    pub fn clear(self: *BufferSink) void {
        self.buffer.clearRetainingCapacity();
    }
};

test "VideoFrameSink, ImageSequenceSink, AudioSampleSink, WaveformSink, NullSink, BufferSink" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(root);
    const img_prefix = try std.fs.path.join(allocator, &.{ root, "frame" });
    defer allocator.free(img_prefix);

    var vf = try frame.VideoFrame.init(allocator, 8, 8, .rgba32);
    defer vf.deinit();
    if (vf.getPlane(0)) |p| {
        var i: usize = 0;
        while (i + 3 < p.len) : (i += 4) {
            p[i] = 180;
            p[i + 1] = 90;
            p[i + 2] = 40;
            p[i + 3] = 255;
        }
    }

    var v_sink = VideoFrameSink.init(allocator);
    defer v_sink.deinit();
    try v_sink.asVideoSink().writeFrame(vf);
    try std.testing.expectEqual(@as(usize, 1), v_sink.getFrames().len);

    var img_sink = ImageSequenceSink.initWithIo(allocator, io, img_prefix, "jpg");
    try img_sink.asVideoSink().writeFrame(vf);
    try std.testing.expectEqual(@as(u32, 1), img_sink.frame_count);

    // Verify real JPEG was written and decodes cleanly
    const jpg_path = try std.fmt.allocPrint(allocator, "{s}_0000.jpg", .{img_prefix});
    defer allocator.free(jpg_path);
    const jpg_bytes = try std.Io.Dir.cwd().readFileAlloc(io, jpg_path, allocator, .limited(1024 * 1024));
    defer allocator.free(jpg_bytes);
    try std.testing.expect(mjpeg.isJpeg(jpg_bytes));
    var dec = mjpeg.MjpegDecoder.init(allocator);
    const decoded_rgb = try dec.decodeFrame(jpg_bytes);
    defer allocator.free(decoded_rgb);
    try std.testing.expectEqual(@as(usize, 8 * 8 * 3), decoded_rgb.len);

    // Also verify lossless PNG export (preserves RGBA32 alpha)
    var png_sink = ImageSequenceSink.initWithIo(allocator, io, img_prefix, "png");
    try png_sink.asVideoSink().writeFrame(vf);
    const png_path = try std.fmt.allocPrint(allocator, "{s}_0000.png", .{img_prefix});
    defer allocator.free(png_path);
    const png_bytes = try std.Io.Dir.cwd().readFileAlloc(io, png_path, allocator, .limited(1024 * 1024));
    defer allocator.free(png_bytes);
    try std.testing.expect(png.isPng(png_bytes));
    var dec_png = try png.decode(allocator, png_bytes);
    defer dec_png.deinit();
    try std.testing.expectEqual(@as(u32, 8), dec_png.width);
    try std.testing.expectEqual(@as(u32, 8), dec_png.height);
    try std.testing.expectEqual(@as(u8, 4), dec_png.channels);
    try std.testing.expectEqual(@as(u8, 180), dec_png.pixels[0]);
    try std.testing.expectEqual(@as(u8, 90), dec_png.pixels[1]);
    try std.testing.expectEqual(@as(u8, 40), dec_png.pixels[2]);
    try std.testing.expectEqual(@as(u8, 255), dec_png.pixels[3]);

    // Also verify PPM export
    var ppm_sink = ImageSequenceSink.initWithIo(allocator, io, img_prefix, "ppm");
    try ppm_sink.asVideoSink().writeFrame(vf);
    const ppm_path = try std.fmt.allocPrint(allocator, "{s}_0000.ppm", .{img_prefix});
    defer allocator.free(ppm_path);
    const ppm_bytes = try std.Io.Dir.cwd().readFileAlloc(io, ppm_path, allocator, .limited(1024 * 1024));
    defer allocator.free(ppm_bytes);
    try std.testing.expect(std.mem.startsWith(u8, ppm_bytes, "P6\n8 8\n255\n"));

    var af = try frame.AudioFrame.init(allocator, 8, .f32le, 2, 48000);
    defer af.deinit();
    for (0..8) |i| {
        af.setSampleF32(0, @intCast(i), 0.5);
        af.setSampleF32(1, @intCast(i), -0.5);
    }

    var a_sink = AudioSampleSink.init(allocator, 48000, 2);
    defer a_sink.deinit();
    try a_sink.asAudioSink().writeSamples(af);
    try std.testing.expectEqual(@as(usize, 8), a_sink.getFrameCount());

    var w_sink = WaveformSink.init(allocator, 48000, 2, 4);
    defer w_sink.deinit();
    try w_sink.asAudioSink().writeSamples(af);
    try std.testing.expectEqual(@as(usize, 2), w_sink.getPeaks().len);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), w_sink.getPeaks()[0].rms, 0.001);

    var w_zero = WaveformSink.init(allocator, 48000, 2, 0);
    defer w_zero.deinit();
    try w_zero.asAudioSink().writeSamples(af);
    try std.testing.expectEqual(@as(usize, 0), w_zero.getPeaks().len);

    var w_huge = WaveformSink.init(allocator, 48000, 2, std.math.maxInt(usize));
    defer w_huge.deinit();
    try w_huge.asAudioSink().writeSamples(af);
    try std.testing.expectEqual(@as(usize, 1), w_huge.getPeaks().len);

    var n_sink = NullSink.init();
    try n_sink.asVideoSink().writeFrame(vf);
    try n_sink.asAudioSink().writeSamples(af);
    try std.testing.expectEqual(@as(u64, 1), n_sink.getFrameCount());
    try std.testing.expectEqual(@as(u64, 1), n_sink.getSampleCount());

    var b_sink = BufferSink.init(allocator);
    defer b_sink.deinit();
    try b_sink.write("abc");
    try std.testing.expectEqualStrings("abc", b_sink.getBuffer());
}
