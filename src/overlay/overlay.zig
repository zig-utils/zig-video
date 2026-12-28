// Home Video Library - Video Overlay / Burn-in
// Text, timecode, watermark, and logo overlay

const std = @import("std");
const Allocator = std.mem.Allocator;

// ============================================================================
// Overlay Types
// ============================================================================

pub const OverlayPosition = struct {
    x: i32, // Negative values = from right/bottom
    y: i32,
    anchor: AnchorPoint = .top_left,
};

pub const AnchorPoint = enum {
    top_left,
    top_center,
    top_right,
    center_left,
    center,
    center_right,
    bottom_left,
    bottom_center,
    bottom_right,
};

pub const BlendMode = enum {
    alpha, // Standard alpha blending
    add, // Additive blending
    multiply, // Multiply blending
    screen, // Screen blending
    overlay, // Overlay blending
};

// ============================================================================
// Text Overlay
// ============================================================================

pub const TextStyle = struct {
    font_size: u32 = 32,
    color: Color = Color.white(),
    background_color: ?Color = null,
    background_padding: u8 = 4,
    outline_width: u8 = 0,
    outline_color: Color = Color.black(),
    shadow_offset_x: i8 = 0,
    shadow_offset_y: i8 = 0,
    shadow_color: Color = Color.black(),
    opacity: u8 = 255,
    bold: bool = false,
    italic: bool = false,
};

pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub fn white() Color {
        return .{ .r = 255, .g = 255, .b = 255 };
    }

    pub fn black() Color {
        return .{ .r = 0, .g = 0, .b = 0 };
    }

    pub fn rgb(r: u8, g: u8, b: u8) Color {
        return .{ .r = r, .g = g, .b = b };
    }

    pub fn rgba(r: u8, g: u8, b: u8, a: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = a };
    }

    pub fn toYUV(self: Color) struct { y: u8, u: u8, v: u8 } {
        const r_f = @as(f32, @floatFromInt(self.r));
        const g_f = @as(f32, @floatFromInt(self.g));
        const b_f = @as(f32, @floatFromInt(self.b));

        const y = 0.299 * r_f + 0.587 * g_f + 0.114 * b_f;
        const u = -0.147 * r_f - 0.289 * g_f + 0.436 * b_f + 128.0;
        const v = 0.615 * r_f - 0.515 * g_f - 0.100 * b_f + 128.0;

        return .{
            .y = @intFromFloat(std.math.clamp(y, 0, 255)),
            .u = @intFromFloat(std.math.clamp(u, 0, 255)),
            .v = @intFromFloat(std.math.clamp(v, 0, 255)),
        };
    }
};

pub const TextOverlay = struct {
    text: []const u8,
    position: OverlayPosition,
    style: TextStyle,
    blend_mode: BlendMode = .alpha,
    allocator: Allocator,

    pub fn init(allocator: Allocator, text: []const u8, position: OverlayPosition) !TextOverlay {
        return .{
            .text = try allocator.dupe(u8, text),
            .position = position,
            .style = .{},
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *TextOverlay) void {
        self.allocator.free(self.text);
    }

    /// Render text to a simple bitmap (simplified - would use real font rendering)
    pub fn render(self: *const TextOverlay, allocator: Allocator) !SimpleBitmap {
        // Simplified text rendering - each character is 8x16 pixels
        const char_width: usize = 8;
        const char_height: u32 = 16;
        const width_usize = std.math.mul(usize, self.text.len, char_width) catch return error.TextTooLong;
        if (width_usize > std.math.maxInt(u32)) return error.TextTooLong;
        const width: u32 = @intCast(width_usize);
        const height = char_height;

        var bitmap = SimpleBitmap.init(allocator, width, height);
        errdefer bitmap.deinit();
        try bitmap.allocate();

        // Fill background if specified
        if (self.style.background_color) |bg| {
            bitmap.fill(bg);
        }

        // Render each character (simplified)
        for (self.text, 0..) |char, i| {
            const x_offset = @as(u32, @intCast(i)) * char_width;
            try self.renderChar(&bitmap, char, x_offset, 0);
        }

        // Apply outline if specified
        if (self.style.outline_width > 0) {
            try bitmap.applyOutline(self.style.outline_color, self.style.outline_width);
        }

        // Apply shadow if specified
        if (self.style.shadow_offset_x != 0 or self.style.shadow_offset_y != 0) {
            try bitmap.applyShadow(
                self.style.shadow_color,
                self.style.shadow_offset_x,
                self.style.shadow_offset_y,
            );
        }

        return bitmap;
    }

    fn renderChar(self: *const TextOverlay, bitmap: *SimpleBitmap, char: u8, x: u32, y: u32) !void {
        // Simplified character rendering using a basic 8x16 font
        const char_patterns = getCharPattern(char);

        for (char_patterns, 0..) |row, dy| {
            for (0..8) |dx| {
                if (row & (@as(u8, 1) << @intCast(7 - dx)) != 0) {
                    const px = x + @as(u32, @intCast(dx));
                    const py = y + @as(u32, @intCast(dy));
                    bitmap.setPixel(px, py, self.style.color);
                }
            }
        }
    }
};

// Simplified 8x16 font patterns (only a few characters)
fn getCharPattern(char: u8) [16]u8 {
    return switch (char) {
        '0' => [16]u8{ 0x3C, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x3C, 0x00, 0x00 },
        '1' => [16]u8{ 0x18, 0x38, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x7E, 0x00, 0x00 },
        '2' => [16]u8{ 0x3C, 0x66, 0x66, 0x06, 0x06, 0x0C, 0x18, 0x30, 0x60, 0x60, 0x60, 0x60, 0x66, 0x7E, 0x00, 0x00 },
        ':' => [16]u8{ 0x00, 0x00, 0x00, 0x18, 0x18, 0x00, 0x00, 0x00, 0x00, 0x00, 0x18, 0x18, 0x00, 0x00, 0x00, 0x00 },
        else => [16]u8{ 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00 },
    };
}

// ============================================================================
// Timecode Overlay
// ============================================================================

pub const TimecodeFormat = enum {
    smpte, // HH:MM:SS:FF
    milliseconds, // HH:MM:SS.mmm
    frames, // Frame number
};

pub const TimecodeOverlay = struct {
    format: TimecodeFormat,
    frame_rate: f32,
    position: OverlayPosition,
    style: TextStyle,
    blend_mode: BlendMode = .alpha,

    pub fn init(frame_rate: f32, position: OverlayPosition) TimecodeOverlay {
        return .{
            .format = .smpte,
            .frame_rate = frame_rate,
            .position = position,
            .style = .{},
        };
    }

    pub fn formatTimecode(
        self: *const TimecodeOverlay,
        frame_number: u64,
        allocator: Allocator,
    ) ![]const u8 {
        const fps: f64 = if (std.math.isFinite(self.frame_rate) and self.frame_rate > 0.0)
            @as(f64, self.frame_rate)
        else
            1.0;

        return switch (self.format) {
            .smpte => {
                const total_seconds_f = @as(f64, @floatFromInt(frame_number)) / fps;
                const total_seconds: u64 = if (std.math.isFinite(total_seconds_f) and total_seconds_f > 0.0)
                    @intFromFloat(@min(total_seconds_f, 1.8e19))
                else
                    0;
                const hours = total_seconds / 3600;
                const minutes = (total_seconds / 60) % 60;
                const seconds = total_seconds % 60;
                const frames_f = @mod(@as(f64, @floatFromInt(frame_number)), fps);
                const frames: u32 = if (std.math.isFinite(frames_f) and frames_f >= 0.0)
                    @intFromFloat(@min(frames_f, @as(f64, std.math.maxInt(u32))))
                else
                    0;

                return try std.fmt.allocPrint(allocator, "{d:0>2}:{d:0>2}:{d:0>2}:{d:0>2}", .{
                    hours,
                    minutes,
                    seconds,
                    frames,
                });
            },
            .milliseconds => {
                const total_ms_f = (@as(f64, @floatFromInt(frame_number)) / fps) * 1000.0;
                const total_ms: u64 = if (std.math.isFinite(total_ms_f) and total_ms_f > 0.0)
                    @intFromFloat(@min(total_ms_f, 1.8e19))
                else
                    0;
                const hours = total_ms / 3_600_000;
                const minutes = (total_ms / 60_000) % 60;
                const seconds = (total_ms / 1_000) % 60;
                const milliseconds = total_ms % 1_000;

                return try std.fmt.allocPrint(allocator, "{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}", .{
                    hours,
                    minutes,
                    seconds,
                    milliseconds,
                });
            },
            .frames => try std.fmt.allocPrint(allocator, "{d}", .{frame_number}),
        };
    }
};

// ============================================================================
// Image/Logo Overlay
// ============================================================================

pub const ImageOverlay = struct {
    bitmap: SimpleBitmap,
    position: OverlayPosition,
    opacity: u8 = 255,
    blend_mode: BlendMode = .alpha,
    scale: f32 = 1.0,

    pub fn init(bitmap: SimpleBitmap, position: OverlayPosition) ImageOverlay {
        return .{
            .bitmap = bitmap,
            .position = position,
        };
    }

    pub fn deinit(self: *ImageOverlay) void {
        self.bitmap.deinit();
    }
};

// ============================================================================
// Simple Bitmap
// ============================================================================

pub const SimpleBitmap = struct {
    width: u32,
    height: u32,
    data: ?[]u8 = null, // RGBA format
    allocator: Allocator,

    pub fn init(allocator: Allocator, width: u32, height: u32) SimpleBitmap {
        return .{
            .width = width,
            .height = height,
            .allocator = allocator,
        };
    }

    pub fn allocate(self: *SimpleBitmap) !void {
        const px = std.math.mul(usize, self.width, self.height) catch return error.InvalidDimensions;
        const size = std.math.mul(usize, px, 4) catch return error.InvalidDimensions;
        const buf = try self.allocator.alloc(u8, size);
        @memset(buf, 0);
        if (self.data) |old| self.allocator.free(old);
        self.data = buf;
    }

    pub fn deinit(self: *SimpleBitmap) void {
        if (self.data) |data| {
            self.allocator.free(data);
            self.data = null;
        }
    }

    pub fn setPixel(self: *SimpleBitmap, x: u32, y: u32, color: Color) void {
        const buf = self.data orelse return;
        if (x >= self.width or y >= self.height) return;

        const idx = (@as(usize, y) * @as(usize, self.width) + @as(usize, x)) * 4;
        if (idx + 3 >= buf.len) return;
        buf[idx] = color.r;
        buf[idx + 1] = color.g;
        buf[idx + 2] = color.b;
        buf[idx + 3] = color.a;
    }

    pub fn getPixel(self: *const SimpleBitmap, x: u32, y: u32) ?Color {
        const buf = self.data orelse return null;
        if (x >= self.width or y >= self.height) return null;

        const idx = (@as(usize, y) * @as(usize, self.width) + @as(usize, x)) * 4;
        if (idx + 3 >= buf.len) return null;
        return Color{
            .r = buf[idx],
            .g = buf[idx + 1],
            .b = buf[idx + 2],
            .a = buf[idx + 3],
        };
    }

    pub fn fill(self: *SimpleBitmap, color: Color) void {
        if (self.data == null) return;

        for (0..self.height) |y| {
            for (0..self.width) |x| {
                self.setPixel(@intCast(x), @intCast(y), color);
            }
        }
    }

    pub fn applyOutline(self: *SimpleBitmap, color: Color, width: u8) !void {
        _ = self;
        _ = color;
        _ = width;
        // Simplified - would dilate the alpha channel
    }

    pub fn applyShadow(self: *SimpleBitmap, color: Color, offset_x: i8, offset_y: i8) !void {
        _ = self;
        _ = color;
        _ = offset_x;
        _ = offset_y;
        // Simplified - would create shadow layer
    }
};

// ============================================================================
// Overlay Compositor
// ============================================================================

pub const OverlayCompositor = struct {
    width: u32,
    height: u32,
    allocator: Allocator,

    pub fn init(allocator: Allocator, width: u32, height: u32) OverlayCompositor {
        return .{
            .width = width,
            .height = height,
            .allocator = allocator,
        };
    }

    /// Composite overlay onto YUV420 frame
    pub fn compositeOntoYUV(
        self: *const OverlayCompositor,
        frame: []u8,
        overlay_bitmap: *const SimpleBitmap,
        position: OverlayPosition,
        blend_mode: BlendMode,
    ) !void {
        const w: usize = self.width;
        const h: usize = self.height;
        const y_size = std.math.mul(usize, w, h) catch return error.InvalidDimensions;
        const uv_width = w / 2;
        const uv_height = h / 2;
        const uv_size = std.math.mul(usize, uv_width, uv_height) catch return error.InvalidDimensions;
        const total_needed = std.math.add(usize, y_size, std.math.mul(usize, uv_size, 2) catch return error.InvalidDimensions) catch return error.InvalidDimensions;
        if (frame.len < total_needed) return error.BufferTooSmall;

        const start_x = self.calculateX(position, overlay_bitmap.width);
        const start_y = self.calculateY(position, overlay_bitmap.height);

        // Composite onto Y plane
        const y_plane = frame[0..y_size];
        try self.compositeLuma(y_plane, overlay_bitmap, start_x, start_y, blend_mode);

        // Composite onto U/V planes (subsampled 4:2:0)
        const u_offset = y_size;
        const v_offset = u_offset + uv_size;

        const u_plane = frame[u_offset .. u_offset + uv_size];
        const v_plane = frame[v_offset .. v_offset + uv_size];

        try self.compositeChroma(u_plane, v_plane, overlay_bitmap, start_x, start_y, blend_mode);
    }

    fn compositeLuma(
        self: *const OverlayCompositor,
        y_plane: []u8,
        overlay: *const SimpleBitmap,
        start_x: i64,
        start_y: i64,
        blend_mode: BlendMode,
    ) !void {
        const w_i64: i64 = self.width;
        const h_i64: i64 = self.height;
        for (0..overlay.height) |oy| {
            const y = start_y + @as(i64, @intCast(oy));
            if (y < 0 or y >= h_i64) continue;

            for (0..overlay.width) |ox| {
                const x = start_x + @as(i64, @intCast(ox));
                if (x < 0 or x >= w_i64) continue;

                const pixel = overlay.getPixel(@intCast(ox), @intCast(oy)) orelse continue;
                const yuv = pixel.toYUV();
                const alpha = @as(f32, @floatFromInt(pixel.a)) / 255.0;

                const idx: usize = @intCast(y * w_i64 + x);
                if (idx >= y_plane.len) continue;
                const bg_y = y_plane[idx];

                y_plane[idx] = self.blendValue(bg_y, yuv.y, alpha, blend_mode);
            }
        }
    }

    fn compositeChroma(
        self: *const OverlayCompositor,
        u_plane: []u8,
        v_plane: []u8,
        overlay: *const SimpleBitmap,
        start_x: i64,
        start_y: i64,
        blend_mode: BlendMode,
    ) !void {
        const w_i64: i64 = self.width;
        const h_i64: i64 = self.height;
        const uv_width: i64 = @intCast(self.width / 2);
        const uv_height: i64 = @intCast(self.height / 2);
        if (uv_width == 0 or uv_height == 0) return;

        for (0..overlay.height) |oy| {
            const y = start_y + @as(i64, @intCast(oy));
            if (y < 0 or y >= h_i64) continue;

            for (0..overlay.width) |ox| {
                const x = start_x + @as(i64, @intCast(ox));
                if (x < 0 or x >= w_i64) continue;

                // Subsample to 4:2:0 and guard odd-dimension boundaries
                const uv_x = @divTrunc(x, 2);
                const uv_y = @divTrunc(y, 2);
                if (uv_x < 0 or uv_y < 0 or uv_x >= uv_width or uv_y >= uv_height) continue;

                const pixel = overlay.getPixel(@intCast(ox), @intCast(oy)) orelse continue;
                const yuv = pixel.toYUV();
                const alpha = @as(f32, @floatFromInt(pixel.a)) / 255.0;

                const idx: usize = @intCast(uv_y * uv_width + uv_x);
                if (idx >= u_plane.len or idx >= v_plane.len) continue;
                const bg_u = u_plane[idx];
                const bg_v = v_plane[idx];

                u_plane[idx] = self.blendValue(bg_u, yuv.u, alpha, blend_mode);
                v_plane[idx] = self.blendValue(bg_v, yuv.v, alpha, blend_mode);
            }
        }
    }

    fn blendValue(self: *const OverlayCompositor, bg: u8, fg: u8, alpha: f32, mode: BlendMode) u8 {
        _ = self;

        const a = if (std.math.isFinite(alpha)) std.math.clamp(alpha, 0.0, 1.0) else 0.0;
        const bg_f = @as(f32, @floatFromInt(bg));
        const fg_f = @as(f32, @floatFromInt(fg));

        const result = switch (mode) {
            .alpha => bg_f * (1.0 - a) + fg_f * a,
            .add => std.math.clamp(bg_f + fg_f * a, 0, 255),
            .multiply => (bg_f * fg_f * a) / 255.0,
            .screen => 255.0 - ((255.0 - bg_f) * (255.0 - fg_f * a) / 255.0),
            .overlay => if (bg_f < 128)
                (2.0 * bg_f * fg_f * a) / 255.0
            else
                255.0 - (2.0 * (255.0 - bg_f) * (255.0 - fg_f * a) / 255.0),
        };

        if (!std.math.isFinite(result)) return bg;
        return @intFromFloat(std.math.clamp(result, 0, 255));
    }

    fn calculateX(self: *const OverlayCompositor, position: OverlayPosition, overlay_width: u32) i64 {
        const w_i64: i64 = self.width;
        const ow_i64: i64 = overlay_width;
        const px: i64 = position.x;
        const base_x = if (px < 0)
            w_i64 + px - ow_i64
        else
            px;

        return switch (position.anchor) {
            .top_center, .center, .bottom_center => base_x - @divTrunc(ow_i64, 2),
            .top_right, .center_right, .bottom_right => base_x - ow_i64,
            else => base_x,
        };
    }

    fn calculateY(self: *const OverlayCompositor, position: OverlayPosition, overlay_height: u32) i64 {
        const h_i64: i64 = self.height;
        const oh_i64: i64 = overlay_height;
        const py: i64 = position.y;
        const base_y = if (py < 0)
            h_i64 + py - oh_i64
        else
            py;

        return switch (position.anchor) {
            .center_left, .center, .center_right => base_y - @divTrunc(oh_i64, 2),
            .bottom_left, .bottom_center, .bottom_right => base_y - oh_i64,
            else => base_y,
        };
    }
};

// ============================================================================
// Tests
// ============================================================================

test "Color to YUV conversion" {
    const testing = std.testing;

    const white = Color.white();
    const yuv = white.toYUV();

    // White should be ~235 in Y, 128 in U/V (for limited range)
    try testing.expect(yuv.y > 200);
    try testing.expectApproxEqAbs(@as(f32, 128), @as(f32, @floatFromInt(yuv.u)), 5);
    try testing.expectApproxEqAbs(@as(f32, 128), @as(f32, @floatFromInt(yuv.v)), 5);
}

test "SimpleBitmap pixel operations" {
    const testing = std.testing;

    var bitmap = SimpleBitmap.init(testing.allocator, 10, 10);
    try bitmap.allocate();
    defer bitmap.deinit();

    const red = Color.rgb(255, 0, 0);
    bitmap.setPixel(5, 5, red);

    const pixel = bitmap.getPixel(5, 5);
    try testing.expect(pixel != null);
    try testing.expectEqual(@as(u8, 255), pixel.?.r);
    try testing.expectEqual(@as(u8, 0), pixel.?.g);
}

test "Timecode formatting" {
    const testing = std.testing;

    const tc = TimecodeOverlay.init(25.0, .{ .x = 10, .y = 10 });

    // Frame 0 = 00:00:00:00
    const tc_str = try tc.formatTimecode(0, testing.allocator);
    defer testing.allocator.free(tc_str);

    try testing.expect(std.mem.eql(u8, tc_str, "00:00:00:00"));
}

test "Overlay guards invalid frame rates, short YUV buffers, and odd frame dims" {
    const testing = std.testing;

    const bad_tc = TimecodeOverlay.init(0.0, .{ .x = 0, .y = 0 });
    const s = try bad_tc.formatTimecode(100, testing.allocator);
    defer testing.allocator.free(s);
    try testing.expectEqualStrings("00:01:40:00", s);

    var bm = SimpleBitmap.init(testing.allocator, 5, 5);
    try bm.allocate();
    defer bm.deinit();
    bm.fill(Color.white());

    const comp = OverlayCompositor.init(testing.allocator, 5, 5);
    var tiny_buf: [10]u8 = @splat(0);
    try testing.expectError(error.BufferTooSmall, comp.compositeOntoYUV(&tiny_buf, &bm, .{ .x = 0, .y = 0 }, .alpha));

    // Odd 5x5 YUV420 buffer (Y=25, U=4, V=4) must not OOB in compositeChroma.
    var odd_buf: [25 + 4 + 4]u8 = @splat(128);
    try comp.compositeOntoYUV(&odd_buf, &bm, .{ .x = 0, .y = 0 }, .alpha);
}
