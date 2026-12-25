//! Versioned C99 ABI (`_v1` symbols) for `zig-video`.
const std = @import("std");
const video = @import("video");

pub const Status = enum(c_int) {
    ok = 0,
    invalid_argument = 1,
    io_error = 2,
    invalid_format = 3,
    unsupported_format = 4,
    out_of_memory = 5,
    buffer_too_small = 6,
};

pub const ProbeInfoC = extern struct {
    format: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    fps_num: u32 = 0,
    fps_den: u32 = 0,
    sample_rate: u32 = 0,
    duration_us: u64 = 0,
    audio_channels: u16 = 0,
    video_tracks: u16 = 0,
    audio_tracks: u16 = 0,
    subtitle_tracks: u16 = 0,
};

pub const ImageRgb24C = extern struct {
    pixels: ?[*]u8 = null,
    byte_len: usize = 0,
    width: u32 = 0,
    height: u32 = 0,
};

pub const BytesC = extern struct {
    data: ?[*]u8 = null,
    len: usize = 0,
};

threadlocal var last_err_buf: [256]u8 = @splat(0);

fn setLastError(msg: []const u8) void {
    const n = @min(msg.len, last_err_buf.len - 1);
    @memcpy(last_err_buf[0..n], msg[0..n]);
    last_err_buf[n] = 0;
}

fn clearLastError() void {
    last_err_buf[0] = 0;
}

fn capiAllocator() std.mem.Allocator {
    return std.heap.smp_allocator;
}

fn mapError(e: anyerror) Status {
    setLastError(@errorName(e));
    return switch (e) {
        error.OutOfMemory => .out_of_memory,
        error.UnsupportedFormat => .unsupported_format,
        error.InvalidFormat,
        error.InvalidHeader,
        error.InvalidMagicBytes,
        error.TruncatedData,
        error.CorruptedData,
        error.UnexpectedEof,
        => .invalid_format,
        else => .io_error,
    };
}

export fn zig_video_version_v1() u32 {
    const v = video.version;
    return @intCast(v.major * 10_000 + v.minor * 100 + v.patch);
}

export fn zig_video_last_error_v1() [*:0]const u8 {
    return @ptrCast(&last_err_buf);
}

export fn zig_video_detect_format_v1(bytes: ?[*]const u8, len: usize) u32 {
    const b = bytes orelse return 0;
    if (len == 0) return 0;
    return @backingInt(video.probe.detectFormat(b[0..len]));
}

export fn zig_video_probe_bytes_v1(
    bytes: ?[*]const u8,
    len: usize,
    out_info: ?*ProbeInfoC,
) Status {
    clearLastError();
    const out = out_info orelse return .invalid_argument;
    const b = bytes orelse return .invalid_argument;
    if (len == 0) return .invalid_argument;

    const info = video.probe.probeMemory(capiAllocator(), b[0..len]) catch |e| return mapError(e);
    out.* = .{
        .format = @backingInt(info.format),
        .width = info.width,
        .height = info.height,
        .fps_num = info.fps_num,
        .fps_den = info.fps_den,
        .sample_rate = info.sample_rate,
        .duration_us = info.duration_us,
        .audio_channels = info.audio_channels,
        .video_tracks = info.video_tracks,
        .audio_tracks = info.audio_tracks,
        .subtitle_tracks = info.subtitle_tracks,
    };
    return .ok;
}

export fn zig_video_yuv420p_to_rgba_v1(
    y_plane: ?[*]const u8,
    u_plane: ?[*]const u8,
    v_plane: ?[*]const u8,
    width: u32,
    height: u32,
    out_rgba: ?[*]u8,
    out_len: usize,
) Status {
    clearLastError();
    const yp = y_plane orelse return .invalid_argument;
    const up = u_plane orelse return .invalid_argument;
    const vp = v_plane orelse return .invalid_argument;
    const dst = out_rgba orelse return .invalid_argument;
    if (width == 0 or height == 0) return .invalid_argument;

    const w: usize = width;
    const h: usize = height;
    const needed = std.math.mul(usize, std.math.mul(usize, w, h) catch return .invalid_argument, 4) catch return .invalid_argument;
    if (out_len < needed) return .buffer_too_small;

    const uv_w = (w + 1) / 2;
    for (0..h) |row| {
        const uv_row = row >> 1;
        for (0..w) |col| {
            const y_val: i32 = yp[row * w + col];
            const uv_idx = uv_row * uv_w + (col >> 1);
            const u_val: i32 = @as(i32, up[uv_idx]) - 128;
            const v_val: i32 = @as(i32, vp[uv_idx]) - 128;

            const c = y_val - 16;
            const r = std.math.clamp((298 * c + 409 * v_val + 128) >> 8, 0, 255);
            const g = std.math.clamp((298 * c - 100 * u_val - 208 * v_val + 128) >> 8, 0, 255);
            const b = std.math.clamp((298 * c + 516 * u_val + 128) >> 8, 0, 255);

            const dst_idx = (row * w + col) * 4;
            dst[dst_idx] = @intCast(r);
            dst[dst_idx + 1] = @intCast(g);
            dst[dst_idx + 2] = @intCast(b);
            dst[dst_idx + 3] = 255;
        }
    }
    return .ok;
}

export fn zig_video_rgba_to_yuv420p_v1(
    rgba: ?[*]const u8,
    width: u32,
    height: u32,
    out_y: ?[*]u8,
    out_u: ?[*]u8,
    out_v: ?[*]u8,
) Status {
    clearLastError();
    const src = rgba orelse return .invalid_argument;
    const yp = out_y orelse return .invalid_argument;
    const up = out_u orelse return .invalid_argument;
    const vp = out_v orelse return .invalid_argument;
    if (width == 0 or height == 0) return .invalid_argument;

    const w: usize = width;
    const h: usize = height;
    _ = std.math.mul(usize, std.math.mul(usize, w, h) catch return .invalid_argument, 4) catch return .invalid_argument;
    const uv_w = (w + 1) / 2;

    for (0..h) |row| {
        for (0..w) |col| {
            const idx = (row * w + col) * 4;
            const r: i32 = src[idx];
            const g: i32 = src[idx + 1];
            const b: i32 = src[idx + 2];
            const y_val = ((66 * r + 129 * g + 25 * b + 128) >> 8) + 16;
            yp[row * w + col] = @intCast(std.math.clamp(y_val, 0, 255));
        }
    }

    var row: usize = 0;
    while (row < h) : (row += 2) {
        const row2 = @min(row + 1, h - 1);
        var col: usize = 0;
        while (col < w) : (col += 2) {
            const col2 = @min(col + 1, w - 1);
            const coords = [4][2]usize{
                .{ row, col },
                .{ row, col2 },
                .{ row2, col },
                .{ row2, col2 },
            };
            var r_sum: i32 = 0;
            var g_sum: i32 = 0;
            var b_sum: i32 = 0;
            for (coords) |pt| {
                const idx = (pt[0] * w + pt[1]) * 4;
                r_sum += src[idx];
                g_sum += src[idx + 1];
                b_sum += src[idx + 2];
            }
            const r = @divTrunc(r_sum + 2, 4);
            const g = @divTrunc(g_sum + 2, 4);
            const b = @divTrunc(b_sum + 2, 4);
            const u_val = ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128;
            const v_val = ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128;
            const uv_idx = (row >> 1) * uv_w + (col >> 1);
            up[uv_idx] = @intCast(std.math.clamp(u_val, 0, 255));
            vp[uv_idx] = @intCast(std.math.clamp(v_val, 0, 255));
        }
    }
    return .ok;
}

export fn zig_video_encode_mjpeg_v1(
    rgb24: ?[*]const u8,
    width: u32,
    height: u32,
    quality: u8,
    out_jpeg: ?*BytesC,
) Status {
    clearLastError();
    const src = rgb24 orelse return .invalid_argument;
    const out = out_jpeg orelse return .invalid_argument;
    if (width == 0 or height == 0 or width > std.math.maxInt(u16) or height > std.math.maxInt(u16)) {
        return .invalid_argument;
    }
    const byte_len = std.math.mul(usize, std.math.mul(usize, width, height) catch return .invalid_argument, 3) catch return .invalid_argument;

    const enc = video.MjpegEncoder.init(capiAllocator(), .{
        .quality = if (quality == 0) 85 else @min(quality, 100),
        .chroma_subsampling = .yuv420,
    });
    const encoded = enc.encodeRgb24(src[0..byte_len], @intCast(width), @intCast(height)) catch |e| return mapError(e);
    out.* = .{ .data = encoded.ptr, .len = encoded.len };
    return .ok;
}

export fn zig_video_decode_mjpeg_v1(
    jpeg_bytes: ?[*]const u8,
    len: usize,
    out_image: ?*ImageRgb24C,
) Status {
    clearLastError();
    const src = jpeg_bytes orelse return .invalid_argument;
    const out = out_image orelse return .invalid_argument;
    if (len == 0) return .invalid_argument;

    var dec = video.MjpegDecoder.init(capiAllocator());
    const pixels = dec.decodeFrame(src[0..len]) catch |e| return mapError(e);
    const info = dec.frame_info orelse {
        capiAllocator().free(pixels);
        return .invalid_format;
    };
    out.* = .{
        .pixels = pixels.ptr,
        .byte_len = pixels.len,
        .width = info.width,
        .height = info.height,
    };
    return .ok;
}

export fn zig_video_bytes_free_v1(buf: ?*BytesC) void {
    const b = buf orelse return;
    if (b.data) |p| {
        if (b.len > 0) capiAllocator().free(p[0..b.len]);
    }
    b.* = .{};
}

export fn zig_video_image_free_v1(image: ?*ImageRgb24C) void {
    const img = image orelse return;
    if (img.pixels) |p| {
        if (img.byte_len > 0) capiAllocator().free(p[0..img.byte_len]);
    }
    img.* = .{};
}

test "C ABI version, format detection, probe, and YUV/RGBA round-trip" {
    try std.testing.expectEqual(@as(u32, 100), zig_video_version_v1());

    var info: ProbeInfoC = .{};
    try std.testing.expectEqual(Status.invalid_argument, zig_video_probe_bytes_v1(null, 0, &info));

    const junk = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    try std.testing.expectEqual(@as(u32, 0), zig_video_detect_format_v1(&junk, junk.len));
    try std.testing.expectEqual(Status.unsupported_format, zig_video_probe_bytes_v1(&junk, junk.len, &info));

    // Round-trip 2x2 RGBA -> YUV420p -> RGBA
    const rgba_in = [_]u8{
        200, 100, 50, 255, 200, 100, 50, 255,
        200, 100, 50, 255, 200, 100, 50, 255,
    };
    var y_buf: [4]u8 = undefined;
    var u_buf: [1]u8 = undefined;
    var v_buf: [1]u8 = undefined;
    var rgba_out: [16]u8 = undefined;
    try std.testing.expectEqual(Status.ok, zig_video_rgba_to_yuv420p_v1(&rgba_in, 2, 2, &y_buf, &u_buf, &v_buf));
    try std.testing.expectEqual(Status.ok, zig_video_yuv420p_to_rgba_v1(&y_buf, &u_buf, &v_buf, 2, 2, &rgba_out, rgba_out.len));
    try std.testing.expect(@abs(@as(i32, rgba_out[0]) - 200) <= 4);
    try std.testing.expect(@abs(@as(i32, rgba_out[1]) - 100) <= 4);
    try std.testing.expect(@abs(@as(i32, rgba_out[2]) - 50) <= 4);
    try std.testing.expectEqual(@as(u8, 255), rgba_out[3]);
}
