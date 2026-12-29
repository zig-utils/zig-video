// Pure-Zig RFC 2083 PNG Encoder & Decoder with self-contained RFC 1950/1951 Zlib/DEFLATE.
// Zero external dependencies; portable across Zig 0.17.1+ and fuzz-hardened.

const std = @import("std");
const Allocator = std.mem.Allocator;
const err = @import("../core/error.zig");

const VideoError = err.VideoError;

pub const PNG_SIGNATURE = [8]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A };

pub const ColorType = enum(u8) {
    grayscale = 0,
    rgb = 2,
    indexed = 3,
    grayscale_alpha = 4,
    rgba = 6,
};

pub const DecodedPng = struct {
    width: u32,
    height: u32,
    color_type: ColorType,
    channels: u8, // 1=gray, 2=gray+alpha, 3=rgb24, 4=rgba32
    pixels: []u8,
    allocator: Allocator,

    pub fn deinit(self: *DecodedPng) void {
        self.allocator.free(self.pixels);
    }

    /// Convert decoded pixels to tightly packed RGB24 (`width * height * 3` bytes).
    pub fn toRgb24(self: *const DecodedPng, allocator: Allocator) ![]u8 {
        const px_count = std.math.mul(usize, self.width, self.height) catch return VideoError.InvalidDimensions;
        const out_len = std.math.mul(usize, px_count, 3) catch return VideoError.InvalidDimensions;
        const out = try allocator.alloc(u8, out_len);
        switch (self.channels) {
            3 => @memcpy(out, self.pixels[0..out_len]),
            4 => {
                for (0..px_count) |i| {
                    out[i * 3] = self.pixels[i * 4];
                    out[i * 3 + 1] = self.pixels[i * 4 + 1];
                    out[i * 3 + 2] = self.pixels[i * 4 + 2];
                }
            },
            1 => {
                for (0..px_count) |i| {
                    const g = self.pixels[i];
                    out[i * 3] = g;
                    out[i * 3 + 1] = g;
                    out[i * 3 + 2] = g;
                }
            },
            2 => {
                for (0..px_count) |i| {
                    const g = self.pixels[i * 2];
                    out[i * 3] = g;
                    out[i * 3 + 1] = g;
                    out[i * 3 + 2] = g;
                }
            },
            else => {
                allocator.free(out);
                return VideoError.UnsupportedPixelFormat;
            },
        }
        return out;
    }

    /// Convert decoded pixels to tightly packed RGBA32 (`width * height * 4` bytes).
    pub fn toRgba32(self: *const DecodedPng, allocator: Allocator) ![]u8 {
        const px_count = std.math.mul(usize, self.width, self.height) catch return VideoError.InvalidDimensions;
        const out_len = std.math.mul(usize, px_count, 4) catch return VideoError.InvalidDimensions;
        const out = try allocator.alloc(u8, out_len);
        switch (self.channels) {
            4 => @memcpy(out, self.pixels[0..out_len]),
            3 => {
                for (0..px_count) |i| {
                    out[i * 4] = self.pixels[i * 3];
                    out[i * 4 + 1] = self.pixels[i * 3 + 1];
                    out[i * 4 + 2] = self.pixels[i * 3 + 2];
                    out[i * 4 + 3] = 255;
                }
            },
            1 => {
                for (0..px_count) |i| {
                    const g = self.pixels[i];
                    out[i * 4] = g;
                    out[i * 4 + 1] = g;
                    out[i * 4 + 2] = g;
                    out[i * 4 + 3] = 255;
                }
            },
            2 => {
                for (0..px_count) |i| {
                    const g = self.pixels[i * 2];
                    out[i * 4] = g;
                    out[i * 4 + 1] = g;
                    out[i * 4 + 2] = g;
                    out[i * 4 + 3] = self.pixels[i * 2 + 1];
                }
            },
            else => {
                allocator.free(out);
                return VideoError.UnsupportedPixelFormat;
            },
        }
        return out;
    }
};

pub fn isPng(data: []const u8) bool {
    return data.len >= 8 and std.mem.eql(u8, data[0..8], &PNG_SIGNATURE);
}

// ============================================================================
// CRC-32 (IEEE 802.3 / PNG) & Adler-32 (RFC 1950)
// ============================================================================

const crc32_table = blk: {
    @setEvalBranchQuota(10000);
    var table: [256]u32 = undefined;
    for (0..256) |i| {
        var c: u32 = @intCast(i);
        for (0..8) |_| {
            c = if ((c & 1) != 0) (c >> 1) ^ 0xEDB88320 else c >> 1;
        }
        table[i] = c;
    }
    break :blk table;
};

fn crc32Update(crc_in: u32, data: []const u8) u32 {
    var c = crc_in;
    for (data) |b| {
        c = crc32_table[(c ^ b) & 0xFF] ^ (c >> 8);
    }
    return c;
}

pub fn crc32(data: []const u8) u32 {
    return crc32Update(0xFFFFFFFF, data) ^ 0xFFFFFFFF;
}

pub fn adler32(data: []const u8) u32 {
    const MOD_ADLER: u32 = 65521;
    // Standard zlib NMAX: largest n such that 255*n*(n+1)/2 + (n+1)*(65520) <= 2^32 - 1.
    const NMAX: usize = 5552;
    var s1: u32 = 1;
    var s2: u32 = 0;
    var i: usize = 0;
    while (i < data.len) {
        const end = @min(data.len, i + NMAX);
        for (data[i..end]) |b| {
            s1 += b;
            s2 += s1;
        }
        s1 %= MOD_ADLER;
        s2 %= MOD_ADLER;
        i = end;
    }
    return (s2 << 16) | s1;
}

// ============================================================================
// RFC 1951 DEFLATE / INFLATE Tables & Bit Streams
// ============================================================================

const len_base = [_]u16{
    3,  4,  5,  6,  7,  8,  9,  10,  11,  13,  15,  17,  19,  23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
};
const len_extra = [_]u4{
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
};
const dist_base = [_]u16{
    1,    2,    3,    4,    5,    7,    9,    13,    17,    25,
    33,   49,   65,   97,   129,  193,  257,  385,   513,   769,
    1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
};
const dist_extra = [_]u4{
    0, 0, 0,  0,  1,  1,  2,  2,  3,  3,
    4, 4, 5,  5,  6,  6,  7,  7,  8,  8,
    9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
};
const cl_order = [_]u8{ 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };

const FixedCode = struct { code: u16, bits: u5 };

const fixed_litlen_table: [288]FixedCode = blk: {
    @setEvalBranchQuota(10000);
    var t: [288]FixedCode = undefined;
    for (0..288) |sym| {
        const raw_code: u16 = if (sym <= 143)
            @intCast(0x30 + sym)
        else if (sym <= 255)
            @intCast(0x190 + (sym - 144))
        else if (sym <= 279)
            @intCast(sym - 256)
        else
            @intCast(0xC0 + (sym - 280));
        const bits: u5 = if (sym <= 143) 8 else if (sym <= 255) 9 else if (sym <= 279) 7 else 8;
        var rev: u16 = 0;
        var v = raw_code;
        var b: u5 = 0;
        while (b < bits) : (b += 1) {
            rev = (rev << 1) | (v & 1);
            v >>= 1;
        }
        t[sym] = .{ .code = rev, .bits = bits };
    }
    break :blk t;
};

const rev5_table: [32]u8 = blk: {
    var t: [32]u8 = undefined;
    for (0..32) |i| {
        var rev: u8 = 0;
        var v: u8 = @intCast(i);
        for (0..5) |_| {
            rev = (rev << 1) | (v & 1);
            v >>= 1;
        }
        t[i] = rev;
    }
    break :blk t;
};

const LsbBitWriter = struct {
    allocator: Allocator,
    bytes: std.ArrayList(u8) = .empty,
    acc: u32 = 0,
    nbits: u5 = 0,

    fn deinit(self: *LsbBitWriter) void {
        self.bytes.deinit(self.allocator);
    }

    fn writeBits(self: *LsbBitWriter, val: u32, count: u5) !void {
        if (count == 0) return;
        self.acc |= (val << self.nbits);
        self.nbits += count;
        while (self.nbits >= 8) {
            try self.bytes.append(self.allocator, @truncate(self.acc));
            self.acc >>= 8;
            self.nbits -= 8;
        }
    }

    fn writeFixedLitLen(self: *LsbBitWriter, sym: u16) !void {
        const entry = fixed_litlen_table[sym];
        try self.writeBits(entry.code, entry.bits);
    }

    fn writeFixedDist(self: *LsbBitWriter, d_idx: usize) !void {
        try self.writeBits(rev5_table[d_idx], 5);
    }

    fn flush(self: *LsbBitWriter) !void {
        if (self.nbits > 0) {
            try self.bytes.append(self.allocator, @truncate(self.acc));
            self.acc = 0;
            self.nbits = 0;
        }
    }
};

fn writeStoredZlib(allocator: Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, &.{ 0x78, 0x01 });
    var offset: usize = 0;
    while (true) {
        const take: usize = @min(65535, raw.len - offset);
        const is_final = (offset + take >= raw.len);
        try out.append(allocator, if (is_final) 0x01 else 0x00);
        const len_u16: u16 = @intCast(take);
        const nlen_u16: u16 = ~len_u16;
        var hdr: [4]u8 = undefined;
        std.mem.writeInt(u16, hdr[0..2], len_u16, .little);
        std.mem.writeInt(u16, hdr[2..4], nlen_u16, .little);
        try out.appendSlice(allocator, &hdr);
        if (take > 0) try out.appendSlice(allocator, raw[offset .. offset + take]);
        offset += take;
        if (is_final) break;
    }

    var a32: [4]u8 = undefined;
    std.mem.writeInt(u32, &a32, adler32(raw), .big);
    try out.appendSlice(allocator, &a32);
    return out.toOwnedSlice(allocator);
}

fn lz77Hash(raw: []const u8, pos: usize) usize {
    return ((@as(usize, raw[pos]) << 8) ^ (@as(usize, raw[pos + 1]) << 4) ^ @as(usize, raw[pos + 2])) & 4095;
}

const LzMatch = struct { len: usize, dist: usize };

fn findBestMatch(raw: []const u8, pos: usize, head: []const i32, prev: []const i32) LzMatch {
    const WINDOW_SIZE: usize = 32768;
    const WINDOW_MASK: usize = WINDOW_SIZE - 1;
    const MAX_CHAIN: usize = 16;

    if (pos + 3 > raw.len) return .{ .len = 0, .dist = 0 };
    const max_l = @min(@as(usize, 258), raw.len - pos);
    var best_len: usize = 2;
    var best_dist: usize = 0;

    var cur = head[lz77Hash(raw, pos)];
    var steps: usize = 0;
    while (cur >= 0 and steps < MAX_CHAIN) : (steps += 1) {
        const cand: usize = @intCast(cur);
        const dist = pos - cand;
        if (dist == 0 or dist > WINDOW_SIZE) break;

        if (raw[cand + best_len] == raw[pos + best_len] and raw[cand] == raw[pos]) {
            var l: usize = 0;
            while (l < max_l and raw[cand + l] == raw[pos + l]) : (l += 1) {}
            if (l > best_len) {
                best_len = l;
                best_dist = dist;
                if (best_len == max_l) break;
            }
        }
        cur = prev[cand & WINDOW_MASK];
    }

    return if (best_len >= 3) .{ .len = best_len, .dist = best_dist } else .{ .len = 0, .dist = 0 };
}

/// Compress raw bytes into an RFC 1950 zlib stream using 32K hash-chain LZ77
/// with 1-step lazy matching + Fixed Huffman (falling back to stored blocks).
pub fn deflateZlib(allocator: Allocator, raw: []const u8) ![]u8 {
    if (raw.len < 16) return writeStoredZlib(allocator, raw);

    var bw = LsbBitWriter{ .allocator = allocator };
    defer bw.deinit();

    try bw.bytes.ensureTotalCapacity(allocator, @min(raw.len, 65536));
    try bw.bytes.appendSlice(allocator, &.{ 0x78, 0x01 });
    // Single final Fixed-Huffman block: BFINAL=1, BTYPE=01
    try bw.writeBits(1, 1);
    try bw.writeBits(1, 2);

    const HASH_SIZE: usize = 4096;
    const WINDOW_SIZE: usize = 32768;
    const WINDOW_MASK: usize = WINDOW_SIZE - 1;
    var head = try allocator.alloc(i32, HASH_SIZE);
    defer allocator.free(head);
    var prev = try allocator.alloc(i32, WINDOW_SIZE);
    defer allocator.free(prev);
    @memset(head, -1);
    @memset(prev, -1);

    var pos: usize = 0;
    while (pos < raw.len) {
        var match = findBestMatch(raw, pos, head, prev);

        if (pos + 3 <= raw.len) {
            const h = lz77Hash(raw, pos);
            prev[pos & WINDOW_MASK] = head[h];
            head[h] = @intCast(pos);
        }

        // 1-step lazy matching: defer short match if next byte starts a strictly longer match.
        if (match.len >= 3 and match.len < 32 and pos + 4 <= raw.len) {
            const next_match = findBestMatch(raw, pos + 1, head, prev);
            if (next_match.len > match.len + 1) {
                try bw.writeFixedLitLen(raw[pos]);
                pos += 1;
                const h1 = lz77Hash(raw, pos);
                prev[pos & WINDOW_MASK] = head[h1];
                head[h1] = @intCast(pos);
                match = next_match;
            }
        }

        if (match.len >= 3) {
            var l_idx: usize = 0;
            while (l_idx + 1 < len_base.len and len_base[l_idx + 1] <= match.len) : (l_idx += 1) {}
            try bw.writeFixedLitLen(@intCast(257 + l_idx));
            if (len_extra[l_idx] > 0) {
                try bw.writeBits(@intCast(match.len - len_base[l_idx]), len_extra[l_idx]);
            }

            var d_idx: usize = 0;
            while (d_idx + 1 < dist_base.len and dist_base[d_idx + 1] <= match.dist) : (d_idx += 1) {}
            try bw.writeFixedDist(d_idx);
            if (dist_extra[d_idx] > 0) {
                try bw.writeBits(@intCast(match.dist - dist_base[d_idx]), dist_extra[d_idx]);
            }

            const end_pos = pos + match.len;
            var k = pos + 1;
            while (k < end_pos and k + 3 <= raw.len) : (k += 1) {
                const hk = lz77Hash(raw, k);
                prev[k & WINDOW_MASK] = head[hk];
                head[hk] = @intCast(k);
            }
            pos = end_pos;
        } else {
            try bw.writeFixedLitLen(raw[pos]);
            pos += 1;
        }
    }

    // End of block (256)
    try bw.writeFixedLitLen(256);
    try bw.flush();

    var a32: [4]u8 = undefined;
    std.mem.writeInt(u32, &a32, adler32(raw), .big);
    try bw.bytes.appendSlice(allocator, &a32);

    // Fallback to stored zlib blocks if incompressible
    const stored_est = raw.len + 6 + ((raw.len / 65535) + 1) * 5;
    if (bw.bytes.items.len > stored_est) {
        return writeStoredZlib(allocator, raw);
    }
    return bw.bytes.toOwnedSlice(allocator);
}

const LsbBitReader = struct {
    data: []const u8,
    byte_pos: usize = 0,
    acc: u32 = 0,
    nbits: u5 = 0,

    fn ensureBits(self: *LsbBitReader, need: u5) !void {
        while (self.nbits < need) {
            if (self.byte_pos >= self.data.len) return VideoError.TruncatedData;
            self.acc |= @as(u32, self.data[self.byte_pos]) << self.nbits;
            self.byte_pos += 1;
            self.nbits += 8;
        }
    }

    fn readBits(self: *LsbBitReader, count: u5) !u32 {
        if (count == 0) return 0;
        try self.ensureBits(count);
        const mask: u32 = (@as(u32, 1) << count) - 1;
        const val = self.acc & mask;
        self.acc >>= count;
        self.nbits -= count;
        return val;
    }

    fn alignByte(self: *LsbBitReader) void {
        const drop: u5 = self.nbits & 7;
        self.acc >>= drop;
        self.nbits -= drop;
    }

    fn readAlignedByte(self: *LsbBitReader) !u8 {
        if (self.nbits >= 8) {
            const b: u8 = @truncate(self.acc);
            self.acc >>= 8;
            self.nbits -= 8;
            return b;
        }
        if (self.byte_pos >= self.data.len) return VideoError.TruncatedData;
        const b = self.data[self.byte_pos];
        self.byte_pos += 1;
        return b;
    }
};

const HuffTable = struct {
    counts: [16]u16 = @splat(0),
    symbols: [288]u16 = @splat(0),

    fn build(lengths: []const u8) !HuffTable {
        var t = HuffTable{};
        for (lengths) |len| {
            if (len > 15) return VideoError.CorruptFrame;
            t.counts[len] += 1;
        }
        if (t.counts[0] == lengths.len) return t;

        var left: i32 = 1;
        for (1..16) |bits| {
            left = (left << 1) - @as(i32, t.counts[bits]);
            if (left < 0) return VideoError.CorruptFrame;
        }

        var offsets: [16]u16 = @splat(0);
        for (1..15) |bits| {
            offsets[bits + 1] = offsets[bits] + t.counts[bits];
        }
        for (lengths, 0..) |len, sym| {
            if (len != 0) {
                const idx = offsets[len];
                if (idx >= t.symbols.len) return VideoError.CorruptFrame;
                t.symbols[idx] = @intCast(sym);
                offsets[len] += 1;
            }
        }
        return t;
    }

    fn decode(self: *const HuffTable, br: *LsbBitReader) !u16 {
        var code: i32 = 0;
        var first: i32 = 0;
        var index: usize = 0;
        for (1..16) |len| {
            code |= @as(i32, @intCast(try br.readBits(1)));
            const count: i32 = self.counts[len];
            if (code - count < first) {
                const sym_idx = index + @as(usize, @intCast(code - first));
                if (sym_idx >= self.symbols.len) return VideoError.CorruptFrame;
                return self.symbols[sym_idx];
            }
            index += @intCast(count);
            first = (first + count) << 1;
            code <<= 1;
        }
        return VideoError.CorruptFrame;
    }
};

/// Decompress an RFC 1950 zlib stream with strict output bound and Adler-32 check.
pub fn inflateZlib(allocator: Allocator, input: []const u8, max_output_bytes: usize) ![]u8 {
    if (input.len < 6) return VideoError.TruncatedData;
    const cmf = input[0];
    const flg = input[1];
    if ((cmf & 0x0F) != 8) return VideoError.UnsupportedFormat;
    if ((cmf >> 4) > 7) return VideoError.InvalidHeader;
    if (((@as(u16, cmf) * 256 + flg) % 31) != 0) return VideoError.InvalidHeader;
    if ((flg & 0x20) != 0) return VideoError.UnsupportedFormat; // FDICT not supported in PNG

    var br = LsbBitReader{ .data = input[2 .. input.len - 4] };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    // Prebuild fixed Huffman tables once
    var fixed_ll_lens: [288]u8 = undefined;
    for (0..144) |i| fixed_ll_lens[i] = 8;
    for (144..256) |i| fixed_ll_lens[i] = 9;
    for (256..280) |i| fixed_ll_lens[i] = 7;
    for (280..288) |i| fixed_ll_lens[i] = 8;
    const fixed_ll = try HuffTable.build(&fixed_ll_lens);

    var fixed_dist_lens: [32]u8 = @splat(5);
    const fixed_dist = try HuffTable.build(&fixed_dist_lens);

    while (true) {
        const bfinal = try br.readBits(1);
        const btype = try br.readBits(2);

        if (btype == 0) {
            br.alignByte();
            const l0 = try br.readAlignedByte();
            const l1 = try br.readAlignedByte();
            const nl0 = try br.readAlignedByte();
            const nl1 = try br.readAlignedByte();
            const len: u16 = @as(u16, l0) | (@as(u16, l1) << 8);
            const nlen: u16 = @as(u16, nl0) | (@as(u16, nl1) << 8);
            if (len != ~nlen) return VideoError.CorruptFrame;
            if (out.items.len + len > max_output_bytes) return VideoError.BufferTooSmall;
            for (0..len) |_| {
                try out.append(allocator, try br.readAlignedByte());
            }
        } else if (btype == 1 or btype == 2) {
            var dyn_ll: HuffTable = undefined;
            var dyn_dist: HuffTable = undefined;
            const ll_tab: *const HuffTable = if (btype == 1) &fixed_ll else blk: {
                const hlit = (try br.readBits(5)) + 257;
                const hdist = (try br.readBits(5)) + 1;
                const hclen = (try br.readBits(4)) + 4;
                if (hlit > 286 or hdist > 30) return VideoError.CorruptFrame;

                var cl_lens: [19]u8 = @splat(0);
                for (0..hclen) |i| {
                    cl_lens[cl_order[i]] = @intCast(try br.readBits(3));
                }
                const cl_tab = try HuffTable.build(&cl_lens);

                const total_codes: usize = hlit + hdist;
                var all_lens: [320]u8 = @splat(0);
                var idx: usize = 0;
                while (idx < total_codes) {
                    const sym = try cl_tab.decode(&br);
                    if (sym < 16) {
                        all_lens[idx] = @intCast(sym);
                        idx += 1;
                    } else if (sym == 16) {
                        if (idx == 0) return VideoError.CorruptFrame;
                        const rep = (try br.readBits(2)) + 3;
                        if (idx + rep > total_codes) return VideoError.CorruptFrame;
                        const prev = all_lens[idx - 1];
                        for (0..rep) |_| {
                            all_lens[idx] = prev;
                            idx += 1;
                        }
                    } else if (sym == 17) {
                        const rep = (try br.readBits(3)) + 3;
                        if (idx + rep > total_codes) return VideoError.CorruptFrame;
                        for (0..rep) |_| {
                            all_lens[idx] = 0;
                            idx += 1;
                        }
                    } else if (sym == 18) {
                        const rep = (try br.readBits(7)) + 11;
                        if (idx + rep > total_codes) return VideoError.CorruptFrame;
                        for (0..rep) |_| {
                            all_lens[idx] = 0;
                            idx += 1;
                        }
                    } else {
                        return VideoError.CorruptFrame;
                    }
                }
                dyn_ll = try HuffTable.build(all_lens[0..hlit]);
                dyn_dist = try HuffTable.build(all_lens[hlit .. hlit + hdist]);
                break :blk &dyn_ll;
            };
            const dist_tab: *const HuffTable = if (btype == 1) &fixed_dist else &dyn_dist;

            while (true) {
                const sym = try ll_tab.decode(&br);
                if (sym < 256) {
                    if (out.items.len >= max_output_bytes) return VideoError.BufferTooSmall;
                    try out.append(allocator, @intCast(sym));
                } else if (sym == 256) {
                    break;
                } else {
                    const l_idx = sym - 257;
                    if (l_idx >= len_base.len) return VideoError.CorruptFrame;
                    const length: usize = len_base[l_idx] + try br.readBits(len_extra[l_idx]);
                    const d_sym = try dist_tab.decode(&br);
                    if (d_sym >= dist_base.len) return VideoError.CorruptFrame;
                    const distance: usize = dist_base[d_sym] + try br.readBits(dist_extra[d_sym]);
                    if (distance == 0 or distance > out.items.len) return VideoError.CorruptFrame;
                    if (out.items.len + length > max_output_bytes) return VideoError.BufferTooSmall;

                    for (0..length) |_| {
                        const b = out.items[out.items.len - distance];
                        try out.append(allocator, b);
                    }
                }
            }
        } else {
            return VideoError.CorruptFrame;
        }

        if (bfinal != 0) break;
    }

    // Verify trailing Adler-32
    const expected_adler = std.mem.readInt(u32, input[input.len - 4 ..][0..4], .big);
    if (adler32(out.items) != expected_adler) return VideoError.CorruptFrame;
    return out.toOwnedSlice(allocator);
}

// ============================================================================
// PNG Encoder & Decoder
// ============================================================================

fn appendChunk(allocator: Allocator, out: *std.ArrayList(u8), chunk_type: *const [4]u8, payload: []const u8) !void {
    var len_b: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_b, @intCast(payload.len), .big);
    try out.appendSlice(allocator, &len_b);
    try out.appendSlice(allocator, chunk_type);
    if (payload.len > 0) try out.appendSlice(allocator, payload);
    var c = crc32Update(0xFFFFFFFF, chunk_type);
    c = crc32Update(c, payload) ^ 0xFFFFFFFF;
    var crc_b: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_b, c, .big);
    try out.appendSlice(allocator, &crc_b);
}

fn encodeInternal(allocator: Allocator, pixels: []const u8, width: u32, height: u32, color_type: ColorType, bpp: usize) ![]u8 {
    if (width == 0 or height == 0 or width > 16384 or height > 16384) return VideoError.InvalidDimensions;
    const row_bytes = std.math.mul(usize, width, bpp) catch return VideoError.InvalidDimensions;
    const total_raw = std.math.mul(usize, row_bytes, height) catch return VideoError.InvalidDimensions;
    if (pixels.len < total_raw) return VideoError.BufferTooSmall;

    const filtered_len = std.math.mul(usize, row_bytes + 1, height) catch return VideoError.InvalidDimensions;
    const filtered = try allocator.alloc(u8, filtered_len);
    defer allocator.free(filtered);

    // Reusable 4-filter scratch buffer (Sub=1, Up=2, Average=3, Paeth=4)
    const scratch = try allocator.alloc(u8, row_bytes * 4);
    defer allocator.free(scratch);
    const sub_buf = scratch[0..row_bytes];
    const up_buf = scratch[row_bytes .. row_bytes * 2];
    const avg_buf = scratch[row_bytes * 2 .. row_bytes * 3];
    const paeth_buf = scratch[row_bytes * 3 .. row_bytes * 4];

    // Adaptive scanline filter selection (None/Sub/Up/Average/Paeth by minimum SAD)
    for (0..height) |y| {
        const src_row = pixels[y * row_bytes .. (y + 1) * row_bytes];
        const prev_row: ?[]const u8 = if (y > 0) pixels[(y - 1) * row_bytes .. y * row_bytes] else null;
        const dst_row = filtered[y * (row_bytes + 1) .. (y + 1) * (row_bytes + 1)];

        var scores: [5]u64 = @splat(0);
        for (0..row_bytes) |x| {
            const cur = src_row[x];
            const a: u8 = if (x >= bpp) src_row[x - bpp] else 0;
            const b: u8 = if (prev_row) |pr| pr[x] else 0;
            const c: u8 = if (prev_row) |pr| (if (x >= bpp) pr[x - bpp] else 0) else 0;

            const d_sub: u8 = cur -% a;
            const d_up: u8 = cur -% b;
            const d_avg: u8 = cur -% @as(u8, @intCast((@as(u16, a) + @as(u16, b)) >> 1));
            const d_paeth: u8 = cur -% paethPredictor(a, b, c);

            sub_buf[x] = d_sub;
            up_buf[x] = d_up;
            avg_buf[x] = d_avg;
            paeth_buf[x] = d_paeth;

            scores[0] += @abs(@as(i16, @as(i8, @bitCast(cur))));
            scores[1] += @abs(@as(i16, @as(i8, @bitCast(d_sub))));
            scores[2] += @abs(@as(i16, @as(i8, @bitCast(d_up))));
            scores[3] += @abs(@as(i16, @as(i8, @bitCast(d_avg))));
            scores[4] += @abs(@as(i16, @as(i8, @bitCast(d_paeth))));
        }

        var best_f: u8 = 0;
        var best_score: u64 = scores[0];
        for (1..5) |fi| {
            if (scores[fi] < best_score) {
                best_score = scores[fi];
                best_f = @intCast(fi);
            }
        }

        dst_row[0] = best_f;
        const chosen: []const u8 = switch (best_f) {
            0 => src_row,
            1 => sub_buf,
            2 => up_buf,
            3 => avg_buf,
            else => paeth_buf,
        };
        @memcpy(dst_row[1..], chosen);
    }

    const compressed = try deflateZlib(allocator, filtered);
    defer allocator.free(compressed);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, &PNG_SIGNATURE);

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = @backingInt(color_type);
    ihdr[10] = 0; // deflate compression
    ihdr[11] = 0; // adaptive filter
    ihdr[12] = 0; // non-interlaced
    try appendChunk(allocator, &out, "IHDR", &ihdr);
    try appendChunk(allocator, &out, "IDAT", compressed);
    try appendChunk(allocator, &out, "IEND", &.{});

    return out.toOwnedSlice(allocator);
}

pub fn encodeRgb24(allocator: Allocator, pixels: []const u8, width: u32, height: u32) ![]u8 {
    return encodeInternal(allocator, pixels, width, height, .rgb, 3);
}

pub fn encodeRgba32(allocator: Allocator, pixels: []const u8, width: u32, height: u32) ![]u8 {
    return encodeInternal(allocator, pixels, width, height, .rgba, 4);
}

pub fn encodeGray8(allocator: Allocator, pixels: []const u8, width: u32, height: u32) ![]u8 {
    return encodeInternal(allocator, pixels, width, height, .grayscale, 1);
}

fn paethPredictor(a: u8, b: u8, c: u8) u8 {
    const ai: i32 = a;
    const bi: i32 = b;
    const ci: i32 = c;
    const p = ai + bi - ci;
    const pa = @abs(p - ai);
    const pb = @abs(p - bi);
    const pc = @abs(p - ci);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

/// Decode an 8-bit or 16-bit non-interlaced PNG image (grayscale, RGB, palette,
/// gray+alpha, RGBA, with optional tRNS transparency chunk). 16-bit channels are
/// downsampled to 8-bit output.
pub fn decode(allocator: Allocator, data: []const u8) !DecodedPng {
    if (!isPng(data)) return VideoError.InvalidMagicBytes;

    var pos: usize = 8;
    var has_ihdr = false;
    var width: u32 = 0;
    var height: u32 = 0;
    var bit_depth: u8 = 8;
    var color_type: ColorType = .rgb;
    var palette: []const u8 = &.{};
    var trns: []const u8 = &.{};

    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(allocator);

    const MAX_IDAT_BYTES: usize = 64 * 1024 * 1024;

    while (pos + 12 <= data.len) {
        const chunk_len = std.mem.readInt(u32, data[pos..][0..4], .big);
        const chunk_type = data[pos + 4 ..][0..4];
        const payload_start = pos + 8;
        const payload_end = std.math.add(usize, payload_start, chunk_len) catch return VideoError.TruncatedData;
        if (payload_end + 4 > data.len) return VideoError.TruncatedData;

        const payload = data[payload_start..payload_end];
        const expected_crc = std.mem.readInt(u32, data[payload_end..][0..4], .big);
        const calc_crc = crc32(data[pos + 4 .. payload_end]);
        if (calc_crc != expected_crc) return VideoError.CorruptFrame;

        if (std.mem.eql(u8, chunk_type, "IHDR")) {
            if (chunk_len != 13) return VideoError.InvalidHeader;
            width = std.mem.readInt(u32, payload[0..4], .big);
            height = std.mem.readInt(u32, payload[4..8], .big);
            bit_depth = payload[8];
            const ct_raw = payload[9];
            const comp = payload[10];
            const filt = payload[11];
            const interlace = payload[12];

            if (width == 0 or height == 0 or width > 16384 or height > 16384) return VideoError.InvalidDimensions;
            if (comp != 0 or filt != 0 or interlace != 0) return VideoError.UnsupportedFormat;
            color_type = switch (ct_raw) {
                0 => .grayscale,
                2 => .rgb,
                3 => .indexed,
                4 => .grayscale_alpha,
                6 => .rgba,
                else => return VideoError.UnsupportedFormat,
            };
            if (bit_depth != 8 and !(bit_depth == 16 and color_type != .indexed)) {
                return VideoError.UnsupportedFormat;
            }
            has_ihdr = true;
        } else if (std.mem.eql(u8, chunk_type, "PLTE")) {
            if ((payload.len % 3) != 0) return VideoError.InvalidHeader;
            palette = payload;
        } else if (std.mem.eql(u8, chunk_type, "tRNS")) {
            trns = payload;
        } else if (std.mem.eql(u8, chunk_type, "IDAT")) {
            if (idat.items.len + payload.len > MAX_IDAT_BYTES) return VideoError.BufferTooSmall;
            try idat.appendSlice(allocator, payload);
        } else if (std.mem.eql(u8, chunk_type, "IEND")) {
            break;
        }

        pos = payload_end + 4;
    }

    if (!has_ihdr or idat.items.len == 0) return VideoError.InvalidHeader;

    const base_channels: usize = switch (color_type) {
        .grayscale, .indexed => 1,
        .grayscale_alpha => 2,
        .rgb => 3,
        .rgba => 4,
    };
    const bytes_per_sample: usize = if (bit_depth == 16) 2 else 1;
    const raw_bpp: usize = base_channels * bytes_per_sample;
    const row_bytes = std.math.mul(usize, width, raw_bpp) catch return VideoError.InvalidDimensions;
    const expected_inflated = std.math.mul(usize, row_bytes + 1, height) catch return VideoError.InvalidDimensions;
    if (expected_inflated > 64 * 1024 * 1024) return VideoError.InvalidDimensions;

    const inflated = try inflateZlib(allocator, idat.items, expected_inflated);
    defer allocator.free(inflated);
    if (inflated.len != expected_inflated) return VideoError.TruncatedData;

    const raw_pixels = try allocator.alloc(u8, row_bytes * height);
    errdefer allocator.free(raw_pixels);

    // Reconstruct PNG scanlines (filter types 0..4)
    for (0..height) |y| {
        const f_row = inflated[y * (row_bytes + 1) .. (y + 1) * (row_bytes + 1)];
        const filter_type = f_row[0];
        const dst_row = raw_pixels[y * row_bytes .. (y + 1) * row_bytes];
        const prev_row: ?[]const u8 = if (y > 0) raw_pixels[(y - 1) * row_bytes .. y * row_bytes] else null;

        switch (filter_type) {
            0 => @memcpy(dst_row, f_row[1..]),
            1 => {
                for (0..row_bytes) |x| {
                    const left: u8 = if (x >= raw_bpp) dst_row[x - raw_bpp] else 0;
                    dst_row[x] = f_row[1 + x] +% left;
                }
            },
            2 => {
                for (0..row_bytes) |x| {
                    const up: u8 = if (prev_row) |pr| pr[x] else 0;
                    dst_row[x] = f_row[1 + x] +% up;
                }
            },
            3 => {
                for (0..row_bytes) |x| {
                    const left: u16 = if (x >= raw_bpp) dst_row[x - raw_bpp] else 0;
                    const up: u16 = if (prev_row) |pr| pr[x] else 0;
                    dst_row[x] = f_row[1 + x] +% @as(u8, @intCast((left + up) >> 1));
                }
            },
            4 => {
                for (0..row_bytes) |x| {
                    const a: u8 = if (x >= raw_bpp) dst_row[x - raw_bpp] else 0;
                    const b: u8 = if (prev_row) |pr| pr[x] else 0;
                    const c: u8 = if (prev_row) |pr| (if (x >= raw_bpp) pr[x - raw_bpp] else 0) else 0;
                    dst_row[x] = f_row[1 + x] +% paethPredictor(a, b, c);
                }
            },
            else => return VideoError.CorruptFrame,
        }
    }

    const px_count = @as(usize, width) * @as(usize, height);

    // Expand indexed PLTE images (into RGBA32 when tRNS is present, RGB24 otherwise)
    if (color_type == .indexed) {
        if (palette.len < 3) return VideoError.InvalidHeader;
        const pal_entries = palette.len / 3;
        if (trns.len > 0) {
            if (trns.len > 256) return VideoError.InvalidHeader;
            const rgba = try allocator.alloc(u8, px_count * 4);
            errdefer allocator.free(rgba);
            for (0..px_count) |i| {
                const idx: usize = raw_pixels[i];
                if (idx >= pal_entries) return VideoError.CorruptFrame;
                rgba[i * 4] = palette[idx * 3];
                rgba[i * 4 + 1] = palette[idx * 3 + 1];
                rgba[i * 4 + 2] = palette[idx * 3 + 2];
                rgba[i * 4 + 3] = if (idx < trns.len) trns[idx] else 255;
            }
            allocator.free(raw_pixels);
            return .{
                .width = width,
                .height = height,
                .color_type = .rgba,
                .channels = 4,
                .pixels = rgba,
                .allocator = allocator,
            };
        }
        const rgb = try allocator.alloc(u8, px_count * 3);
        errdefer allocator.free(rgb);
        for (0..px_count) |i| {
            const idx: usize = raw_pixels[i];
            if (idx >= pal_entries) return VideoError.CorruptFrame;
            rgb[i * 3] = palette[idx * 3];
            rgb[i * 3 + 1] = palette[idx * 3 + 1];
            rgb[i * 3 + 2] = palette[idx * 3 + 2];
        }
        allocator.free(raw_pixels);
        return .{
            .width = width,
            .height = height,
            .color_type = .rgb,
            .channels = 3,
            .pixels = rgb,
            .allocator = allocator,
        };
    }

    // Apply grayscale tRNS transparency key (expands to grayscale+alpha)
    if (color_type == .grayscale and trns.len > 0) {
        if (trns.len != 2) return VideoError.InvalidHeader;
        const key16 = std.mem.readInt(u16, trns[0..2], .big);
        const ga = try allocator.alloc(u8, px_count * 2);
        errdefer allocator.free(ga);
        if (bit_depth == 16) {
            for (0..px_count) |i| {
                const sample16 = std.mem.readInt(u16, raw_pixels[i * 2 ..][0..2], .big);
                ga[i * 2] = raw_pixels[i * 2];
                ga[i * 2 + 1] = if (sample16 == key16) 0 else 255;
            }
        } else {
            for (0..px_count) |i| {
                const g = raw_pixels[i];
                ga[i * 2] = g;
                ga[i * 2 + 1] = if (@as(u16, g) == key16) 0 else 255;
            }
        }
        allocator.free(raw_pixels);
        return .{
            .width = width,
            .height = height,
            .color_type = .grayscale_alpha,
            .channels = 2,
            .pixels = ga,
            .allocator = allocator,
        };
    }

    // Apply RGB tRNS transparency key (expands to RGBA32)
    if (color_type == .rgb and trns.len > 0) {
        if (trns.len != 6) return VideoError.InvalidHeader;
        const kr = std.mem.readInt(u16, trns[0..2], .big);
        const kg = std.mem.readInt(u16, trns[2..4], .big);
        const kb = std.mem.readInt(u16, trns[4..6], .big);
        const rgba = try allocator.alloc(u8, px_count * 4);
        errdefer allocator.free(rgba);
        if (bit_depth == 16) {
            for (0..px_count) |i| {
                const sr = std.mem.readInt(u16, raw_pixels[i * 6 ..][0..2], .big);
                const sg = std.mem.readInt(u16, raw_pixels[i * 6 + 2 ..][0..2], .big);
                const sb = std.mem.readInt(u16, raw_pixels[i * 6 + 4 ..][0..2], .big);
                rgba[i * 4] = raw_pixels[i * 6];
                rgba[i * 4 + 1] = raw_pixels[i * 6 + 2];
                rgba[i * 4 + 2] = raw_pixels[i * 6 + 4];
                rgba[i * 4 + 3] = if (sr == kr and sg == kg and sb == kb) 0 else 255;
            }
        } else {
            for (0..px_count) |i| {
                const r = raw_pixels[i * 3];
                const g = raw_pixels[i * 3 + 1];
                const b = raw_pixels[i * 3 + 2];
                rgba[i * 4] = r;
                rgba[i * 4 + 1] = g;
                rgba[i * 4 + 2] = b;
                rgba[i * 4 + 3] = if (@as(u16, r) == kr and @as(u16, g) == kg and @as(u16, b) == kb) 0 else 255;
            }
        }
        allocator.free(raw_pixels);
        return .{
            .width = width,
            .height = height,
            .color_type = .rgba,
            .channels = 4,
            .pixels = rgba,
            .allocator = allocator,
        };
    }

    // Downsample remaining 16-bit images to 8-bit by taking MSB of each big-endian channel
    if (bit_depth == 16) {
        const sample_count = px_count * base_channels;
        const out8 = try allocator.alloc(u8, sample_count);
        for (0..sample_count) |i| {
            out8[i] = raw_pixels[i * 2];
        }
        allocator.free(raw_pixels);
        return .{
            .width = width,
            .height = height,
            .color_type = color_type,
            .channels = @intCast(base_channels),
            .pixels = out8,
            .allocator = allocator,
        };
    }

    return .{
        .width = width,
        .height = height,
        .color_type = color_type,
        .channels = @intCast(base_channels),
        .pixels = raw_pixels,
        .allocator = allocator,
    };
}

// ============================================================================
// Tests
// ============================================================================

test "PNG pure-Zig RFC 2083 lossless round-trip across RGB24, RGBA32, Gray8, and CRC rejection" {
    const allocator = std.testing.allocator;
    const w: u32 = 32;
    const h: u32 = 24;

    // 1. RGB24 gradient + repeating pattern (exercises LZ77 + Sub filter compression)
    var rgb: [w * h * 3]u8 = undefined;
    for (0..h) |y| {
        for (0..w) |x| {
            const o = (y * w + x) * 3;
            rgb[o] = @intCast((x * 8) & 0xFF);
            rgb[o + 1] = @intCast((y * 10) & 0xFF);
            rgb[o + 2] = if ((x / 4 + y / 4) % 2 == 0) 200 else 40;
        }
    }
    const png_rgb = try encodeRgb24(allocator, &rgb, w, h);
    defer allocator.free(png_rgb);
    try std.testing.expect(isPng(png_rgb));
    // Must compress well smaller than raw 2304 bytes
    try std.testing.expect(png_rgb.len < rgb.len);

    var dec_rgb = try decode(allocator, png_rgb);
    defer dec_rgb.deinit();
    try std.testing.expectEqual(w, dec_rgb.width);
    try std.testing.expectEqual(h, dec_rgb.height);
    try std.testing.expectEqual(@as(u8, 3), dec_rgb.channels);
    try std.testing.expectEqualSlices(u8, &rgb, dec_rgb.pixels);

    // 2. RGBA32 lossless round-trip
    var rgba: [16 * 12 * 4]u8 = undefined;
    for (0..16 * 12) |i| {
        rgba[i * 4] = @truncate(i * 11);
        rgba[i * 4 + 1] = @truncate(i * 23);
        rgba[i * 4 + 2] = @truncate(i * 37);
        rgba[i * 4 + 3] = @truncate(255 - (i & 0x7F));
    }
    const png_rgba = try encodeRgba32(allocator, &rgba, 16, 12);
    defer allocator.free(png_rgba);
    var dec_rgba = try decode(allocator, png_rgba);
    defer dec_rgba.deinit();
    try std.testing.expectEqual(@as(u8, 4), dec_rgba.channels);
    try std.testing.expectEqualSlices(u8, &rgba, dec_rgba.pixels);

    // 3. Corrupt CRC rejection
    var bad = try allocator.dupe(u8, png_rgb);
    defer allocator.free(bad);
    bad[bad.len - 13] ^= 0xFF;
    try std.testing.expectError(VideoError.CorruptFrame, decode(allocator, bad));
}

test "PNG 16-bit channel decoding and tRNS transparency across indexed, gray, and RGB" {
    const allocator = std.testing.allocator;

    // 1. 16-bit 2x1 RGB PNG with tRNS key matching pixel 0
    {
        var raw_scan = [_]u8{
            0, // Filter None
            0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, // pixel 0 (matches tRNS -> alpha 0)
            0xFE, 0xDC, 0x40, 0x00, 0x20, 0x10, // pixel 1 (opaque -> alpha 255)
        };
        const z = try deflateZlib(allocator, &raw_scan);
        defer allocator.free(z);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try out.appendSlice(allocator, &PNG_SIGNATURE);
        var ihdr: [13]u8 = undefined;
        std.mem.writeInt(u32, ihdr[0..4], 2, .big);
        std.mem.writeInt(u32, ihdr[4..8], 1, .big);
        ihdr[8] = 16;
        ihdr[9] = 2; // RGB
        ihdr[10] = 0;
        ihdr[11] = 0;
        ihdr[12] = 0;
        try appendChunk(allocator, &out, "IHDR", &ihdr);
        const trns = [_]u8{ 0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC };
        try appendChunk(allocator, &out, "tRNS", &trns);
        try appendChunk(allocator, &out, "IDAT", z);
        try appendChunk(allocator, &out, "IEND", &.{});

        var dec = try decode(allocator, out.items);
        defer dec.deinit();
        try std.testing.expectEqual(@as(u8, 4), dec.channels);
        try std.testing.expectEqualSlices(u8, &.{ 0x12, 0x56, 0x9A, 0x00, 0xFE, 0x40, 0x20, 0xFF }, dec.pixels);
    }

    // 2. Indexed PLTE + tRNS (2x1) -> RGBA32 with per-entry alpha
    {
        var raw_scan = [_]u8{ 0, 0, 1 };
        const z = try deflateZlib(allocator, &raw_scan);
        defer allocator.free(z);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try out.appendSlice(allocator, &PNG_SIGNATURE);
        var ihdr: [13]u8 = undefined;
        std.mem.writeInt(u32, ihdr[0..4], 2, .big);
        std.mem.writeInt(u32, ihdr[4..8], 1, .big);
        ihdr[8] = 8;
        ihdr[9] = 3; // Indexed
        ihdr[10] = 0;
        ihdr[11] = 0;
        ihdr[12] = 0;
        try appendChunk(allocator, &out, "IHDR", &ihdr);
        const plte = [_]u8{ 10, 20, 30, 200, 210, 220 };
        const trns = [_]u8{64}; // entry 0 alpha=64, entry 1 defaults to 255
        try appendChunk(allocator, &out, "PLTE", &plte);
        try appendChunk(allocator, &out, "tRNS", &trns);
        try appendChunk(allocator, &out, "IDAT", z);
        try appendChunk(allocator, &out, "IEND", &.{});

        var dec = try decode(allocator, out.items);
        defer dec.deinit();
        try std.testing.expectEqual(@as(u8, 4), dec.channels);
        try std.testing.expectEqualSlices(u8, &.{ 10, 20, 30, 64, 200, 210, 220, 255 }, dec.pixels);
    }

    // 3. 8-bit grayscale + tRNS -> Gray+Alpha
    {
        var raw_scan = [_]u8{ 0, 77, 128 };
        const z = try deflateZlib(allocator, &raw_scan);
        defer allocator.free(z);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try out.appendSlice(allocator, &PNG_SIGNATURE);
        var ihdr: [13]u8 = undefined;
        std.mem.writeInt(u32, ihdr[0..4], 2, .big);
        std.mem.writeInt(u32, ihdr[4..8], 1, .big);
        ihdr[8] = 8;
        ihdr[9] = 0; // Grayscale
        ihdr[10] = 0;
        ihdr[11] = 0;
        ihdr[12] = 0;
        try appendChunk(allocator, &out, "IHDR", &ihdr);
        const trns = [_]u8{ 0, 77 };
        try appendChunk(allocator, &out, "tRNS", &trns);
        try appendChunk(allocator, &out, "IDAT", z);
        try appendChunk(allocator, &out, "IEND", &.{});

        var dec = try decode(allocator, out.items);
        defer dec.deinit();
        try std.testing.expectEqual(@as(u8, 2), dec.channels);
        try std.testing.expectEqualSlices(u8, &.{ 77, 0, 128, 255 }, dec.pixels);
    }
}
