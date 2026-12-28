// Home Video Library - Audio Resampling
// Sample rate conversion with various quality levels

const std = @import("std");
const types = @import("../../core/types.zig");
const frame = @import("../../core/frame.zig");
const err = @import("../../core/error.zig");

const VideoError = err.VideoError;
const AudioFrame = frame.AudioFrame;
const SampleFormat = types.SampleFormat;

// ============================================================================
// Resample Quality
// ============================================================================

pub const ResampleQuality = enum {
    /// Fast but lower quality (linear interpolation)
    low,
    /// Balanced (cubic interpolation)
    medium,
    /// High quality (sinc interpolation)
    high,
};

// ============================================================================
// Resample Filter
// ============================================================================

pub const ResampleFilter = struct {
    target_rate: u32,
    quality: ResampleQuality,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, target_rate: u32, quality: ResampleQuality) Self {
        return .{
            .target_rate = target_rate,
            .quality = quality,
            .allocator = allocator,
        };
    }

    /// Resample an audio frame to the target sample rate
    pub fn apply(self: *const Self, input: *const AudioFrame) !AudioFrame {
        if (input.sample_rate == 0 or self.target_rate == 0) return VideoError.InvalidSampleRate;
        if (input.channels == 0) return VideoError.InvalidChannelLayout;
        if (input.sample_rate == self.target_rate) {
            return try input.clone();
        }

        const ratio = @as(f64, @floatFromInt(self.target_rate)) / @as(f64, @floatFromInt(input.sample_rate));
        const raw_samples = @ceil(@as(f64, @floatFromInt(input.num_samples)) * ratio);
        // Clamp to u32 range to avoid @intFromFloat UB on overflow.
        const output_samples: u32 = if (!std.math.isFinite(raw_samples) or raw_samples <= 0.0)
            0
        else if (raw_samples >= @as(f64, @floatFromInt(std.math.maxInt(u32))))
            std.math.maxInt(u32)
        else
            @intFromFloat(raw_samples);

        var output = try AudioFrame.init(
            self.allocator,
            output_samples,
            input.format,
            input.channels,
            self.target_rate,
        );
        errdefer output.deinit();

        switch (input.format) {
            .s16le, .s16be => try self.resampleS16(input, &output, ratio),
            .f32le, .f32be => try self.resampleF32(input, &output, ratio),
            else => return VideoError.UnsupportedSampleFormat,
        }

        output.pts = input.pts;
        output.sample_rate = self.target_rate;
        return output;
    }

    fn resampleS16(self: *const Self, input: *const AudioFrame, output: *AudioFrame, ratio: f64) !void {
        const src = input.data;
        const dst = output.data;
        const endian: std.builtin.Endian = if (input.format == .s16be) .big else .little;

        const channels = input.channels;
        const in_samples = input.num_samples;
        const out_samples = output.num_samples;

        for (0..out_samples) |out_idx| {
            const in_pos = @as(f64, @floatFromInt(out_idx)) / ratio;

            for (0..channels) |ch| {
                const sample = switch (self.quality) {
                    .low => self.interpolateLinearS16(src, endian, in_pos, ch, channels, in_samples),
                    .medium => self.interpolateCubicS16(src, endian, in_pos, ch, channels, in_samples),
                    .high => self.interpolateSincS16(src, endian, in_pos, ch, channels, in_samples),
                };

                setSampleS16(dst, endian, out_idx, ch, channels, clampI16(sample));
            }
        }
    }

    fn resampleF32(self: *const Self, input: *const AudioFrame, output: *AudioFrame, ratio: f64) !void {
        const src = input.data;
        const dst = output.data;
        const endian: std.builtin.Endian = if (input.format == .f32be) .big else .little;

        const channels = input.channels;
        const in_samples = input.num_samples;
        const out_samples = output.num_samples;

        for (0..out_samples) |out_idx| {
            const in_pos = @as(f64, @floatFromInt(out_idx)) / ratio;

            for (0..channels) |ch| {
                const sample = switch (self.quality) {
                    .low => self.interpolateLinearF32(src, endian, in_pos, ch, channels, in_samples),
                    .medium => self.interpolateCubicF32(src, endian, in_pos, ch, channels, in_samples),
                    .high => self.interpolateSincF32(src, endian, in_pos, ch, channels, in_samples),
                };

                const safe: f32 = if (std.math.isFinite(sample)) @floatCast(sample) else 0.0;
                const clamped = @max(-1.0, @min(1.0, safe));
                setSampleF32(dst, endian, out_idx, ch, channels, clamped);
            }
        }
    }

    fn safeFloorIndex(pos: f64, max_samples: u64) usize {
        if (!std.math.isFinite(pos) or max_samples == 0) return 0;
        const max_idx_u64 = max_samples - 1;
        const max_idx_f: f64 = @floatFromInt(max_idx_u64);
        const f = @floor(pos);
        if (f <= 0.0) return 0;
        if (f >= max_idx_f) return @intCast(@min(max_idx_u64, std.math.maxInt(usize)));
        return @intCast(@as(u64, @intFromFloat(f)));
    }

    // Linear interpolation (low quality)
    fn interpolateLinearS16(_: *const Self, src: []const u8, endian: std.builtin.Endian, pos: f64, ch: usize, channels: u8, max_samples: u64) f64 {
        if (max_samples == 0 or !std.math.isFinite(pos)) return 0;
        const idx0 = safeFloorIndex(pos, max_samples);
        const idx1: usize = @intCast(@min(@as(u64, idx0) +| 1, max_samples - 1));
        const frac = pos - @floor(pos);

        const s0 = getSampleS16(src, endian, idx0, ch, channels);
        const s1 = getSampleS16(src, endian, idx1, ch, channels);

        return s0 + (s1 - s0) * frac;
    }

    fn interpolateLinearF32(_: *const Self, src: []const u8, endian: std.builtin.Endian, pos: f64, ch: usize, channels: u8, max_samples: u64) f64 {
        if (max_samples == 0 or !std.math.isFinite(pos)) return 0;
        const idx0 = safeFloorIndex(pos, max_samples);
        const idx1: usize = @intCast(@min(@as(u64, idx0) +| 1, max_samples - 1));
        const frac = pos - @floor(pos);

        const s0 = getSampleF32(src, endian, idx0, ch, channels);
        const s1 = getSampleF32(src, endian, idx1, ch, channels);

        return s0 + (s1 - s0) * frac;
    }

    // Cubic interpolation (medium quality)
    fn interpolateCubicS16(_: *const Self, src: []const u8, endian: std.builtin.Endian, pos: f64, ch: usize, channels: u8, max_samples: u64) f64 {
        if (max_samples == 0 or !std.math.isFinite(pos)) return 0;
        const idx1 = safeFloorIndex(pos, max_samples);
        const idx0 = if (idx1 > 0) idx1 - 1 else 0;
        const idx2: usize = @intCast(@min(@as(u64, idx1) +| 1, max_samples - 1));
        const idx3: usize = @intCast(@min(@as(u64, idx1) +| 2, max_samples - 1));
        const frac = pos - @floor(pos);

        const s0 = getSampleS16(src, endian, idx0, ch, channels);
        const s1 = getSampleS16(src, endian, idx1, ch, channels);
        const s2 = getSampleS16(src, endian, idx2, ch, channels);
        const s3 = getSampleS16(src, endian, idx3, ch, channels);

        return cubicInterpolate(s0, s1, s2, s3, frac);
    }

    fn interpolateCubicF32(_: *const Self, src: []const u8, endian: std.builtin.Endian, pos: f64, ch: usize, channels: u8, max_samples: u64) f64 {
        if (max_samples == 0 or !std.math.isFinite(pos)) return 0;
        const idx1 = safeFloorIndex(pos, max_samples);
        const idx0 = if (idx1 > 0) idx1 - 1 else 0;
        const idx2: usize = @intCast(@min(@as(u64, idx1) +| 1, max_samples - 1));
        const idx3: usize = @intCast(@min(@as(u64, idx1) +| 2, max_samples - 1));
        const frac = pos - @floor(pos);

        const s0 = getSampleF32(src, endian, idx0, ch, channels);
        const s1 = getSampleF32(src, endian, idx1, ch, channels);
        const s2 = getSampleF32(src, endian, idx2, ch, channels);
        const s3 = getSampleF32(src, endian, idx3, ch, channels);

        return cubicInterpolate(s0, s1, s2, s3, frac);
    }

    // Sinc interpolation (high quality)
    fn interpolateSincS16(_: *const Self, src: []const u8, endian: std.builtin.Endian, pos: f64, ch: usize, channels: u8, max_samples: u64) f64 {
        if (max_samples == 0 or !std.math.isFinite(pos)) return 0;
        const floor_pos = @floor(pos);
        const frac = pos - floor_pos;
        const taps: i64 = 8; // Number of sinc lobes
        if (floor_pos < -@as(f64, @floatFromInt(taps)) or floor_pos > @as(f64, @floatFromInt(max_samples)) + @as(f64, @floatFromInt(taps))) {
            return 0;
        }
        const center: i128 = @intFromFloat(floor_pos);
        const max_i128: i128 = max_samples;

        var result: f64 = 0;
        var weight_sum: f64 = 0;

        var i: i64 = -taps + 1;
        while (i <= taps) : (i += 1) {
            const idx = center + i;
            if (idx >= 0 and idx < max_i128) {
                const x = @as(f64, @floatFromInt(i)) - frac;
                const w = sincWindow(x, taps);
                const sample = getSampleS16(src, endian, @intCast(idx), ch, channels);
                result += sample * w;
                weight_sum += w;
            }
        }

        return if (weight_sum > 0) result / weight_sum else 0;
    }

    fn interpolateSincF32(_: *const Self, src: []const u8, endian: std.builtin.Endian, pos: f64, ch: usize, channels: u8, max_samples: u64) f64 {
        if (max_samples == 0 or !std.math.isFinite(pos)) return 0;
        const floor_pos = @floor(pos);
        const frac = pos - floor_pos;
        const taps: i64 = 8;
        if (floor_pos < -@as(f64, @floatFromInt(taps)) or floor_pos > @as(f64, @floatFromInt(max_samples)) + @as(f64, @floatFromInt(taps))) {
            return 0;
        }
        const center: i128 = @intFromFloat(floor_pos);
        const max_i128: i128 = max_samples;

        var result: f64 = 0;
        var weight_sum: f64 = 0;

        var i: i64 = -taps + 1;
        while (i <= taps) : (i += 1) {
            const idx = center + i;
            if (idx >= 0 and idx < max_i128) {
                const x = @as(f64, @floatFromInt(i)) - frac;
                const w = sincWindow(x, taps);
                const sample = getSampleF32(src, endian, @intCast(idx), ch, channels);
                result += sample * w;
                weight_sum += w;
            }
        }

        return if (weight_sum > 0) result / weight_sum else 0;
    }
};

// ============================================================================
// Channel Mixer
// ============================================================================

pub const ChannelMixer = struct {
    target_channels: u8,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, target_channels: u8) Self {
        return .{
            .target_channels = target_channels,
            .allocator = allocator,
        };
    }

    /// Mix channels to target count
    pub fn apply(self: *const Self, input: *const AudioFrame) !AudioFrame {
        if (input.channels == 0 or self.target_channels == 0) {
            return VideoError.InvalidChannelLayout;
        }
        if (input.channels == self.target_channels) {
            return try input.clone();
        }

        var output = try AudioFrame.init(
            self.allocator,
            input.num_samples,
            input.format,
            self.target_channels,
            input.sample_rate,
        );
        errdefer output.deinit();

        switch (input.format) {
            .s16le, .s16be => try self.mixS16(input, &output),
            .f32le, .f32be => try self.mixF32(input, &output),
            else => return VideoError.UnsupportedSampleFormat,
        }

        output.pts = input.pts;
        output.sample_rate = input.sample_rate;
        return output;
    }

    fn mixS16(self: *const Self, input: *const AudioFrame, output: *AudioFrame) !void {
        const src = input.data;
        const dst = output.data;
        const endian: std.builtin.Endian = if (input.format == .s16be) .big else .little;
        const in_ch = input.channels;
        const out_ch = self.target_channels;

        for (0..input.num_samples) |sample_idx| {
            if (in_ch == 2 and out_ch == 1) {
                // Stereo to mono
                const l = getSampleS16(src, endian, sample_idx, 0, 2);
                const r = getSampleS16(src, endian, sample_idx, 1, 2);
                const mono = (l + r) / 2.0;
                setSampleS16(dst, endian, sample_idx, 0, 1, clampI16(mono));
            } else if (in_ch == 1 and out_ch == 2) {
                // Mono to stereo
                const mono = getSampleS16(src, endian, sample_idx, 0, 1);
                const s = clampI16(mono);
                setSampleS16(dst, endian, sample_idx, 0, 2, s);
                setSampleS16(dst, endian, sample_idx, 1, 2, s);
            } else {
                // Generic upmix/downmix
                for (0..out_ch) |ch| {
                    const src_ch = ch % in_ch;
                    const sample = getSampleS16(src, endian, sample_idx, src_ch, in_ch);
                    setSampleS16(dst, endian, sample_idx, ch, out_ch, clampI16(sample));
                }
            }
        }
    }

    fn mixF32(self: *const Self, input: *const AudioFrame, output: *AudioFrame) !void {
        const src = input.data;
        const dst = output.data;
        const endian: std.builtin.Endian = if (input.format == .f32be) .big else .little;
        const in_ch = input.channels;
        const out_ch = self.target_channels;

        for (0..input.num_samples) |sample_idx| {
            if (in_ch == 2 and out_ch == 1) {
                const l = getSampleF32(src, endian, sample_idx, 0, 2);
                const r = getSampleF32(src, endian, sample_idx, 1, 2);
                const mono = (l + r) / 2.0;
                setSampleF32(dst, endian, sample_idx, 0, 1, @floatCast(mono));
            } else if (in_ch == 1 and out_ch == 2) {
                const mono = getSampleF32(src, endian, sample_idx, 0, 1);
                setSampleF32(dst, endian, sample_idx, 0, 2, @floatCast(mono));
                setSampleF32(dst, endian, sample_idx, 1, 2, @floatCast(mono));
            } else {
                for (0..out_ch) |ch| {
                    const src_ch = ch % in_ch;
                    const sample = getSampleF32(src, endian, sample_idx, src_ch, in_ch);
                    setSampleF32(dst, endian, sample_idx, ch, out_ch, @floatCast(sample));
                }
            }
        }
    }
};

// ============================================================================
// Helper Functions
// ============================================================================

fn sampleByteOffset(sample_idx: usize, channel: usize, channels: u8, bytes_per_sample: usize) ?usize {
    const base = std.math.mul(usize, sample_idx, channels) catch return null;
    const elem = std.math.add(usize, base, channel) catch return null;
    return std.math.mul(usize, elem, bytes_per_sample) catch null;
}

fn getSampleS16(data: []const u8, endian: std.builtin.Endian, sample_idx: usize, channel: usize, channels: u8) f64 {
    const offset = sampleByteOffset(sample_idx, channel, channels, 2) orelse return 0;
    if (offset > data.len or data.len - offset < 2) return 0;
    const sample = std.mem.readInt(i16, data[offset..][0..2], endian);
    return @floatFromInt(sample);
}

fn setSampleS16(data: []u8, endian: std.builtin.Endian, sample_idx: usize, channel: usize, channels: u8, value: i16) void {
    const offset = sampleByteOffset(sample_idx, channel, channels, 2) orelse return;
    if (offset > data.len or data.len - offset < 2) return;
    std.mem.writeInt(i16, data[offset..][0..2], value, endian);
}

fn getSampleF32(data: []const u8, endian: std.builtin.Endian, sample_idx: usize, channel: usize, channels: u8) f64 {
    const offset = sampleByteOffset(sample_idx, channel, channels, 4) orelse return 0;
    if (offset > data.len or data.len - offset < 4) return 0;
    const sample: f32 = @bitCast(std.mem.readInt(u32, data[offset..][0..4], endian));
    return @floatCast(sample);
}

fn setSampleF32(data: []u8, endian: std.builtin.Endian, sample_idx: usize, channel: usize, channels: u8, value: f32) void {
    const offset = sampleByteOffset(sample_idx, channel, channels, 4) orelse return;
    if (offset > data.len or data.len - offset < 4) return;
    std.mem.writeInt(u32, data[offset..][0..4], @bitCast(value), endian);
}

fn cubicInterpolate(y0: f64, y1: f64, y2: f64, y3: f64, t: f64) f64 {
    const a0 = y3 - y2 - y0 + y1;
    const a1 = y0 - y1 - a0;
    const a2 = y2 - y0;
    const a3 = y1;

    return a0 * t * t * t + a1 * t * t + a2 * t + a3;
}

fn sincWindow(x: f64, taps: i32) f64 {
    if (x == 0) return 1;

    const a = @as(f64, @floatFromInt(taps));
    const pi_x = std.math.pi * x;

    // Lanczos window
    if (@abs(x) >= a) return 0;

    const sinc = @sin(pi_x) / pi_x;
    const window = @sin(pi_x / a) / (pi_x / a);
    return sinc * window;
}

fn clampI16(val: f64) i16 {
    if (!std.math.isFinite(val)) return 0;
    return @intFromFloat(@round(@max(-32768.0, @min(32767.0, val))));
}

// ============================================================================
// Tests
// ============================================================================

test "ResampleFilter initialization" {
    const allocator = std.testing.allocator;
    const filter = ResampleFilter.init(allocator, 48000, .high);

    try std.testing.expectEqual(@as(u32, 48000), filter.target_rate);
    try std.testing.expectEqual(ResampleQuality.high, filter.quality);
}

test "ChannelMixer initialization" {
    const allocator = std.testing.allocator;
    const mixer = ChannelMixer.init(allocator, 1);

    try std.testing.expectEqual(@as(u8, 1), mixer.target_channels);
}

test "cubicInterpolate" {
    // At t=0, should return y1
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), cubicInterpolate(1, 2, 3, 4, 0), 0.001);
    // At t=1, should return y2
    try std.testing.expectApproxEqAbs(@as(f64, 3.0), cubicInterpolate(1, 2, 3, 4, 1), 0.001);
}

test "sincWindow" {
    // At x=0, should return 1
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), sincWindow(0, 8), 0.001);
    // Outside window, should return 0
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), sincWindow(10, 8), 0.001);
}

test "clampI16" {
    try std.testing.expectEqual(@as(i16, 0), clampI16(0));
    try std.testing.expectEqual(@as(i16, 32767), clampI16(40000));
    try std.testing.expectEqual(@as(i16, -32768), clampI16(-40000));
    try std.testing.expectEqual(@as(i16, 0), clampI16(std.math.nan(f64)));
}

test "ResampleFilter qualities and ChannelMixer handle valid and invalid rates" {
    const allocator = std.testing.allocator;
    var input = try AudioFrame.init(allocator, 32, .f32le, 2, 24000);
    defer input.deinit();
    for (0..32) |i| {
        input.setSampleF32(0, @intCast(i), 0.25);
        input.setSampleF32(1, @intCast(i), -0.25);
    }

    inline for (.{ ResampleQuality.low, ResampleQuality.medium, ResampleQuality.high }) |q| {
        const rf = ResampleFilter.init(allocator, 48000, q);
        var out = try rf.apply(&input);
        defer out.deinit();
        try std.testing.expectEqual(@as(u32, 64), out.num_samples);
    }

    const zero_rate = ResampleFilter.init(allocator, 0, .low);
    try std.testing.expectError(VideoError.InvalidSampleRate, zero_rate.apply(&input));

    const mixer = ChannelMixer.init(allocator, 1);
    var mono = try mixer.apply(&input);
    defer mono.deinit();
    try std.testing.expectEqual(@as(u8, 1), mono.channels);
}
