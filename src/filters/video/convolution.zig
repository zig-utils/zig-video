// Home Video Library - Convolution Filters
// Blur, sharpen, edge detection and other kernel-based filters

const std = @import("std");
const types = @import("../../core/types.zig");
const frame = @import("../../core/frame.zig");
const err = @import("../../core/error.zig");

const VideoError = err.VideoError;
const VideoFrame = frame.VideoFrame;
const PixelFormat = types.PixelFormat;

// ============================================================================
// Convolution Kernel
// ============================================================================

pub const Kernel = struct {
    data: []const f32,
    width: usize,
    height: usize,
    divisor: f32,
    bias: f32,

    pub fn init(data: []const f32, width: usize, height: usize) Kernel {
        var sum: f32 = 0;
        for (data) |v| {
            if (std.math.isFinite(v)) sum += v;
        }
        const divisor = if (std.math.isFinite(sum) and sum != 0) sum else 1;

        return .{
            .data = data,
            .width = width,
            .height = height,
            .divisor = divisor,
            .bias = 0,
        };
    }

    pub fn initWithDivisor(data: []const f32, width: usize, height: usize, divisor: f32, bias: f32) Kernel {
        return .{
            .data = data,
            .width = width,
            .height = height,
            // Prevent a caller-supplied zero or non-finite divisor from causing NaN/Inf
            // in the convolution result.
            .divisor = if (!std.math.isFinite(divisor) or divisor == 0) 1 else divisor,
            .bias = if (std.math.isFinite(bias)) bias else 0,
        };
    }

    pub fn get(self: *const Kernel, x: usize, y: usize) f32 {
        const idx = y * self.width + x;
        if (idx >= self.data.len) return 0;
        return self.data[idx];
    }
};

// ============================================================================
// Predefined Kernels
// ============================================================================

pub const Kernels = struct {
    /// Box blur 3x3
    pub const box_blur_3x3 = Kernel.init(&[_]f32{
        1, 1, 1,
        1, 1, 1,
        1, 1, 1,
    }, 3, 3);

    /// Box blur 5x5
    pub const box_blur_5x5 = Kernel.init(&[_]f32{
        1, 1, 1, 1, 1,
        1, 1, 1, 1, 1,
        1, 1, 1, 1, 1,
        1, 1, 1, 1, 1,
        1, 1, 1, 1, 1,
    }, 5, 5);

    /// Gaussian blur 3x3
    pub const gaussian_blur_3x3 = Kernel.initWithDivisor(&[_]f32{
        1, 2, 1,
        2, 4, 2,
        1, 2, 1,
    }, 3, 3, 16, 0);

    /// Gaussian blur 5x5
    pub const gaussian_blur_5x5 = Kernel.initWithDivisor(&[_]f32{
        1, 4,  6,  4,  1,
        4, 16, 24, 16, 4,
        6, 24, 36, 24, 6,
        4, 16, 24, 16, 4,
        1, 4,  6,  4,  1,
    }, 5, 5, 256, 0);

    /// Sharpen
    pub const sharpen = Kernel.initWithDivisor(&[_]f32{
        0,  -1, 0,
        -1, 5,  -1,
        0,  -1, 0,
    }, 3, 3, 1, 0);

    /// Sharpen (strong)
    pub const sharpen_strong = Kernel.initWithDivisor(&[_]f32{
        -1, -1, -1,
        -1, 9,  -1,
        -1, -1, -1,
    }, 3, 3, 1, 0);

    /// Edge detection (Sobel X)
    pub const sobel_x = Kernel.initWithDivisor(&[_]f32{
        -1, 0, 1,
        -2, 0, 2,
        -1, 0, 1,
    }, 3, 3, 1, 128);

    /// Edge detection (Sobel Y)
    pub const sobel_y = Kernel.initWithDivisor(&[_]f32{
        -1, -2, -1,
        0,  0,  0,
        1,  2,  1,
    }, 3, 3, 1, 128);

    /// Edge detection (Laplacian)
    pub const laplacian = Kernel.initWithDivisor(&[_]f32{
        0, 1,  0,
        1, -4, 1,
        0, 1,  0,
    }, 3, 3, 1, 128);

    /// Emboss
    pub const emboss = Kernel.initWithDivisor(&[_]f32{
        -2, -1, 0,
        -1, 1,  1,
        0,  1,  2,
    }, 3, 3, 1, 128);

    /// Unsharp mask
    pub const unsharp_mask = Kernel.initWithDivisor(&[_]f32{
        1, 4,  6,    4,  1,
        4, 16, 24,   16, 4,
        6, 24, -476, 24, 6,
        4, 16, 24,   16, 4,
        1, 4,  6,    4,  1,
    }, 5, 5, -256, 0);
};

// ============================================================================
// Convolution Filter
// ============================================================================

pub const ConvolutionFilter = struct {
    kernel: Kernel,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, kernel: Kernel) Self {
        return .{
            .kernel = kernel,
            .allocator = allocator,
        };
    }

    /// Apply convolution to a video frame
    pub fn apply(self: *const Self, input: *const VideoFrame) !VideoFrame {
        // Guard degenerate dimensions before we compute `height - 1` /
        // `width - 1` as clamp bounds.
        if (input.width == 0 or input.height == 0) {
            return try VideoFrame.init(self.allocator, input.width, input.height, input.format);
        }
        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            input.format,
        );
        errdefer output.deinit();

        const bytes_per_pixel = getBytesPerPixel(input.format);

        if (input.getPlane(0)) |src| {
            if (output.getPlane(0)) |dst| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);

                const kw = self.kernel.width;
                const kh = self.kernel.height;
                const kw_half = kw / 2;
                const kh_half = kh / 2;
                const div = if (std.math.isFinite(self.kernel.divisor) and self.kernel.divisor != 0) self.kernel.divisor else 1;
                const inv_div: f32 = 1.0 / div;
                const bias = self.kernel.bias;

                const max_src_row_need = @as(usize, input.width) * bytes_per_pixel;
                const src_bounds_ok = (@as(usize, input.height) - 1) * src_stride + max_src_row_need <= src.len;
                const dst_bounds_ok = (@as(usize, input.height) - 1) * dst_stride + max_src_row_need <= dst.len;

                if (bytes_per_pixel == 4 and src_bounds_ok and dst_bounds_ok) {
                    const Vec4f = @Vector(4, f32);
                    const zero4: Vec4f = @splat(0.0);
                    const max4: Vec4f = @splat(255.0);
                    const v_inv_div: Vec4f = @splat(inv_div);
                    const v_bias: Vec4f = @splat(bias);
                    const max_y_i: i64 = @as(i64, @intCast(input.height)) - 1;
                    const max_x_i: i64 = @as(i64, @intCast(input.width)) - 1;

                    for (0..input.height) |y| {
                        const dst_row = dst[y * dst_stride ..];
                        const src_row_self = src[y * src_stride ..];
                        for (0..input.width) |x| {
                            var acc: Vec4f = zero4;
                            for (0..kh) |ky| {
                                const sy = @as(i64, @intCast(y)) + @as(i64, @intCast(ky)) - @as(i64, @intCast(kh_half));
                                const csy: usize = @intCast(@max(0, @min(max_y_i, sy)));
                                const s_row = src[csy * src_stride ..];
                                for (0..kw) |kx| {
                                    const w = self.kernel.get(kx, ky);
                                    if (w == 0) continue;
                                    const sx = @as(i64, @intCast(x)) + @as(i64, @intCast(kx)) - @as(i64, @intCast(kw_half));
                                    const csx: usize = @intCast(@max(0, @min(max_x_i, sx)));
                                    const px: Vec4f = @floatFromInt(@as(@Vector(4, u8), s_row[csx * 4 ..][0..4].*));
                                    acc += px * @as(Vec4f, @splat(w));
                                }
                            }
                            const res = @max(zero4, @min(max4, @round(acc * v_inv_div + v_bias)));
                            var out_px: [4]u8 = @as(@Vector(4, u8), @intFromFloat(res));
                            out_px[3] = src_row_self[x * 4 + 3];
                            dst_row[x * 4 ..][0..4].* = out_px;
                        }
                    }
                } else {
                    for (0..input.height) |y| {
                        for (0..input.width) |x| {
                            for (0..bytes_per_pixel) |ch| {
                                // Skip alpha channel
                                if (bytes_per_pixel == 4 and ch == 3) {
                                    const offset = y * dst_stride + x * bytes_per_pixel + ch;
                                    const src_offset = y * src_stride + x * bytes_per_pixel + ch;
                                    if (offset < dst.len and src_offset < src.len) {
                                        dst[offset] = src[src_offset];
                                    }
                                    continue;
                                }

                                var sum: f32 = 0;

                                for (0..kh) |ky| {
                                    for (0..kw) |kx| {
                                        const sy = @as(i64, @intCast(y)) + @as(i64, @intCast(ky)) - @as(i64, @intCast(kh_half));
                                        const sx = @as(i64, @intCast(x)) + @as(i64, @intCast(kx)) - @as(i64, @intCast(kw_half));

                                        // Clamp to image bounds
                                        const csy: usize = @intCast(@max(0, @min(@as(i64, @intCast(input.height)) - 1, sy)));
                                        const csx: usize = @intCast(@max(0, @min(@as(i64, @intCast(input.width)) - 1, sx)));

                                        const src_offset = csy * src_stride + csx * bytes_per_pixel + ch;
                                        if (src_offset < src.len) {
                                            const pixel: f32 = @floatFromInt(src[src_offset]);
                                            sum += pixel * self.kernel.get(kx, ky);
                                        }
                                    }
                                }

                                const result = sum * inv_div + bias;
                                const dst_offset = y * dst_stride + x * bytes_per_pixel + ch;
                                if (dst_offset < dst.len) {
                                    dst[dst_offset] = clampU8(result);
                                }
                            }
                        }
                    }
                }
            }
        }

        // Copy chroma planes unchanged for YUV formats
        if (isYuvPlanar(input.format)) {
            for (1..3) |plane_idx| {
                if (input.getPlane(@intCast(plane_idx))) |src_plane| {
                    if (output.getPlane(@intCast(plane_idx))) |dst_plane| {
                        const len = @min(src_plane.len, dst_plane.len);
                        @memcpy(dst_plane[0..len], src_plane[0..len]);
                    }
                }
            }
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }
};

// ============================================================================
// Blur Filter
// ============================================================================

pub const BlurFilter = struct {
    radius: u8,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, radius: u8) Self {
        return .{
            .radius = @max(1, @min(radius, 10)),
            .allocator = allocator,
        };
    }

    /// Exact separable 1D-H + 1D-V SIMD convolution for packed 4-byte RGBA/BGRA frames.
    /// Keeps float intermediate sums so `(sum_h * sum_v) / (div^2)` matches 2D convolution.
    fn applySeparableRgba(self: *const Self, input: *const VideoFrame, weights: []const f32, inv_div_sq: f32) !VideoFrame {
        var output = try VideoFrame.init(self.allocator, input.width, input.height, input.format);
        errdefer output.deinit();

        const w: usize = input.width;
        const h: usize = input.height;
        const src = input.getPlane(0).?;
        const dst = output.getPlane(0).?;
        const src_stride: usize = input.strides[0];
        const dst_stride: usize = output.strides[0];
        const half: i64 = @intCast(weights.len / 2);
        const max_x_i: i64 = @as(i64, @intCast(w)) - 1;
        const max_y_i: i64 = @as(i64, @intCast(h)) - 1;

        const Vec4f = @Vector(4, f32);
        const zero4: Vec4f = @splat(0.0);
        const max4: Vec4f = @splat(255.0);
        const v_inv: Vec4f = @splat(inv_div_sq);

        const tmp = try self.allocator.alloc(Vec4f, w * h);
        defer self.allocator.free(tmp);

        // Horizontal 1D pass
        for (0..h) |y| {
            const s_row = src[y * src_stride ..];
            const t_row = tmp[y * w ..];
            for (0..w) |x| {
                var acc: Vec4f = zero4;
                for (weights, 0..) |wt, k| {
                    const sx = @as(i64, @intCast(x)) + @as(i64, @intCast(k)) - half;
                    const csx: usize = @intCast(@max(0, @min(max_x_i, sx)));
                    const px: Vec4f = @floatFromInt(@as(@Vector(4, u8), s_row[csx * 4 ..][0..4].*));
                    acc += px * @as(Vec4f, @splat(wt));
                }
                t_row[x] = acc;
            }
        }

        // Vertical 1D pass
        for (0..h) |y| {
            const d_row = dst[y * dst_stride ..];
            const s_row = src[y * src_stride ..];
            for (0..w) |x| {
                var acc: Vec4f = zero4;
                for (weights, 0..) |wt, k| {
                    const sy = @as(i64, @intCast(y)) + @as(i64, @intCast(k)) - half;
                    const csy: usize = @intCast(@max(0, @min(max_y_i, sy)));
                    acc += tmp[csy * w + x] * @as(Vec4f, @splat(wt));
                }
                const res = @max(zero4, @min(max4, @round(acc * v_inv)));
                var out_px: [4]u8 = @as(@Vector(4, u8), @intFromFloat(res));
                out_px[3] = s_row[x * 4 + 3];
                d_row[x * 4 ..][0..4].* = out_px;
            }
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }

    fn canUseSeparableRgba(input: *const VideoFrame) bool {
        if (input.width == 0 or input.height == 0) return false;
        if (getBytesPerPixel(input.format) != 4) return false;
        const src = input.getPlane(0) orelse return false;
        const need = (@as(usize, input.height) - 1) * @as(usize, input.strides[0]) + @as(usize, input.width) * 4;
        return need <= src.len;
    }

    /// Apply box blur
    pub fn apply(self: *const Self, input: *const VideoFrame) !VideoFrame {
        const use_3x3 = self.radius <= 2;
        if (canUseSeparableRgba(input)) {
            const w3 = [_]f32{ 1, 1, 1 };
            const w5 = [_]f32{ 1, 1, 1, 1, 1 };
            const weights: []const f32 = if (use_3x3) &w3 else &w5;
            const inv_div_sq: f32 = if (use_3x3) 1.0 / 9.0 else 1.0 / 25.0;

            var result = try self.applySeparableRgba(input, weights, inv_div_sq);
            errdefer result.deinit();
            const iterations = (self.radius - 1) / 2;
            for (0..iterations) |_| {
                const next = try self.applySeparableRgba(&result, weights, inv_div_sq);
                result.deinit();
                result = next;
            }
            return result;
        }

        const kernel = if (use_3x3) Kernels.box_blur_3x3 else Kernels.box_blur_5x5;
        var filter = ConvolutionFilter.init(self.allocator, kernel);

        // Apply multiple times for larger radius
        var result = try filter.apply(input);
        errdefer result.deinit();

        const iterations = (self.radius - 1) / 2;
        for (0..iterations) |_| {
            const next = try filter.apply(&result);
            result.deinit();
            result = next;
        }

        return result;
    }

    /// Apply Gaussian blur
    pub fn applyGaussian(self: *const Self, input: *const VideoFrame) !VideoFrame {
        const use_3x3 = self.radius <= 2;
        if (canUseSeparableRgba(input)) {
            const w3 = [_]f32{ 1, 2, 1 };
            const w5 = [_]f32{ 1, 4, 6, 4, 1 };
            return self.applySeparableRgba(input, if (use_3x3) &w3 else &w5, if (use_3x3) 1.0 / 16.0 else 1.0 / 256.0);
        }

        const kernel = if (use_3x3) Kernels.gaussian_blur_3x3 else Kernels.gaussian_blur_5x5;
        var filter = ConvolutionFilter.init(self.allocator, kernel);
        return try filter.apply(input);
    }
};

// ============================================================================
// Sharpen Filter
// ============================================================================

pub const SharpenFilter = struct {
    strength: f32,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, strength: f32) Self {
        return .{
            .strength = if (std.math.isFinite(strength)) std.math.clamp(strength, 0.0, 2.0) else 1.0,
            .allocator = allocator,
        };
    }

    pub fn apply(self: *const Self, input: *const VideoFrame) !VideoFrame {
        const kernel = if (self.strength > 1.0) Kernels.sharpen_strong else Kernels.sharpen;
        var filter = ConvolutionFilter.init(self.allocator, kernel);
        return try filter.apply(input);
    }
};

// ============================================================================
// Edge Detection Filter
// ============================================================================

pub const EdgeDetectionMode = enum {
    sobel,
    laplacian,
};

pub const EdgeDetectionFilter = struct {
    mode: EdgeDetectionMode,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, mode: EdgeDetectionMode) Self {
        return .{
            .mode = mode,
            .allocator = allocator,
        };
    }

    pub fn apply(self: *const Self, input: *const VideoFrame) !VideoFrame {
        switch (self.mode) {
            .sobel => {
                // Apply Sobel X and Y, combine results
                var filter_x = ConvolutionFilter.init(self.allocator, Kernels.sobel_x);
                var filter_y = ConvolutionFilter.init(self.allocator, Kernels.sobel_y);

                var result_x = try filter_x.apply(input);
                defer result_x.deinit();
                var result_y = try filter_y.apply(input);
                defer result_y.deinit();

                // Combine: sqrt(x^2 + y^2)
                return try self.combineSobel(&result_x, &result_y);
            },
            .laplacian => {
                var filter = ConvolutionFilter.init(self.allocator, Kernels.laplacian);
                return try filter.apply(input);
            },
        }
    }

    fn combineSobel(self: *const Self, frame_x: *const VideoFrame, frame_y: *const VideoFrame) !VideoFrame {
        var output = try VideoFrame.init(
            self.allocator,
            frame_x.width,
            frame_x.height,
            frame_x.format,
        );
        errdefer output.deinit();

        if (frame_x.getPlane(0)) |src_x| {
            if (frame_y.getPlane(0)) |src_y| {
                if (output.getPlane(0)) |dst| {
                    for (0..@min(src_x.len, @min(src_y.len, dst.len))) |i| {
                        const vx = @as(f32, @floatFromInt(src_x[i])) - 128;
                        const vy = @as(f32, @floatFromInt(src_y[i])) - 128;
                        const magnitude = @sqrt(vx * vx + vy * vy);
                        dst[i] = clampU8(magnitude);
                    }
                }
            }
        }

        output.pts = frame_x.pts;
        output.duration = frame_x.duration;
        return output;
    }
};

// ============================================================================
// Helper Functions
// ============================================================================

fn clampU8(val: f32) u8 {
    if (!std.math.isFinite(val)) return 0;
    return @intFromFloat(@round(std.math.clamp(val, 0.0, 255.0)));
}

fn getBytesPerPixel(format: PixelFormat) usize {
    return switch (format) {
        .rgb24, .bgr24 => 3,
        .rgba32, .bgra32, .argb32, .abgr32 => 4,
        else => 1,
    };
}

fn isYuvPlanar(format: PixelFormat) bool {
    return switch (format) {
        .yuv420p, .yuv422p, .yuv444p => true,
        else => false,
    };
}

// ============================================================================
// Tests
// ============================================================================

test "Kernel initialization" {
    const data = [_]f32{ 1, 2, 1, 2, 4, 2, 1, 2, 1 };
    const kernel = Kernel.init(&data, 3, 3);

    try std.testing.expectEqual(@as(usize, 3), kernel.width);
    try std.testing.expectEqual(@as(usize, 3), kernel.height);
    try std.testing.expectApproxEqAbs(@as(f32, 16), kernel.divisor, 0.001);
}

test "Kernel get" {
    const kernel = Kernels.gaussian_blur_3x3;
    try std.testing.expectApproxEqAbs(@as(f32, 4), kernel.get(1, 1), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1), kernel.get(0, 0), 0.001);
}

test "BlurFilter initialization" {
    const allocator = std.testing.allocator;
    const filter = BlurFilter.init(allocator, 3);
    try std.testing.expectEqual(@as(u8, 3), filter.radius);

    // Test clamping
    const filter_high = BlurFilter.init(allocator, 100);
    try std.testing.expectEqual(@as(u8, 10), filter_high.radius);
}

test "SharpenFilter initialization" {
    const allocator = std.testing.allocator;
    const filter = SharpenFilter.init(allocator, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), filter.strength, 0.001);

    // Test clamping
    const filter_high = SharpenFilter.init(allocator, 10);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), filter_high.strength, 0.001);
}

test "EdgeDetectionFilter initialization" {
    const allocator = std.testing.allocator;
    const sobel = EdgeDetectionFilter.init(allocator, .sobel);
    try std.testing.expectEqual(EdgeDetectionMode.sobel, sobel.mode);

    const laplacian = EdgeDetectionFilter.init(allocator, .laplacian);
    try std.testing.expectEqual(EdgeDetectionMode.laplacian, laplacian.mode);
}

test "Predefined kernels" {
    try std.testing.expectEqual(@as(usize, 3), Kernels.sharpen.width);
    try std.testing.expectEqual(@as(usize, 5), Kernels.gaussian_blur_5x5.width);
    try std.testing.expectApproxEqAbs(@as(f32, 256), Kernels.gaussian_blur_5x5.divisor, 0.001);
}

test "ConvolutionFilter guards NaN divisor, NaN bias, and short kernel data" {
    const allocator = std.testing.allocator;
    const k = Kernel.initWithDivisor(&[_]f32{ 1, 2 }, 3, 3, std.math.nan(f32), std.math.inf(f32));
    try std.testing.expectEqual(@as(f32, 1.0), k.divisor);
    try std.testing.expectEqual(@as(f32, 0.0), k.bias);
    try std.testing.expectEqual(@as(f32, 0.0), k.get(2, 2));

    var frame_in = try VideoFrame.init(allocator, 2, 2, .rgba32);
    defer frame_in.deinit();
    @memset(frame_in.data, 128);
    const filter = ConvolutionFilter.init(allocator, k);
    var frame_out = try filter.apply(&frame_in);
    defer frame_out.deinit();
    try std.testing.expectEqual(@as(u8, 128), frame_out.data[3]);
}

test "Separable RGBA BlurFilter matches 2D RGB24 ConvolutionFilter bit-exact" {
    const allocator = std.testing.allocator;
    var rgba = try VideoFrame.init(allocator, 11, 9, .rgba32);
    defer rgba.deinit();
    var rgb = try VideoFrame.init(allocator, 11, 9, .rgb24);
    defer rgb.deinit();

    for (0..9) |y| {
        for (0..11) |x| {
            const px = [4]u8{
                @intCast((x * 23 + y * 11) % 256),
                @intCast((y * 29 + x * 7 + 15) % 256),
                @intCast((x * 13 + y * 19 + 80) % 256),
                213,
            };
            rgba.setPixelRGBA(@intCast(x), @intCast(y), px);
            rgb.setPixelRGBA(@intCast(x), @intCast(y), px);
        }
    }

    const blur5 = BlurFilter.init(allocator, 3);
    var g_rgba = try blur5.applyGaussian(&rgba);
    defer g_rgba.deinit();
    var g_rgb = try blur5.applyGaussian(&rgb);
    defer g_rgb.deinit();

    for (0..9) |y| {
        for (0..11) |x| {
            const p4 = g_rgba.getPixelRGBA(@intCast(x), @intCast(y)).?;
            const p3 = g_rgb.getPixelRGBA(@intCast(x), @intCast(y)).?;
            try std.testing.expectEqual(p3[0], p4[0]);
            try std.testing.expectEqual(p3[1], p4[1]);
            try std.testing.expectEqual(p3[2], p4[2]);
            try std.testing.expectEqual(@as(u8, 213), p4[3]);
        }
    }
}
