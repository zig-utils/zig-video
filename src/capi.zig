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

pub const ScaleAlgoC = enum(u32) {
    nearest = 0,
    bilinear = 1,
    bicubic = 2,
    lanczos = 3,
    area = 4,
};

pub const SubtitleFormatC = enum(u32) {
    unknown = 0,
    srt = 1,
    vtt = 2,
    ass = 3,
    ttml = 4,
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

pub const AudioI16C = extern struct {
    samples: ?[*]i16 = null,
    sample_count: usize = 0,
    sample_rate: u32 = 0,
    channels: u16 = 0,
    bits_per_sample: u16 = 0,
};

pub const CmafSummaryC = extern struct {
    total_bytes: u64 = 0,
    duration_ms: u64 = 0,
    video_segments: u32 = 0,
    audio_segments: u32 = 0,
};

pub const LoudnessC = extern struct {
    integrated_lufs: f64 = -70.0,
    momentary_lufs: f64 = -70.0,
    short_term_lufs: f64 = -70.0,
    loudness_range: f64 = 0.0,
    true_peak_db: f64 = -std.math.inf(f64),
    sample_peak_db: f64 = -std.math.inf(f64),
};

pub const PsnrC = extern struct {
    y: f64 = 0.0,
    u: f64 = 0.0,
    v: f64 = 0.0,
    average: f64 = 0.0,
    mse_y: f64 = 0.0,
    mse_u: f64 = 0.0,
    mse_v: f64 = 0.0,
};

pub const SsimC = extern struct {
    y: f64 = 0.0,
    u: f64 = 0.0,
    v: f64 = 0.0,
    average: f64 = 0.0,
};

pub const BlackFrameC = extern struct {
    average_brightness: f32 = 0.0,
    black_pixel_ratio: f32 = 0.0,
    is_black: u8 = 0,
    min_brightness: u8 = 0,
    max_brightness: u8 = 0,
    _reserved: u8 = 0,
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
    const Vec8i = @Vector(8, i32);
    const Vec8u8 = @Vector(8, u8);
    const v_16: Vec8i = @splat(16);
    const v_128: Vec8i = @splat(128);
    const v_298: Vec8i = @splat(298);
    const v_409: Vec8i = @splat(409);
    const v_100: Vec8i = @splat(100);
    const v_208: Vec8i = @splat(208);
    const v_516: Vec8i = @splat(516);
    const v_zero: Vec8i = @splat(0);
    const v_255: Vec8i = @splat(255);
    const v_shift8: @Vector(8, u5) = @splat(8);

    const even_h = h & ~@as(usize, 1);
    const simd_w = w & ~@as(usize, 7);

    var row: usize = 0;
    while (row < even_h) : (row += 2) {
        const uv_row = (row >> 1) * uv_w;
        const y0_row = yp[row * w ..];
        const y1_row = yp[(row + 1) * w ..];
        const d0_row = dst[row * w * 4 ..];
        const d1_row = dst[(row + 1) * w * 4 ..];

        var col: usize = 0;
        while (col < simd_w) : (col += 8) {
            const c_off = uv_row + (col >> 1);
            const u_arr = [8]i32{
                up[c_off + 0], up[c_off + 0], up[c_off + 1], up[c_off + 1],
                up[c_off + 2], up[c_off + 2], up[c_off + 3], up[c_off + 3],
            };
            const v_arr = [8]i32{
                vp[c_off + 0], vp[c_off + 0], vp[c_off + 1], vp[c_off + 1],
                vp[c_off + 2], vp[c_off + 2], vp[c_off + 3], vp[c_off + 3],
            };
            const u_v: Vec8i = @as(Vec8i, u_arr) - v_128;
            const v_v: Vec8i = @as(Vec8i, v_arr) - v_128;
            const r_chr = v_409 * v_v + v_128;
            const g_chr = v_128 - v_100 * u_v - v_208 * v_v;
            const b_chr = v_516 * u_v + v_128;

            inline for (.{ .{ y0_row, d0_row }, .{ y1_row, d1_row } }) |pair| {
                const y_bytes: Vec8u8 = pair[0][col..][0..8].*;
                const c_v = v_298 * (@as(Vec8i, @intCast(y_bytes)) - v_16);
                const r_b: [8]u8 = @as(Vec8u8, @intCast(@max(v_zero, @min(v_255, (c_v + r_chr) >> v_shift8))));
                const g_b: [8]u8 = @as(Vec8u8, @intCast(@max(v_zero, @min(v_255, (c_v + g_chr) >> v_shift8))));
                const b_b: [8]u8 = @as(Vec8u8, @intCast(@max(v_zero, @min(v_255, (c_v + b_chr) >> v_shift8))));
                const out_blk = pair[1][col * 4 ..][0..32];
                inline for (0..8) |k| {
                    out_blk[k * 4] = r_b[k];
                    out_blk[k * 4 + 1] = g_b[k];
                    out_blk[k * 4 + 2] = b_b[k];
                    out_blk[k * 4 + 3] = 255;
                }
            }
        }

        // Scalar tail for remaining columns on this row pair
        while (col < w) : (col += 1) {
            const uv_idx = uv_row + (col >> 1);
            const u_val: i32 = @as(i32, up[uv_idx]) - 128;
            const v_val: i32 = @as(i32, vp[uv_idx]) - 128;
            inline for (.{ row, row + 1 }) |r_idx| {
                const c = @as(i32, yp[r_idx * w + col]) - 16;
                const dst_idx = (r_idx * w + col) * 4;
                dst[dst_idx] = @intCast(std.math.clamp((298 * c + 409 * v_val + 128) >> 8, 0, 255));
                dst[dst_idx + 1] = @intCast(std.math.clamp((298 * c - 100 * u_val - 208 * v_val + 128) >> 8, 0, 255));
                dst[dst_idx + 2] = @intCast(std.math.clamp((298 * c + 516 * u_val + 128) >> 8, 0, 255));
                dst[dst_idx + 3] = 255;
            }
        }
    }

    // Scalar tail for final odd row (if height is odd)
    if (row < h) {
        const uv_row = (row >> 1) * uv_w;
        for (0..w) |col| {
            const c = @as(i32, yp[row * w + col]) - 16;
            const uv_idx = uv_row + (col >> 1);
            const u_val: i32 = @as(i32, up[uv_idx]) - 128;
            const v_val: i32 = @as(i32, vp[uv_idx]) - 128;
            const dst_idx = (row * w + col) * 4;
            dst[dst_idx] = @intCast(std.math.clamp((298 * c + 409 * v_val + 128) >> 8, 0, 255));
            dst[dst_idx + 1] = @intCast(std.math.clamp((298 * c - 100 * u_val - 208 * v_val + 128) >> 8, 0, 255));
            dst[dst_idx + 2] = @intCast(std.math.clamp((298 * c + 516 * u_val + 128) >> 8, 0, 255));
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

    const Vec8i = @Vector(8, i32);
    const Vec8u8 = @Vector(8, u8);
    const Vec4i = @Vector(4, i32);
    const Vec4u8 = @Vector(4, u8);

    const v8_66: Vec8i = @splat(66);
    const v8_129: Vec8i = @splat(129);
    const v8_25: Vec8i = @splat(25);
    const v8_128: Vec8i = @splat(128);
    const v8_16: Vec8i = @splat(16);
    const v8_zero: Vec8i = @splat(0);
    const v8_255: Vec8i = @splat(255);
    const v8_shift8: @Vector(8, u5) = @splat(8);

    const v4_2: Vec4i = @splat(2);
    const v4_shift2: @Vector(4, u5) = @splat(2);
    const v4_shift8: @Vector(4, u5) = @splat(8);
    const v4_n38: Vec4i = @splat(-38);
    const v4_n74: Vec4i = @splat(-74);
    const v4_112: Vec4i = @splat(112);
    const v4_n94: Vec4i = @splat(-94);
    const v4_n18: Vec4i = @splat(-18);
    const v4_128: Vec4i = @splat(128);
    const v4_zero: Vec4i = @splat(0);
    const v4_255: Vec4i = @splat(255);
    const even_mask = [4]i32{ 0, 2, 4, 6 };
    const odd_mask = [4]i32{ 1, 3, 5, 7 };
    const r_mask = [8]i32{ 0, 4, 8, 12, 16, 20, 24, 28 };
    const g_mask = [8]i32{ 1, 5, 9, 13, 17, 21, 25, 29 };
    const b_mask = [8]i32{ 2, 6, 10, 14, 18, 22, 26, 30 };

    const even_h = h & ~@as(usize, 1);
    const simd_w = w & ~@as(usize, 7);

    // Fused 2-row x 8-pixel SIMD pass for Y + U + V
    var row: usize = 0;
    while (row < even_h) : (row += 2) {
        const s0_row = src[row * w * 4 ..];
        const s1_row = src[(row + 1) * w * 4 ..];
        const y0_row = yp[row * w ..];
        const y1_row = yp[(row + 1) * w ..];
        const uv_row = (row >> 1) * uv_w;

        var col: usize = 0;
        while (col < simd_w) : (col += 8) {
            const s0: @Vector(32, u8) = s0_row[col * 4 ..][0..32].*;
            const s1: @Vector(32, u8) = s1_row[col * 4 ..][0..32].*;
            const r0: Vec8i = @intCast(@shuffle(u8, s0, undefined, r_mask));
            const g0: Vec8i = @intCast(@shuffle(u8, s0, undefined, g_mask));
            const b0: Vec8i = @intCast(@shuffle(u8, s0, undefined, b_mask));
            const r1: Vec8i = @intCast(@shuffle(u8, s1, undefined, r_mask));
            const g1: Vec8i = @intCast(@shuffle(u8, s1, undefined, g_mask));
            const b1: Vec8i = @intCast(@shuffle(u8, s1, undefined, b_mask));

            const y0_v = @max(v8_zero, @min(v8_255, ((v8_66 * r0 + v8_129 * g0 + v8_25 * b0 + v8_128) >> v8_shift8) + v8_16));
            const y1_v = @max(v8_zero, @min(v8_255, ((v8_66 * r1 + v8_129 * g1 + v8_25 * b1 + v8_128) >> v8_shift8) + v8_16));
            y0_row[col..][0..8].* = @as([8]u8, @as(Vec8u8, @intCast(y0_v)));
            y1_row[col..][0..8].* = @as([8]u8, @as(Vec8u8, @intCast(y1_v)));

            const rv = r0 + r1;
            const gv = g0 + g1;
            const bv = b0 + b1;
            const r_avg: Vec4i = (@shuffle(i32, rv, undefined, even_mask) + @shuffle(i32, rv, undefined, odd_mask) + v4_2) >> v4_shift2;
            const g_avg: Vec4i = (@shuffle(i32, gv, undefined, even_mask) + @shuffle(i32, gv, undefined, odd_mask) + v4_2) >> v4_shift2;
            const b_avg: Vec4i = (@shuffle(i32, bv, undefined, even_mask) + @shuffle(i32, bv, undefined, odd_mask) + v4_2) >> v4_shift2;

            const u_v = @max(v4_zero, @min(v4_255, ((v4_n38 * r_avg + v4_n74 * g_avg + v4_112 * b_avg + v4_128) >> v4_shift8) + v4_128));
            const v_v = @max(v4_zero, @min(v4_255, ((v4_112 * r_avg + v4_n94 * g_avg + v4_n18 * b_avg + v4_128) >> v4_shift8) + v4_128));
            const uv_off = uv_row + (col >> 1);
            up[uv_off..][0..4].* = @as([4]u8, @as(Vec4u8, @intCast(u_v)));
            vp[uv_off..][0..4].* = @as([4]u8, @as(Vec4u8, @intCast(v_v)));
        }

        // Scalar tail for remaining columns on this row pair
        while (col < w) : (col += 2) {
            const col2 = @min(col + 1, w - 1);
            var r_sum: i32 = 0;
            var g_sum: i32 = 0;
            var b_sum: i32 = 0;
            inline for (.{ row, row + 1 }) |r_idx| {
                const idx1 = (r_idx * w + col) * 4;
                const r1: i32 = src[idx1];
                const g1: i32 = src[idx1 + 1];
                const b1: i32 = src[idx1 + 2];
                yp[r_idx * w + col] = @intCast(std.math.clamp(((66 * r1 + 129 * g1 + 25 * b1 + 128) >> 8) + 16, 0, 255));
                r_sum += r1;
                g_sum += g1;
                b_sum += b1;

                const idx2 = (r_idx * w + col2) * 4;
                const r2: i32 = src[idx2];
                const g2: i32 = src[idx2 + 1];
                const b2: i32 = src[idx2 + 2];
                if (col2 != col) {
                    yp[r_idx * w + col2] = @intCast(std.math.clamp(((66 * r2 + 129 * g2 + 25 * b2 + 128) >> 8) + 16, 0, 255));
                }
                r_sum += r2;
                g_sum += g2;
                b_sum += b2;
            }
            const r = (r_sum + 2) >> 2;
            const g = (g_sum + 2) >> 2;
            const b = (b_sum + 2) >> 2;
            const uv_idx = uv_row + (col >> 1);
            up[uv_idx] = @intCast(std.math.clamp(((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128, 0, 255));
            vp[uv_idx] = @intCast(std.math.clamp(((112 * r - 94 * g - 18 * b + 128) >> 8) + 128, 0, 255));
        }
    }

    // Scalar tail for final odd row (if height is odd)
    if (row < h) {
        const uv_row = (row >> 1) * uv_w;
        var col: usize = 0;
        while (col < w) : (col += 2) {
            const col2 = @min(col + 1, w - 1);
            const idx1 = (row * w + col) * 4;
            const r1: i32 = src[idx1];
            const g1: i32 = src[idx1 + 1];
            const b1: i32 = src[idx1 + 2];
            yp[row * w + col] = @intCast(std.math.clamp(((66 * r1 + 129 * g1 + 25 * b1 + 128) >> 8) + 16, 0, 255));

            const idx2 = (row * w + col2) * 4;
            const r2: i32 = src[idx2];
            const g2: i32 = src[idx2 + 1];
            const b2: i32 = src[idx2 + 2];
            if (col2 != col) {
                yp[row * w + col2] = @intCast(std.math.clamp(((66 * r2 + 129 * g2 + 25 * b2 + 128) >> 8) + 16, 0, 255));
            }
            const r = ((r1 + r2) * 2 + 2) >> 2;
            const g = ((g1 + g2) * 2 + 2) >> 2;
            const b = ((b1 + b2) * 2 + 2) >> 2;
            const uv_idx = uv_row + (col >> 1);
            up[uv_idx] = @intCast(std.math.clamp(((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128, 0, 255));
            vp[uv_idx] = @intCast(std.math.clamp(((112 * r - 94 * g - 18 * b + 128) >> 8) + 128, 0, 255));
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

export fn zig_video_scale_rgba_v1(
    src_rgba: ?[*]const u8,
    src_width: u32,
    src_height: u32,
    dst_width: u32,
    dst_height: u32,
    algorithm: u32,
    out_rgba: ?[*]u8,
    out_len: usize,
) Status {
    clearLastError();
    const src = src_rgba orelse return .invalid_argument;
    const dst = out_rgba orelse return .invalid_argument;
    const max_dim: u32 = 16384;
    if (src_width == 0 or src_height == 0 or dst_width == 0 or dst_height == 0) return .invalid_argument;
    if (src_width > max_dim or src_height > max_dim or dst_width > max_dim or dst_height > max_dim) return .invalid_argument;

    const algo: video.ScaleAlgorithm = switch (algorithm) {
        0 => .nearest,
        1 => .bilinear,
        2 => .bicubic,
        3 => .lanczos,
        4 => .area,
        else => return .invalid_argument,
    };

    const src_row_bytes = std.math.mul(usize, src_width, 4) catch return .invalid_argument;
    const dst_row_bytes = std.math.mul(usize, dst_width, 4) catch return .invalid_argument;
    const out_needed = std.math.mul(usize, dst_row_bytes, dst_height) catch return .invalid_argument;
    if (out_len < out_needed) return .buffer_too_small;

    const alloc = capiAllocator();
    var src_frame = video.VideoFrame.init(alloc, src_width, src_height, .rgba32) catch |e| return mapError(e);
    defer src_frame.deinit();

    const src_stride: usize = src_frame.strides[0];
    for (0..src_height) |row| {
        const dst_off = row * src_stride;
        const src_off = row * src_row_bytes;
        @memcpy(src_frame.data[dst_off .. dst_off + src_row_bytes], src[src_off .. src_off + src_row_bytes]);
    }

    const filter = video.ScaleFilter.init(alloc, dst_width, dst_height, algo);
    var dst_frame = filter.apply(&src_frame) catch |e| return mapError(e);
    defer dst_frame.deinit();

    const dst_stride: usize = dst_frame.strides[0];
    for (0..dst_height) |row| {
        const s_off = row * dst_stride;
        const d_off = row * dst_row_bytes;
        @memcpy(dst[d_off .. d_off + dst_row_bytes], dst_frame.data[s_off .. s_off + dst_row_bytes]);
    }
    return .ok;
}

export fn zig_video_convert_subtitles_v1(
    input: ?[*]const u8,
    input_len: usize,
    target_format: u32,
    out_bytes: ?*BytesC,
) Status {
    clearLastError();
    const src = input orelse return .invalid_argument;
    const out = out_bytes orelse return .invalid_argument;
    if (input_len == 0) return .invalid_argument;

    const target: video.SubtitleFormatType = switch (target_format) {
        1 => .srt,
        2 => .vtt,
        3 => .ass,
        4 => .ttml,
        else => return .invalid_argument,
    };

    const converted = video.convertSubtitle(src[0..input_len], target, capiAllocator()) catch |e| return mapError(e);
    out.* = .{ .data = converted.ptr, .len = converted.len };
    return .ok;
}

export fn zig_video_remux_v1(
    input: ?[*]const u8,
    input_len: usize,
    target_format: u32,
    out_bytes: ?*BytesC,
) Status {
    clearLastError();
    const src = input orelse return .invalid_argument;
    const out = out_bytes orelse return .invalid_argument;
    if (input_len == 0) return .invalid_argument;

    const target: video.ContainerFormat = switch (target_format) {
        1, 2 => .mp4,
        3 => .webm,
        4 => .mkv,
        5 => .flv,
        6 => .ts,
        7 => .ogg,
        9 => .avi,
        else => return .unsupported_format,
    };

    const remuxed = video.remuxMemory(capiAllocator(), src[0..input_len], target, .{}) catch |e| return mapError(e);
    out.* = .{ .data = remuxed.ptr, .len = remuxed.len };
    return .ok;
}

export fn zig_video_encode_gif_v1(
    rgb24_frames: ?[*]const u8,
    frame_count: u32,
    width: u32,
    height: u32,
    delay_cs: u16,
    out_bytes: ?*BytesC,
) Status {
    clearLastError();
    const src = rgb24_frames orelse return .invalid_argument;
    const out = out_bytes orelse return .invalid_argument;
    if (frame_count == 0 or width == 0 or height == 0 or width > std.math.maxInt(u16) or height > std.math.maxInt(u16)) {
        return .invalid_argument;
    }
    const frame_bytes = std.math.mul(usize, std.math.mul(usize, width, height) catch return .invalid_argument, 3) catch return .invalid_argument;
    const total_bytes = std.math.mul(usize, frame_bytes, frame_count) catch return .invalid_argument;

    var writer = video.GifWriter.init(capiAllocator(), @intCast(width), @intCast(height));
    defer writer.deinit();

    const all = src[0..total_bytes];
    for (0..frame_count) |i| {
        const start = i * frame_bytes;
        writer.addFrame(all[start .. start + frame_bytes], if (delay_cs == 0) 10 else delay_cs) catch |e| return mapError(e);
    }

    const encoded = writer.write() catch |e| return mapError(e);
    out.* = .{ .data = encoded.ptr, .len = encoded.len };
    return .ok;
}

export fn zig_video_decode_gif_frame_v1(
    gif_bytes: ?[*]const u8,
    len: usize,
    frame_index: u32,
    out_image: ?*ImageRgb24C,
) Status {
    clearLastError();
    const src = gif_bytes orelse return .invalid_argument;
    const out = out_image orelse return .invalid_argument;
    if (len == 0) return .invalid_argument;

    var reader = video.GifReader.init(capiAllocator(), src[0..len]) catch |e| return mapError(e);
    defer reader.deinit();
    reader.readFrames() catch |e| return mapError(e);

    if (frame_index >= reader.frames.items.len) return .invalid_argument;
    const w: usize = reader.header.width;
    const h: usize = reader.header.height;
    if (w == 0 or h == 0) return .invalid_format;
    const canvas_len = std.math.mul(usize, std.math.mul(usize, w, h) catch return .invalid_format, 3) catch return .invalid_format;

    const canvas = capiAllocator().alloc(u8, canvas_len) catch |e| return mapError(e);
    errdefer capiAllocator().free(canvas);
    @memset(canvas, 0);

    for (0..frame_index + 1) |fi| {
        reader.renderFrameRgb24(fi, canvas) catch |e| return mapError(e);
    }

    out.* = .{
        .pixels = canvas.ptr,
        .byte_len = canvas.len,
        .width = reader.header.width,
        .height = reader.header.height,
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

export fn zig_video_encode_flac_i16_v1(
    samples: ?[*]const i16,
    sample_count: usize,
    sample_rate: u32,
    channels: u16,
    out_bytes: ?*BytesC,
) Status {
    clearLastError();
    const src = samples orelse return .invalid_argument;
    const out = out_bytes orelse return .invalid_argument;
    if (sample_count == 0 or sample_rate == 0 or channels == 0 or channels > 8) return .invalid_argument;
    if ((sample_count % channels) != 0) return .invalid_argument;

    var writer = video.FlacWriter.init(capiAllocator(), .{
        .sample_rate = sample_rate,
        .channels = @intCast(channels),
        .bits_per_sample = 16,
    }) catch |e| return mapError(e);
    defer writer.deinit();

    writer.writeSamplesI16(src[0..sample_count]) catch |e| return mapError(e);
    const encoded = writer.finalize() catch |e| return mapError(e);
    out.* = .{ .data = encoded.ptr, .len = encoded.len };
    return .ok;
}

export fn zig_video_decode_flac_i16_v1(
    flac_bytes: ?[*]const u8,
    len: usize,
    out_audio: ?*AudioI16C,
) Status {
    clearLastError();
    const src = flac_bytes orelse return .invalid_argument;
    const out = out_audio orelse return .invalid_argument;
    if (len == 0) return .invalid_argument;

    const alloc = capiAllocator();
    var reader = video.FlacReader.init(alloc, src[0..len]) catch |e| return mapError(e);
    defer reader.deinit();

    const si = reader.stream_info orelse return .invalid_format;
    const pcm_i32 = reader.decodeAllPcmI32(alloc) catch |e| return mapError(e);
    defer alloc.free(pcm_i32);

    const pcm_i16 = alloc.alloc(i16, pcm_i32.len) catch |e| return mapError(e);
    const shift_down: u5 = if (si.bits_per_sample > 16) @intCast(si.bits_per_sample - 16) else 0;
    const shift_up: u5 = if (si.bits_per_sample < 16) @intCast(16 - si.bits_per_sample) else 0;
    for (pcm_i32, 0..) |s, i| {
        const scaled: i32 = if (shift_down > 0) s >> shift_down else if (shift_up > 0) s << shift_up else s;
        pcm_i16[i] = @intCast(std.math.clamp(scaled, std.math.minInt(i16), std.math.maxInt(i16)));
    }

    out.* = .{
        .samples = if (pcm_i16.len > 0) pcm_i16.ptr else null,
        .sample_count = pcm_i16.len,
        .sample_rate = si.sample_rate,
        .channels = si.channels,
        .bits_per_sample = si.bits_per_sample,
    };
    return .ok;
}

export fn zig_video_audio_i16_free_v1(audio: ?*AudioI16C) void {
    const a = audio orelse return;
    if (a.samples) |p| {
        if (a.sample_count > 0) capiAllocator().free(p[0..a.sample_count]);
    }
    a.* = .{};
}

export fn zig_video_segment_cmaf_dir_v1(
    input: ?[*]const u8,
    input_len: usize,
    out_dir: ?[*:0]const u8,
    target_duration_ms: u32,
    out_summary: ?*CmafSummaryC,
) Status {
    clearLastError();
    const src = input orelse return .invalid_argument;
    const dir_z = out_dir orelse return .invalid_argument;
    const out = out_summary orelse return .invalid_argument;
    if (input_len == 0) return .invalid_argument;
    const dir = std.mem.span(dir_z);
    if (dir.len == 0) return .invalid_argument;

    const target_secs: f64 = if (target_duration_ms == 0)
        4.0
    else
        @as(f64, @floatFromInt(target_duration_ms)) / 1000.0;

    var pkg = video.segmentMemory(capiAllocator(), src[0..input_len], .{
        .target_duration_secs = target_secs,
    }) catch |e| return mapError(e);
    defer pkg.deinit();

    const summary = pkg.writeToDirWithIo(std.Io.Threaded.global_single_threaded.io(), dir) catch |e| return mapError(e);
    out.* = .{
        .total_bytes = summary.total_bytes,
        .duration_ms = @intFromFloat(@round(@max(0.0, summary.total_duration_secs * 1000.0))),
        .video_segments = summary.video_segments,
        .audio_segments = summary.audio_segments,
    };
    return .ok;
}

export fn zig_video_measure_loudness_i16_v1(
    samples: ?[*]const i16,
    sample_count: usize,
    sample_rate: u32,
    channels: u16,
    out_loudness: ?*LoudnessC,
) Status {
    clearLastError();
    const src = samples orelse return .invalid_argument;
    const out = out_loudness orelse return .invalid_argument;
    if (sample_count == 0 or sample_rate == 0 or channels == 0 or channels > 8) return .invalid_argument;
    if ((sample_count % channels) != 0) return .invalid_argument;

    var meter = video.LoudnessMeter.init(capiAllocator(), sample_rate, @intCast(channels)) catch |e| return mapError(e);
    defer meter.deinit();

    const ch: usize = channels;
    var chunk: [4096]f64 = undefined;
    const max_elems = (chunk.len / ch) * ch;
    var offset: usize = 0;
    while (offset < sample_count) {
        const take = @min(max_elems, sample_count - offset);
        for (0..take) |i| {
            chunk[i] = @as(f64, @floatFromInt(src[offset + i])) / 32768.0;
        }
        meter.process(chunk[0..take]) catch |e| return mapError(e);
        offset += take;
    }

    const res = meter.getResults();
    out.* = .{
        .integrated_lufs = res.integrated_lufs,
        .momentary_lufs = res.momentary_lufs,
        .short_term_lufs = res.short_term_lufs,
        .loudness_range = res.loudness_range,
        .true_peak_db = res.true_peak_db,
        .sample_peak_db = res.sample_peak_db,
    };
    return .ok;
}

export fn zig_video_encode_png_v1(
    pixels: ?[*]const u8,
    width: u32,
    height: u32,
    channels: u8,
    out_bytes: ?*BytesC,
) Status {
    clearLastError();
    const src = pixels orelse return .invalid_argument;
    const out = out_bytes orelse return .invalid_argument;
    if (width == 0 or height == 0 or width > 16384 or height > 16384) return .invalid_argument;
    if (channels != 1 and channels != 3 and channels != 4) return .invalid_argument;

    const total = std.math.mul(usize, std.math.mul(usize, width, height) catch return .invalid_argument, channels) catch return .invalid_argument;
    const encoded = switch (channels) {
        1 => video.encodePngGray8(capiAllocator(), src[0..total], width, height),
        3 => video.encodePngRgb24(capiAllocator(), src[0..total], width, height),
        4 => video.encodePngRgba32(capiAllocator(), src[0..total], width, height),
        else => unreachable,
    } catch |e| return mapError(e);

    out.* = .{ .data = encoded.ptr, .len = encoded.len };
    return .ok;
}

export fn zig_video_decode_png_v1(
    png_bytes: ?[*]const u8,
    len: usize,
    out_image: ?*ImageRgb24C,
) Status {
    clearLastError();
    const src = png_bytes orelse return .invalid_argument;
    const out = out_image orelse return .invalid_argument;
    if (len == 0) return .invalid_argument;

    const alloc = capiAllocator();
    var decoded = video.decodePng(alloc, src[0..len]) catch |e| return mapError(e);
    defer decoded.deinit();

    const rgb = decoded.toRgb24(alloc) catch |e| return mapError(e);
    out.* = .{
        .pixels = rgb.ptr,
        .byte_len = rgb.len,
        .width = decoded.width,
        .height = decoded.height,
    };
    return .ok;
}

export fn zig_video_apply_cube_lut_rgba_v1(
    cube_text: ?[*]const u8,
    cube_len: usize,
    rgba_inplace: ?[*]u8,
    width: u32,
    height: u32,
    use_tetrahedral: u8,
) Status {
    clearLastError();
    const cube = cube_text orelse return .invalid_argument;
    const rgba = rgba_inplace orelse return .invalid_argument;
    if (cube_len == 0 or width == 0 or height == 0 or width > 16384 or height > 16384) return .invalid_argument;
    const byte_len = std.math.mul(usize, std.math.mul(usize, width, height) catch return .invalid_argument, 4) catch return .invalid_argument;

    const parsed = video.parseCube(cube[0..cube_len], capiAllocator()) catch |e| return mapError(e);
    switch (parsed) {
        .lut_3d => |l| {
            var lut3d = l;
            defer lut3d.deinit();
            video.LutProcessor.apply3D_rgba_u8(&lut3d, rgba[0..byte_len], width, height, use_tetrahedral != 0);
            return .ok;
        },
        .lut_1d => |l| {
            var lut1d = l;
            defer lut1d.deinit();
            const px_count = @as(usize, width) * @as(usize, height);
            for (0..px_count) |i| {
                const off = i * 4;
                const graded = lut1d.apply(
                    @as(f32, @floatFromInt(rgba[off])) / 255.0,
                    @as(f32, @floatFromInt(rgba[off + 1])) / 255.0,
                    @as(f32, @floatFromInt(rgba[off + 2])) / 255.0,
                );
                rgba[off] = @intFromFloat(std.math.clamp(graded.r * 255.0, 0.0, 255.0));
                rgba[off + 1] = @intFromFloat(std.math.clamp(graded.g * 255.0, 0.0, 255.0));
                rgba[off + 2] = @intFromFloat(std.math.clamp(graded.b * 255.0, 0.0, 255.0));
            }
            return .ok;
        },
    }
}

export fn zig_video_extract_thumbnail_png_v1(
    input: ?[*]const u8,
    input_len: usize,
    max_width: u32,
    max_height: u32,
    grid_cols: u32,
    count: u32,
    out_png: ?*BytesC,
) Status {
    clearLastError();
    const src = input orelse return .invalid_argument;
    const out = out_png orelse return .invalid_argument;
    if (input_len == 0) return .invalid_argument;

    const alloc = capiAllocator();
    const eff_count: u32 = if (count > 0) count else if (grid_cols > 0) 4 else 1;
    var thumbs = video.extractThumbnailsFromMemory(alloc, src[0..input_len], eff_count, .{
        .format = .png,
        .max_width = if (max_width > 0) max_width else null,
        .max_height = if (max_height > 0) max_height else null,
    }) catch |e| return mapError(e);
    defer {
        for (thumbs.items) |*t| t.deinit();
        thumbs.deinit(alloc);
    }
    if (thumbs.items.len == 0) return .invalid_format;

    const encoded: []u8 = if (grid_cols > 0) blk: {
        var sheet = video.createSpriteSheet(thumbs.items, grid_cols, alloc) catch |e| return mapError(e);
        defer sheet.deinit();
        break :blk sheet.encode(.png, 90) catch |e| return mapError(e);
    } else thumbs.items[0].encode(.png, 90) catch |e| return mapError(e);

    out.* = .{ .data = encoded.ptr, .len = encoded.len };
    return .ok;
}

export fn zig_video_psnr_yuv420p_v1(
    reference: ?[*]const u8,
    distorted: ?[*]const u8,
    byte_len: usize,
    width: u32,
    height: u32,
    bit_depth: u8,
    out_psnr: ?*PsnrC,
) Status {
    clearLastError();
    const ref = reference orelse return .invalid_argument;
    const dist = distorted orelse return .invalid_argument;
    const out = out_psnr orelse return .invalid_argument;
    if (byte_len == 0 or width == 0 or height == 0) return .invalid_argument;
    const bd: u8 = if (bit_depth == 0) 8 else bit_depth;
    if (bd > 16) return .invalid_argument;

    const res = video.calculatePsnr(ref[0..byte_len], dist[0..byte_len], width, height, bd) catch |e| switch (e) {
        error.SizeMismatch, error.InvalidDimensions, error.InvalidBitDepth, error.InvalidFrameSize => {
            setLastError(@errorName(e));
            return .invalid_argument;
        },
    };
    out.* = .{
        .y = res.y,
        .u = res.u,
        .v = res.v,
        .average = res.average,
        .mse_y = res.mse_y,
        .mse_u = res.mse_u,
        .mse_v = res.mse_v,
    };
    return .ok;
}

export fn zig_video_ssim_yuv420p_v1(
    reference: ?[*]const u8,
    distorted: ?[*]const u8,
    byte_len: usize,
    width: u32,
    height: u32,
    out_ssim: ?*SsimC,
) Status {
    clearLastError();
    const ref = reference orelse return .invalid_argument;
    const dist = distorted orelse return .invalid_argument;
    const out = out_ssim orelse return .invalid_argument;
    if (byte_len == 0 or width == 0 or height == 0) return .invalid_argument;

    const res = video.calculateSsim(ref[0..byte_len], dist[0..byte_len], width, height, capiAllocator()) catch |e| switch (e) {
        error.SizeMismatch, error.InvalidDimensions, error.InvalidFrameSize => {
            setLastError(@errorName(e));
            return .invalid_argument;
        },
    };
    out.* = .{
        .y = res.y,
        .u = res.u,
        .v = res.v,
        .average = res.average,
    };
    return .ok;
}

export fn zig_video_detect_black_frame_v1(
    luma: ?[*]const u8,
    byte_len: usize,
    width: u32,
    height: u32,
    threshold: f32,
    black_ratio_threshold: f32,
    out_result: ?*BlackFrameC,
) Status {
    clearLastError();
    const data = luma orelse return .invalid_argument;
    const out = out_result orelse return .invalid_argument;
    if (width == 0 or height == 0) return .invalid_argument;
    const pixels = std.math.mul(usize, width, height) catch return .invalid_argument;
    if (byte_len < pixels) return .buffer_too_small;

    const res = video.detectBlackFrame(data[0..byte_len], width, height, .{
        .threshold = threshold,
        .picture_black_ratio_th = black_ratio_threshold,
    });
    out.* = .{
        .average_brightness = res.average_brightness,
        .black_pixel_ratio = res.black_pixel_ratio,
        .is_black = if (res.is_black) 1 else 0,
        .min_brightness = res.min_brightness,
        .max_brightness = res.max_brightness,
    };
    return .ok;
}

fn parseToneMapConfigC(
    transfer: u8,
    gamut: u8,
    op: u8,
    source_peak_nits: f32,
    target_peak_nits: f32,
) ?video.ToneMapConfig {
    const tr: video.HdrTransfer = switch (transfer) {
        0 => .pq,
        1 => .hlg,
        2 => .linear,
        else => return null,
    };
    const gm: video.ColorGamut = switch (gamut) {
        0 => .bt2020,
        1 => .dci_p3,
        2 => .bt709,
        else => return null,
    };
    const tmo: video.ToneMapOperator = switch (op) {
        0 => .bt2390,
        1 => .aces,
        2 => .hable,
        3 => .reinhard,
        4 => .mobius,
        else => return null,
    };
    return .{
        .transfer = tr,
        .source_gamut = gm,
        .operator = tmo,
        .source_peak_nits = if (source_peak_nits > 0.0) source_peak_nits else 1000.0,
        .target_peak_nits = if (target_peak_nits > 0.0) target_peak_nits else 100.0,
    };
}

export fn zig_video_tonemap_rgba8_v1(
    src_rgba: ?[*]const u8,
    dst_rgba: ?[*]u8,
    width: u32,
    height: u32,
    transfer: u8,
    gamut: u8,
    op: u8,
    source_peak_nits: f32,
    target_peak_nits: f32,
) Status {
    clearLastError();
    const src = src_rgba orelse return .invalid_argument;
    const dst = dst_rgba orelse return .invalid_argument;
    if (width == 0 or height == 0) return .invalid_argument;
    const pixels = std.math.mul(usize, width, height) catch return .invalid_argument;
    const byte_len = std.math.mul(usize, pixels, 4) catch return .invalid_argument;
    const cfg = parseToneMapConfigC(transfer, gamut, op, source_peak_nits, target_peak_nits) orelse return .invalid_argument;

    const tm = video.ToneMapper.init(cfg);
    tm.toneMapRgba8(src[0..byte_len], dst[0..byte_len], width, height) catch |e| return mapError(e);
    return .ok;
}

export fn zig_video_tonemap_rgba16_v1(
    src_rgba16: ?[*]const u16,
    dst_rgba8: ?[*]u8,
    width: u32,
    height: u32,
    transfer: u8,
    gamut: u8,
    op: u8,
    source_peak_nits: f32,
    target_peak_nits: f32,
) Status {
    clearLastError();
    const src = src_rgba16 orelse return .invalid_argument;
    const dst = dst_rgba8 orelse return .invalid_argument;
    if (width == 0 or height == 0) return .invalid_argument;
    const pixels = std.math.mul(usize, width, height) catch return .invalid_argument;
    const sample_len = std.math.mul(usize, pixels, 4) catch return .invalid_argument;
    const cfg = parseToneMapConfigC(transfer, gamut, op, source_peak_nits, target_peak_nits) orelse return .invalid_argument;

    const tm = video.ToneMapper.init(cfg);
    tm.toneMapRgba16(src[0..sample_len], dst[0..sample_len], width, height) catch |e| return mapError(e);
    return .ok;
}

test "C ABI version, format detection, probe, and YUV/RGBA round-trip" {
    const packed_version = zig_video_version_v1();
    try std.testing.expectEqual(video.VERSION.MAJOR, packed_version / 10_000);
    try std.testing.expectEqual(video.VERSION.MINOR, packed_version / 100 % 100);
    try std.testing.expectEqual(video.VERSION.PATCH, packed_version % 100);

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

    // Scale 2x2 RGBA -> 4x4 RGBA
    var scaled: [4 * 4 * 4]u8 = undefined;
    try std.testing.expectEqual(
        Status.ok,
        zig_video_scale_rgba_v1(&rgba_in, 2, 2, 4, 4, @backingInt(ScaleAlgoC.bilinear), &scaled, scaled.len),
    );
    try std.testing.expectEqual(@as(u8, 200), scaled[0]);
    try std.testing.expectEqual(@as(u8, 255), scaled[3]);
    try std.testing.expectEqual(
        Status.buffer_too_small,
        zig_video_scale_rgba_v1(&rgba_in, 2, 2, 4, 4, @backingInt(ScaleAlgoC.nearest), &scaled, 4),
    );
    try std.testing.expectEqual(
        Status.invalid_argument,
        zig_video_scale_rgba_v1(&rgba_in, 2, 2, 4, 4, 99, &scaled, scaled.len),
    );

    // Subtitle conversion SRT -> WebVTT
    const sample_srt = "1\n00:00:01,000 --> 00:00:02,000\nHello C ABI\n";
    var vtt_bytes: BytesC = .{};
    try std.testing.expectEqual(
        Status.ok,
        zig_video_convert_subtitles_v1(sample_srt.ptr, sample_srt.len, @backingInt(SubtitleFormatC.vtt), &vtt_bytes),
    );
    defer zig_video_bytes_free_v1(&vtt_bytes);
    try std.testing.expect(vtt_bytes.data != null and vtt_bytes.len > 0);
    const vtt_slice = vtt_bytes.data.?[0..vtt_bytes.len];
    try std.testing.expect(std.mem.startsWith(u8, vtt_slice, "WEBVTT"));
    try std.testing.expect(std.mem.indexOf(u8, vtt_slice, "Hello C ABI") != null);

    // GIF encode + decode via C ABI
    const gif_frames = [_]u8{
        200, 50,  50, 200, 50,  50, 200, 50,  50, 200, 50,  50,
        50,  200, 50, 50,  200, 50, 50,  200, 50, 50,  200, 50,
    };
    var gif_bytes: BytesC = .{};
    try std.testing.expectEqual(Status.ok, zig_video_encode_gif_v1(&gif_frames, 2, 2, 2, 10, &gif_bytes));
    defer zig_video_bytes_free_v1(&gif_bytes);
    try std.testing.expect(gif_bytes.data != null and gif_bytes.len > 13);

    var decoded_gif: ImageRgb24C = .{};
    try std.testing.expectEqual(Status.ok, zig_video_decode_gif_frame_v1(gif_bytes.data, gif_bytes.len, 1, &decoded_gif));
    defer zig_video_image_free_v1(&decoded_gif);
    try std.testing.expectEqual(@as(u32, 2), decoded_gif.width);
    try std.testing.expectEqual(@as(u32, 2), decoded_gif.height);
    try std.testing.expectEqual(@as(usize, 12), decoded_gif.byte_len);

    // Remux WebM -> WebM via C ABI
    var wm = video.WebmMuxer.init(std.testing.allocator, .webm);
    defer wm.deinit();
    const vt = try wm.addVideoTrack(.{ .codec_id = video.WebmCodecId.V_VP9, .width = 160, .height = 90 });
    try wm.writePacket(vt, 0, &.{ 0x82, 0x49, 0x83, 0x42 }, true);
    const wm_in = try wm.finalize();
    defer std.testing.allocator.free(wm_in);

    var remux_out: BytesC = .{};
    try std.testing.expectEqual(Status.ok, zig_video_remux_v1(wm_in.ptr, wm_in.len, 3, &remux_out));
    defer zig_video_bytes_free_v1(&remux_out);
    try std.testing.expect(remux_out.data != null and remux_out.len > 0);
    try std.testing.expectEqual(@as(u32, 3), zig_video_detect_format_v1(remux_out.data, remux_out.len));

    // FLAC encode + decode lossless round-trip via C ABI
    var pcm_in: [256]i16 = undefined;
    for (0..128) |i| {
        const v: i16 = @intCast(@as(i32, @intCast(i * 150)) - 9000);
        pcm_in[i * 2] = v;
        pcm_in[i * 2 + 1] = -v;
    }
    var flac_out: BytesC = .{};
    try std.testing.expectEqual(Status.ok, zig_video_encode_flac_i16_v1(&pcm_in, pcm_in.len, 48000, 2, &flac_out));
    defer zig_video_bytes_free_v1(&flac_out);
    try std.testing.expect(flac_out.data != null and flac_out.len > 42);

    var dec_audio: AudioI16C = .{};
    try std.testing.expectEqual(Status.ok, zig_video_decode_flac_i16_v1(flac_out.data, flac_out.len, &dec_audio));
    defer zig_video_audio_i16_free_v1(&dec_audio);
    try std.testing.expectEqual(@as(u32, 48000), dec_audio.sample_rate);
    try std.testing.expectEqual(@as(u16, 2), dec_audio.channels);
    try std.testing.expectEqual(@as(usize, 256), dec_audio.sample_count);
    try std.testing.expectEqualSlices(i16, &pcm_in, dec_audio.samples.?[0..dec_audio.sample_count]);

    // CMAF segmentation to directory via C ABI
    var mp4_mux = video.Mp4Muxer.init(std.testing.allocator);
    defer mp4_mux.deinit();
    const sps = [_]u8{ 0x67, 0x42, 0x00, 0x1E, 0x9A, 0x74, 0x05, 0x01, 0xED, 0x80 };
    const pps = [_]u8{ 0x68, 0xCE, 0x3C, 0x80 };
    const avcc = [_]u8{ 1, 0x42, 0x00, 0x1E, 0xFF, 0xE1, 0x00, @intCast(sps.len) } ++ sps ++ [_]u8{ 1, 0x00, @intCast(pps.len) } ++ pps;
    const vt_id = try mp4_mux.addVideoTrack(.{ .width = 320, .height = 180, .codec = .h264, .timescale = 90000, .codec_config = &avcc });
    for (0..10) |fi| {
        const pkt = [_]u8{ 0, 0, 0, 4, if (fi == 0 or fi == 5) 0x65 else 0x41, 0x88, @intCast(fi), 0x11 };
        try mp4_mux.writeSample(vt_id, .{ .data = &pkt, .duration = 9000, .pts = @intCast(fi * 9000), .dts = @intCast(fi * 9000), .is_keyframe = (fi == 0 or fi == 5), .composition_offset = 0 });
    }
    const mp4_in = try mp4_mux.finalize();
    defer std.testing.allocator.free(mp4_in);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root_dir = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(root_dir);
    const seg_dir_z = try std.fmt.allocPrintSentinel(std.testing.allocator, "{s}/cmaf", .{root_dir}, 0);
    defer std.testing.allocator.free(seg_dir_z);

    var summary: CmafSummaryC = .{};
    try std.testing.expectEqual(Status.ok, zig_video_segment_cmaf_dir_v1(mp4_in.ptr, mp4_in.len, seg_dir_z.ptr, 500, &summary));
    try std.testing.expectEqual(@as(u32, 2), summary.video_segments);
    try std.testing.expect(summary.total_bytes > 200);

    // ITU-R BS.1770 loudness metering via C ABI (0.5s 1kHz stereo sine)
    const n_frames: usize = 24_000;
    const sine_pcm = try std.testing.allocator.alloc(i16, n_frames * 2);
    defer std.testing.allocator.free(sine_pcm);
    for (0..n_frames) |i| {
        const t = @as(f64, @floatFromInt(i)) / 48_000.0;
        const v: i16 = @intFromFloat(@round(@sin(t * 1000.0 * 2.0 * std.math.pi) * 16000.0));
        sine_pcm[i * 2] = v;
        sine_pcm[i * 2 + 1] = v;
    }
    var loudness: LoudnessC = .{};
    try std.testing.expectEqual(Status.ok, zig_video_measure_loudness_i16_v1(sine_pcm.ptr, sine_pcm.len, 48_000, 2, &loudness));
    try std.testing.expect(loudness.integrated_lufs > -20.0 and loudness.integrated_lufs < -2.0);
    try std.testing.expect(loudness.sample_peak_db > -7.0 and loudness.sample_peak_db < -5.5);

    // PNG encode + decode round-trip via C ABI
    const png_rgb_in = [_]u8{
        255, 10, 20,  30,  240, 40,
        50,  60, 230, 120, 130, 140,
    };
    var png_out: BytesC = .{};
    try std.testing.expectEqual(Status.ok, zig_video_encode_png_v1(&png_rgb_in, 2, 2, 3, &png_out));
    defer zig_video_bytes_free_v1(&png_out);
    try std.testing.expect(png_out.data != null and png_out.len > 30);

    var png_dec: ImageRgb24C = .{};
    try std.testing.expectEqual(Status.ok, zig_video_decode_png_v1(png_out.data, png_out.len, &png_dec));
    defer zig_video_image_free_v1(&png_dec);
    try std.testing.expectEqual(@as(u32, 2), png_dec.width);
    try std.testing.expectEqual(@as(u32, 2), png_dec.height);
    try std.testing.expectEqualSlices(u8, &png_rgb_in, png_dec.pixels.?[0..png_dec.byte_len]);

    // 3D .cube LUT tetrahedral grading on RGBA via C ABI
    const cube_lut =
        \\LUT_3D_SIZE 2
        \\0.0 0.0 0.0
        \\1.0 0.0 0.0
        \\0.0 1.0 0.0
        \\1.0 1.0 0.0
        \\0.0 0.0 1.0
        \\1.0 0.0 1.0
        \\0.0 1.0 1.0
        \\1.0 1.0 1.0
        \\
    ;
    var lut_rgba = [_]u8{ 80, 140, 200, 222, 200, 60, 110, 155 };
    try std.testing.expectEqual(Status.ok, zig_video_apply_cube_lut_rgba_v1(cube_lut.ptr, cube_lut.len, &lut_rgba, 2, 1, 1));
    try std.testing.expect(@abs(@as(i32, lut_rgba[0]) - 80) <= 1);
    try std.testing.expectEqual(@as(u8, 222), lut_rgba[3]);

    // Video thumbnail sprite-sheet PNG extraction from GIF via C ABI
    var thumb_png: BytesC = .{};
    try std.testing.expectEqual(Status.ok, zig_video_extract_thumbnail_png_v1(gif_bytes.data, gif_bytes.len, 0, 0, 2, 2, &thumb_png));
    defer zig_video_bytes_free_v1(&thumb_png);
    try std.testing.expect(thumb_png.data != null and thumb_png.len > 30);
    try std.testing.expect(video.isPng(thumb_png.data.?[0..thumb_png.len]));

    // PSNR, SSIM, and black-frame analysis via C ABI
    var yuv_ref: [16 * 16 * 3 / 2]u8 = @splat(100);
    var yuv_dist: [16 * 16 * 3 / 2]u8 = @splat(110);
    var psnr_res: PsnrC = .{};
    try std.testing.expectEqual(Status.ok, zig_video_psnr_yuv420p_v1(&yuv_ref, &yuv_dist, yuv_ref.len, 16, 16, 8, &psnr_res));
    try std.testing.expectApproxEqAbs(@as(f64, 100.0), psnr_res.mse_y, 1e-6);
    try std.testing.expect(psnr_res.y > 25.0 and psnr_res.y < 30.0);

    var ssim_res: SsimC = .{};
    try std.testing.expectEqual(Status.ok, zig_video_ssim_yuv420p_v1(&yuv_ref, &yuv_ref, yuv_ref.len, 16, 16, &ssim_res));
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), ssim_res.average, 1e-6);

    var black_y: [16 * 16]u8 = @splat(12);
    var bf_res: BlackFrameC = .{};
    try std.testing.expectEqual(Status.ok, zig_video_detect_black_frame_v1(&black_y, black_y.len, 16, 16, 32.0, 0.98, &bf_res));
    try std.testing.expectEqual(@as(u8, 1), bf_res.is_black);
    try std.testing.expectEqual(@as(u8, 12), bf_res.min_brightness);
    try std.testing.expectEqual(@as(u8, 12), bf_res.max_brightness);

    // HDR-to-SDR tone mapping (RGBA8 and RGBA16) via C ABI
    const hdr_rgba8 = [_]u8{ 192, 192, 192, 210, 128, 128, 128, 180 };
    var sdr_rgba8: [8]u8 = undefined;
    try std.testing.expectEqual(
        Status.ok,
        zig_video_tonemap_rgba8_v1(&hdr_rgba8, &sdr_rgba8, 2, 1, 0, 0, 0, 1000.0, 100.0),
    );
    try std.testing.expect(sdr_rgba8[0] > sdr_rgba8[4]);
    try std.testing.expectEqual(@as(u8, 210), sdr_rgba8[3]);
    try std.testing.expectEqual(@as(u8, 180), sdr_rgba8[7]);
    try std.testing.expectEqual(
        Status.invalid_argument,
        zig_video_tonemap_rgba8_v1(&hdr_rgba8, &sdr_rgba8, 2, 1, 9, 0, 0, 1000.0, 100.0),
    );

    const hdr_rgba16 = [_]u16{ 49270, 49270, 49270, 65535, 33000, 20000, 10000, 32768 };
    var sdr_from16: [8]u8 = undefined;
    try std.testing.expectEqual(
        Status.ok,
        zig_video_tonemap_rgba16_v1(&hdr_rgba16, &sdr_from16, 2, 1, 0, 0, 1, 1000.0, 100.0),
    );
    try std.testing.expect(sdr_from16[0] >= 240);
    try std.testing.expectEqual(@as(u8, 255), sdr_from16[3]);
    try std.testing.expect(sdr_from16[4] > sdr_from16[5] and sdr_from16[5] > sdr_from16[6]);
    try std.testing.expectEqual(@as(u8, 128), sdr_from16[7]);
}

test "C ABI SIMD YUV420p <-> RGBA matches scalar reference bit-exact on odd dimensions" {
    const w: usize = 19; // 2x8 SIMD + 3-pixel scalar tail
    const h: usize = 5; // 2x2 SIMD pairs + 1 odd row tail
    const uv_w = (w + 1) / 2;
    const uv_h = (h + 1) / 2;

    var rgba_in: [w * h * 4]u8 = undefined;
    for (0..w * h) |i| {
        rgba_in[i * 4] = @truncate(i * 29 + 11);
        rgba_in[i * 4 + 1] = @truncate(i * 53 + 37);
        rgba_in[i * 4 + 2] = @truncate(239 -% @as(u8, @truncate(i * 41)));
        rgba_in[i * 4 + 3] = 200;
    }

    var y_out: [w * h]u8 = undefined;
    var u_out: [uv_w * uv_h]u8 = undefined;
    var v_out: [uv_w * uv_h]u8 = undefined;
    try std.testing.expectEqual(Status.ok, zig_video_rgba_to_yuv420p_v1(&rgba_in, w, h, &y_out, &u_out, &v_out));

    // Verify Y bit-exact
    for (0..h) |row| {
        for (0..w) |col| {
            const idx = (row * w + col) * 4;
            const exp_y: u8 = @intCast(std.math.clamp(((66 * @as(i32, rgba_in[idx]) + 129 * @as(i32, rgba_in[idx + 1]) + 25 * @as(i32, rgba_in[idx + 2]) + 128) >> 8) + 16, 0, 255));
            try std.testing.expectEqual(exp_y, y_out[row * w + col]);
        }
    }
    // Verify U, V bit-exact
    var row: usize = 0;
    while (row < h) : (row += 2) {
        const row2 = @min(row + 1, h - 1);
        var col: usize = 0;
        while (col < w) : (col += 2) {
            const col2 = @min(col + 1, w - 1);
            var r_sum: i32 = 0;
            var g_sum: i32 = 0;
            var b_sum: i32 = 0;
            for ([4][2]usize{ .{ row, col }, .{ row, col2 }, .{ row2, col }, .{ row2, col2 } }) |pt| {
                const idx = (pt[0] * w + pt[1]) * 4;
                r_sum += rgba_in[idx];
                g_sum += rgba_in[idx + 1];
                b_sum += rgba_in[idx + 2];
            }
            const r = @divTrunc(r_sum + 2, 4);
            const g = @divTrunc(g_sum + 2, 4);
            const b = @divTrunc(b_sum + 2, 4);
            const exp_u: u8 = @intCast(std.math.clamp(((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128, 0, 255));
            const exp_v: u8 = @intCast(std.math.clamp(((112 * r - 94 * g - 18 * b + 128) >> 8) + 128, 0, 255));
            const uv_idx = (row >> 1) * uv_w + (col >> 1);
            try std.testing.expectEqual(exp_u, u_out[uv_idx]);
            try std.testing.expectEqual(exp_v, v_out[uv_idx]);
        }
    }

    // Verify decode YUV420p -> RGBA bit-exact
    var rgba_out: [w * h * 4]u8 = undefined;
    try std.testing.expectEqual(Status.ok, zig_video_yuv420p_to_rgba_v1(&y_out, &u_out, &v_out, w, h, &rgba_out, rgba_out.len));
    for (0..h) |r_i| {
        for (0..w) |c_i| {
            const c = @as(i32, y_out[r_i * w + c_i]) - 16;
            const uv_idx = (r_i >> 1) * uv_w + (c_i >> 1);
            const u_v: i32 = @as(i32, u_out[uv_idx]) - 128;
            const v_v: i32 = @as(i32, v_out[uv_idx]) - 128;
            const d = (r_i * w + c_i) * 4;
            try std.testing.expectEqual(@as(u8, @intCast(std.math.clamp((298 * c + 409 * v_v + 128) >> 8, 0, 255))), rgba_out[d]);
            try std.testing.expectEqual(@as(u8, @intCast(std.math.clamp((298 * c - 100 * u_v - 208 * v_v + 128) >> 8, 0, 255))), rgba_out[d + 1]);
            try std.testing.expectEqual(@as(u8, @intCast(std.math.clamp((298 * c + 516 * u_v + 128) >> 8, 0, 255))), rgba_out[d + 2]);
            try std.testing.expectEqual(@as(u8, 255), rgba_out[d + 3]);
        }
    }
}
