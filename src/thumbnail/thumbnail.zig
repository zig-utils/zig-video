// Home Video Library - Thumbnail/Frame Extraction
// Extract video frames and export as images
// Uses the image package for encoding (JPEG, PNG, BMP, WebP)

const std = @import("std");
const Allocator = std.mem.Allocator;

// ============================================================================
// Thumbnail Extraction
// ============================================================================

/// Output format for extracted thumbnails
pub const ThumbnailFormat = enum {
    jpeg,
    png,
    bmp,
    webp,

    pub fn extension(self: ThumbnailFormat) []const u8 {
        return switch (self) {
            .jpeg => "jpg",
            .png => "png",
            .bmp => "bmp",
            .webp => "webp",
        };
    }

    pub fn mimeType(self: ThumbnailFormat) []const u8 {
        return switch (self) {
            .jpeg => "image/jpeg",
            .png => "image/png",
            .bmp => "image/bmp",
            .webp => "image/webp",
        };
    }
};

/// Options for thumbnail extraction
pub const ThumbnailOptions = struct {
    format: ThumbnailFormat = .jpeg,
    quality: u8 = 80, // 1-100 for JPEG/WebP
    max_width: ?u32 = null, // Scale down if larger
    max_height: ?u32 = null,
    preserve_aspect: bool = true,
};

/// Represents an extracted frame ready for encoding
pub const ExtractedFrame = struct {
    width: u32,
    height: u32,
    pixels: []u8, // RGB24 format
    pts: i64 = 0, // Presentation timestamp
    allocator: Allocator,

    pub fn deinit(self: *ExtractedFrame) void {
        self.allocator.free(self.pixels);
    }

    /// Scale the frame to fit within max dimensions
    pub fn scale(self: *ExtractedFrame, max_width: u32, max_height: u32, preserve_aspect: bool) !void {
        if (max_width == 0 or max_height == 0 or self.width == 0 or self.height == 0) {
            return error.InvalidDimensions;
        }
        if (self.width <= max_width and self.height <= max_height) return;

        const src_needed = try checkedRgbSize(self.width, self.height);
        if (self.pixels.len < src_needed) return error.BufferTooSmall;

        var new_width = max_width;
        var new_height = max_height;

        if (preserve_aspect) {
            const aspect = @as(f64, @floatFromInt(self.width)) / @as(f64, @floatFromInt(self.height));
            if (self.width > self.height) {
                new_width = max_width;
                const h_f = @round(@as(f64, @floatFromInt(max_width)) / aspect);
                new_height = @max(@as(u32, 1), @min(max_height, @as(u32, @intFromFloat(std.math.clamp(h_f, 1.0, @as(f64, @floatFromInt(max_height)))))));
            } else {
                new_height = max_height;
                const w_f = @round(@as(f64, @floatFromInt(max_height)) * aspect);
                new_width = @max(@as(u32, 1), @min(max_width, @as(u32, @intFromFloat(std.math.clamp(w_f, 1.0, @as(f64, @floatFromInt(max_width)))))));
            }
        }

        // Allocate new buffer
        const new_size = try checkedRgbSize(new_width, new_height);
        const new_pixels = try self.allocator.alloc(u8, new_size);
        errdefer self.allocator.free(new_pixels);

        // Simple bilinear scaling
        bilinearScale(self.pixels, self.width, self.height, new_pixels, new_width, new_height);

        // Replace old buffer
        self.allocator.free(self.pixels);
        self.pixels = new_pixels;
        self.width = new_width;
        self.height = new_height;
    }
};

fn checkedRgbSize(width: u32, height: u32) !usize {
    const px = std.math.mul(usize, width, height) catch return error.InvalidDimensions;
    return std.math.mul(usize, px, 3) catch return error.InvalidDimensions;
}

/// Bilinear interpolation for scaling
fn bilinearScale(
    src: []const u8,
    src_width: u32,
    src_height: u32,
    dst: []u8,
    dst_width: u32,
    dst_height: u32,
) void {
    if (src_width == 0 or src_height == 0 or dst_width == 0 or dst_height == 0) return;
    const sw: usize = src_width;
    const sh: usize = src_height;
    const dw: usize = dst_width;
    const dh: usize = dst_height;
    const src_need = std.math.mul(usize, std.math.mul(usize, sw, sh) catch return, 3) catch return;
    const dst_need = std.math.mul(usize, std.math.mul(usize, dw, dh) catch return, 3) catch return;
    if (src.len < src_need or dst.len < dst_need) return;

    const x_ratio = if (dst_width > 1)
        @as(f32, @floatFromInt(src_width - 1)) / @as(f32, @floatFromInt(dst_width - 1))
    else
        0;
    const y_ratio = if (dst_height > 1)
        @as(f32, @floatFromInt(src_height - 1)) / @as(f32, @floatFromInt(dst_height - 1))
    else
        0;

    var y: usize = 0;
    while (y < dh) : (y += 1) {
        var x: usize = 0;
        while (x < dw) : (x += 1) {
            const src_x = @as(f32, @floatFromInt(x)) * x_ratio;
            const src_y = @as(f32, @floatFromInt(y)) * y_ratio;

            const x_low: usize = @min(@as(usize, @intFromFloat(src_x)), sw - 1);
            const y_low: usize = @min(@as(usize, @intFromFloat(src_y)), sh - 1);
            const x_high = @min(x_low + 1, sw - 1);
            const y_high = @min(y_low + 1, sh - 1);

            const x_weight = src_x - @as(f32, @floatFromInt(x_low));
            const y_weight = src_y - @as(f32, @floatFromInt(y_low));

            const dst_idx = (y * dw + x) * 3;

            // Interpolate each channel
            var c: usize = 0;
            while (c < 3) : (c += 1) {
                const tl = src[(y_low * sw + x_low) * 3 + c];
                const tr = src[(y_low * sw + x_high) * 3 + c];
                const bl = src[(y_high * sw + x_low) * 3 + c];
                const br = src[(y_high * sw + x_high) * 3 + c];

                const top = @as(f32, @floatFromInt(tl)) * (1 - x_weight) + @as(f32, @floatFromInt(tr)) * x_weight;
                const bottom = @as(f32, @floatFromInt(bl)) * (1 - x_weight) + @as(f32, @floatFromInt(br)) * x_weight;
                const value = top * (1 - y_weight) + bottom * y_weight;

                dst[dst_idx + c] = @intFromFloat(std.math.clamp(value, 0, 255));
            }
        }
    }
}

// ============================================================================
// Frame Position Helpers
// ============================================================================

/// Calculate frame positions for thumbnail grid
pub fn calculateGridPositions(
    total_duration_ms: u64,
    count: u32,
    skip_start_ms: u64,
    skip_end_ms: u64,
) ![]u64 {
    const allocator = std.heap.page_allocator;

    const total_skip = std.math.add(u64, skip_start_ms, skip_end_ms) catch return error.InvalidDuration;
    if (total_duration_ms <= total_skip) {
        return error.InvalidDuration;
    }

    const effective_duration = total_duration_ms - total_skip;
    const interval = effective_duration / (@as(u64, count) + 1);

    const positions = try allocator.alloc(u64, count);
    errdefer allocator.free(positions);

    var i: u32 = 0;
    while (i < count) : (i += 1) {
        positions[i] = skip_start_ms + interval * (@as(u64, i) + 1);
    }

    return positions;
}

/// Calculate position for a single thumbnail at percentage
pub fn calculatePercentagePosition(total_duration_ms: u64, percentage: f32) u64 {
    if (!std.math.isFinite(percentage)) return 0;
    const clamped = std.math.clamp(percentage, 0.0, 100.0);
    const raw = @as(f64, @floatFromInt(total_duration_ms)) * @as(f64, clamped) / 100.0;
    if (!std.math.isFinite(raw) or raw <= 0.0) return 0;
    if (raw >= 1.8e19) return total_duration_ms;
    return @min(total_duration_ms, @as(u64, @intFromFloat(raw)));
}

// ============================================================================
// YUV to RGB Conversion
// ============================================================================

/// Convert YUV420P frame to RGB24
pub fn yuv420pToRgb24(
    y_plane: []const u8,
    u_plane: []const u8,
    v_plane: []const u8,
    width: u32,
    height: u32,
    allocator: Allocator,
) ![]u8 {
    if (width == 0 or height == 0) return error.InvalidDimensions;
    const w: usize = width;
    const h: usize = height;
    const y_size = std.math.mul(usize, w, h) catch return error.InvalidDimensions;
    const uv_w = (w + 1) / 2;
    const uv_h = (h + 1) / 2;
    const uv_size = std.math.mul(usize, uv_w, uv_h) catch return error.InvalidDimensions;
    if (y_plane.len < y_size or u_plane.len < uv_size or v_plane.len < uv_size) {
        return error.BufferTooSmall;
    }

    const rgb_size = try checkedRgbSize(width, height);
    const rgb = try allocator.alloc(u8, rgb_size);
    errdefer allocator.free(rgb);

    var row: usize = 0;
    while (row < h) : (row += 1) {
        var col: usize = 0;
        while (col < w) : (col += 1) {
            const y_idx = row * w + col;
            const uv_idx = (row / 2) * uv_w + (col / 2);
            const rgb_idx = y_idx * 3;

            const y: i32 = y_plane[y_idx];
            const u: i32 = @as(i32, u_plane[uv_idx]) - 128;
            const v: i32 = @as(i32, v_plane[uv_idx]) - 128;

            // BT.601 conversion
            var r = y + ((351 * v) >> 8);
            var g = y - ((179 * v + 86 * u) >> 8);
            var b = y + ((443 * u) >> 8);

            r = std.math.clamp(r, 0, 255);
            g = std.math.clamp(g, 0, 255);
            b = std.math.clamp(b, 0, 255);

            rgb[rgb_idx] = @intCast(r);
            rgb[rgb_idx + 1] = @intCast(g);
            rgb[rgb_idx + 2] = @intCast(b);
        }
    }

    return rgb;
}

/// Convert NV12 frame to RGB24
pub fn nv12ToRgb24(
    y_plane: []const u8,
    uv_plane: []const u8,
    width: u32,
    height: u32,
    allocator: Allocator,
) ![]u8 {
    if (width == 0 or height == 0) return error.InvalidDimensions;
    const w: usize = width;
    const h: usize = height;
    const y_size = std.math.mul(usize, w, h) catch return error.InvalidDimensions;
    const uv_stride = ((w + 1) / 2) * 2;
    const uv_h = (h + 1) / 2;
    const uv_size = std.math.mul(usize, uv_stride, uv_h) catch return error.InvalidDimensions;
    if (y_plane.len < y_size or uv_plane.len < uv_size) {
        return error.BufferTooSmall;
    }

    const rgb_size = try checkedRgbSize(width, height);
    const rgb = try allocator.alloc(u8, rgb_size);
    errdefer allocator.free(rgb);

    var row: usize = 0;
    while (row < h) : (row += 1) {
        var col: usize = 0;
        while (col < w) : (col += 1) {
            const y_idx = row * w + col;
            const uv_row = row / 2;
            const uv_col = (col / 2) * 2;
            const uv_idx = uv_row * uv_stride + uv_col;
            const rgb_idx = y_idx * 3;

            const y: i32 = y_plane[y_idx];
            const u: i32 = @as(i32, uv_plane[uv_idx]) - 128;
            const v: i32 = @as(i32, uv_plane[uv_idx + 1]) - 128;

            var r = y + ((351 * v) >> 8);
            var g = y - ((179 * v + 86 * u) >> 8);
            var b = y + ((443 * u) >> 8);

            r = std.math.clamp(r, 0, 255);
            g = std.math.clamp(g, 0, 255);
            b = std.math.clamp(b, 0, 255);

            rgb[rgb_idx] = @intCast(r);
            rgb[rgb_idx + 1] = @intCast(g);
            rgb[rgb_idx + 2] = @intCast(b);
        }
    }

    return rgb;
}

// ============================================================================
// Sprite Sheet Generation
// ============================================================================

/// Generate a sprite sheet from multiple frames
pub const SpriteSheet = struct {
    width: u32,
    height: u32,
    columns: u32,
    rows: u32,
    frame_width: u32,
    frame_height: u32,
    pixels: []u8,
    allocator: Allocator,

    pub fn deinit(self: *SpriteSheet) void {
        self.allocator.free(self.pixels);
    }
};

/// Create a sprite sheet from extracted frames
pub fn createSpriteSheet(
    frames: []const ExtractedFrame,
    columns: u32,
    allocator: Allocator,
) !SpriteSheet {
    if (frames.len == 0) return error.NoFrames;
    if (columns == 0) return error.InvalidColumns;

    const frame_width = frames[0].width;
    const frame_height = frames[0].height;
    if (frame_width == 0 or frame_height == 0) return error.InvalidDimensions;
    const frame_row_bytes = std.math.mul(usize, frame_width, 3) catch return error.InvalidDimensions;
    const frame_bytes = try checkedRgbSize(frame_width, frame_height);
    for (frames) |f| {
        if (f.width != frame_width or f.height != frame_height or f.pixels.len < frame_bytes) {
            return error.InvalidFrameDimensions;
        }
    }

    const cols_usize: usize = columns;
    const rows_usize = (frames.len + cols_usize - 1) / cols_usize;
    if (rows_usize > std.math.maxInt(u32)) return error.InvalidDimensions;
    const rows: u32 = @intCast(rows_usize);

    const sheet_width = std.math.mul(u32, frame_width, columns) catch return error.InvalidDimensions;
    const sheet_height = std.math.mul(u32, frame_height, rows) catch return error.InvalidDimensions;
    const sheet_size = try checkedRgbSize(sheet_width, sheet_height);

    const pixels = try allocator.alloc(u8, sheet_size);
    errdefer allocator.free(pixels);
    @memset(pixels, 0);

    // Copy frames into sprite sheet
    const sheet_w_usize: usize = sheet_width;
    for (frames, 0..) |frame, i| {
        const col = i % cols_usize;
        const row = i / cols_usize;
        const x_offset = col * frame_width;
        const y_offset = row * frame_height;

        var y: usize = 0;
        while (y < frame_height) : (y += 1) {
            const src_offset = y * frame_row_bytes;
            const dst_offset = ((y_offset + y) * sheet_w_usize + x_offset) * 3;
            @memcpy(pixels[dst_offset..][0..frame_row_bytes], frame.pixels[src_offset..][0..frame_row_bytes]);
        }
    }

    return SpriteSheet{
        .width = sheet_width,
        .height = sheet_height,
        .columns = columns,
        .rows = rows,
        .frame_width = frame_width,
        .frame_height = frame_height,
        .pixels = pixels,
        .allocator = allocator,
    };
}

// ============================================================================
// Tests
// ============================================================================

test "Calculate grid positions" {
    const testing = std.testing;

    const positions = try calculateGridPositions(60000, 3, 0, 0);
    defer std.heap.page_allocator.free(positions);

    try testing.expectEqual(@as(usize, 3), positions.len);
    try testing.expectEqual(@as(u64, 15000), positions[0]);
    try testing.expectEqual(@as(u64, 30000), positions[1]);
    try testing.expectEqual(@as(u64, 45000), positions[2]);
}

test "Calculate percentage position" {
    const testing = std.testing;

    try testing.expectEqual(@as(u64, 0), calculatePercentagePosition(60000, 0));
    try testing.expectEqual(@as(u64, 30000), calculatePercentagePosition(60000, 50));
    try testing.expectEqual(@as(u64, 60000), calculatePercentagePosition(60000, 100));
}

test "Bilinear scale" {
    const testing = std.testing;

    // 2x2 image with red, green, blue, white
    const src = [_]u8{
        255, 0, 0,   0,   255, 0,
        0,   0, 255, 255, 255, 255,
    };

    var dst: [12]u8 = undefined;
    bilinearScale(&src, 2, 2, &dst, 2, 2);

    // Same size should produce same output
    try testing.expectEqualSlices(u8, &src, &dst);
}

test "Thumbnail format" {
    const testing = std.testing;

    try testing.expectEqualStrings("jpg", ThumbnailFormat.jpeg.extension());
    try testing.expectEqualStrings("image/png", ThumbnailFormat.png.mimeType());
}

test "Thumbnail helpers guard NaN, short planes, and invalid sprite sheet parameters" {
    const testing = std.testing;

    try testing.expectEqual(@as(u64, 0), calculatePercentagePosition(60000, std.math.nan(f32)));
    try testing.expectError(error.BufferTooSmall, yuv420pToRgb24(&.{1}, &.{1}, &.{1}, 4, 4, testing.allocator));
    try testing.expectError(error.BufferTooSmall, nv12ToRgb24(&.{1}, &.{1}, 4, 4, testing.allocator));
    try testing.expectError(error.InvalidDuration, calculateGridPositions(100, 2, std.math.maxInt(u64), 10));

    const px = try testing.allocator.alloc(u8, 4 * 4 * 3);
    @memset(px, 128);
    var frame = ExtractedFrame{ .width = 4, .height = 4, .pixels = px, .allocator = testing.allocator };
    defer frame.deinit();
    try testing.expectError(error.InvalidColumns, createSpriteSheet(&.{frame}, 0, testing.allocator));
}
