// Home Video Library - Scale Filter
// High-quality image scaling using various interpolation methods

const std = @import("std");
const types = @import("../../core/types.zig");
const frame = @import("../../core/frame.zig");
const err = @import("../../core/error.zig");

const VideoError = err.VideoError;
const VideoFrame = frame.VideoFrame;
const PixelFormat = types.PixelFormat;

// ============================================================================
// Scaling Algorithm
// ============================================================================

pub const ScaleAlgorithm = enum {
    /// Nearest neighbor - fast but blocky
    nearest,
    /// Bilinear interpolation - smooth, balanced
    bilinear,
    /// Bicubic interpolation - sharper than bilinear
    bicubic,
    /// Lanczos resampling - highest quality, slowest
    lanczos,
    /// Area averaging - best for downscaling
    area,
};

// ============================================================================
// Scale Filter
// ============================================================================

pub const ScaleFilter = struct {
    width: u32,
    height: u32,
    algorithm: ScaleAlgorithm,
    allocator: std.mem.Allocator,

    // Pre-computed weights for Lanczos
    lanczos_a: f32,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32, algorithm: ScaleAlgorithm) Self {
        return .{
            .width = width,
            .height = height,
            .algorithm = algorithm,
            .allocator = allocator,
            .lanczos_a = 3.0, // Lanczos-3
        };
    }

    /// Scale a video frame to the target dimensions
    pub fn apply(self: *const Self, input: *const VideoFrame) !VideoFrame {
        if (self.width == 0 or self.height == 0 or input.width == 0 or input.height == 0) {
            return VideoError.InvalidDimensions;
        }
        if (input.width == self.width and input.height == self.height) {
            // No scaling needed, return a copy
            return try input.clone();
        }

        return switch (self.algorithm) {
            .nearest => try self.scaleNearest(input),
            .bilinear => try self.scaleBilinear(input),
            .bicubic => try self.scaleBicubic(input),
            .lanczos => try self.scaleLanczos(input),
            .area => try self.scaleArea(input),
        };
    }

    /// Nearest neighbor scaling - fastest
    fn scaleNearest(self: *const Self, input: *const VideoFrame) !VideoFrame {
        var output = try VideoFrame.init(
            self.allocator,
            @intCast(self.width),
            @intCast(self.height),
            input.format,
        );
        errdefer output.deinit();

        const src_width = input.width;
        const src_height = input.height;
        const dst_width = self.width;
        const dst_height = self.height;

        // Process Y plane (or RGB if not planar)
        if (input.getPlane(0)) |src_plane| {
            if (output.getPlane(0)) |dst_plane| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);

                for (0..dst_height) |dst_y| {
                    const src_y = @min((dst_y * src_height) / dst_height, src_height - 1);

                    for (0..dst_width) |dst_x| {
                        const src_x = @min((dst_x * src_width) / dst_width, src_width - 1);

                        // For RGB, we need to handle multiple bytes per pixel
                        const bytes_per_pixel = getBytesPerPixel(input.format);
                        const src_offset = src_y * src_stride + src_x * bytes_per_pixel;
                        const dst_offset = dst_y * dst_stride + dst_x * bytes_per_pixel;

                        for (0..bytes_per_pixel) |i| {
                            if (src_offset + i < src_plane.len and dst_offset + i < dst_plane.len) {
                                dst_plane[dst_offset + i] = src_plane[src_offset + i];
                            }
                        }
                    }
                }
            }
        }

        // Process UV planes for YUV formats
        if (input.format == .yuv420p or input.format == .yuv422p or input.format == .yuv444p) {
            const chroma_width = getChromaWidth(input.format, dst_width);
            const chroma_height = getChromaHeight(input.format, dst_height);
            const src_chroma_width = getChromaWidth(input.format, src_width);
            const src_chroma_height = getChromaHeight(input.format, src_height);

            for (1..3) |plane_idx| {
                if (input.getPlane(@intCast(plane_idx))) |src_plane| {
                    if (output.getPlane(@intCast(plane_idx))) |dst_plane| {
                        const src_stride = @as(usize, input.strides[plane_idx]);
                        const dst_stride = @as(usize, output.strides[plane_idx]);

                        for (0..chroma_height) |dst_y| {
                            const src_y = @min((dst_y * src_chroma_height) / chroma_height, src_chroma_height - 1);

                            for (0..chroma_width) |dst_x| {
                                const src_x = @min((dst_x * src_chroma_width) / chroma_width, src_chroma_width - 1);

                                const src_offset = src_y * src_stride + src_x;
                                const dst_offset = dst_y * dst_stride + dst_x;

                                if (src_offset < src_plane.len and dst_offset < dst_plane.len) {
                                    dst_plane[dst_offset] = src_plane[src_offset];
                                }
                            }
                        }
                    }
                }
            }
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }

    /// Bilinear interpolation - good quality/speed balance
    fn scaleBilinear(self: *const Self, input: *const VideoFrame) !VideoFrame {
        var output = try VideoFrame.init(
            self.allocator,
            @intCast(self.width),
            @intCast(self.height),
            input.format,
        );
        errdefer output.deinit();

        const src_width: f32 = @floatFromInt(input.width);
        const src_height: f32 = @floatFromInt(input.height);
        const dst_width: f32 = @floatFromInt(self.width);
        const dst_height: f32 = @floatFromInt(self.height);

        const scale_x = src_width / dst_width;
        const scale_y = src_height / dst_height;

        // Process Y plane (or RGB)
        if (input.getPlane(0)) |src_plane| {
            if (output.getPlane(0)) |dst_plane| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);
                const bytes_per_pixel = getBytesPerPixel(input.format);
                // Guard against zero-sized inputs where `width - 1` /
                // `height - 1` would underflow usize below.
                if (input.width == 0 or input.height == 0) return output;
                const max_src_x = input.width - 1;
                const max_src_y = input.height - 1;

                // Precompute horizontal source indices and fractions once for all rows
                const XSample = struct { x0: usize, x1: usize, frac: f32 };
                const x_table = try self.allocator.alloc(XSample, self.width);
                defer self.allocator.free(x_table);
                for (0..self.width) |dst_x| {
                    const src_xf = @as(f32, @floatFromInt(dst_x)) * scale_x;
                    const x0: usize = @min(@as(usize, @intFromFloat(@floor(src_xf))), max_src_x);
                    x_table[dst_x] = .{
                        .x0 = x0,
                        .x1 = @min(x0 + 1, max_src_x),
                        .frac = src_xf - @floor(src_xf),
                    };
                }

                // SIMD 4-channel fast path for packed 32-bit RGBA/BGRA/ARGB/ABGR formats
                const max_src_row_need = (@as(usize, max_src_x) + 1) * bytes_per_pixel;
                const max_dst_row_need = @as(usize, self.width) * bytes_per_pixel;
                const src_bounds_ok = max_src_y * src_stride + max_src_row_need <= src_plane.len;
                const dst_bounds_ok = (@as(usize, self.height) - 1) * dst_stride + max_dst_row_need <= dst_plane.len;

                if (bytes_per_pixel == 4 and src_bounds_ok and dst_bounds_ok) {
                    const Vec4f = @Vector(4, f32);
                    const zero4: Vec4f = @splat(0.0);
                    const max4: Vec4f = @splat(255.0);

                    for (0..self.height) |dst_y| {
                        const src_yf = @as(f32, @floatFromInt(dst_y)) * scale_y;
                        const src_y0: usize = @min(@as(usize, @intFromFloat(@floor(src_yf))), max_src_y);
                        const src_y1: usize = @min(src_y0 + 1, max_src_y);
                        const yf_v: Vec4f = @splat(src_yf - @floor(src_yf));

                        const row0 = src_plane[src_y0 * src_stride ..];
                        const row1 = src_plane[src_y1 * src_stride ..];
                        const dst_row = dst_plane[dst_y * dst_stride ..];

                        for (x_table, 0..) |xs, dst_x| {
                            const o0 = xs.x0 * 4;
                            const o1 = xs.x1 * 4;
                            const p00: Vec4f = @floatFromInt(@as(@Vector(4, u8), row0[o0..][0..4].*));
                            const p10: Vec4f = @floatFromInt(@as(@Vector(4, u8), row0[o1..][0..4].*));
                            const p01: Vec4f = @floatFromInt(@as(@Vector(4, u8), row1[o0..][0..4].*));
                            const p11: Vec4f = @floatFromInt(@as(@Vector(4, u8), row1[o1..][0..4].*));

                            const xf_v: Vec4f = @splat(xs.frac);
                            const top = p00 + (p10 - p00) * xf_v;
                            const bot = p01 + (p11 - p01) * xf_v;
                            const res = @round(top + (bot - top) * yf_v);
                            const clamped = @max(zero4, @min(max4, res));
                            const out_px: [4]u8 = @as(@Vector(4, u8), @intFromFloat(clamped));
                            dst_row[dst_x * 4 ..][0..4].* = out_px;
                        }
                    }
                } else {
                    for (0..self.height) |dst_y| {
                        const src_yf = @as(f32, @floatFromInt(dst_y)) * scale_y;
                        const src_y0: usize = @min(@as(usize, @intFromFloat(@floor(src_yf))), max_src_y);
                        const src_y1: usize = @min(src_y0 + 1, max_src_y);
                        const y_frac = src_yf - @floor(src_yf);

                        for (x_table, 0..) |xs, dst_x| {
                            for (0..bytes_per_pixel) |i| {
                                const p00 = getPixel(src_plane, xs.x0, src_y0, src_stride, bytes_per_pixel, i);
                                const p10 = getPixel(src_plane, xs.x1, src_y0, src_stride, bytes_per_pixel, i);
                                const p01 = getPixel(src_plane, xs.x0, src_y1, src_stride, bytes_per_pixel, i);
                                const p11 = getPixel(src_plane, xs.x1, src_y1, src_stride, bytes_per_pixel, i);

                                const top = lerp(p00, p10, xs.frac);
                                const bottom = lerp(p01, p11, xs.frac);
                                const result = lerp(top, bottom, y_frac);

                                const dst_offset = dst_y * dst_stride + dst_x * bytes_per_pixel + i;
                                if (dst_offset < dst_plane.len) {
                                    dst_plane[dst_offset] = @intFromFloat(@round(@max(0, @min(255, result))));
                                }
                            }
                        }
                    }
                }
            }
        }

        // Process UV planes for YUV formats
        if (input.format == .yuv420p or input.format == .yuv422p or input.format == .yuv444p) {
            try self.scaleChromaBilinear(input, &output);
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }

    fn scaleChromaBilinear(self: *const Self, input: *const VideoFrame, output: *VideoFrame) !void {
        const chroma_width = getChromaWidth(input.format, self.width);
        const chroma_height = getChromaHeight(input.format, self.height);
        const src_chroma_width = getChromaWidth(input.format, input.width);
        const src_chroma_height = getChromaHeight(input.format, input.height);
        if (chroma_width == 0 or chroma_height == 0 or src_chroma_width == 0 or src_chroma_height == 0) return;

        const scale_x = @as(f32, @floatFromInt(src_chroma_width)) / @as(f32, @floatFromInt(chroma_width));
        const scale_y = @as(f32, @floatFromInt(src_chroma_height)) / @as(f32, @floatFromInt(chroma_height));
        const max_src_x = src_chroma_width - 1;
        const max_src_y = src_chroma_height - 1;

        for (1..3) |plane_idx| {
            if (input.getPlane(@intCast(plane_idx))) |src_plane| {
                if (output.getPlane(@intCast(plane_idx))) |dst_plane| {
                    const src_stride = @as(usize, input.strides[plane_idx]);
                    const dst_stride = @as(usize, output.strides[plane_idx]);

                    for (0..chroma_height) |dst_y| {
                        const src_yf = @as(f32, @floatFromInt(dst_y)) * scale_y;
                        const src_y0: usize = @min(@as(usize, @intFromFloat(@floor(src_yf))), max_src_y);
                        const src_y1: usize = @min(src_y0 + 1, max_src_y);
                        const y_frac = src_yf - @floor(src_yf);

                        for (0..chroma_width) |dst_x| {
                            const src_xf = @as(f32, @floatFromInt(dst_x)) * scale_x;
                            const src_x0: usize = @min(@as(usize, @intFromFloat(@floor(src_xf))), max_src_x);
                            const src_x1: usize = @min(src_x0 + 1, max_src_x);
                            const x_frac = src_xf - @floor(src_xf);

                            const p00 = getPixel(src_plane, src_x0, src_y0, src_stride, 1, 0);
                            const p10 = getPixel(src_plane, src_x1, src_y0, src_stride, 1, 0);
                            const p01 = getPixel(src_plane, src_x0, src_y1, src_stride, 1, 0);
                            const p11 = getPixel(src_plane, src_x1, src_y1, src_stride, 1, 0);

                            const top = lerp(p00, p10, x_frac);
                            const bottom = lerp(p01, p11, x_frac);
                            const result = lerp(top, bottom, y_frac);

                            const dst_offset = dst_y * dst_stride + dst_x;
                            if (dst_offset < dst_plane.len) {
                                dst_plane[dst_offset] = @intFromFloat(@round(@max(0, @min(255, result))));
                            }
                        }
                    }
                }
            }
        }
    }

    /// Bicubic interpolation - sharper than bilinear
    fn scaleBicubic(self: *const Self, input: *const VideoFrame) !VideoFrame {
        var output = try VideoFrame.init(
            self.allocator,
            @intCast(self.width),
            @intCast(self.height),
            input.format,
        );
        errdefer output.deinit();

        const src_width: f32 = @floatFromInt(input.width);
        const src_height: f32 = @floatFromInt(input.height);
        const dst_width: f32 = @floatFromInt(self.width);
        const dst_height: f32 = @floatFromInt(self.height);

        const scale_x = src_width / dst_width;
        const scale_y = src_height / dst_height;

        if (input.getPlane(0)) |src_plane| {
            if (output.getPlane(0)) |dst_plane| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);
                const bytes_per_pixel = getBytesPerPixel(input.format);
                if (input.width == 0 or input.height == 0) return output;

                const max_src_x_i: i32 = @as(i32, @intCast(input.width)) - 1;
                const max_src_y_i: i32 = @as(i32, @intCast(input.height)) - 1;

                // Precompute 4-tap horizontal indices and Catmull-Rom weights once for all rows
                const XTap = struct { idx: [4]usize, w: [4]f32 };
                const x_table = try self.allocator.alloc(XTap, self.width);
                defer self.allocator.free(x_table);
                for (0..self.width) |dst_x| {
                    const src_xf = @as(f32, @floatFromInt(dst_x)) * scale_x;
                    const src_x_int: i32 = @intFromFloat(@floor(src_xf));
                    const x_frac = src_xf - @floor(src_xf);
                    var tap: XTap = undefined;
                    inline for (0..4) |i| {
                        tap.idx[i] = @intCast(clamp(src_x_int - 1 + @as(i32, @intCast(i)), 0, max_src_x_i));
                        tap.w[i] = cubicWeight(@as(f32, @floatFromInt(i)) - 1.0 - x_frac);
                    }
                    x_table[dst_x] = tap;
                }

                const max_src_row_need = @as(usize, input.width) * bytes_per_pixel;
                const max_dst_row_need = @as(usize, self.width) * bytes_per_pixel;
                const src_bounds_ok = (@as(usize, input.height) - 1) * src_stride + max_src_row_need <= src_plane.len;
                const dst_bounds_ok = (@as(usize, self.height) - 1) * dst_stride + max_dst_row_need <= dst_plane.len;

                if (bytes_per_pixel == 4 and src_bounds_ok and dst_bounds_ok) {
                    // SIMD 4-channel Catmull-Rom bicubic kernel
                    const Vec4f = @Vector(4, f32);
                    const zero4: Vec4f = @splat(0.0);
                    const max4: Vec4f = @splat(255.0);

                    for (0..self.height) |dst_y| {
                        const src_yf = @as(f32, @floatFromInt(dst_y)) * scale_y;
                        const src_y_int: i32 = @intFromFloat(@floor(src_yf));
                        const y_frac = src_yf - @floor(src_yf);

                        var rows: [4][]const u8 = undefined;
                        var wy_v: [4]Vec4f = undefined;
                        inline for (0..4) |j| {
                            const y_idx: usize = @intCast(clamp(src_y_int - 1 + @as(i32, @intCast(j)), 0, max_src_y_i));
                            rows[j] = src_plane[y_idx * src_stride ..];
                            wy_v[j] = @splat(cubicWeight(@as(f32, @floatFromInt(j)) - 1.0 - y_frac));
                        }
                        const dst_row = dst_plane[dst_y * dst_stride ..];

                        for (x_table, 0..) |xt, dst_x| {
                            const wx0: Vec4f = @splat(xt.w[0]);
                            const wx1: Vec4f = @splat(xt.w[1]);
                            const wx2: Vec4f = @splat(xt.w[2]);
                            const wx3: Vec4f = @splat(xt.w[3]);
                            const o0 = xt.idx[0] * 4;
                            const o1 = xt.idx[1] * 4;
                            const o2 = xt.idx[2] * 4;
                            const o3 = xt.idx[3] * 4;

                            var acc: Vec4f = zero4;
                            inline for (0..4) |j| {
                                const r = rows[j];
                                const p0: Vec4f = @floatFromInt(@as(@Vector(4, u8), r[o0..][0..4].*));
                                const p1: Vec4f = @floatFromInt(@as(@Vector(4, u8), r[o1..][0..4].*));
                                const p2: Vec4f = @floatFromInt(@as(@Vector(4, u8), r[o2..][0..4].*));
                                const p3: Vec4f = @floatFromInt(@as(@Vector(4, u8), r[o3..][0..4].*));
                                const row_sum = p0 * wx0 + p1 * wx1 + p2 * wx2 + p3 * wx3;
                                acc += row_sum * wy_v[j];
                            }

                            const clamped = @max(zero4, @min(max4, @round(acc)));
                            const out_px: [4]u8 = @as(@Vector(4, u8), @intFromFloat(clamped));
                            dst_row[dst_x * 4 ..][0..4].* = out_px;
                        }
                    }
                } else {
                    for (0..self.height) |dst_y| {
                        const src_yf = @as(f32, @floatFromInt(dst_y)) * scale_y;
                        const src_y_int: i32 = @intFromFloat(@floor(src_yf));
                        const y_frac = src_yf - @floor(src_yf);

                        var y_idx: [4]usize = undefined;
                        var wy: [4]f32 = undefined;
                        inline for (0..4) |j| {
                            y_idx[j] = @intCast(clamp(src_y_int - 1 + @as(i32, @intCast(j)), 0, max_src_y_i));
                            wy[j] = cubicWeight(@as(f32, @floatFromInt(j)) - 1.0 - y_frac);
                        }

                        for (x_table, 0..) |xt, dst_x| {
                            for (0..bytes_per_pixel) |ch| {
                                var result: f32 = 0;
                                inline for (0..4) |j| {
                                    var row_sum: f32 = 0;
                                    inline for (0..4) |i| {
                                        row_sum += getPixel(src_plane, xt.idx[i], y_idx[j], src_stride, bytes_per_pixel, ch) * xt.w[i];
                                    }
                                    result += row_sum * wy[j];
                                }

                                const dst_offset = dst_y * dst_stride + dst_x * bytes_per_pixel + ch;
                                if (dst_offset < dst_plane.len) {
                                    dst_plane[dst_offset] = @intFromFloat(@round(@max(0, @min(255, result))));
                                }
                            }
                        }
                    }
                }
            }
        }

        // Handle chroma planes
        if (input.format == .yuv420p or input.format == .yuv422p or input.format == .yuv444p) {
            try self.scaleChromaBilinear(input, &output); // Use bilinear for chroma
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }

    /// Lanczos resampling - highest quality
    fn scaleLanczos(self: *const Self, input: *const VideoFrame) !VideoFrame {
        var output = try VideoFrame.init(
            self.allocator,
            @intCast(self.width),
            @intCast(self.height),
            input.format,
        );
        errdefer output.deinit();

        const src_width: f32 = @floatFromInt(input.width);
        const src_height: f32 = @floatFromInt(input.height);
        const dst_width: f32 = @floatFromInt(self.width);
        const dst_height: f32 = @floatFromInt(self.height);

        const scale_x = src_width / dst_width;
        const scale_y = src_height / dst_height;

        const a: i32 = @intFromFloat(self.lanczos_a);

        if (input.getPlane(0)) |src_plane| {
            if (output.getPlane(0)) |dst_plane| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);
                const bytes_per_pixel = getBytesPerPixel(input.format);
                if (input.width == 0 or input.height == 0) return output;

                const max_src_x_i: i32 = @as(i32, @intCast(input.width)) - 1;
                const max_src_y_i: i32 = @as(i32, @intCast(input.height)) - 1;
                const max_src_row_need = @as(usize, input.width) * bytes_per_pixel;
                const max_dst_row_need = @as(usize, self.width) * bytes_per_pixel;
                const src_bounds_ok = (@as(usize, input.height) - 1) * src_stride + max_src_row_need <= src_plane.len;
                const dst_bounds_ok = (@as(usize, self.height) - 1) * dst_stride + max_dst_row_need <= dst_plane.len;

                if (a == 3 and bytes_per_pixel == 4 and src_bounds_ok and dst_bounds_ok) {
                    // Precomputed 6-tap horizontal Lanczos-3 table + SIMD @Vector(4, f32) RGBA kernel
                    const XTap6 = struct { idx: [6]usize, w: [6]f32 };
                    const x_table = try self.allocator.alloc(XTap6, self.width);
                    defer self.allocator.free(x_table);
                    for (0..self.width) |dst_x| {
                        const src_xf = @as(f32, @floatFromInt(dst_x)) * scale_x;
                        const src_x_int: i32 = @intFromFloat(@floor(src_xf));
                        const x_frac = src_xf - @floor(src_xf);
                        var tap: XTap6 = undefined;
                        var w_sum: f32 = 0.0;
                        inline for (0..6) |k| {
                            const offset_i: i32 = @as(i32, @intCast(k)) - 2;
                            tap.idx[k] = @intCast(clamp(src_x_int + offset_i, 0, max_src_x_i));
                            const w = lanczosKernel(@as(f32, @floatFromInt(offset_i)) - x_frac, 3.0);
                            tap.w[k] = w;
                            w_sum += w;
                        }
                        if (w_sum > 0.0) {
                            const inv = 1.0 / w_sum;
                            inline for (0..6) |k| tap.w[k] *= inv;
                        }
                        x_table[dst_x] = tap;
                    }

                    const Vec4f = @Vector(4, f32);
                    const zero4: Vec4f = @splat(0.0);
                    const max4: Vec4f = @splat(255.0);

                    for (0..self.height) |dst_y| {
                        const src_yf = @as(f32, @floatFromInt(dst_y)) * scale_y;
                        const src_y_int: i32 = @intFromFloat(@floor(src_yf));
                        const y_frac = src_yf - @floor(src_yf);

                        var rows: [6][]const u8 = undefined;
                        var wy_arr: [6]f32 = undefined;
                        var wy_sum: f32 = 0.0;
                        inline for (0..6) |k| {
                            const offset_j: i32 = @as(i32, @intCast(k)) - 2;
                            const y_idx: usize = @intCast(clamp(src_y_int + offset_j, 0, max_src_y_i));
                            rows[k] = src_plane[y_idx * src_stride ..];
                            const w = lanczosKernel(@as(f32, @floatFromInt(offset_j)) - y_frac, 3.0);
                            wy_arr[k] = w;
                            wy_sum += w;
                        }
                        const inv_wy: f32 = if (wy_sum > 0.0) 1.0 / wy_sum else 1.0;
                        var wy_v: [6]Vec4f = undefined;
                        inline for (0..6) |k| wy_v[k] = @splat(wy_arr[k] * inv_wy);

                        const dst_row = dst_plane[dst_y * dst_stride ..];
                        for (x_table, 0..) |xt, dst_x| {
                            var wx_v: [6]Vec4f = undefined;
                            var ox: [6]usize = undefined;
                            inline for (0..6) |k| {
                                wx_v[k] = @splat(xt.w[k]);
                                ox[k] = xt.idx[k] * 4;
                            }

                            var acc: Vec4f = zero4;
                            inline for (0..6) |j| {
                                const r = rows[j];
                                var row_sum: Vec4f = zero4;
                                inline for (0..6) |i| {
                                    const px: Vec4f = @floatFromInt(@as(@Vector(4, u8), r[ox[i]..][0..4].*));
                                    row_sum += px * wx_v[i];
                                }
                                acc += row_sum * wy_v[j];
                            }

                            const clamped = @max(zero4, @min(max4, @round(acc)));
                            const out_px: [4]u8 = @as(@Vector(4, u8), @intFromFloat(clamped));
                            dst_row[dst_x * 4 ..][0..4].* = out_px;
                        }
                    }
                } else {
                    for (0..self.height) |dst_y| {
                        const src_yf = @as(f32, @floatFromInt(dst_y)) * scale_y;
                        const src_y_int: i32 = @intFromFloat(@floor(src_yf));
                        const y_frac = src_yf - @floor(src_yf);

                        for (0..self.width) |dst_x| {
                            const src_xf = @as(f32, @floatFromInt(dst_x)) * scale_x;
                            const src_x_int: i32 = @intFromFloat(@floor(src_xf));
                            const x_frac = src_xf - @floor(src_xf);

                            for (0..bytes_per_pixel) |ch| {
                                var result: f32 = 0;
                                var weight_sum: f32 = 0;

                                // 2a x 2a kernel
                                var j: i32 = -a + 1;
                                while (j <= a) : (j += 1) {
                                    const y_idx = clamp(src_y_int + j, 0, max_src_y_i);
                                    const dy = @as(f32, @floatFromInt(j)) - y_frac;
                                    const wy = lanczosKernel(dy, self.lanczos_a);

                                    var i: i32 = -a + 1;
                                    while (i <= a) : (i += 1) {
                                        const x_idx = clamp(src_x_int + i, 0, max_src_x_i);
                                        const dx = @as(f32, @floatFromInt(i)) - x_frac;
                                        const wx = lanczosKernel(dx, self.lanczos_a);

                                        const w = wx * wy;
                                        const pixel = getPixel(src_plane, @intCast(x_idx), @intCast(y_idx), src_stride, bytes_per_pixel, ch);
                                        result += pixel * w;
                                        weight_sum += w;
                                    }
                                }

                                if (weight_sum > 0) {
                                    result /= weight_sum;
                                }

                                const dst_offset = dst_y * dst_stride + dst_x * bytes_per_pixel + ch;
                                if (dst_offset < dst_plane.len) {
                                    dst_plane[dst_offset] = @intFromFloat(@round(@max(0, @min(255, result))));
                                }
                            }
                        }
                    }
                }
            }
        }

        if (input.format == .yuv420p or input.format == .yuv422p or input.format == .yuv444p) {
            try self.scaleChromaBilinear(input, &output);
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }

    /// Area averaging - best for downscaling
    fn scaleArea(self: *const Self, input: *const VideoFrame) !VideoFrame {
        // For downscaling, use area averaging
        // For upscaling, fall back to bilinear
        if (self.width >= input.width and self.height >= input.height) {
            return try self.scaleBilinear(input);
        }

        var output = try VideoFrame.init(
            self.allocator,
            @intCast(self.width),
            @intCast(self.height),
            input.format,
        );
        errdefer output.deinit();

        const scale_x = @as(f32, @floatFromInt(input.width)) / @as(f32, @floatFromInt(self.width));
        const scale_y = @as(f32, @floatFromInt(input.height)) / @as(f32, @floatFromInt(self.height));

        if (input.getPlane(0)) |src_plane| {
            if (output.getPlane(0)) |dst_plane| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);
                const bytes_per_pixel = getBytesPerPixel(input.format);
                if (input.width == 0 or input.height == 0) return output;

                const max_src_row_need = @as(usize, input.width) * bytes_per_pixel;
                const max_dst_row_need = @as(usize, self.width) * bytes_per_pixel;
                const src_bounds_ok = (@as(usize, input.height) - 1) * src_stride + max_src_row_need <= src_plane.len;
                const dst_bounds_ok = (@as(usize, self.height) - 1) * dst_stride + max_dst_row_need <= dst_plane.len;

                if (bytes_per_pixel == 4 and src_bounds_ok and dst_bounds_ok) {
                    const XSpan = struct { start: usize, end: usize };
                    const x_spans = try self.allocator.alloc(XSpan, self.width);
                    defer self.allocator.free(x_spans);
                    for (0..self.width) |dst_x| {
                        const sx0 = @as(f32, @floatFromInt(dst_x)) * scale_x;
                        x_spans[dst_x] = .{
                            .start = @intFromFloat(@floor(sx0)),
                            .end = @min(@as(usize, @intFromFloat(@ceil(sx0 + scale_x))), input.width),
                        };
                    }

                    const Vec4f = @Vector(4, f32);
                    const zero4: Vec4f = @splat(0.0);
                    const max4: Vec4f = @splat(255.0);

                    for (0..self.height) |dst_y| {
                        const src_y0: f32 = @as(f32, @floatFromInt(dst_y)) * scale_y;
                        const y_start: usize = @intFromFloat(@floor(src_y0));
                        const y_end: usize = @min(@as(usize, @intFromFloat(@ceil(src_y0 + scale_y))), input.height);
                        const dst_row = dst_plane[dst_y * dst_stride ..];

                        for (x_spans, 0..) |xs, dst_x| {
                            var sum: Vec4f = zero4;
                            const count_usize = (y_end -| y_start) * (xs.end -| xs.start);
                            for (y_start..y_end) |sy| {
                                const s_row = src_plane[sy * src_stride ..];
                                for (xs.start..xs.end) |sx| {
                                    sum += @as(Vec4f, @floatFromInt(@as(@Vector(4, u8), s_row[sx * 4 ..][0..4].*)));
                                }
                            }
                            const res = if (count_usize > 0)
                                sum * @as(Vec4f, @splat(1.0 / @as(f32, @floatFromInt(count_usize))))
                            else
                                zero4;
                            const clamped = @max(zero4, @min(max4, @round(res)));
                            const out_px: [4]u8 = @as(@Vector(4, u8), @intFromFloat(clamped));
                            dst_row[dst_x * 4 ..][0..4].* = out_px;
                        }
                    }
                } else {
                    for (0..self.height) |dst_y| {
                        const src_y0: f32 = @as(f32, @floatFromInt(dst_y)) * scale_y;
                        const src_y1: f32 = src_y0 + scale_y;

                        for (0..self.width) |dst_x| {
                            const src_x0: f32 = @as(f32, @floatFromInt(dst_x)) * scale_x;
                            const src_x1: f32 = src_x0 + scale_x;

                            for (0..bytes_per_pixel) |ch| {
                                var sum: f32 = 0;
                                var count: f32 = 0;

                                const y_start: usize = @intFromFloat(@floor(src_y0));
                                const y_end: usize = @min(@as(usize, @intFromFloat(@ceil(src_y1))), input.height);
                                const x_start: usize = @intFromFloat(@floor(src_x0));
                                const x_end: usize = @min(@as(usize, @intFromFloat(@ceil(src_x1))), input.width);

                                for (y_start..y_end) |sy| {
                                    for (x_start..x_end) |sx| {
                                        const pixel = getPixel(src_plane, sx, sy, src_stride, bytes_per_pixel, ch);
                                        sum += pixel;
                                        count += 1;
                                    }
                                }

                                const result = if (count > 0) sum / count else 0;
                                const dst_offset = dst_y * dst_stride + dst_x * bytes_per_pixel + ch;
                                if (dst_offset < dst_plane.len) {
                                    dst_plane[dst_offset] = @intFromFloat(@round(@max(0, @min(255, result))));
                                }
                            }
                        }
                    }
                }
            }
        }

        if (input.format == .yuv420p or input.format == .yuv422p or input.format == .yuv444p) {
            try self.scaleChromaBilinear(input, &output);
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }
};

// ============================================================================
// Helper Functions
// ============================================================================

fn getBytesPerPixel(format: PixelFormat) usize {
    return switch (format) {
        .rgb24, .bgr24 => 3,
        .rgba32, .bgra32, .argb32, .abgr32 => 4,
        .gray8 => 1,
        else => 1, // Planar formats (Y plane)
    };
}

fn getChromaWidth(format: PixelFormat, luma_width: u32) usize {
    return switch (format) {
        .yuv420p, .yuv422p, .nv12, .nv21 => luma_width / 2,
        else => luma_width,
    };
}

fn getChromaHeight(format: PixelFormat, luma_height: u32) usize {
    return switch (format) {
        .yuv420p, .nv12, .nv21 => luma_height / 2,
        else => luma_height,
    };
}

fn getPixel(plane: []u8, x: usize, y: usize, stride: usize, bytes_per_pixel: usize, channel: usize) f32 {
    const offset = y * stride + x * bytes_per_pixel + channel;
    if (offset < plane.len) {
        return @floatFromInt(plane[offset]);
    }
    return 0;
}

fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

fn clamp(val: i32, min_val: i32, max_val: i32) i32 {
    return @max(min_val, @min(max_val, val));
}

/// Cubic interpolation weight (Catmull-Rom)
fn cubicWeight(x: f32) f32 {
    const abs_x = @abs(x);
    if (abs_x < 1) {
        return 1.5 * abs_x * abs_x * abs_x - 2.5 * abs_x * abs_x + 1;
    } else if (abs_x < 2) {
        return -0.5 * abs_x * abs_x * abs_x + 2.5 * abs_x * abs_x - 4 * abs_x + 2;
    }
    return 0;
}

/// Lanczos kernel
fn lanczosKernel(x: f32, a: f32) f32 {
    if (x == 0) return 1;
    if (@abs(x) >= a) return 0;

    const pi_x = std.math.pi * x;
    const sinc = @sin(pi_x) / pi_x;
    const window = @sin(pi_x / a) / (pi_x / a);
    return sinc * window;
}

// ============================================================================
// Tests
// ============================================================================

test "ScaleFilter initialization" {
    const allocator = std.testing.allocator;
    const filter = ScaleFilter.init(allocator, 1920, 1080, .bilinear);

    try std.testing.expectEqual(@as(u32, 1920), filter.width);
    try std.testing.expectEqual(@as(u32, 1080), filter.height);
    try std.testing.expectEqual(ScaleAlgorithm.bilinear, filter.algorithm);
}

test "Helper functions" {
    try std.testing.expectEqual(@as(usize, 3), getBytesPerPixel(.rgb24));
    try std.testing.expectEqual(@as(usize, 4), getBytesPerPixel(.rgba32));
    try std.testing.expectEqual(@as(usize, 1), getBytesPerPixel(.yuv420p));

    try std.testing.expectEqual(@as(usize, 960), getChromaWidth(.yuv420p, 1920));
    try std.testing.expectEqual(@as(usize, 540), getChromaHeight(.yuv420p, 1080));
}

test "Cubic weight function" {
    // At x=0, weight should be 1
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), cubicWeight(0), 0.001);
    // At x=2, weight should be 0
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), cubicWeight(2), 0.001);
}

test "Lanczos kernel" {
    // At x=0, kernel should be 1
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), lanczosKernel(0, 3), 0.001);
    // At x=a, kernel should be 0
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), lanczosKernel(3, 3), 0.001);
}

test "Linear interpolation" {
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), lerp(0, 10, 0), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 5.0), lerp(0, 10, 0.5), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 10.0), lerp(0, 10, 1.0), 0.001);
}

test "SIMD bicubic RGBA matches RGB24 scalar path on identical color channels" {
    const allocator = std.testing.allocator;
    var rgba = try VideoFrame.init(allocator, 16, 12, .rgba32);
    defer rgba.deinit();
    var rgb = try VideoFrame.init(allocator, 16, 12, .rgb24);
    defer rgb.deinit();

    for (0..12) |y| {
        for (0..16) |x| {
            const px = [4]u8{
                @intCast((x * 17 + y * 5) % 256),
                @intCast((y * 23 + x * 3) % 256),
                @intCast((x * 9 + y * 13 + 40) % 256),
                255,
            };
            rgba.setPixelRGBA(@intCast(x), @intCast(y), px);
            rgb.setPixelRGBA(@intCast(x), @intCast(y), px);
        }
    }

    const filter = ScaleFilter.init(allocator, 8, 6, .bicubic);
    var out_rgba = try filter.apply(&rgba);
    defer out_rgba.deinit();
    var out_rgb = try filter.apply(&rgb);
    defer out_rgb.deinit();

    for (0..6) |y| {
        for (0..8) |x| {
            const p4 = out_rgba.getPixelRGBA(@intCast(x), @intCast(y)).?;
            const p3 = out_rgb.getPixelRGBA(@intCast(x), @intCast(y)).?;
            try std.testing.expectEqual(p3[0], p4[0]);
            try std.testing.expectEqual(p3[1], p4[1]);
            try std.testing.expectEqual(p3[2], p4[2]);
            try std.testing.expectEqual(@as(u8, 255), p4[3]);
        }
    }
}

test "SIMD Lanczos and Area RGBA match RGB24 scalar path" {
    const allocator = std.testing.allocator;
    var rgba = try VideoFrame.init(allocator, 16, 12, .rgba32);
    defer rgba.deinit();
    var rgb = try VideoFrame.init(allocator, 16, 12, .rgb24);
    defer rgb.deinit();

    for (0..12) |y| {
        for (0..16) |x| {
            const px = [4]u8{
                @intCast((x * 15 + y * 9) % 256),
                @intCast((y * 21 + x * 5 + 20) % 256),
                @intCast((x * 11 + y * 17 + 60) % 256),
                200,
            };
            rgba.setPixelRGBA(@intCast(x), @intCast(y), px);
            rgb.setPixelRGBA(@intCast(x), @intCast(y), px);
        }
    }

    inline for (.{ ScaleAlgorithm.lanczos, ScaleAlgorithm.area }) |algo| {
        const filter = ScaleFilter.init(allocator, 8, 6, algo);
        var out_rgba = try filter.apply(&rgba);
        defer out_rgba.deinit();
        var out_rgb = try filter.apply(&rgb);
        defer out_rgb.deinit();

        for (0..6) |y| {
            for (0..8) |x| {
                const p4 = out_rgba.getPixelRGBA(@intCast(x), @intCast(y)).?;
                const p3 = out_rgb.getPixelRGBA(@intCast(x), @intCast(y)).?;
                try std.testing.expect(@abs(@as(i32, p3[0]) - @as(i32, p4[0])) <= 1);
                try std.testing.expect(@abs(@as(i32, p3[1]) - @as(i32, p4[1])) <= 1);
                try std.testing.expect(@abs(@as(i32, p3[2]) - @as(i32, p4[2])) <= 1);
                try std.testing.expectEqual(@as(u8, 200), p4[3]);
            }
        }
    }
}
