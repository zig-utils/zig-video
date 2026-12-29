// Home Video Library - Thumbnail/Frame Extraction
// Extract video frames and export as images
// Uses the image package for encoding (JPEG, PNG, BMP, WebP)

const std = @import("std");
const Allocator = std.mem.Allocator;
const png = @import("../containers/png.zig");
const mjpeg = @import("../codecs/video/mjpeg.zig");
const gif = @import("../containers/gif.zig");
const avi = @import("../containers/avi.zig");
const mp4 = @import("../containers/mp4.zig");
const source_mod = @import("../io/source.zig");
const probe = @import("../util/probe.zig");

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

    /// Encode this RGB24 frame as PNG, JPEG, or uncompressed 24-bit BMP.
    pub fn encode(self: *const ExtractedFrame, format: ThumbnailFormat, quality: u8) ![]u8 {
        return encodeRgb24Image(self.allocator, self.pixels, self.width, self.height, format, quality);
    }
};

/// Encode tightly packed RGB24 pixels as PNG, Baseline JPEG, or 24-bit BMP.
pub fn encodeRgb24Image(
    allocator: Allocator,
    pixels: []const u8,
    width: u32,
    height: u32,
    format: ThumbnailFormat,
    quality: u8,
) ![]u8 {
    if (width == 0 or height == 0) return error.InvalidDimensions;
    const needed = try checkedRgbSize(width, height);
    if (pixels.len < needed) return error.BufferTooSmall;

    return switch (format) {
        .png => try png.encodeRgb24(allocator, pixels[0..needed], width, height),
        .jpeg => blk: {
            if (width > std.math.maxInt(u16) or height > std.math.maxInt(u16)) return error.InvalidDimensions;
            const enc = mjpeg.MjpegEncoder.init(allocator, .{
                .quality = if (quality == 0) 85 else @min(quality, 100),
                .chroma_subsampling = .yuv420,
            });
            break :blk try enc.encodeRgb24(pixels[0..needed], @intCast(width), @intCast(height));
        },
        .bmp => try encodeRgb24Bmp(allocator, pixels[0..needed], width, height),
        .webp => error.UnsupportedFormat,
    };
}

fn encodeRgb24Bmp(allocator: Allocator, pixels: []const u8, width: u32, height: u32) ![]u8 {
    const row_raw = std.math.mul(usize, width, 3) catch return error.InvalidDimensions;
    const row_padded = (row_raw + 3) & ~@as(usize, 3);
    const img_size = std.math.mul(usize, row_padded, height) catch return error.InvalidDimensions;
    const file_size = std.math.add(usize, 54, img_size) catch return error.InvalidDimensions;
    if (file_size > std.math.maxInt(u32)) return error.InvalidDimensions;

    const out = try allocator.alloc(u8, file_size);
    @memset(out, 0);
    // BITMAPFILEHEADER (14 bytes)
    out[0] = 'B';
    out[1] = 'M';
    std.mem.writeInt(u32, out[2..6], @intCast(file_size), .little);
    std.mem.writeInt(u32, out[10..14], 54, .little);
    // BITMAPINFOHEADER (40 bytes)
    std.mem.writeInt(u32, out[14..18], 40, .little);
    std.mem.writeInt(i32, out[18..22], @intCast(width), .little);
    std.mem.writeInt(i32, out[22..26], @intCast(height), .little);
    std.mem.writeInt(u16, out[26..28], 1, .little); // planes
    std.mem.writeInt(u16, out[28..30], 24, .little); // 24-bit BGR
    std.mem.writeInt(u32, out[34..38], @intCast(img_size), .little);

    // BMP rows are bottom-up BGR
    for (0..height) |y| {
        const src_y = height - 1 - y;
        const dst_off = 54 + y * row_padded;
        for (0..width) |x| {
            const s = (src_y * width + x) * 3;
            out[dst_off + x * 3] = pixels[s + 2];
            out[dst_off + x * 3 + 1] = pixels[s + 1];
            out[dst_off + x * 3 + 2] = pixels[s];
        }
    }
    return out;
}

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

    /// Encode this sprite sheet as PNG, Baseline JPEG, or 24-bit BMP.
    pub fn encode(self: *const SpriteSheet, format: ThumbnailFormat, quality: u8) ![]u8 {
        return encodeRgb24Image(self.allocator, self.pixels, self.width, self.height, format, quality);
    }
};

/// Extract up to `count` evenly-spaced RGB24 thumbnails from GIF, MJPEG, AVI(MJPEG), or MP4(MJPEG) bytes.
pub fn extractThumbnailsFromMemory(
    allocator: Allocator,
    input: []const u8,
    count: u32,
    options: ThumbnailOptions,
) !std.ArrayList(ExtractedFrame) {
    if (input.len == 0 or count == 0) return error.InvalidArgument;
    const target_count: usize = @min(count, 256);

    var result: std.ArrayList(ExtractedFrame) = .empty;
    errdefer {
        for (result.items) |*f| f.deinit();
        result.deinit(allocator);
    }

    const fmt = probe.detectFormat(input);
    switch (fmt) {
        .gif => {
            var reader = try gif.GifReader.init(allocator, input);
            defer reader.deinit();
            try reader.readFrames();
            const total = reader.frames.items.len;
            if (total == 0) return error.NoFrames;

            const w: u32 = reader.header.width;
            const h: u32 = reader.header.height;
            const canvas_len = try checkedRgbSize(w, h);
            const canvas = try allocator.alloc(u8, canvas_len);
            defer allocator.free(canvas);
            @memset(canvas, 0);

            const n_take = @min(target_count, total);
            var next_target: usize = 0;
            for (0..total) |fi| {
                try reader.renderFrameRgb24(fi, canvas);
                const want_idx = if (n_take <= 1) 0 else (next_target * (total - 1)) / (n_take - 1);
                if (fi == want_idx) {
                    var ef = ExtractedFrame{
                        .width = w,
                        .height = h,
                        .pixels = try allocator.dupe(u8, canvas),
                        .pts = @intCast(fi),
                        .allocator = allocator,
                    };
                    errdefer ef.deinit();
                    if (options.max_width != null or options.max_height != null) {
                        try ef.scale(options.max_width orelse w, options.max_height orelse h, options.preserve_aspect);
                    }
                    try result.append(allocator, ef);
                    next_target += 1;
                    if (next_target >= n_take) break;
                }
            }
        },
        .mjpeg => {
            var dec = mjpeg.MjpegDecoder.init(allocator);
            const px = try dec.decodeFrame(input);
            errdefer allocator.free(px);
            const info = dec.frame_info orelse return error.InvalidHeader;
            var ef = ExtractedFrame{
                .width = info.width,
                .height = info.height,
                .pixels = px,
                .pts = 0,
                .allocator = allocator,
            };
            if (options.max_width != null or options.max_height != null) {
                try ef.scale(options.max_width orelse ef.width, options.max_height orelse ef.height, options.preserve_aspect);
            }
            try result.append(allocator, ef);
        },
        .avi => {
            var reader = try avi.AviReader.init(allocator, input);
            defer reader.deinit();
            var pkts = try reader.readPackets(allocator);
            defer pkts.deinit(allocator);

            var v_indices: std.ArrayList(usize) = .empty;
            defer v_indices.deinit(allocator);
            for (pkts.items, 0..) |pkt, idx| {
                if (pkt.kind == .video and pkt.data.len >= 4) try v_indices.append(allocator, idx);
            }
            if (v_indices.items.len == 0) return error.NoFrames;

            const n_take = @min(target_count, v_indices.items.len);
            for (0..n_take) |k| {
                const pos_idx = if (n_take <= 1) 0 else (k * (v_indices.items.len - 1)) / (n_take - 1);
                const pkt = pkts.items[v_indices.items[pos_idx]];
                var dec = mjpeg.MjpegDecoder.init(allocator);
                const px = try dec.decodeFrame(pkt.data);
                errdefer allocator.free(px);
                const info = dec.frame_info orelse return error.InvalidHeader;
                var ef = ExtractedFrame{
                    .width = info.width,
                    .height = info.height,
                    .pixels = px,
                    .pts = @intCast(pos_idx),
                    .allocator = allocator,
                };
                if (options.max_width != null or options.max_height != null) {
                    try ef.scale(options.max_width orelse ef.width, options.max_height orelse ef.height, options.preserve_aspect);
                }
                try result.append(allocator, ef);
            }
        },
        .mp4, .mov => {
            var buf_src = source_mod.BufferSource.init(input);
            var src = buf_src.source();
            var reader = mp4.Mp4Reader.init(allocator, &src);
            defer reader.deinit();
            try reader.parse();

            var v_idx: ?usize = null;
            for (reader.tracks.items, 0..) |t, i| {
                if (t.info.track_type == .video and t.sample_table.total_samples > 0) {
                    v_idx = i;
                    break;
                }
            }
            const ti = v_idx orelse return error.NoFrames;
            const total = reader.tracks.items[ti].sample_table.total_samples;
            const n_take = @min(target_count, total);

            for (0..n_take) |k| {
                const si: u32 = if (n_take <= 1) 0 else @intCast((k * (total - 1)) / (n_take - 1));
                const sz = reader.tracks.items[ti].sample_table.getSampleSize(si) orelse return error.TruncatedData;
                if (sz == 0 or sz > 32 * 1024 * 1024) return error.InvalidHeader;
                const sample_buf = try allocator.alloc(u8, sz);
                defer allocator.free(sample_buf);
                _ = try reader.readSample(ti, si, sample_buf);

                var dec = mjpeg.MjpegDecoder.init(allocator);
                const px = try dec.decodeFrame(sample_buf);
                errdefer allocator.free(px);
                const info = dec.frame_info orelse return error.InvalidHeader;
                var ef = ExtractedFrame{
                    .width = info.width,
                    .height = info.height,
                    .pixels = px,
                    .pts = @intCast(si),
                    .allocator = allocator,
                };
                if (options.max_width != null or options.max_height != null) {
                    try ef.scale(options.max_width orelse ef.width, options.max_height orelse ef.height, options.preserve_aspect);
                }
                try result.append(allocator, ef);
            }
        },
        else => return error.UnsupportedFormat,
    }

    return result;
}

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

test "extractThumbnailsFromMemory and sprite sheet encode to valid PNG, JPEG, and BMP" {
    const allocator = std.testing.allocator;

    // Create a 4-frame animated GIF with distinct solid colors
    var gw = gif.GifWriter.init(allocator, 8, 8);
    defer gw.deinit();
    const colors = [_][3]u8{
        .{ 220, 40, 40 },
        .{ 40, 220, 40 },
        .{ 40, 40, 220 },
        .{ 220, 220, 40 },
    };
    var frame_rgb: [8 * 8 * 3]u8 = undefined;
    for (colors) |c| {
        for (0..8 * 8) |i| {
            frame_rgb[i * 3] = c[0];
            frame_rgb[i * 3 + 1] = c[1];
            frame_rgb[i * 3 + 2] = c[2];
        }
        try gw.addFrame(&frame_rgb, 10);
    }
    const gif_bytes = try gw.write();
    defer allocator.free(gif_bytes);

    var thumbs = try extractThumbnailsFromMemory(allocator, gif_bytes, 4, .{});
    defer {
        for (thumbs.items) |*t| t.deinit();
        thumbs.deinit(allocator);
    }
    try std.testing.expectEqual(@as(usize, 4), thumbs.items.len);

    // Create a 2x2 sprite sheet (16x16) and encode to PNG, JPEG, and BMP
    var sheet = try createSpriteSheet(thumbs.items, 2, allocator);
    defer sheet.deinit();
    try std.testing.expectEqual(@as(u32, 16), sheet.width);
    try std.testing.expectEqual(@as(u32, 16), sheet.height);

    const png_bytes = try sheet.encode(.png, 90);
    defer allocator.free(png_bytes);
    try std.testing.expect(png.isPng(png_bytes));
    var dec_png = try png.decode(allocator, png_bytes);
    defer dec_png.deinit();
    try std.testing.expectEqual(@as(u32, 16), dec_png.width);
    try std.testing.expectEqual(@as(u32, 16), dec_png.height);
    try std.testing.expectEqualSlices(u8, sheet.pixels, dec_png.pixels);

    const jpg_bytes = try sheet.encode(.jpeg, 90);
    defer allocator.free(jpg_bytes);
    try std.testing.expectEqual(@as(u8, 0xFF), jpg_bytes[0]);
    try std.testing.expectEqual(@as(u8, 0xD8), jpg_bytes[1]);

    const bmp_bytes = try sheet.encode(.bmp, 90);
    defer allocator.free(bmp_bytes);
    try std.testing.expectEqualSlices(u8, "BM", bmp_bytes[0..2]);
}
