const std = @import("std");
const types = @import("../core/types.zig");
const frame = @import("../core/frame.zig");

fn validFps(r: types.Rational) ?f64 {
    if (r.num <= 0 or r.denom <= 0) return null;
    const fps = @as(f64, @floatFromInt(r.num)) / @as(f64, @floatFromInt(r.denom));
    if (!std.math.isFinite(fps) or fps <= 0.0) return null;
    return fps;
}

fn frameIndexToUs(frame_idx: u64, r: types.Rational) u64 {
    if (r.num <= 0 or r.denom <= 0) return 0;
    const num: u128 = @intCast(r.num);
    const den: u128 = @intCast(r.denom);
    const us = (@as(u128, frame_idx) * den * 1_000_000) / num;
    return @intCast(@min(us, std.math.maxInt(u64)));
}

fn frameDurationUs(r: types.Rational) u64 {
    return frameIndexToUs(1, r);
}

fn totalFramesForDuration(duration_us: u64, r: types.Rational) u64 {
    if (r.num <= 0 or r.denom <= 0) return 0;
    const num: u128 = @intCast(r.num);
    const den: u128 = @intCast(r.denom);
    const total = (@as(u128, duration_us) * num) / (den * 1_000_000);
    return @intCast(@min(total, std.math.maxInt(u64)));
}

fn samplesForDuration(duration_us: u64, sample_rate: u32) u64 {
    if (sample_rate == 0) return 0;
    const total = (@as(u128, duration_us) * sample_rate) / 1_000_000;
    return @intCast(@min(total, std.math.maxInt(u64)));
}

fn sampleIndexToUs(sample_idx: u64, sample_rate: u32) u64 {
    if (sample_rate == 0) return 0;
    const us = (@as(u128, sample_idx) * 1_000_000) / sample_rate;
    return @intCast(@min(us, std.math.maxInt(u64)));
}

fn clampTimestamp(us: u64) types.Timestamp {
    return types.Timestamp.fromMicroseconds(@intCast(@min(us, @as(u64, std.math.maxInt(i64)))));
}

/// Video source interface
pub const VideoSource = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const Resolution = struct {
        width: u32,
        height: u32,
    };

    pub const VTable = struct {
        getNextFrame: *const fn (ptr: *anyopaque) anyerror!?frame.VideoFrame,
        reset: *const fn (ptr: *anyopaque) anyerror!void,
        getDuration: *const fn (ptr: *anyopaque) u64,
        getFrameRate: *const fn (ptr: *anyopaque) types.Rational,
        getResolution: *const fn (ptr: *anyopaque) Resolution,
        deinit: *const fn (ptr: *anyopaque) void,
    };

    pub fn getNextFrame(self: VideoSource) !?frame.VideoFrame {
        return self.vtable.getNextFrame(self.ptr);
    }

    pub fn reset(self: VideoSource) !void {
        return self.vtable.reset(self.ptr);
    }

    pub fn getDuration(self: VideoSource) u64 {
        return self.vtable.getDuration(self.ptr);
    }

    pub fn getFrameRate(self: VideoSource) types.Rational {
        return self.vtable.getFrameRate(self.ptr);
    }

    pub fn getResolution(self: VideoSource) Resolution {
        return self.vtable.getResolution(self.ptr);
    }

    pub fn deinit(self: VideoSource) void {
        self.vtable.deinit(self.ptr);
    }
};

/// Audio source interface
pub const AudioSource = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        getNextSamples: *const fn (ptr: *anyopaque, sample_count: usize) anyerror!?frame.AudioFrame,
        reset: *const fn (ptr: *anyopaque) anyerror!void,
        getSampleRate: *const fn (ptr: *anyopaque) u32,
        getChannelCount: *const fn (ptr: *anyopaque) u8,
        getDuration: *const fn (ptr: *anyopaque) u64,
        deinit: *const fn (ptr: *anyopaque) void,
    };

    pub fn getNextSamples(self: AudioSource, sample_count: usize) !?frame.AudioFrame {
        return self.vtable.getNextSamples(self.ptr, sample_count);
    }

    pub fn reset(self: AudioSource) !void {
        return self.vtable.reset(self.ptr);
    }

    pub fn getSampleRate(self: AudioSource) u32 {
        return self.vtable.getSampleRate(self.ptr);
    }

    pub fn getChannelCount(self: AudioSource) u8 {
        return self.vtable.getChannelCount(self.ptr);
    }

    pub fn getDuration(self: AudioSource) u64 {
        return self.vtable.getDuration(self.ptr);
    }

    pub fn deinit(self: AudioSource) void {
        self.vtable.deinit(self.ptr);
    }
};

/// Image sequence source (create video from images)
pub const ImageSequenceSource = struct {
    allocator: std.mem.Allocator,
    image_paths: [][]const u8,
    current_index: usize,
    frame_rate: types.Rational,
    width: u32,
    height: u32,

    pub fn init(allocator: std.mem.Allocator, image_paths: [][]const u8, frame_rate: types.Rational) !ImageSequenceSource {
        if (image_paths.len == 0) return error.NoImages;

        // Would load first image to get dimensions
        return ImageSequenceSource{
            .allocator = allocator,
            .image_paths = image_paths,
            .current_index = 0,
            .frame_rate = frame_rate,
            .width = 1920, // Would get from first image
            .height = 1080,
        };
    }

    pub fn deinit(self: *ImageSequenceSource) void {
        _ = self;
    }

    pub fn asVideoSource(self: *ImageSequenceSource) VideoSource {
        return VideoSource{
            .ptr = self,
            .vtable = &.{
                .getNextFrame = getNextFrameImpl,
                .reset = resetImpl,
                .getDuration = getDurationImpl,
                .getFrameRate = getFrameRateImpl,
                .getResolution = getResolutionImpl,
                .deinit = deinitImpl,
            },
        };
    }

    fn getNextFrameImpl(ptr: *anyopaque) !?frame.VideoFrame {
        const self: *ImageSequenceSource = @ptrCast(@alignCast(ptr));

        if (self.current_index >= self.image_paths.len) return null;

        const image_path = self.image_paths[self.current_index];

        // Load image file
        const io = std.Io.Threaded.global_single_threaded.io();
        const image_data = try std.Io.Dir.cwd().readFileAlloc(io, image_path, self.allocator, .limited(64 * 1024 * 1024));
        defer self.allocator.free(image_data);

        // Create video frame (assuming RGB24 format from image decode)
        // In a real implementation, would use packages/image to decode
        var video_frame = try frame.VideoFrame.init(self.allocator, self.width, self.height, .rgb24);

        // Set timestamp based on frame index and frame rate
        const timestamp_us = frameIndexToUs(self.current_index, self.frame_rate);
        video_frame.pts = clampTimestamp(timestamp_us);
        video_frame.duration = types.Duration.fromMicroseconds(frameDurationUs(self.frame_rate));

        video_frame.is_key_frame = true;
        video_frame.decode_order = self.current_index;
        video_frame.display_order = self.current_index;

        self.current_index += 1;

        return video_frame;
    }

    fn resetImpl(ptr: *anyopaque) !void {
        const self: *ImageSequenceSource = @ptrCast(@alignCast(ptr));
        self.current_index = 0;
    }

    fn getDurationImpl(ptr: *anyopaque) u64 {
        const self: *ImageSequenceSource = @ptrCast(@alignCast(ptr));
        return frameIndexToUs(self.image_paths.len, self.frame_rate);
    }

    fn getFrameRateImpl(ptr: *anyopaque) types.Rational {
        const self: *ImageSequenceSource = @ptrCast(@alignCast(ptr));
        return self.frame_rate;
    }

    fn getResolutionImpl(ptr: *anyopaque) VideoSource.Resolution {
        const self: *ImageSequenceSource = @ptrCast(@alignCast(ptr));
        return .{ .width = self.width, .height = self.height };
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *ImageSequenceSource = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// Canvas source (procedural frame generation)
pub const CanvasSource = struct {
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    frame_rate: types.Rational,
    duration_us: u64,
    current_frame: u64,
    render_callback: *const fn (frame_number: u64, pixels: []u8, user_data: ?*anyopaque) anyerror!void,
    user_data: ?*anyopaque,

    pub fn init(
        allocator: std.mem.Allocator,
        width: u32,
        height: u32,
        frame_rate: types.Rational,
        duration_us: u64,
        render_callback: *const fn (frame_number: u64, pixels: []u8, user_data: ?*anyopaque) anyerror!void,
        user_data: ?*anyopaque,
    ) CanvasSource {
        return .{
            .allocator = allocator,
            .width = width,
            .height = height,
            .frame_rate = frame_rate,
            .duration_us = duration_us,
            .current_frame = 0,
            .render_callback = render_callback,
            .user_data = user_data,
        };
    }

    pub fn deinit(self: *CanvasSource) void {
        _ = self;
    }

    pub fn asVideoSource(self: *CanvasSource) VideoSource {
        return VideoSource{
            .ptr = self,
            .vtable = &.{
                .getNextFrame = getNextFrameImpl,
                .reset = resetImpl,
                .getDuration = getDurationImpl,
                .getFrameRate = getFrameRateImpl,
                .getResolution = getResolutionImpl,
                .deinit = deinitImpl,
            },
        };
    }

    fn getNextFrameImpl(ptr: *anyopaque) !?frame.VideoFrame {
        const self: *CanvasSource = @ptrCast(@alignCast(ptr));

        if (validFps(self.frame_rate) == null) return null;
        const total_frames = totalFramesForDuration(self.duration_us, self.frame_rate);

        if (self.current_frame >= total_frames) return null;

        // Create video frame with RGBA format
        var video_frame = try frame.VideoFrame.init(self.allocator, self.width, self.height, .rgba32);
        errdefer video_frame.deinit();

        // Call render callback to fill the frame data
        try self.render_callback(self.current_frame, video_frame.data, self.user_data);

        // Set frame metadata
        video_frame.pts = clampTimestamp(frameIndexToUs(self.current_frame, self.frame_rate));
        video_frame.duration = types.Duration.fromMicroseconds(frameDurationUs(self.frame_rate));

        video_frame.is_key_frame = true;
        video_frame.decode_order = self.current_frame;
        video_frame.display_order = self.current_frame;

        self.current_frame += 1;

        return video_frame;
    }

    fn resetImpl(ptr: *anyopaque) !void {
        const self: *CanvasSource = @ptrCast(@alignCast(ptr));
        self.current_frame = 0;
    }

    fn getDurationImpl(ptr: *anyopaque) u64 {
        const self: *CanvasSource = @ptrCast(@alignCast(ptr));
        return self.duration_us;
    }

    fn getFrameRateImpl(ptr: *anyopaque) types.Rational {
        const self: *CanvasSource = @ptrCast(@alignCast(ptr));
        return self.frame_rate;
    }

    fn getResolutionImpl(ptr: *anyopaque) VideoSource.Resolution {
        const self: *CanvasSource = @ptrCast(@alignCast(ptr));
        return .{ .width = self.width, .height = self.height };
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *CanvasSource = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// Tone generator audio source
pub const ToneGeneratorSource = struct {
    allocator: std.mem.Allocator,
    frequency_hz: f32,
    sample_rate: u32,
    channels: u8,
    duration_us: u64,
    samples_generated: u64,
    amplitude: f32,

    pub fn init(allocator: std.mem.Allocator, frequency_hz: f32, sample_rate: u32, channels: u8, duration_us: u64) ToneGeneratorSource {
        return .{
            .allocator = allocator,
            .frequency_hz = frequency_hz,
            .sample_rate = sample_rate,
            .channels = channels,
            .duration_us = duration_us,
            .samples_generated = 0,
            .amplitude = 0.5, // -6dB
        };
    }

    pub fn deinit(self: *ToneGeneratorSource) void {
        _ = self;
    }

    pub fn asAudioSource(self: *ToneGeneratorSource) AudioSource {
        return AudioSource{
            .ptr = self,
            .vtable = &.{
                .getNextSamples = getNextSamplesImpl,
                .reset = resetImpl,
                .getSampleRate = getSampleRateImpl,
                .getChannelCount = getChannelCountImpl,
                .getDuration = getDurationImpl,
                .deinit = deinitImpl,
            },
        };
    }

    fn getNextSamplesImpl(ptr: *anyopaque, sample_count: usize) !?frame.AudioFrame {
        const self: *ToneGeneratorSource = @ptrCast(@alignCast(ptr));

        if (self.sample_rate == 0 or self.channels == 0 or sample_count == 0) return null;
        const total_samples = samplesForDuration(self.duration_us, self.sample_rate);

        if (self.samples_generated >= total_samples) return null;

        const remaining = total_samples - self.samples_generated;
        const samples_to_generate: u32 = @intCast(@min(
            @min(@as(u64, sample_count), remaining),
            @as(u64, std.math.maxInt(u32)),
        ));

        // Create audio frame (f32 planar format)
        var audio_frame = try frame.AudioFrame.init(
            self.allocator,
            samples_to_generate,
            .f32p,
            self.channels,
            self.sample_rate,
        );
        errdefer audio_frame.deinit();

        const angular_frequency = 2.0 * std.math.pi * self.frequency_hz / @as(f32, @floatFromInt(self.sample_rate));

        // Generate sine wave for each channel
        for (0..self.channels) |ch| {
            for (0..samples_to_generate) |i| {
                const sample_index = self.samples_generated + i;
                const t = @as(f32, @floatFromInt(sample_index));
                const value = self.amplitude * @sin(angular_frequency * t);

                audio_frame.setSampleF32(@intCast(ch), @intCast(i), value);
            }
        }

        // Set timestamp
        audio_frame.pts = clampTimestamp(sampleIndexToUs(self.samples_generated, self.sample_rate));

        self.samples_generated += samples_to_generate;

        return audio_frame;
    }

    fn resetImpl(ptr: *anyopaque) !void {
        const self: *ToneGeneratorSource = @ptrCast(@alignCast(ptr));
        self.samples_generated = 0;
    }

    fn getSampleRateImpl(ptr: *anyopaque) u32 {
        const self: *ToneGeneratorSource = @ptrCast(@alignCast(ptr));
        return self.sample_rate;
    }

    fn getChannelCountImpl(ptr: *anyopaque) u8 {
        const self: *ToneGeneratorSource = @ptrCast(@alignCast(ptr));
        return self.channels;
    }

    fn getDurationImpl(ptr: *anyopaque) u64 {
        const self: *ToneGeneratorSource = @ptrCast(@alignCast(ptr));
        return self.duration_us;
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *ToneGeneratorSource = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// Silence audio source
pub const SilenceSource = struct {
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
    duration_us: u64,
    samples_generated: u64,

    pub fn init(allocator: std.mem.Allocator, sample_rate: u32, channels: u8, duration_us: u64) SilenceSource {
        return .{
            .allocator = allocator,
            .sample_rate = sample_rate,
            .channels = channels,
            .duration_us = duration_us,
            .samples_generated = 0,
        };
    }

    pub fn deinit(self: *SilenceSource) void {
        _ = self;
    }

    pub fn asAudioSource(self: *SilenceSource) AudioSource {
        return AudioSource{
            .ptr = self,
            .vtable = &.{
                .getNextSamples = getNextSamplesImpl,
                .reset = resetImpl,
                .getSampleRate = getSampleRateImpl,
                .getChannelCount = getChannelCountImpl,
                .getDuration = getDurationImpl,
                .deinit = deinitImpl,
            },
        };
    }

    fn getNextSamplesImpl(ptr: *anyopaque, sample_count: usize) !?frame.AudioFrame {
        const self: *SilenceSource = @ptrCast(@alignCast(ptr));

        if (self.sample_rate == 0 or self.channels == 0 or sample_count == 0) return null;
        const total_samples = samplesForDuration(self.duration_us, self.sample_rate);

        if (self.samples_generated >= total_samples) return null;

        const remaining = total_samples - self.samples_generated;
        const samples_to_generate: u32 = @intCast(@min(
            @min(@as(u64, sample_count), remaining),
            @as(u64, std.math.maxInt(u32)),
        ));

        // Create audio frame (f32 planar format)
        var audio_frame = try frame.AudioFrame.init(
            self.allocator,
            samples_to_generate,
            .f32p,
            self.channels,
            self.sample_rate,
        );
        errdefer audio_frame.deinit();

        // Frame is already zero-initialized, so silence is automatic
        // Just set timestamp
        audio_frame.pts = clampTimestamp(sampleIndexToUs(self.samples_generated, self.sample_rate));

        self.samples_generated += samples_to_generate;

        return audio_frame;
    }

    fn resetImpl(ptr: *anyopaque) !void {
        const self: *SilenceSource = @ptrCast(@alignCast(ptr));
        self.samples_generated = 0;
    }

    fn getSampleRateImpl(ptr: *anyopaque) u32 {
        const self: *SilenceSource = @ptrCast(@alignCast(ptr));
        return self.sample_rate;
    }

    fn getChannelCountImpl(ptr: *anyopaque) u8 {
        const self: *SilenceSource = @ptrCast(@alignCast(ptr));
        return self.channels;
    }

    fn getDurationImpl(ptr: *anyopaque) u64 {
        const self: *SilenceSource = @ptrCast(@alignCast(ptr));
        return self.duration_us;
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *SilenceSource = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// Raw video source (from pixel buffers)
pub const RawVideoSource = struct {
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    pixel_format: types.PixelFormat,
    frame_rate: types.Rational,
    frames: [][]const u8,
    current_frame: usize,

    pub fn init(
        allocator: std.mem.Allocator,
        width: u32,
        height: u32,
        pixel_format: types.PixelFormat,
        frame_rate: types.Rational,
        frames: [][]const u8,
    ) RawVideoSource {
        return .{
            .allocator = allocator,
            .width = width,
            .height = height,
            .pixel_format = pixel_format,
            .frame_rate = frame_rate,
            .frames = frames,
            .current_frame = 0,
        };
    }

    pub fn deinit(self: *RawVideoSource) void {
        _ = self;
    }

    pub fn asVideoSource(self: *RawVideoSource) VideoSource {
        return VideoSource{
            .ptr = self,
            .vtable = &.{
                .getNextFrame = getNextFrameImpl,
                .reset = resetImpl,
                .getDuration = getDurationImpl,
                .getFrameRate = getFrameRateImpl,
                .getResolution = getResolutionImpl,
                .deinit = deinitImpl,
            },
        };
    }

    fn getNextFrameImpl(ptr: *anyopaque) !?frame.VideoFrame {
        const self: *RawVideoSource = @ptrCast(@alignCast(ptr));

        if (self.current_frame >= self.frames.len) return null;

        const pixel_data = self.frames[self.current_frame];

        // Create video frame and copy data
        var video_frame = try frame.VideoFrame.init(self.allocator, self.width, self.height, self.pixel_format);
        errdefer video_frame.deinit();

        // Copy pixel data into frame
        const copy_size = @min(pixel_data.len, video_frame.data.len);
        @memcpy(video_frame.data[0..copy_size], pixel_data[0..copy_size]);

        // Set frame metadata
        video_frame.pts = clampTimestamp(frameIndexToUs(self.current_frame, self.frame_rate));
        video_frame.duration = types.Duration.fromMicroseconds(frameDurationUs(self.frame_rate));

        video_frame.is_key_frame = true;
        video_frame.decode_order = @intCast(self.current_frame);
        video_frame.display_order = @intCast(self.current_frame);

        self.current_frame += 1;

        return video_frame;
    }

    fn resetImpl(ptr: *anyopaque) !void {
        const self: *RawVideoSource = @ptrCast(@alignCast(ptr));
        self.current_frame = 0;
    }

    fn getDurationImpl(ptr: *anyopaque) u64 {
        const self: *RawVideoSource = @ptrCast(@alignCast(ptr));
        return frameIndexToUs(self.frames.len, self.frame_rate);
    }

    fn getFrameRateImpl(ptr: *anyopaque) types.Rational {
        const self: *RawVideoSource = @ptrCast(@alignCast(ptr));
        return self.frame_rate;
    }

    fn getResolutionImpl(ptr: *anyopaque) VideoSource.Resolution {
        const self: *RawVideoSource = @ptrCast(@alignCast(ptr));
        return .{ .width = self.width, .height = self.height };
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *RawVideoSource = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

/// Raw audio source (from sample buffers)
pub const RawAudioSource = struct {
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
    samples: []f32,
    current_sample: usize,

    pub fn init(allocator: std.mem.Allocator, sample_rate: u32, channels: u8, samples: []f32) RawAudioSource {
        return .{
            .allocator = allocator,
            .sample_rate = sample_rate,
            .channels = channels,
            .samples = samples,
            .current_sample = 0,
        };
    }

    pub fn deinit(self: *RawAudioSource) void {
        _ = self;
    }

    pub fn asAudioSource(self: *RawAudioSource) AudioSource {
        return AudioSource{
            .ptr = self,
            .vtable = &.{
                .getNextSamples = getNextSamplesImpl,
                .reset = resetImpl,
                .getSampleRate = getSampleRateImpl,
                .getChannelCount = getChannelCountImpl,
                .getDuration = getDurationImpl,
                .deinit = deinitImpl,
            },
        };
    }

    fn getNextSamplesImpl(ptr: *anyopaque, sample_count: usize) !?frame.AudioFrame {
        const self: *RawAudioSource = @ptrCast(@alignCast(ptr));

        if (self.channels == 0 or self.sample_rate == 0 or sample_count == 0) return null;
        const total_frames = self.samples.len / self.channels;
        if (self.current_sample >= total_frames) return null;

        const frames_to_read: u32 = @intCast(@min(
            @min(sample_count, total_frames - self.current_sample),
            @as(usize, std.math.maxInt(u32)),
        ));

        // Create audio frame (f32 interleaved format)
        var audio_frame = try frame.AudioFrame.init(
            self.allocator,
            frames_to_read,
            .f32le,
            self.channels,
            self.sample_rate,
        );
        errdefer audio_frame.deinit();

        // Copy sample data from source buffer
        const start_idx = self.current_sample * self.channels;

        for (0..frames_to_read) |frame_idx| {
            for (0..self.channels) |ch| {
                const src_idx = start_idx + frame_idx * self.channels + ch;
                const sample_value = if (src_idx < self.samples.len) self.samples[src_idx] else 0.0;
                audio_frame.setSampleF32(@intCast(ch), @intCast(frame_idx), sample_value);
            }
        }

        // Set timestamp
        audio_frame.pts = clampTimestamp(sampleIndexToUs(self.current_sample, self.sample_rate));

        self.current_sample += frames_to_read;

        return audio_frame;
    }

    fn resetImpl(ptr: *anyopaque) !void {
        const self: *RawAudioSource = @ptrCast(@alignCast(ptr));
        self.current_sample = 0;
    }

    fn getSampleRateImpl(ptr: *anyopaque) u32 {
        const self: *RawAudioSource = @ptrCast(@alignCast(ptr));
        return self.sample_rate;
    }

    fn getChannelCountImpl(ptr: *anyopaque) u8 {
        const self: *RawAudioSource = @ptrCast(@alignCast(ptr));
        return self.channels;
    }

    fn getDurationImpl(ptr: *anyopaque) u64 {
        const self: *RawAudioSource = @ptrCast(@alignCast(ptr));
        if (self.channels == 0 or self.sample_rate == 0) return 0;
        const total_samples = self.samples.len / self.channels;
        return sampleIndexToUs(total_samples, self.sample_rate);
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *RawAudioSource = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

test "CanvasSource, ToneGeneratorSource, SilenceSource, RawVideoSource, RawAudioSource" {
    const allocator = std.testing.allocator;

    const Cb = struct {
        fn render(frame_num: u64, pixels: []u8, _: ?*anyopaque) !void {
            @memset(pixels, @truncate(frame_num + 1));
        }
    };

    var canvas = CanvasSource.init(allocator, 4, 2, types.Rational.FPS_30, 100_000, Cb.render, null);
    const vsrc = canvas.asVideoSource();
    var vf = (try vsrc.getNextFrame()).?;
    defer vf.deinit();
    try std.testing.expectEqual(@as(u8, 1), vf.data[0]);
    try vsrc.reset();

    var tone = ToneGeneratorSource.init(allocator, 440.0, 48000, 2, 10_000);
    const asrc = tone.asAudioSource();
    var af = (try asrc.getNextSamples(256)).?;
    defer af.deinit();
    try std.testing.expectEqual(@as(u32, 256), af.num_samples);
    try std.testing.expect(af.getSampleF32(0, 10).? > 0.0);

    var silence = SilenceSource.init(allocator, 48000, 1, 10_000);
    const ssrc = silence.asAudioSource();
    var sf = (try ssrc.getNextSamples(128)).?;
    defer sf.deinit();
    try std.testing.expectEqual(@as(f32, 0.0), sf.getSampleF32(0, 0).?);

    const buf0 = [_]u8{ 10, 20, 30, 40, 10, 20, 30, 40, 10, 20, 30, 40, 10, 20, 30, 40 };
    var raw_frames = [_][]const u8{&buf0};
    var rv = RawVideoSource.init(allocator, 2, 2, .rgba32, types.Rational.FPS_30, &raw_frames);
    var rvf = (try rv.asVideoSource().getNextFrame()).?;
    defer rvf.deinit();
    try std.testing.expectEqual(@as(u8, 10), rvf.data[0]);

    var raw_pcm = [_]f32{ 0.25, -0.25, 0.5, -0.5 };
    var ra = RawAudioSource.init(allocator, 48000, 2, &raw_pcm);
    var raf = (try ra.asAudioSource().getNextSamples(2)).?;
    defer raf.deinit();
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), raf.getSampleF32(0, 1).?, 0.001);

    // Invalid rates/channels must return null/0 rather than dividing by zero
    var bad_canvas = CanvasSource.init(allocator, 4, 2, .{ .num = 0, .denom = 0 }, 100_000, Cb.render, null);
    try std.testing.expect((try bad_canvas.asVideoSource().getNextFrame()) == null);

    var bad_tone = ToneGeneratorSource.init(allocator, 440.0, 0, 2, 10_000);
    try std.testing.expect((try bad_tone.asAudioSource().getNextSamples(64)) == null);

    var bad_raw_audio = RawAudioSource.init(allocator, 0, 0, &raw_pcm);
    try std.testing.expectEqual(@as(u64, 0), bad_raw_audio.asAudioSource().getDuration());
    try std.testing.expect((try bad_raw_audio.asAudioSource().getNextSamples(64)) == null);
}
