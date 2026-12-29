// Home Video Library - Color Space Conversion
// YUV <-> RGB conversion with various color space standards

const std = @import("std");
const types = @import("../../core/types.zig");
const frame = @import("../../core/frame.zig");
const err = @import("../../core/error.zig");
const yuv_rgb = @import("../../core/yuv_rgb.zig");

const VideoError = err.VideoError;
const VideoFrame = frame.VideoFrame;
const PixelFormat = types.PixelFormat;

// ============================================================================
// Color Space Standards
// ============================================================================

pub const ColorStandard = enum {
    /// ITU-R BT.601 (SD video)
    bt601,
    /// ITU-R BT.709 (HD video)
    bt709,
    /// ITU-R BT.2020 (UHD/HDR video)
    bt2020,
    /// JPEG/JFIF (full range)
    jpeg,
};

// ============================================================================
// Conversion Coefficients
// ============================================================================

const Coefficients = struct {
    kr: f32, // Red coefficient
    kg: f32, // Green coefficient (computed as 1 - kr - kb)
    kb: f32, // Blue coefficient

    pub fn fromStandard(standard: ColorStandard) Coefficients {
        return switch (standard) {
            .bt601 => .{ .kr = 0.299, .kg = 0.587, .kb = 0.114 },
            .bt709 => .{ .kr = 0.2126, .kg = 0.7152, .kb = 0.0722 },
            .bt2020 => .{ .kr = 0.2627, .kg = 0.6780, .kb = 0.0593 },
            .jpeg => .{ .kr = 0.299, .kg = 0.587, .kb = 0.114 },
        };
    }
};

// ============================================================================
// Color Space Converter
// ============================================================================

pub const ColorSpaceConverter = struct {
    source_format: PixelFormat,
    target_format: PixelFormat,
    standard: ColorStandard,
    full_range: bool,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(
        allocator: std.mem.Allocator,
        source_format: PixelFormat,
        target_format: PixelFormat,
        standard: ColorStandard,
    ) Self {
        return .{
            .source_format = source_format,
            .target_format = target_format,
            .standard = standard,
            .full_range = standard == .jpeg,
            .allocator = allocator,
        };
    }

    /// Convert a video frame to a different color space
    pub fn convert(self: *const Self, input: *const VideoFrame) !VideoFrame {
        if (input.format == self.target_format) {
            return try input.clone();
        }

        // Determine conversion direction
        const is_yuv_to_rgb = isYuvFormat(self.source_format) and isRgbFormat(self.target_format);
        const is_rgb_to_yuv = isRgbFormat(self.source_format) and isYuvFormat(self.target_format);

        if (is_yuv_to_rgb) {
            return try self.yuvToRgb(input);
        } else if (is_rgb_to_yuv) {
            return try self.rgbToYuv(input);
        }

        return VideoError.UnsupportedColorConversion;
    }

    fn conversion(self: *const Self) yuv_rgb.Conversion {
        const matrix: yuv_rgb.Matrix = switch (self.standard) {
            .bt601, .jpeg => .bt601,
            .bt709 => .bt709,
            .bt2020 => .bt2020,
        };
        return yuv_rgb.Conversion.init(matrix, if (self.full_range) .full else .limited);
    }

    fn yuvToRgb(self: *const Self, input: *const VideoFrame) !VideoFrame {
        if (input.width == 0 or input.height == 0) return VideoError.InvalidDimensions;
        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            self.target_format,
        );
        errdefer output.deinit();

        const conv = self.conversion();
        const is_semi_planar = input.format == .nv12 or input.format == .nv21;

        // Get planes
        const y_plane = input.getPlane(0) orelse return VideoError.CorruptFrame;
        const u_plane = input.getPlane(1) orelse return VideoError.CorruptFrame;
        const v_plane = if (is_semi_planar) u_plane else (input.getPlane(2) orelse return VideoError.CorruptFrame);
        const out_plane = output.getPlane(0) orelse return VideoError.CorruptFrame;

        const y_stride = @as(usize, input.strides[0]);
        const u_stride = @as(usize, input.strides[1]);
        const v_stride = if (is_semi_planar) u_stride else @as(usize, input.strides[2]);
        const out_stride = @as(usize, output.strides[0]);

        const is_420 = input.format == .yuv420p or is_semi_planar;
        const even_dims = ((input.width | input.height) & 1) == 0;

        // Fast SIMD path 1: direct delegation to yuv_rgb.decode420 for RGB24 output
        if (is_420 and even_dims and self.target_format == .rgb24) {
            const src = if (is_semi_planar)
                yuv_rgb.I420.semiPlanar(input.width, input.height, y_plane, input.strides[0], u_plane, input.strides[1], input.format == .nv21) catch return VideoError.CorruptFrame
            else
                yuv_rgb.I420{
                    .width = input.width,
                    .height = input.height,
                    .planes = .{ y_plane, u_plane, v_plane },
                    .strides = .{ input.strides[0], input.strides[1], input.strides[2] },
                };
            yuv_rgb.decode420(src, conv, out_plane, output.strides[0]) catch return VideoError.CorruptFrame;
            output.pts = input.pts;
            output.duration = input.duration;
            return output;
        }

        // Fast SIMD path 2: 8-pixel fixed-point SIMD for RGBA32 / BGRA32 / BGR24
        if (is_420 and even_dims and (self.target_format == .rgba32 or self.target_format == .bgra32 or self.target_format == .bgr24)) {
            const src = if (is_semi_planar)
                yuv_rgb.I420.semiPlanar(input.width, input.height, y_plane, input.strides[0], u_plane, input.strides[1], input.format == .nv21) catch return VideoError.CorruptFrame
            else
                yuv_rgb.I420{
                    .width = input.width,
                    .height = input.height,
                    .planes = .{ y_plane, u_plane, v_plane },
                    .strides = .{ input.strides[0], input.strides[1], input.strides[2] },
                };
            src.validate() catch return VideoError.CorruptFrame;
            const bpp: usize = if (self.target_format == .bgr24) 3 else 4;
            const needed_out = (@as(usize, input.height) - 1) * out_stride + @as(usize, input.width) * bpp;
            if (out_stride < @as(usize, input.width) * bpp or out_plane.len < needed_out) return VideoError.CorruptFrame;
            decode420PackedSimd(src, conv, out_plane, out_stride, self.target_format);
            output.pts = input.pts;
            output.duration = input.duration;
            return output;
        }

        const bytes_per_pixel: usize = switch (self.target_format) {
            .rgba32, .bgra32, .argb32, .abgr32 => 4,
            else => 3,
        };
        const chroma_subsample_x = getChromaSubsampleX(input.format);
        const chroma_subsample_y = getChromaSubsampleY(input.format);
        if (chroma_subsample_x == 0 or chroma_subsample_y == 0) return VideoError.UnsupportedFormat;

        for (0..input.height) |y| {
            const chroma_y = y / chroma_subsample_y;

            for (0..input.width) |x| {
                const chroma_x = x / chroma_subsample_x;

                const y_byte = y_plane[y * y_stride + x];
                const u_byte = if (input.format == .nv12)
                    u_plane[chroma_y * u_stride + chroma_x * 2]
                else if (input.format == .nv21)
                    u_plane[chroma_y * u_stride + chroma_x * 2 + 1]
                else
                    u_plane[chroma_y * u_stride + chroma_x];
                const v_byte = if (input.format == .nv12)
                    u_plane[chroma_y * u_stride + chroma_x * 2 + 1]
                else if (input.format == .nv21)
                    u_plane[chroma_y * u_stride + chroma_x * 2]
                else
                    v_plane[chroma_y * v_stride + chroma_x];

                const rgb = conv.toRgb(y_byte, u_byte, v_byte);
                const out_offset = y * out_stride + x * bytes_per_pixel;

                switch (self.target_format) {
                    .bgr24 => {
                        out_plane[out_offset] = rgb[2];
                        out_plane[out_offset + 1] = rgb[1];
                        out_plane[out_offset + 2] = rgb[0];
                    },
                    .bgra32 => {
                        out_plane[out_offset] = rgb[2];
                        out_plane[out_offset + 1] = rgb[1];
                        out_plane[out_offset + 2] = rgb[0];
                        out_plane[out_offset + 3] = 255;
                    },
                    .argb32 => {
                        out_plane[out_offset] = 255;
                        out_plane[out_offset + 1] = rgb[0];
                        out_plane[out_offset + 2] = rgb[1];
                        out_plane[out_offset + 3] = rgb[2];
                    },
                    .abgr32 => {
                        out_plane[out_offset] = 255;
                        out_plane[out_offset + 1] = rgb[2];
                        out_plane[out_offset + 2] = rgb[1];
                        out_plane[out_offset + 3] = rgb[0];
                    },
                    .rgba32 => {
                        out_plane[out_offset] = rgb[0];
                        out_plane[out_offset + 1] = rgb[1];
                        out_plane[out_offset + 2] = rgb[2];
                        out_plane[out_offset + 3] = 255;
                    },
                    else => {
                        out_plane[out_offset] = rgb[0];
                        out_plane[out_offset + 1] = rgb[1];
                        out_plane[out_offset + 2] = rgb[2];
                    },
                }
            }
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }

    fn rgbToYuv(self: *const Self, input: *const VideoFrame) !VideoFrame {
        if (input.width == 0 or input.height == 0) return VideoError.InvalidDimensions;
        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            self.target_format,
        );
        errdefer output.deinit();

        const conv = self.conversion();
        const is_semi_planar = self.target_format == .nv12 or self.target_format == .nv21;
        const in_plane = input.getPlane(0) orelse return VideoError.CorruptFrame;
        const y_plane = output.getPlane(0) orelse return VideoError.CorruptFrame;
        const u_plane = output.getPlane(1) orelse return VideoError.CorruptFrame;
        const v_plane = if (is_semi_planar) u_plane else (output.getPlane(2) orelse return VideoError.CorruptFrame);

        const in_stride = @as(usize, input.strides[0]);
        const y_stride = @as(usize, output.strides[0]);
        const u_stride = @as(usize, output.strides[1]);
        const v_stride = if (is_semi_planar) u_stride else @as(usize, output.strides[2]);

        const is_420 = self.target_format == .yuv420p or is_semi_planar;
        const even_dims = ((input.width | input.height) & 1) == 0;

        // Fast SIMD path 1: direct delegation to yuv_rgb.encode420 / encodeSemi420 for RGB24 input
        if (is_420 and even_dims and input.format == .rgb24) {
            if (is_semi_planar) {
                yuv_rgb.encodeSemi420(
                    in_plane,
                    input.width,
                    input.height,
                    input.strides[0],
                    .{ y_plane, u_plane },
                    .{ output.strides[0], output.strides[1] },
                    self.target_format == .nv21,
                    conv,
                ) catch return VideoError.CorruptFrame;
            } else {
                yuv_rgb.encode420(
                    in_plane,
                    input.width,
                    input.height,
                    input.strides[0],
                    .{ y_plane, u_plane, v_plane },
                    .{ output.strides[0], output.strides[1], output.strides[2] },
                    conv,
                ) catch return VideoError.CorruptFrame;
            }
            output.pts = input.pts;
            output.duration = input.duration;
            return output;
        }

        // Fast SIMD path 2: zero-allocation 8-pixel SIMD for RGBA32 / BGRA32 / BGR24 -> 4:2:0
        if (is_420 and even_dims and (input.format == .rgba32 or input.format == .bgra32 or input.format == .bgr24)) {
            const bpp: usize = if (input.format == .bgr24) 3 else 4;
            const needed_in = (@as(usize, input.height) - 1) * in_stride + @as(usize, input.width) * bpp;
            if (in_stride < @as(usize, input.width) * bpp or in_plane.len < needed_in) return VideoError.CorruptFrame;
            const dst_u = if (self.target_format == .nv21) u_plane[1..] else u_plane;
            const dst_v = if (self.target_format == .nv12) u_plane[1..] else if (self.target_format == .nv21) u_plane else v_plane;
            const step: usize = if (is_semi_planar) 2 else 1;
            const view = yuv_rgb.I420{
                .width = input.width,
                .height = input.height,
                .planes = .{ y_plane, dst_u, dst_v },
                .strides = .{ output.strides[0], output.strides[1], if (is_semi_planar) output.strides[1] else output.strides[2] },
                .chroma_step = @intCast(step),
            };
            view.validate() catch return VideoError.CorruptFrame;
            encodePackedTo420Simd(in_plane, input.width, input.height, in_stride, input.format, .{ y_plane, dst_u, dst_v }, .{ y_stride, u_stride, v_stride }, step, conv);
            output.pts = input.pts;
            output.duration = input.duration;
            return output;
        }

        const bytes_per_pixel: usize = switch (input.format) {
            .rgba32, .bgra32, .argb32, .abgr32 => 4,
            else => 3,
        };
        const chroma_subsample_x = getChromaSubsampleX(self.target_format);
        const chroma_subsample_y = getChromaSubsampleY(self.target_format);

        const chroma_width = (@as(usize, input.width) + chroma_subsample_x - 1) / chroma_subsample_x;
        const chroma_height = (@as(usize, input.height) + chroma_subsample_y - 1) / chroma_subsample_y;

        var r_accum = try self.allocator.alloc(i64, chroma_width * chroma_height);
        defer self.allocator.free(r_accum);
        var g_accum = try self.allocator.alloc(i64, chroma_width * chroma_height);
        defer self.allocator.free(g_accum);
        var b_accum = try self.allocator.alloc(i64, chroma_width * chroma_height);
        defer self.allocator.free(b_accum);
        var count = try self.allocator.alloc(i64, chroma_width * chroma_height);
        defer self.allocator.free(count);

        @memset(r_accum, 0);
        @memset(g_accum, 0);
        @memset(b_accum, 0);
        @memset(count, 0);

        for (0..input.height) |y| {
            for (0..input.width) |x| {
                const in_offset = y * in_stride + x * bytes_per_pixel;
                const rgb = readPackedRgb(in_plane, in_offset, input.format);
                y_plane[y * y_stride + x] = conv.luma(rgb[0], rgb[1], rgb[2]);

                const chroma_x = x / chroma_subsample_x;
                const chroma_y = y / chroma_subsample_y;
                const chroma_idx = chroma_y * chroma_width + chroma_x;
                if (chroma_idx < r_accum.len) {
                    r_accum[chroma_idx] += rgb[0];
                    g_accum[chroma_idx] += rgb[1];
                    b_accum[chroma_idx] += rgb[2];
                    count[chroma_idx] += 1;
                }
            }
        }

        const scale: i64 = 65536;
        for (0..chroma_height) |cy| {
            for (0..chroma_width) |cx| {
                const idx = cy * chroma_width + cx;
                const n = count[idx];
                if (n > 0) {
                    const mu = conv.forward[1];
                    const mv = conv.forward[2];
                    const denom = scale * n;
                    const half = @divTrunc(denom, 2);
                    const u_val: u8 = @intCast(std.math.clamp(@divFloor(mu[0] * r_accum[idx] + mu[1] * g_accum[idx] + mu[2] * b_accum[idx] + half, denom) + 128, 0, 255));
                    const v_val: u8 = @intCast(std.math.clamp(@divFloor(mv[0] * r_accum[idx] + mv[1] * g_accum[idx] + mv[2] * b_accum[idx] + half, denom) + 128, 0, 255));

                    if (self.target_format == .nv12) {
                        u_plane[cy * u_stride + cx * 2] = u_val;
                        u_plane[cy * u_stride + cx * 2 + 1] = v_val;
                    } else if (self.target_format == .nv21) {
                        u_plane[cy * u_stride + cx * 2] = v_val;
                        u_plane[cy * u_stride + cx * 2 + 1] = u_val;
                    } else {
                        u_plane[cy * u_stride + cx] = u_val;
                        v_plane[cy * v_stride + cx] = v_val;
                    }
                }
            }
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }
};

fn readPackedRgb(plane: []const u8, offset: usize, fmt: PixelFormat) [3]u8 {
    return switch (fmt) {
        .bgr24, .bgra32 => .{ plane[offset + 2], plane[offset + 1], plane[offset] },
        .argb32 => .{ plane[offset + 1], plane[offset + 2], plane[offset + 3] },
        .abgr32 => .{ plane[offset + 3], plane[offset + 2], plane[offset + 1] },
        else => .{ plane[offset], plane[offset + 1], plane[offset + 2] },
    };
}

fn decode420PackedSimd(
    src: yuv_rgb.I420,
    conv: yuv_rgb.Conversion,
    out: []u8,
    out_stride: usize,
    target_format: PixelFormat,
) void {
    const Vec8i = @Vector(8, i32);
    const Vec8u8 = @Vector(8, u8);
    const v_y_off: Vec8i = @splat(@intCast(conv.y_offset));
    const v_cy: Vec8i = @splat(@intCast(conv.cy));
    const v_rv: Vec8i = @splat(@intCast(conv.rv));
    const v_gu: Vec8i = @splat(@intCast(conv.gu));
    const v_gv: Vec8i = @splat(@intCast(conv.gv));
    const v_bu: Vec8i = @splat(@intCast(conv.bu));
    const v_half: Vec8i = @splat(32768);
    const v_zero: Vec8i = @splat(0);
    const v_max: Vec8i = @splat(255);
    const v_shift: @Vector(8, u5) = @splat(16);
    const v_128: Vec8i = @splat(128);

    const is_bgr = target_format == .bgr24 or target_format == .bgra32;
    const is_4bpp = target_format == .rgba32 or target_format == .bgra32;
    const chroma_w = src.width / 2;
    const chroma_h = src.height / 2;

    for (0..chroma_h) |cy| {
        const y0_row = src.planes[0][(cy * 2) * src.strides[0] ..];
        const y1_row = src.planes[0][(cy * 2 + 1) * src.strides[0] ..];
        const u_row = src.planes[1][cy * src.strides[1] ..];
        const v_row = src.planes[2][cy * src.strides[2] ..];
        const out0_row = out[(cy * 2) * out_stride ..];
        const out1_row = out[(cy * 2 + 1) * out_stride ..];

        var cx: usize = 0;
        while (cx + 4 <= chroma_w) : (cx += 4) {
            const x = cx * 2;
            const u_arr = [8]i32{
                u_row[(cx + 0) * src.chroma_step],
                u_row[(cx + 0) * src.chroma_step],
                u_row[(cx + 1) * src.chroma_step],
                u_row[(cx + 1) * src.chroma_step],
                u_row[(cx + 2) * src.chroma_step],
                u_row[(cx + 2) * src.chroma_step],
                u_row[(cx + 3) * src.chroma_step],
                u_row[(cx + 3) * src.chroma_step],
            };
            const v_arr = [8]i32{
                v_row[(cx + 0) * src.chroma_step],
                v_row[(cx + 0) * src.chroma_step],
                v_row[(cx + 1) * src.chroma_step],
                v_row[(cx + 1) * src.chroma_step],
                v_row[(cx + 2) * src.chroma_step],
                v_row[(cx + 2) * src.chroma_step],
                v_row[(cx + 3) * src.chroma_step],
                v_row[(cx + 3) * src.chroma_step],
            };
            const cb: Vec8i = @as(Vec8i, u_arr) - v_128;
            const cr: Vec8i = @as(Vec8i, v_arr) - v_128;
            const cr_r = v_rv * cr + v_half;
            const cg_g = v_gu * cb + v_gv * cr + v_half;
            const cb_b = v_bu * cb + v_half;

            inline for (.{ .{ y0_row, out0_row }, .{ y1_row, out1_row } }) |pair| {
                const y_bytes: Vec8u8 = pair[0][x..][0..8].*;
                const luma = v_cy * (@as(Vec8i, @intCast(y_bytes)) - v_y_off);
                const r_v: [8]u8 = @as(Vec8u8, @intCast(@max(v_zero, @min(v_max, (luma + cr_r) >> v_shift))));
                const g_v: [8]u8 = @as(Vec8u8, @intCast(@max(v_zero, @min(v_max, (luma + cg_g) >> v_shift))));
                const b_v: [8]u8 = @as(Vec8u8, @intCast(@max(v_zero, @min(v_max, (luma + cb_b) >> v_shift))));
                if (is_4bpp) {
                    const dst = pair[1][x * 4 ..][0..32];
                    inline for (0..8) |k| {
                        dst[k * 4] = if (is_bgr) b_v[k] else r_v[k];
                        dst[k * 4 + 1] = g_v[k];
                        dst[k * 4 + 2] = if (is_bgr) r_v[k] else b_v[k];
                        dst[k * 4 + 3] = 255;
                    }
                } else {
                    const dst = pair[1][x * 3 ..][0..24];
                    inline for (0..8) |k| {
                        dst[k * 3] = b_v[k];
                        dst[k * 3 + 1] = g_v[k];
                        dst[k * 3 + 2] = r_v[k];
                    }
                }
            }
        }

        while (cx < chroma_w) : (cx += 1) {
            const u_byte = u_row[cx * src.chroma_step];
            const v_byte = v_row[cx * src.chroma_step];
            inline for (0..2) |dy| inline for (0..2) |dx| {
                const y = cy * 2 + dy;
                const x = cx * 2 + dx;
                const rgb = conv.toRgb(src.planes[0][y * src.strides[0] + x], u_byte, v_byte);
                if (is_4bpp) {
                    const o = y * out_stride + x * 4;
                    out[o] = if (is_bgr) rgb[2] else rgb[0];
                    out[o + 1] = rgb[1];
                    out[o + 2] = if (is_bgr) rgb[0] else rgb[2];
                    out[o + 3] = 255;
                } else {
                    const o = y * out_stride + x * 3;
                    out[o] = rgb[2];
                    out[o + 1] = rgb[1];
                    out[o + 2] = rgb[0];
                }
            };
        }
    }
}

fn encodePackedTo420Simd(
    src_plane: []const u8,
    width: u32,
    height: u32,
    in_stride: usize,
    src_format: PixelFormat,
    planes: [3][]u8,
    strides: [3]usize,
    step: usize,
    conv: yuv_rgb.Conversion,
) void {
    const Vec8i = @Vector(8, i32);
    const Vec8u8 = @Vector(8, u8);
    const Vec4i = @Vector(4, i32);
    const Vec4u8 = @Vector(4, u8);

    const v8_yr: Vec8i = @splat(@intCast(conv.forward[0][0]));
    const v8_yg: Vec8i = @splat(@intCast(conv.forward[0][1]));
    const v8_yb: Vec8i = @splat(@intCast(conv.forward[0][2]));
    const v8_y_off: Vec8i = @splat(@intCast(conv.y_offset));
    const v8_half16: Vec8i = @splat(32768);
    const v8_shift16: @Vector(8, u5) = @splat(16);
    const v8_zero: Vec8i = @splat(0);
    const v8_max: Vec8i = @splat(255);

    const v4_ur: Vec4i = @splat(@intCast(conv.forward[1][0]));
    const v4_ug: Vec4i = @splat(@intCast(conv.forward[1][1]));
    const v4_ub: Vec4i = @splat(@intCast(conv.forward[1][2]));
    const v4_vr: Vec4i = @splat(@intCast(conv.forward[2][0]));
    const v4_vg: Vec4i = @splat(@intCast(conv.forward[2][1]));
    const v4_vb: Vec4i = @splat(@intCast(conv.forward[2][2]));
    const v4_half18: Vec4i = @splat(65536 * 2);
    const v4_shift18: @Vector(4, u5) = @splat(18);
    const v4_128: Vec4i = @splat(128);
    const v4_zero: Vec4i = @splat(0);
    const v4_max: Vec4i = @splat(255);

    const even_mask = [4]i32{ 0, 2, 4, 6 };
    const odd_mask = [4]i32{ 1, 3, 5, 7 };
    const c0_4 = [8]i32{ 0, 4, 8, 12, 16, 20, 24, 28 };
    const c1_4 = [8]i32{ 1, 5, 9, 13, 17, 21, 25, 29 };
    const c2_4 = [8]i32{ 2, 6, 10, 14, 18, 22, 26, 30 };
    const b_3 = [8]i32{ 0, 3, 6, 9, 12, 15, 18, 21 };
    const g_3 = [8]i32{ 1, 4, 7, 10, 13, 16, 19, 22 };
    const r_3 = [8]i32{ 2, 5, 8, 11, 14, 17, 20, 23 };

    const is_4bpp = src_format == .rgba32 or src_format == .bgra32;
    const is_bgr = src_format == .bgr24 or src_format == .bgra32;
    const bpp: usize = if (is_4bpp) 4 else 3;
    const chroma_w = width / 2;
    const chroma_h = height / 2;

    for (0..chroma_h) |cy| {
        const row0 = src_plane[(cy * 2) * in_stride ..];
        const row1 = src_plane[(cy * 2 + 1) * in_stride ..];
        const y0_out = planes[0][(cy * 2) * strides[0] ..];
        const y1_out = planes[0][(cy * 2 + 1) * strides[0] ..];
        const u_out = planes[1][cy * strides[1] ..];
        const v_out = planes[2][cy * strides[2] ..];

        var cx: usize = 0;
        while (cx + 4 <= chroma_w) : (cx += 4) {
            const x = cx * 2;
            var r0: Vec8i = undefined;
            var g0: Vec8i = undefined;
            var b0: Vec8i = undefined;
            var r1: Vec8i = undefined;
            var g1: Vec8i = undefined;
            var b1: Vec8i = undefined;

            if (is_4bpp) {
                const s0: @Vector(32, u8) = row0[x * 4 ..][0..32].*;
                const s1: @Vector(32, u8) = row1[x * 4 ..][0..32].*;
                const ch0_0: Vec8i = @intCast(@shuffle(u8, s0, undefined, c0_4));
                const ch1_0: Vec8i = @intCast(@shuffle(u8, s0, undefined, c1_4));
                const ch2_0: Vec8i = @intCast(@shuffle(u8, s0, undefined, c2_4));
                const ch0_1: Vec8i = @intCast(@shuffle(u8, s1, undefined, c0_4));
                const ch1_1: Vec8i = @intCast(@shuffle(u8, s1, undefined, c1_4));
                const ch2_1: Vec8i = @intCast(@shuffle(u8, s1, undefined, c2_4));
                r0 = if (is_bgr) ch2_0 else ch0_0;
                g0 = ch1_0;
                b0 = if (is_bgr) ch0_0 else ch2_0;
                r1 = if (is_bgr) ch2_1 else ch0_1;
                g1 = ch1_1;
                b1 = if (is_bgr) ch0_1 else ch2_1;
            } else {
                const s0: @Vector(24, u8) = row0[x * 3 ..][0..24].*;
                const s1: @Vector(24, u8) = row1[x * 3 ..][0..24].*;
                b0 = @intCast(@shuffle(u8, s0, undefined, b_3));
                g0 = @intCast(@shuffle(u8, s0, undefined, g_3));
                r0 = @intCast(@shuffle(u8, s0, undefined, r_3));
                b1 = @intCast(@shuffle(u8, s1, undefined, b_3));
                g1 = @intCast(@shuffle(u8, s1, undefined, g_3));
                r1 = @intCast(@shuffle(u8, s1, undefined, r_3));
            }

            const y0_v = @max(v8_zero, @min(v8_max, ((v8_yr * r0 + v8_yg * g0 + v8_yb * b0 + v8_half16) >> v8_shift16) + v8_y_off));
            const y1_v = @max(v8_zero, @min(v8_max, ((v8_yr * r1 + v8_yg * g1 + v8_yb * b1 + v8_half16) >> v8_shift16) + v8_y_off));
            y0_out[x..][0..8].* = @as([8]u8, @as(Vec8u8, @intCast(y0_v)));
            y1_out[x..][0..8].* = @as([8]u8, @as(Vec8u8, @intCast(y1_v)));

            const r_vsum = r0 + r1;
            const g_vsum = g0 + g1;
            const b_vsum = b0 + b1;
            const r_sum: Vec4i = @shuffle(i32, r_vsum, undefined, even_mask) + @shuffle(i32, r_vsum, undefined, odd_mask);
            const g_sum: Vec4i = @shuffle(i32, g_vsum, undefined, even_mask) + @shuffle(i32, g_vsum, undefined, odd_mask);
            const b_sum: Vec4i = @shuffle(i32, b_vsum, undefined, even_mask) + @shuffle(i32, b_vsum, undefined, odd_mask);

            const u_v = @max(v4_zero, @min(v4_max, ((v4_ur * r_sum + v4_ug * g_sum + v4_ub * b_sum + v4_half18) >> v4_shift18) + v4_128));
            const v_v = @max(v4_zero, @min(v4_max, ((v4_vr * r_sum + v4_vg * g_sum + v4_vb * b_sum + v4_half18) >> v4_shift18) + v4_128));
            const u_bytes: [4]u8 = @as(Vec4u8, @intCast(u_v));
            const v_bytes: [4]u8 = @as(Vec4u8, @intCast(v_v));

            if (step == 1) {
                u_out[cx..][0..4].* = u_bytes;
                v_out[cx..][0..4].* = v_bytes;
            } else {
                inline for (0..4) |k| {
                    u_out[(cx + k) * step] = u_bytes[k];
                    v_out[(cx + k) * step] = v_bytes[k];
                }
            }
        }

        const scale: i64 = 65536;
        while (cx < chroma_w) : (cx += 1) {
            var sum: [3]i64 = @splat(0);
            inline for (0..2) |dy| inline for (0..2) |dx| {
                const x = cx * 2 + dx;
                const y = cy * 2 + dy;
                const rgb = readPackedRgb(src_plane, y * in_stride + x * bpp, src_format);
                planes[0][y * strides[0] + x] = conv.luma(rgb[0], rgb[1], rgb[2]);
                sum[0] += rgb[0];
                sum[1] += rgb[1];
                sum[2] += rgb[2];
            };
            const mu = conv.forward[1];
            const mv = conv.forward[2];
            u_out[cx * step] = @intCast(std.math.clamp(@divFloor(mu[0] * sum[0] + mu[1] * sum[1] + mu[2] * sum[2] + scale * 2, scale * 4) + 128, 0, 255));
            v_out[cx * step] = @intCast(std.math.clamp(@divFloor(mv[0] * sum[0] + mv[1] * sum[1] + mv[2] * sum[2] + scale * 2, scale * 4) + 128, 0, 255));
        }
    }
}

// ============================================================================
// Convenience Functions
// ============================================================================

/// Convert YUV420P to RGB24
pub fn yuv420pToRgb24(allocator: std.mem.Allocator, input: *const VideoFrame) !VideoFrame {
    const converter = ColorSpaceConverter.init(allocator, .yuv420p, .rgb24, .bt709);
    return try converter.convert(input);
}

/// Convert RGB24 to YUV420P
pub fn rgb24ToYuv420p(allocator: std.mem.Allocator, input: *const VideoFrame) !VideoFrame {
    const converter = ColorSpaceConverter.init(allocator, .rgb24, .yuv420p, .bt709);
    return try converter.convert(input);
}

/// Convert YUV420P to RGBA32
pub fn yuv420pToRgba32(allocator: std.mem.Allocator, input: *const VideoFrame) !VideoFrame {
    const converter = ColorSpaceConverter.init(allocator, .yuv420p, .rgba32, .bt709);
    return try converter.convert(input);
}

// ============================================================================
// Helper Functions
// ============================================================================

fn isYuvFormat(format: PixelFormat) bool {
    return switch (format) {
        .yuv420p, .yuv422p, .yuv444p, .nv12, .nv21 => true,
        else => false,
    };
}

fn isRgbFormat(format: PixelFormat) bool {
    return switch (format) {
        .rgb24, .bgr24, .rgba32, .bgra32, .argb32, .abgr32 => true,
        else => false,
    };
}

fn getChromaSubsampleX(format: PixelFormat) usize {
    return switch (format) {
        .yuv420p, .yuv422p, .nv12, .nv21 => 2,
        else => 1,
    };
}

fn getChromaSubsampleY(format: PixelFormat) usize {
    return switch (format) {
        .yuv420p, .nv12, .nv21 => 2,
        else => 1,
    };
}

fn clampU8(val: f32) u8 {
    if (!std.math.isFinite(val)) return 0;
    return @intFromFloat(@round(std.math.clamp(val, 0.0, 255.0)));
}

// ============================================================================
// Tests
// ============================================================================

test "ColorStandard coefficients" {
    const bt601 = Coefficients.fromStandard(.bt601);
    try std.testing.expectApproxEqAbs(@as(f32, 0.299), bt601.kr, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.114), bt601.kb, 0.001);

    const bt709 = Coefficients.fromStandard(.bt709);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2126), bt709.kr, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0722), bt709.kb, 0.001);
}

test "isYuvFormat" {
    try std.testing.expect(isYuvFormat(.yuv420p));
    try std.testing.expect(isYuvFormat(.yuv422p));
    try std.testing.expect(!isYuvFormat(.rgb24));
    try std.testing.expect(!isYuvFormat(.rgba32));
}

test "isRgbFormat" {
    try std.testing.expect(isRgbFormat(.rgb24));
    try std.testing.expect(isRgbFormat(.rgba32));
    try std.testing.expect(!isRgbFormat(.yuv420p));
}

test "getChromaSubsample" {
    try std.testing.expectEqual(@as(usize, 2), getChromaSubsampleX(.yuv420p));
    try std.testing.expectEqual(@as(usize, 2), getChromaSubsampleY(.yuv420p));
    try std.testing.expectEqual(@as(usize, 2), getChromaSubsampleX(.yuv422p));
    try std.testing.expectEqual(@as(usize, 1), getChromaSubsampleY(.yuv422p));
}

test "clampU8" {
    try std.testing.expectEqual(@as(u8, 0), clampU8(-10));
    try std.testing.expectEqual(@as(u8, 128), clampU8(128));
    try std.testing.expectEqual(@as(u8, 255), clampU8(300));
    try std.testing.expectEqual(@as(u8, 0), clampU8(std.math.nan(f32)));
    try std.testing.expectEqual(@as(u8, 0), clampU8(std.math.inf(f32)));
}

test "ColorSpaceConverter initialization" {
    const allocator = std.testing.allocator;
    const converter = ColorSpaceConverter.init(allocator, .yuv420p, .rgb24, .bt709);

    try std.testing.expectEqual(PixelFormat.yuv420p, converter.source_format);
    try std.testing.expectEqual(PixelFormat.rgb24, converter.target_format);
    try std.testing.expectEqual(ColorStandard.bt709, converter.standard);
}

test "ColorSpaceConverter SIMD round-trip across RGBA32, BGRA32, BGR24, NV12, NV21, and odd sizes" {
    const allocator = std.testing.allocator;

    // 1. RGBA32 -> YUV420p -> RGBA32 (width=18 exercises 2x8-pixel SIMD + 2-pixel scalar tail)
    var rgba = try VideoFrame.init(allocator, 18, 6, .rgba32);
    defer rgba.deinit();
    const p = rgba.getPlane(0).?;
    for (0..6) |y| {
        for (0..18) |x| {
            const o = y * rgba.strides[0] + x * 4;
            p[o] = 210;
            p[o + 1] = 80;
            p[o + 2] = 45;
            p[o + 3] = 200;
        }
    }

    const to_yuv = ColorSpaceConverter.init(allocator, .rgba32, .yuv420p, .bt709);
    var yuv = try to_yuv.convert(&rgba);
    defer yuv.deinit();

    const to_rgba = ColorSpaceConverter.init(allocator, .yuv420p, .rgba32, .bt709);
    var back_rgba = try to_rgba.convert(&yuv);
    defer back_rgba.deinit();

    const bp = back_rgba.getPlane(0).?;
    try std.testing.expect(@abs(@as(i32, bp[0]) - 210) <= 3);
    try std.testing.expect(@abs(@as(i32, bp[1]) - 80) <= 3);
    try std.testing.expect(@abs(@as(i32, bp[2]) - 45) <= 3);
    try std.testing.expectEqual(@as(u8, 255), bp[3]);

    // 2. BGRA32 -> NV12 -> BGRA32 (BT.601 studio)
    var bgra = try VideoFrame.init(allocator, 16, 4, .bgra32);
    defer bgra.deinit();
    const bgra_p = bgra.getPlane(0).?;
    for (0..16 * 4) |i| {
        bgra_p[i * 4] = 190; // B
        bgra_p[i * 4 + 1] = 120; // G
        bgra_p[i * 4 + 2] = 50; // R
        bgra_p[i * 4 + 3] = 255;
    }
    const to_nv12 = ColorSpaceConverter.init(allocator, .bgra32, .nv12, .bt601);
    var nv12 = try to_nv12.convert(&bgra);
    defer nv12.deinit();
    const to_bgra = ColorSpaceConverter.init(allocator, .nv12, .bgra32, .bt601);
    var back_bgra = try to_bgra.convert(&nv12);
    defer back_bgra.deinit();
    const bbgra_p = back_bgra.getPlane(0).?;
    try std.testing.expect(@abs(@as(i32, bbgra_p[0]) - 190) <= 3);
    try std.testing.expect(@abs(@as(i32, bbgra_p[1]) - 120) <= 3);
    try std.testing.expect(@abs(@as(i32, bbgra_p[2]) - 50) <= 3);

    // 3. Odd-dimension BGR24 -> YUV444p -> BGR24 (exercises scalar fallback cleanly)
    var odd = try VideoFrame.init(allocator, 7, 5, .bgr24);
    defer odd.deinit();
    const odd_p = odd.getPlane(0).?;
    for (0..7 * 5) |i| {
        odd_p[i * 3] = 60;
        odd_p[i * 3 + 1] = 150;
        odd_p[i * 3 + 2] = 220;
    }
    const to_444 = ColorSpaceConverter.init(allocator, .bgr24, .yuv444p, .jpeg);
    var yuv444 = try to_444.convert(&odd);
    defer yuv444.deinit();
    const to_bgr = ColorSpaceConverter.init(allocator, .yuv444p, .bgr24, .jpeg);
    var back_bgr = try to_bgr.convert(&yuv444);
    defer back_bgr.deinit();
    const bbgr_p = back_bgr.getPlane(0).?;
    try std.testing.expect(@abs(@as(i32, bbgr_p[0]) - 60) <= 3);
    try std.testing.expect(@abs(@as(i32, bbgr_p[1]) - 150) <= 3);
    try std.testing.expect(@abs(@as(i32, bbgr_p[2]) - 220) <= 3);
}
