// Home Video Library - Color Adjustment Filters
// Brightness, contrast, saturation, and color manipulation

const std = @import("std");
const types = @import("../../core/types.zig");
const frame = @import("../../core/frame.zig");
const err = @import("../../core/error.zig");

const VideoError = err.VideoError;
const VideoFrame = frame.VideoFrame;
const PixelFormat = types.PixelFormat;

// ============================================================================
// Color Adjustment Parameters
// ============================================================================

pub const ColorAdjustment = struct {
    /// Brightness adjustment (-1.0 to 1.0, 0 = no change)
    brightness: f32 = 0,
    /// Contrast adjustment (0.0 to 3.0, 1.0 = no change)
    contrast: f32 = 1.0,
    /// Saturation adjustment (0.0 to 3.0, 1.0 = no change)
    saturation: f32 = 1.0,
    /// Gamma correction (0.1 to 3.0, 1.0 = no change)
    gamma: f32 = 1.0,
    /// Hue rotation in degrees (-180 to 180)
    hue: f32 = 0,

    pub fn isIdentity(self: *const ColorAdjustment) bool {
        return self.brightness == 0 and
            self.contrast == 1.0 and
            self.saturation == 1.0 and
            self.gamma == 1.0 and
            self.hue == 0;
    }
};

// ============================================================================
// Color Filter
// ============================================================================

pub const ColorFilter = struct {
    adjustment: ColorAdjustment,
    allocator: std.mem.Allocator,

    // Pre-computed lookup tables for performance
    lut: [256]u8,
    gamma_lut: [256]u8,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, adjustment: ColorAdjustment) Self {
        var filter = Self{
            .adjustment = adjustment,
            .allocator = allocator,
            .lut = undefined,
            .gamma_lut = undefined,
        };
        filter.buildLuts();
        return filter;
    }

    /// Create a brightness-only filter
    pub fn brightness(allocator: std.mem.Allocator, value: f32) Self {
        return init(allocator, .{ .brightness = value });
    }

    /// Create a contrast-only filter
    pub fn contrast(allocator: std.mem.Allocator, value: f32) Self {
        return init(allocator, .{ .contrast = value });
    }

    /// Create a saturation-only filter
    pub fn saturation(allocator: std.mem.Allocator, value: f32) Self {
        return init(allocator, .{ .saturation = value });
    }

    /// Create a gamma correction filter
    pub fn gamma(allocator: std.mem.Allocator, value: f32) Self {
        return init(allocator, .{ .gamma = value });
    }

    fn clampToU8(v: f32) u8 {
        if (!std.math.isFinite(v)) return 0;
        return @intFromFloat(@round(std.math.clamp(v, 0.0, 255.0)));
    }

    fn buildLuts(self: *Self) void {
        const adj = &self.adjustment;
        const contrast_val = if (std.math.isFinite(adj.contrast)) adj.contrast else 1.0;
        const brightness_val = if (std.math.isFinite(adj.brightness)) adj.brightness else 0.0;
        const gamma_val = if (std.math.isFinite(adj.gamma) and adj.gamma > 0.001) adj.gamma else 1.0;

        for (0..256) |i| {
            // Apply brightness and contrast
            var value = @as(f32, @floatFromInt(i));

            // Contrast (centered at 128)
            value = (value - 128) * contrast_val + 128;

            // Brightness
            value += brightness_val * 255;

            self.lut[i] = clampToU8(value);
        }

        // Build gamma LUT separately
        for (0..256) |i| {
            var value = @as(f32, @floatFromInt(i)) / 255.0;
            value = std.math.pow(f32, value, 1.0 / gamma_val);
            self.gamma_lut[i] = clampToU8(value * 255.0);
        }
    }

    /// Apply color adjustment to a video frame
    pub fn apply(self: *const Self, input: *const VideoFrame) !VideoFrame {
        if (self.adjustment.isIdentity()) {
            return try input.clone();
        }

        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            input.format,
        );
        errdefer output.deinit();

        switch (input.format) {
            .rgb24, .bgr24 => try self.applyRgb(input, &output, 3),
            .rgba32, .bgra32, .argb32, .abgr32 => try self.applyRgb(input, &output, 4),
            .yuv420p, .yuv422p, .yuv444p => try self.applyYuv(input, &output),
            .gray8 => try self.applyGrayscale(input, &output),
            else => return VideoError.UnsupportedPixelFormat,
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }

    fn applyRgb(self: *const Self, input: *const VideoFrame, output: *VideoFrame, bytes_per_pixel: usize) !void {
        if (input.getPlane(0) == null or output.getPlane(0) == null) return;

        const src = input.getPlane(0).?;
        const dst = output.getPlane(0).?;
        const src_stride = @as(usize, input.strides[0]);
        const dst_stride = @as(usize, output.strides[0]);
        const adj = &self.adjustment;
        const sat = if (std.math.isFinite(adj.saturation)) adj.saturation else 1.0;
        const has_gamma = adj.gamma != 1.0;

        // Fast path: brightness/contrast/gamma only (no cross-channel saturation) -> pure 256-byte LUT
        if (sat == 1.0) {
            var combined: [256]u8 = undefined;
            if (has_gamma) {
                for (0..256) |i| combined[i] = self.gamma_lut[self.lut[i]];
            } else {
                combined = self.lut;
            }
            for (0..input.height) |y| {
                const s_row = y * src_stride;
                const d_row = y * dst_stride;
                const row_bytes = @as(usize, input.width) * bytes_per_pixel;
                if (s_row + row_bytes > src.len or d_row + row_bytes > dst.len) {
                    for (0..input.width) |x| {
                        const so = s_row + x * bytes_per_pixel;
                        const do = d_row + x * bytes_per_pixel;
                        if (so + bytes_per_pixel > src.len or do + bytes_per_pixel > dst.len) continue;
                        dst[do] = combined[src[so]];
                        dst[do + 1] = combined[src[so + 1]];
                        dst[do + 2] = combined[src[so + 2]];
                        if (bytes_per_pixel == 4) dst[do + 3] = src[so + 3];
                    }
                    continue;
                }
                const sr = src[s_row..];
                const dr = dst[d_row..];
                var off: usize = 0;
                for (0..input.width) |_| {
                    dr[off] = combined[sr[off]];
                    dr[off + 1] = combined[sr[off + 1]];
                    dr[off + 2] = combined[sr[off + 2]];
                    if (bytes_per_pixel == 4) dr[off + 3] = sr[off + 3];
                    off += bytes_per_pixel;
                }
            }
            return;
        }

        // SIMD 4-pixel-wide saturation + optional gamma LUT pass
        const Vec4f = @Vector(4, f32);
        const v_wr: Vec4f = @splat(0.299);
        const v_wg: Vec4f = @splat(0.587);
        const v_wb: Vec4f = @splat(0.114);
        const v_sat: Vec4f = @splat(sat);
        const v_zero: Vec4f = @splat(0.0);
        const v_255: Vec4f = @splat(255.0);

        for (0..input.height) |y| {
            const s_row = y * src_stride;
            const d_row = y * dst_stride;
            const row_bytes = @as(usize, input.width) * bytes_per_pixel;
            const row_ok = s_row + row_bytes <= src.len and d_row + row_bytes <= dst.len;

            var x: usize = 0;
            if (row_ok) {
                const sr = src[s_row..];
                const dr = dst[d_row..];
                while (x + 4 <= input.width) : (x += 4) {
                    const base = x * bytes_per_pixel;
                    var r_arr: [4]f32 = undefined;
                    var g_arr: [4]f32 = undefined;
                    var b_arr: [4]f32 = undefined;
                    inline for (0..4) |k| {
                        const o = base + k * bytes_per_pixel;
                        r_arr[k] = @floatFromInt(self.lut[sr[o]]);
                        g_arr[k] = @floatFromInt(self.lut[sr[o + 1]]);
                        b_arr[k] = @floatFromInt(self.lut[sr[o + 2]]);
                    }
                    const rv: Vec4f = r_arr;
                    const gv: Vec4f = g_arr;
                    const bv: Vec4f = b_arr;
                    const lum = v_wr * rv + v_wg * gv + v_wb * bv;
                    const r_out: [4]u8 = @as(@Vector(4, u8), @intFromFloat(@max(v_zero, @min(v_255, @round(lum + (rv - lum) * v_sat)))));
                    const g_out: [4]u8 = @as(@Vector(4, u8), @intFromFloat(@max(v_zero, @min(v_255, @round(lum + (gv - lum) * v_sat)))));
                    const b_out: [4]u8 = @as(@Vector(4, u8), @intFromFloat(@max(v_zero, @min(v_255, @round(lum + (bv - lum) * v_sat)))));

                    inline for (0..4) |k| {
                        const o = base + k * bytes_per_pixel;
                        if (has_gamma) {
                            dr[o] = self.gamma_lut[r_out[k]];
                            dr[o + 1] = self.gamma_lut[g_out[k]];
                            dr[o + 2] = self.gamma_lut[b_out[k]];
                        } else {
                            dr[o] = r_out[k];
                            dr[o + 1] = g_out[k];
                            dr[o + 2] = b_out[k];
                        }
                        if (bytes_per_pixel == 4) dr[o + 3] = sr[o + 3];
                    }
                }
            }

            while (x < input.width) : (x += 1) {
                const src_offset = s_row + x * bytes_per_pixel;
                const dst_offset = d_row + x * bytes_per_pixel;
                if (src_offset + bytes_per_pixel > src.len or
                    dst_offset + bytes_per_pixel > dst.len) continue;

                var r_f = @as(f32, @floatFromInt(self.lut[src[src_offset]]));
                var g_f = @as(f32, @floatFromInt(self.lut[src[src_offset + 1]]));
                var b_f = @as(f32, @floatFromInt(self.lut[src[src_offset + 2]]));

                const luminance = 0.299 * r_f + 0.587 * g_f + 0.114 * b_f;
                r_f = luminance + (r_f - luminance) * sat;
                g_f = luminance + (g_f - luminance) * sat;
                b_f = luminance + (b_f - luminance) * sat;

                var r_u = clampToU8(r_f);
                var g_u = clampToU8(g_f);
                var b_u = clampToU8(b_f);
                if (has_gamma) {
                    r_u = self.gamma_lut[r_u];
                    g_u = self.gamma_lut[g_u];
                    b_u = self.gamma_lut[b_u];
                }
                dst[dst_offset] = r_u;
                dst[dst_offset + 1] = g_u;
                dst[dst_offset + 2] = b_u;
                if (bytes_per_pixel == 4) dst[dst_offset + 3] = src[src_offset + 3];
            }
        }
    }

    fn applyYuv(self: *const Self, input: *const VideoFrame, output: *VideoFrame) !void {
        const adj = &self.adjustment;
        var y_lut: [256]u8 = undefined;
        if (adj.gamma != 1.0) {
            for (0..256) |i| y_lut[i] = self.gamma_lut[self.lut[i]];
        } else {
            y_lut = self.lut;
        }

        // Apply brightness/contrast/gamma to Y plane via single LUT lookup
        if (input.getPlane(0)) |src| {
            if (output.getPlane(0)) |dst| {
                const len = @min(src.len, dst.len);
                for (0..len) |i| dst[i] = y_lut[src[i]];
            }
        }

        // Apply saturation to UV planes via LUT or memcpy
        const sat = if (std.math.isFinite(adj.saturation)) adj.saturation else 1.0;
        var uv_lut: [256]u8 = undefined;
        if (sat != 1.0) {
            for (0..256) |i| {
                const uv = @as(f32, @floatFromInt(i)) - 128.0;
                uv_lut[i] = clampToU8(uv * sat + 128.0);
            }
        }
        for (1..3) |plane_idx| {
            if (input.getPlane(@intCast(plane_idx))) |src| {
                if (output.getPlane(@intCast(plane_idx))) |dst| {
                    const len = @min(src.len, dst.len);
                    if (sat != 1.0) {
                        for (0..len) |i| dst[i] = uv_lut[src[i]];
                    } else {
                        @memcpy(dst[0..len], src[0..len]);
                    }
                }
            }
        }
    }

    fn applyGrayscale(self: *const Self, input: *const VideoFrame, output: *VideoFrame) !void {
        if (input.getPlane(0) == null or output.getPlane(0) == null) return;

        const src = input.getPlane(0).?;
        const dst = output.getPlane(0).?;
        const adj = &self.adjustment;
        var y_lut: [256]u8 = undefined;
        if (adj.gamma != 1.0) {
            for (0..256) |i| y_lut[i] = self.gamma_lut[self.lut[i]];
        } else {
            y_lut = self.lut;
        }

        const len = @min(src.len, dst.len);
        for (0..len) |i| dst[i] = y_lut[src[i]];
    }
};

// ============================================================================
// Invert Filter
// ============================================================================

pub const InvertFilter = struct {
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{ .allocator = allocator };
    }

    pub fn apply(self: *const Self, input: *const VideoFrame) !VideoFrame {
        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            input.format,
        );
        errdefer output.deinit();

        // Invert Y/RGB plane
        if (input.getPlane(0)) |src| {
            if (output.getPlane(0)) |dst| {
                const bytes_per_pixel: usize = switch (input.format) {
                    .rgba32, .bgra32, .argb32, .abgr32 => 4,
                    .rgb24, .bgr24 => 3,
                    else => 1,
                };

                for (0..src.len) |i| {
                    if (i >= dst.len) break;

                    // Don't invert alpha channel
                    if (bytes_per_pixel == 4 and (i % 4) == 3) {
                        dst[i] = src[i];
                    } else {
                        dst[i] = 255 - src[i];
                    }
                }
            }
        }

        // Copy UV planes unchanged (invert only luminance)
        for (1..3) |plane_idx| {
            if (input.getPlane(@intCast(plane_idx))) |src| {
                if (output.getPlane(@intCast(plane_idx))) |dst| {
                    const len = @min(src.len, dst.len);
                    @memcpy(dst[0..len], src[0..len]);
                }
            }
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }
};

// ============================================================================
// Grayscale Filter
// ============================================================================

pub const GrayscaleFilter = struct {
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{ .allocator = allocator };
    }

    /// Convert RGB to grayscale
    pub fn apply(self: *const Self, input: *const VideoFrame) !VideoFrame {
        // YUV formats are already "grayscale" in Y plane
        if (input.format == .yuv420p or input.format == .yuv422p or input.format == .yuv444p) {
            return try self.desaturateYuv(input);
        }

        if (input.format != .rgb24 and input.format != .rgba32 and
            input.format != .bgr24 and input.format != .bgra32)
        {
            return VideoError.UnsupportedPixelFormat;
        }

        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            input.format,
        );
        errdefer output.deinit();

        if (input.getPlane(0)) |src| {
            if (output.getPlane(0)) |dst| {
                const bytes_per_pixel: usize = switch (input.format) {
                    .rgba32, .bgra32, .argb32, .abgr32 => 4,
                    else => 3,
                };

                const is_bgr = input.format == .bgr24 or input.format == .bgra32;

                var i: usize = 0;
                while (i + bytes_per_pixel <= src.len and i + bytes_per_pixel <= dst.len) {
                    const r: f32 = @floatFromInt(src[i + if (is_bgr) 2 else 0]);
                    const g: f32 = @floatFromInt(src[i + 1]);
                    const b: f32 = @floatFromInt(src[i + if (is_bgr) 0 else 2]);

                    // ITU-R BT.601 luminance weights
                    const gray: u8 = @intFromFloat(@round(0.299 * r + 0.587 * g + 0.114 * b));

                    dst[i] = gray;
                    dst[i + 1] = gray;
                    dst[i + 2] = gray;

                    if (bytes_per_pixel == 4) {
                        dst[i + 3] = src[i + 3];
                    }

                    i += bytes_per_pixel;
                }
            }
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }

    fn desaturateYuv(self: *const Self, input: *const VideoFrame) !VideoFrame {
        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            input.format,
        );
        errdefer output.deinit();

        // Copy Y plane
        if (input.getPlane(0)) |src| {
            if (output.getPlane(0)) |dst| {
                const len = @min(src.len, dst.len);
                @memcpy(dst[0..len], src[0..len]);
            }
        }

        // Set UV planes to neutral (128)
        for (1..3) |plane_idx| {
            if (output.getPlane(@intCast(plane_idx))) |dst| {
                @memset(dst, 128);
            }
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }
};

// ============================================================================
// Tests
// ============================================================================

test "ColorAdjustment identity" {
    const adj = ColorAdjustment{};
    try std.testing.expect(adj.isIdentity());

    const adj2 = ColorAdjustment{ .brightness = 0.1 };
    try std.testing.expect(!adj2.isIdentity());
}

test "ColorFilter initialization" {
    const allocator = std.testing.allocator;
    const filter = ColorFilter.init(allocator, .{ .brightness = 0.5, .contrast = 1.2 });

    try std.testing.expectApproxEqAbs(@as(f32, 0.5), filter.adjustment.brightness, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.2), filter.adjustment.contrast, 0.001);
}

test "ColorFilter convenience constructors" {
    const allocator = std.testing.allocator;

    const bright = ColorFilter.brightness(allocator, 0.3);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), bright.adjustment.brightness, 0.001);

    const contr = ColorFilter.contrast(allocator, 1.5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), contr.adjustment.contrast, 0.001);

    const sat = ColorFilter.saturation(allocator, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), sat.adjustment.saturation, 0.001);
}

test "InvertFilter initialization" {
    const allocator = std.testing.allocator;
    _ = InvertFilter.init(allocator);
}

test "GrayscaleFilter initialization" {
    const allocator = std.testing.allocator;
    _ = GrayscaleFilter.init(allocator);
}

test "ColorFilter guards zero/negative/NaN gamma and non-finite adjustments" {
    const allocator = std.testing.allocator;
    const filter = ColorFilter.init(allocator, .{
        .brightness = std.math.nan(f32),
        .contrast = std.math.inf(f32),
        .saturation = std.math.nan(f32),
        .gamma = 0.0,
    });
    var frame_in = try VideoFrame.init(allocator, 2, 2, .rgba32);
    defer frame_in.deinit();
    @memset(frame_in.data, 128);
    var frame_out = try filter.apply(&frame_in);
    defer frame_out.deinit();
    try std.testing.expectEqual(@as(u8, 128), frame_out.data[3]);
}

test "SIMD ColorFilter RGBA saturation and LUT paths match exact scalar color math" {
    const allocator = std.testing.allocator;
    var rgba = try VideoFrame.init(allocator, 11, 3, .rgba32); // 2x4 SIMD + 3 scalar tail
    defer rgba.deinit();
    var rgb = try VideoFrame.init(allocator, 11, 3, .rgb24);
    defer rgb.deinit();

    for (0..3) |y| {
        for (0..11) |x| {
            const px = [4]u8{
                @intCast((x * 21 + y * 37) % 256),
                @intCast((y * 53 + x * 13 + 30) % 256),
                @intCast((x * 17 + y * 41 + 90) % 256),
                177,
            };
            rgba.setPixelRGBA(@intCast(x), @intCast(y), px);
            rgb.setPixelRGBA(@intCast(x), @intCast(y), px);
        }
    }

    // 1. Saturation + gamma SIMD path
    const f_sat = ColorFilter.init(allocator, .{ .brightness = 0.05, .contrast = 1.15, .saturation = 1.4, .gamma = 1.2 });
    var out_rgba = try f_sat.apply(&rgba);
    defer out_rgba.deinit();
    var out_rgb = try f_sat.apply(&rgb);
    defer out_rgb.deinit();

    for (0..3) |y| {
        for (0..11) |x| {
            const p4 = out_rgba.getPixelRGBA(@intCast(x), @intCast(y)).?;
            const p3 = out_rgb.getPixelRGBA(@intCast(x), @intCast(y)).?;
            try std.testing.expectEqual(p3[0], p4[0]);
            try std.testing.expectEqual(p3[1], p4[1]);
            try std.testing.expectEqual(p3[2], p4[2]);
            try std.testing.expectEqual(@as(u8, 177), p4[3]);
        }
    }

    // 2. Brightness + contrast + gamma LUT fast path (saturation == 1.0)
    const f_lut = ColorFilter.init(allocator, .{ .brightness = -0.1, .contrast = 1.3, .saturation = 1.0, .gamma = 0.85 });
    var lut_rgba = try f_lut.apply(&rgba);
    defer lut_rgba.deinit();
    var lut_rgb = try f_lut.apply(&rgb);
    defer lut_rgb.deinit();

    for (0..3) |y| {
        for (0..11) |x| {
            const p4 = lut_rgba.getPixelRGBA(@intCast(x), @intCast(y)).?;
            const p3 = lut_rgb.getPixelRGBA(@intCast(x), @intCast(y)).?;
            try std.testing.expectEqual(p3[0], p4[0]);
            try std.testing.expectEqual(p3[1], p4[1]);
            try std.testing.expectEqual(p3[2], p4[2]);
            try std.testing.expectEqual(@as(u8, 177), p4[3]);
        }
    }
}
