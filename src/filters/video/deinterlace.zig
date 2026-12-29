// Home Video Library - Deinterlace Filter
// Convert interlaced video to progressive

const std = @import("std");
const types = @import("../../core/types.zig");
const frame = @import("../../core/frame.zig");
const err = @import("../../core/error.zig");

const VideoError = err.VideoError;
const VideoFrame = frame.VideoFrame;
const PixelFormat = types.PixelFormat;

// ============================================================================
// Deinterlace Methods
// ============================================================================

pub const DeinterlaceMethod = enum {
    /// Simple line weaving (fast, lower quality)
    weave,
    /// Bob deinterlacing - double frame rate
    bob,
    /// Blend adjacent lines (medium quality)
    blend,
    /// Linear interpolation (good quality)
    linear,
    /// Yadif-style edge-directed interpolation (high quality)
    yadif,
};

pub const FieldOrder = enum {
    /// Top field first (TFF)
    top_first,
    /// Bottom field first (BFF)
    bottom_first,
    /// Auto-detect from frame
    auto,
};

// ============================================================================
// Deinterlace Filter
// ============================================================================

pub const DeinterlaceFilter = struct {
    method: DeinterlaceMethod,
    field_order: FieldOrder,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, method: DeinterlaceMethod) Self {
        return .{
            .method = method,
            .field_order = .auto,
            .allocator = allocator,
        };
    }

    pub fn initWithFieldOrder(allocator: std.mem.Allocator, method: DeinterlaceMethod, field_order: FieldOrder) Self {
        return .{
            .method = method,
            .field_order = field_order,
            .allocator = allocator,
        };
    }

    /// Apply deinterlacing to a video frame
    pub fn apply(self: *const Self, input: *const VideoFrame) !VideoFrame {
        return switch (self.method) {
            .weave => try self.weaveDeinterlace(input),
            .bob => try self.bobDeinterlace(input, true), // Top field
            .blend => try self.blendDeinterlace(input),
            .linear => try self.linearDeinterlace(input),
            .yadif => try self.yadifDeinterlace(input),
        };
    }

    /// Bob deinterlacing with field selection
    pub fn applyBob(self: *const Self, input: *const VideoFrame, top_field: bool) !VideoFrame {
        return try self.bobDeinterlace(input, top_field);
    }

    // ========================================================================
    // Weave Deinterlacing
    // ========================================================================

    fn weaveDeinterlace(self: *const Self, input: *const VideoFrame) !VideoFrame {
        // Weave just returns the frame as-is (combines both fields)
        // This is essentially a copy, but maintains field structure
        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            input.format,
        );
        errdefer output.deinit();

        // Copy all planes
        for (0..4) |i| {
            if (input.getPlane(@intCast(i))) |src| {
                if (output.getPlane(@intCast(i))) |dst| {
                    const len = @min(src.len, dst.len);
                    @memcpy(dst[0..len], src[0..len]);
                }
            }
        }

        output.pts = input.pts;
        output.duration = input.duration;
        return output;
    }

    // ========================================================================
    // Bob Deinterlacing
    // ========================================================================

    fn bobDeinterlace(self: *const Self, input: *const VideoFrame, top_field: bool) !VideoFrame {
        if (input.width == 0 or input.height == 0) return VideoError.InvalidDimensions;
        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            input.format,
        );
        errdefer output.deinit();

        const bytes_per_pixel = getBytesPerPixel(input.format);
        const line_bytes = @as(usize, input.width) * bytes_per_pixel;

        if (input.getPlane(0)) |src| {
            if (output.getPlane(0)) |dst| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);

                for (0..input.height) |y| {
                    const is_field_line = if (top_field) (y % 2 == 0) else (y % 2 == 1);

                    if (is_field_line) {
                        // Copy from source field line
                        const src_offset = y * src_stride;
                        const dst_offset = y * dst_stride;

                        if (src_offset + line_bytes <= src.len and dst_offset + line_bytes <= dst.len) {
                            @memcpy(dst[dst_offset..][0..line_bytes], src[src_offset..][0..line_bytes]);
                        }
                    } else {
                        // Interpolate from adjacent field lines
                        const above_y = if (y > 0) y - 1 else y;
                        const below_y = if (y < input.height - 1) y + 1 else y;

                        const above_offset = above_y * src_stride;
                        const below_offset = below_y * src_stride;
                        const dst_offset = y * dst_stride;

                        if (above_offset + line_bytes <= src.len and below_offset + line_bytes <= src.len and dst_offset + line_bytes <= dst.len) {
                            blendRowHalfSimd(
                                dst[dst_offset..][0..line_bytes],
                                src[above_offset..][0..line_bytes],
                                src[below_offset..][0..line_bytes],
                            );
                        }
                    }
                }
            }
        }

        // Handle YUV chroma planes
        if (isYuvPlanar(input.format)) {
            const chroma_subsamp = getChromaSubsampling(input.format);
            for (1..3) |plane_idx| {
                if (input.getPlane(@intCast(plane_idx))) |src_plane| {
                    if (output.getPlane(@intCast(plane_idx))) |dst_plane| {
                        const chroma_height = @as(usize, input.height) / chroma_subsamp.y;
                        const chroma_width = @as(usize, input.width) / chroma_subsamp.x;
                        if (chroma_height == 0 or chroma_width == 0) continue;
                        const src_stride = @as(usize, input.strides[plane_idx]);
                        const dst_stride = @as(usize, output.strides[plane_idx]);

                        for (0..chroma_height) |y| {
                            const is_field_line = if (top_field) (y % 2 == 0) else (y % 2 == 1);

                            if (is_field_line) {
                                const src_offset = y * src_stride;
                                const dst_offset = y * dst_stride;
                                if (src_offset + chroma_width <= src_plane.len and dst_offset + chroma_width <= dst_plane.len) {
                                    @memcpy(dst_plane[dst_offset..][0..chroma_width], src_plane[src_offset..][0..chroma_width]);
                                }
                            } else {
                                const above_y = if (y > 0) y - 1 else y;
                                const below_y = if (y < chroma_height - 1) y + 1 else y;
                                const above_offset = above_y * src_stride;
                                const below_offset = below_y * src_stride;
                                const dst_offset = y * dst_stride;

                                if (above_offset + chroma_width <= src_plane.len and below_offset + chroma_width <= src_plane.len and dst_offset + chroma_width <= dst_plane.len) {
                                    blendRowHalfSimd(
                                        dst_plane[dst_offset..][0..chroma_width],
                                        src_plane[above_offset..][0..chroma_width],
                                        src_plane[below_offset..][0..chroma_width],
                                    );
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

    // ========================================================================
    // Blend Deinterlacing
    // ========================================================================

    fn blendDeinterlace(self: *const Self, input: *const VideoFrame) !VideoFrame {
        if (input.width == 0 or input.height == 0) return VideoError.InvalidDimensions;
        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            input.format,
        );
        errdefer output.deinit();

        const bytes_per_pixel = getBytesPerPixel(input.format);
        const line_bytes = @as(usize, input.width) * bytes_per_pixel;

        if (input.getPlane(0)) |src| {
            if (output.getPlane(0)) |dst| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);

                for (0..input.height) |y| {
                    const above_y = if (y > 0) y - 1 else y;
                    const below_y = if (y < input.height - 1) y + 1 else y;
                    const curr_offset = y * src_stride;
                    const above_offset = above_y * src_stride;
                    const below_offset = below_y * src_stride;
                    const dst_offset = y * dst_stride;

                    if (curr_offset + line_bytes <= src.len and above_offset + line_bytes <= src.len and below_offset + line_bytes <= src.len and dst_offset + line_bytes <= dst.len) {
                        blendRow121Simd(
                            dst[dst_offset..][0..line_bytes],
                            src[curr_offset..][0..line_bytes],
                            src[above_offset..][0..line_bytes],
                            src[below_offset..][0..line_bytes],
                        );
                    }
                }
            }
        }

        // Copy chroma planes (less visible interlacing)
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

    // ========================================================================
    // Linear Interpolation Deinterlacing
    // ========================================================================

    fn linearDeinterlace(self: *const Self, input: *const VideoFrame) !VideoFrame {
        if (input.width == 0 or input.height == 0) return VideoError.InvalidDimensions;
        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            input.format,
        );
        errdefer output.deinit();

        const bytes_per_pixel = getBytesPerPixel(input.format);
        const line_bytes = @as(usize, input.width) * bytes_per_pixel;
        const top_field = self.field_order != .bottom_first;

        if (input.getPlane(0)) |src| {
            if (output.getPlane(0)) |dst| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);

                for (0..input.height) |y| {
                    const is_field_line = if (top_field) (y % 2 == 0) else (y % 2 == 1);

                    if (is_field_line) {
                        // Keep original field lines
                        const src_offset = y * src_stride;
                        const dst_offset = y * dst_stride;

                        if (src_offset + line_bytes <= src.len and dst_offset + line_bytes <= dst.len) {
                            @memcpy(dst[dst_offset..][0..line_bytes], src[src_offset..][0..line_bytes]);
                        }
                    } else {
                        // Linear interpolation from field lines (2 lines apart)
                        const above_y = if (y >= 2) y - 2 else 0;
                        const below_y = if (y + 2 < input.height) y + 2 else input.height - 1;

                        // Also use immediate neighbors for smoother result
                        const near_above_y = if (y > 0) y - 1 else y;
                        const near_below_y = if (y < input.height - 1) y + 1 else y;

                        const above_offset = above_y * src_stride;
                        const below_offset = below_y * src_stride;
                        const near_above_offset = near_above_y * src_stride;
                        const near_below_offset = near_below_y * src_stride;
                        const dst_offset = y * dst_stride;

                        if (above_offset + line_bytes <= src.len and below_offset + line_bytes <= src.len and near_above_offset + line_bytes <= src.len and near_below_offset + line_bytes <= src.len and dst_offset + line_bytes <= dst.len) {
                            blendRowLinearSimd(
                                dst[dst_offset..][0..line_bytes],
                                src[near_above_offset..][0..line_bytes],
                                src[near_below_offset..][0..line_bytes],
                                src[above_offset..][0..line_bytes],
                                src[below_offset..][0..line_bytes],
                            );
                        }
                    }
                }
            }
        }

        // Handle chroma planes similarly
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

    // ========================================================================
    // Yadif-style Edge-Directed Interpolation
    // ========================================================================

    fn yadifDeinterlace(self: *const Self, input: *const VideoFrame) !VideoFrame {
        if (input.width == 0 or input.height == 0) return VideoError.InvalidDimensions;
        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            input.height,
            input.format,
        );
        errdefer output.deinit();

        const bytes_per_pixel = getBytesPerPixel(input.format);
        const line_bytes = @as(usize, input.width) * bytes_per_pixel;
        const top_field = self.field_order != .bottom_first;

        if (input.getPlane(0)) |src| {
            if (output.getPlane(0)) |dst| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);
                const width: usize = input.width;
                const height: usize = input.height;

                for (0..height) |y| {
                    const is_field_line = if (top_field) (y % 2 == 0) else (y % 2 == 1);

                    if (is_field_line) {
                        // Keep original field lines
                        const src_offset = y * src_stride;
                        const dst_offset = y * dst_stride;

                        if (src_offset + line_bytes <= src.len and dst_offset + line_bytes <= dst.len) {
                            @memcpy(dst[dst_offset..][0..line_bytes], src[src_offset..][0..line_bytes]);
                        }
                    } else {
                        // Edge-directed interpolation
                        const above_y = if (y > 0) y - 1 else y;
                        const below_y = if (y < height - 1) y + 1 else y;

                        for (0..width) |px| {
                            for (0..bytes_per_pixel) |ch| {
                                const x = px * bytes_per_pixel + ch;
                                const dst_offset = y * dst_stride + x;

                                if (dst_offset >= dst.len) continue;

                                // Get vertical neighbors
                                const above_offset = above_y * src_stride + x;
                                const below_offset = below_y * src_stride + x;

                                if (above_offset >= src.len or below_offset >= src.len) continue;

                                const above: i32 = src[above_offset];
                                const below: i32 = src[below_offset];

                                // Calculate spatial prediction
                                var spatial_pred: i32 = @divTrunc(above + below, 2);

                                // Edge detection - check diagonal neighbors
                                if (px > 0 and px < width - 1) {
                                    const left_above_offset = above_y * src_stride + (px - 1) * bytes_per_pixel + ch;
                                    const right_above_offset = above_y * src_stride + (px + 1) * bytes_per_pixel + ch;
                                    const left_below_offset = below_y * src_stride + (px - 1) * bytes_per_pixel + ch;
                                    const right_below_offset = below_y * src_stride + (px + 1) * bytes_per_pixel + ch;

                                    if (left_above_offset < src.len and right_above_offset < src.len and left_below_offset < src.len and right_below_offset < src.len) {
                                        const left_above: i32 = src[left_above_offset];
                                        const right_above: i32 = src[right_above_offset];
                                        const left_below: i32 = src[left_below_offset];
                                        const right_below: i32 = src[right_below_offset];

                                        // Check for edges
                                        const vert_diff = @abs(above - below);
                                        const diag1_diff = @abs(left_above - right_below);
                                        const diag2_diff = @abs(right_above - left_below);

                                        // Use diagonal interpolation if it has less difference
                                        if (diag1_diff < vert_diff and diag1_diff <= diag2_diff) {
                                            spatial_pred = @divTrunc(left_above + right_below, 2);
                                        } else if (diag2_diff < vert_diff) {
                                            spatial_pred = @divTrunc(right_above + left_below, 2);
                                        }
                                    }
                                }

                                // Clamp to valid range
                                dst[dst_offset] = @intCast(@max(0, @min(255, spatial_pred)));
                            }
                        }
                    }
                }
            }
        }

        // Handle chroma planes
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
// Field Separator - Extract single field
// ============================================================================

pub const FieldSeparator = struct {
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{ .allocator = allocator };
    }

    /// Extract a single field (half height)
    pub fn extractField(self: *const Self, input: *const VideoFrame, top_field: bool) !VideoFrame {
        if (input.width == 0 or input.height < 2) return VideoError.InvalidDimensions;
        const new_height = input.height / 2;

        var output = try VideoFrame.init(
            self.allocator,
            input.width,
            new_height,
            input.format,
        );
        errdefer output.deinit();

        const bytes_per_pixel = getBytesPerPixel(input.format);

        if (input.getPlane(0)) |src| {
            if (output.getPlane(0)) |dst| {
                const src_stride = @as(usize, input.strides[0]);
                const dst_stride = @as(usize, output.strides[0]);

                for (0..new_height) |y| {
                    const src_y = y * 2 + (if (top_field) @as(usize, 0) else @as(usize, 1));
                    const src_offset = src_y * src_stride;
                    const dst_offset = y * dst_stride;
                    const line_bytes = input.width * bytes_per_pixel;

                    if (src_offset + line_bytes <= src.len and dst_offset + line_bytes <= dst.len) {
                        @memcpy(dst[dst_offset..][0..line_bytes], src[src_offset..][0..line_bytes]);
                    }
                }
            }
        }

        // Handle chroma planes for YUV
        if (isYuvPlanar(input.format)) {
            const chroma_subsamp = getChromaSubsampling(input.format);
            for (1..3) |plane_idx| {
                if (input.getPlane(@intCast(plane_idx))) |src_plane| {
                    if (output.getPlane(@intCast(plane_idx))) |dst_plane| {
                        const src_chroma_height = (@as(usize, input.height) + chroma_subsamp.y - 1) / chroma_subsamp.y;
                        const new_chroma_height = (@as(usize, new_height) + chroma_subsamp.y - 1) / chroma_subsamp.y;
                        const chroma_width = (@as(usize, input.width) + chroma_subsamp.x - 1) / chroma_subsamp.x;
                        if (src_chroma_height == 0) continue;
                        const src_stride = @as(usize, input.strides[plane_idx]);
                        const dst_stride = @as(usize, output.strides[plane_idx]);

                        for (0..new_chroma_height) |y| {
                            const src_y = @min(y * 2 + (if (top_field) @as(usize, 0) else @as(usize, 1)), src_chroma_height - 1);
                            const src_offset = src_y * src_stride;
                            const dst_offset = y * dst_stride;

                            if (src_offset + chroma_width <= src_plane.len and dst_offset + chroma_width <= dst_plane.len) {
                                @memcpy(dst_plane[dst_offset..][0..chroma_width], src_plane[src_offset..][0..chroma_width]);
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

    /// Combine two fields into one frame
    pub fn combineFields(self: *const Self, top_field: *const VideoFrame, bottom_field: *const VideoFrame) !VideoFrame {
        if (top_field.width != bottom_field.width or top_field.height != bottom_field.height or top_field.format != bottom_field.format) {
            return VideoError.InvalidDimensions;
        }
        const new_height = std.math.mul(u32, top_field.height, 2) catch return VideoError.InvalidDimensions;

        var output = try VideoFrame.init(
            self.allocator,
            top_field.width,
            new_height,
            top_field.format,
        );
        errdefer output.deinit();

        const bytes_per_pixel = getBytesPerPixel(top_field.format);

        // Interleave top and bottom fields
        if (top_field.getPlane(0)) |top_src| {
            if (bottom_field.getPlane(0)) |bottom_src| {
                if (output.getPlane(0)) |dst| {
                    const top_stride = @as(usize, top_field.strides[0]);
                    const bottom_stride = @as(usize, bottom_field.strides[0]);
                    const dst_stride = @as(usize, output.strides[0]);

                    for (0..top_field.height) |y| {
                        // Top field line
                        const top_offset = y * top_stride;
                        const dst_top_offset = (y * 2) * dst_stride;
                        const line_bytes = top_field.width * bytes_per_pixel;

                        if (top_offset + line_bytes <= top_src.len and dst_top_offset + line_bytes <= dst.len) {
                            @memcpy(dst[dst_top_offset..][0..line_bytes], top_src[top_offset..][0..line_bytes]);
                        }

                        // Bottom field line
                        const bottom_offset = y * bottom_stride;
                        const dst_bottom_offset = (y * 2 + 1) * dst_stride;

                        if (bottom_offset + line_bytes <= bottom_src.len and dst_bottom_offset + line_bytes <= dst.len) {
                            @memcpy(dst[dst_bottom_offset..][0..line_bytes], bottom_src[bottom_offset..][0..line_bytes]);
                        }
                    }
                }
            }
        }

        // Interleave chroma planes for planar YUV formats
        if (isYuvPlanar(top_field.format)) {
            const chroma_subsamp = getChromaSubsampling(top_field.format);
            const field_chroma_h = (@as(usize, top_field.height) + chroma_subsamp.y - 1) / chroma_subsamp.y;
            const chroma_width = (@as(usize, top_field.width) + chroma_subsamp.x - 1) / chroma_subsamp.x;
            for (1..3) |plane_idx| {
                const top_c = top_field.getPlane(@intCast(plane_idx)) orelse continue;
                const bot_c = bottom_field.getPlane(@intCast(plane_idx)) orelse continue;
                const dst_c = output.getPlane(@intCast(plane_idx)) orelse continue;
                const top_stride = @as(usize, top_field.strides[plane_idx]);
                const bot_stride = @as(usize, bottom_field.strides[plane_idx]);
                const dst_stride = @as(usize, output.strides[plane_idx]);

                for (0..field_chroma_h) |y| {
                    const top_off = y * top_stride;
                    const dst_top_off = (y * 2) * dst_stride;
                    if (top_off + chroma_width <= top_c.len and dst_top_off + chroma_width <= dst_c.len) {
                        @memcpy(dst_c[dst_top_off..][0..chroma_width], top_c[top_off..][0..chroma_width]);
                    }
                    const bot_off = y * bot_stride;
                    const dst_bot_off = (y * 2 + 1) * dst_stride;
                    if (bot_off + chroma_width <= bot_c.len and dst_bot_off + chroma_width <= dst_c.len) {
                        @memcpy(dst_c[dst_bot_off..][0..chroma_width], bot_c[bot_off..][0..chroma_width]);
                    }
                }
            }
        }

        output.pts = top_field.pts;
        output.duration = top_field.duration;
        return output;
    }
};

// ============================================================================
// SIMD Row Interpolation Helpers
// ============================================================================

fn blendRowHalfSimd(dst: []u8, above: []const u8, below: []const u8) void {
    const n = dst.len;
    const Vec16u8 = @Vector(16, u8);
    const Vec16u16 = @Vector(16, u16);
    const v_shift: @Vector(16, u4) = @splat(1);
    var x: usize = 0;
    while (x + 16 <= n) : (x += 16) {
        const a: Vec16u16 = @intCast(@as(Vec16u8, above[x..][0..16].*));
        const b: Vec16u16 = @intCast(@as(Vec16u8, below[x..][0..16].*));
        dst[x..][0..16].* = @as(Vec16u8, @intCast((a + b) >> v_shift));
    }
    while (x < n) : (x += 1) {
        dst[x] = @intCast((@as(u16, above[x]) + @as(u16, below[x])) >> 1);
    }
}

fn blendRow121Simd(dst: []u8, curr: []const u8, above: []const u8, below: []const u8) void {
    const n = dst.len;
    const Vec16u8 = @Vector(16, u8);
    const Vec16u16 = @Vector(16, u16);
    const v_shift1: @Vector(16, u4) = @splat(1);
    const v_shift2: @Vector(16, u4) = @splat(2);
    var x: usize = 0;
    while (x + 16 <= n) : (x += 16) {
        const c: Vec16u16 = @intCast(@as(Vec16u8, curr[x..][0..16].*));
        const a: Vec16u16 = @intCast(@as(Vec16u8, above[x..][0..16].*));
        const b: Vec16u16 = @intCast(@as(Vec16u8, below[x..][0..16].*));
        dst[x..][0..16].* = @as(Vec16u8, @intCast(((c << v_shift1) + a + b) >> v_shift2));
    }
    while (x < n) : (x += 1) {
        dst[x] = @intCast((@as(u16, curr[x]) * 2 + @as(u16, above[x]) + @as(u16, below[x])) >> 2);
    }
}

fn blendRowLinearSimd(
    dst: []u8,
    near_above: []const u8,
    near_below: []const u8,
    far_above: []const u8,
    far_below: []const u8,
) void {
    const n = dst.len;
    const Vec8u8 = @Vector(8, u8);
    const Vec8u32 = @Vector(8, u32);
    const v_mul: Vec8u32 = @splat(6554); // exact (s * 6554) >> 16 == s / 10 for 0 <= s <= 2550
    const v_shift2: @Vector(8, u5) = @splat(2);
    const v_shift16: @Vector(8, u5) = @splat(16);
    var x: usize = 0;
    while (x + 8 <= n) : (x += 8) {
        const na: Vec8u32 = @intCast(@as(Vec8u8, near_above[x..][0..8].*));
        const nb: Vec8u32 = @intCast(@as(Vec8u8, near_below[x..][0..8].*));
        const fa: Vec8u32 = @intCast(@as(Vec8u8, far_above[x..][0..8].*));
        const fb: Vec8u32 = @intCast(@as(Vec8u8, far_below[x..][0..8].*));
        const sum = ((na + nb) << v_shift2) + fa + fb;
        dst[x..][0..8].* = @as(Vec8u8, @intCast((sum * v_mul) >> v_shift16));
    }
    while (x < n) : (x += 1) {
        const sum: u32 = (@as(u32, near_above[x]) + @as(u32, near_below[x])) * 4 + @as(u32, far_above[x]) + @as(u32, far_below[x]);
        dst[x] = @intCast(sum / 10);
    }
}

// ============================================================================
// Helper Functions
// ============================================================================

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

const ChromaSubsampling = struct { x: usize, y: usize };

fn getChromaSubsampling(format: PixelFormat) ChromaSubsampling {
    return switch (format) {
        .yuv420p => .{ .x = 2, .y = 2 },
        .yuv422p => .{ .x = 2, .y = 1 },
        .yuv444p => .{ .x = 1, .y = 1 },
        else => .{ .x = 1, .y = 1 },
    };
}

// ============================================================================
// Tests
// ============================================================================

test "DeinterlaceFilter initialization" {
    const allocator = std.testing.allocator;

    const filter = DeinterlaceFilter.init(allocator, .bob);
    try std.testing.expectEqual(DeinterlaceMethod.bob, filter.method);
    try std.testing.expectEqual(FieldOrder.auto, filter.field_order);

    const filter2 = DeinterlaceFilter.initWithFieldOrder(allocator, .yadif, .top_first);
    try std.testing.expectEqual(DeinterlaceMethod.yadif, filter2.method);
    try std.testing.expectEqual(FieldOrder.top_first, filter2.field_order);
}

test "FieldSeparator initialization" {
    const allocator = std.testing.allocator;
    const separator = FieldSeparator.init(allocator);
    _ = separator;
}

test "DeinterlaceMethod enum" {
    try std.testing.expectEqual(@as(usize, 5), @typeInfo(DeinterlaceMethod).@"enum".field_names.len);
}

test "FieldOrder enum" {
    try std.testing.expectEqual(@as(usize, 3), @typeInfo(FieldOrder).@"enum".field_names.len);
}

test "DeinterlaceFilter handles 1-line frames and FieldSeparator rejects height < 2" {
    const allocator = std.testing.allocator;
    var single_row = try VideoFrame.init(allocator, 4, 1, .rgba32);
    defer single_row.deinit();
    @memset(single_row.data, 128);

    inline for ([_]DeinterlaceMethod{ .weave, .bob, .blend, .linear, .yadif }) |m| {
        const filter = DeinterlaceFilter.init(allocator, m);
        var out = try filter.apply(&single_row);
        defer out.deinit();
        try std.testing.expectEqual(@as(u32, 1), out.height);
    }

    const sep = FieldSeparator.init(allocator);
    try std.testing.expectError(VideoError.InvalidDimensions, sep.extractField(&single_row, true));
}

test "SIMD DeinterlaceFilter bob, blend, and linear match exact row formulas" {
    const allocator = std.testing.allocator;
    // Width 19 (19 * 4 = 76 bytes = 4x16 SIMD + 12-byte tail)
    var vf = try VideoFrame.init(allocator, 19, 4, .rgba32);
    defer vf.deinit();
    const row_vals = [4]u8{ 40, 120, 200, 80 };
    const p = vf.getPlane(0).?;
    for (0..4) |y| {
        @memset(p[y * vf.strides[0] ..][0 .. 19 * 4], row_vals[y]);
    }

    const bob = DeinterlaceFilter.init(allocator, .bob);
    var out_bob = try bob.apply(&vf);
    defer out_bob.deinit();
    // Row 1 interpolated from row 0 (40) and row 2 (200) -> 120
    try std.testing.expectEqual(@as(u8, 40), out_bob.getPlane(0).?[0]);
    try std.testing.expectEqual(@as(u8, 120), out_bob.getPlane(0).?[out_bob.strides[0] + 75]);

    const blend = DeinterlaceFilter.init(allocator, .blend);
    var out_blend = try blend.apply(&vf);
    defer out_blend.deinit();
    // Row 1: (120*2 + 40 + 200) / 4 = 120; Row 2: (200*2 + 120 + 80) / 4 = 150
    try std.testing.expectEqual(@as(u8, 150), out_blend.getPlane(0).?[2 * out_blend.strides[0] + 75]);

    const lin = DeinterlaceFilter.init(allocator, .linear);
    var out_lin = try lin.apply(&vf);
    defer out_lin.deinit();
    // Row 1: near=(40,200), far=(40,80) -> (40*4 + 200*4 + 40 + 80) / 10 = 108
    try std.testing.expectEqual(@as(u8, 108), out_lin.getPlane(0).?[out_lin.strides[0] + 75]);
}
