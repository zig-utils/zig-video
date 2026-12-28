//! Pure-Zig Baseline DCT Motion-JPEG (ITU-T T.81 / JFIF) parser, encoder, and decoder.
//! Supports 8-bit Baseline DCT (SOF0) in grayscale and YCbCr (4:4:4, 4:2:2, 4:2:0),
//! standard Annex K default Huffman tables (for DHT-less MJPEG streams), restart markers,
//! and configurable quality scaling.

const std = @import("std");

/// Motion JPEG codec definitions.
pub const Mjpeg = struct {
    /// JPEG markers.
    pub const Marker = enum(u16) {
        soi = 0xFFD8, // Start of Image
        eoi = 0xFFD9, // End of Image
        sos = 0xFFDA, // Start of Scan
        sof0 = 0xFFC0, // Start of Frame (Baseline DCT)
        sof2 = 0xFFC2, // Start of Frame (Progressive DCT)
        dht = 0xFFC4, // Define Huffman Table
        dqt = 0xFFDB, // Define Quantization Table
        dri = 0xFFDD, // Define Restart Interval
        app0 = 0xFFE0, // Application-specific (JFIF)
        app1 = 0xFFE1, // Application-specific (EXIF)
        com = 0xFFFE, // Comment
    };

    /// JPEG frame component descriptor.
    pub const Component = struct {
        id: u8 = 0,
        horizontal_sampling: u4 = 1,
        vertical_sampling: u4 = 1,
        quantization_table: u8 = 0,
    };

    /// Parsed SOF frame info.
    pub const FrameInfo = struct {
        width: u16,
        height: u16,
        bit_depth: u8,
        component_count: u8,
        components: [4]Component,
    };
};

// ============================================================================
// ITU-T T.81 Annex K Standard Tables & Zigzag Order
// ============================================================================

/// Zigzag index -> natural 8x8 raster index.
const ZIGZAG_TO_NATURAL: [64]u8 = .{
    0,  1,  8,  16, 9,  2,  3,  10,
    17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
};

/// ITU-T T.81 Table K.1 (Luminance quantization table in natural raster order).
const STD_LUMA_QUANT: [64]u8 = .{
    16, 11, 10, 16, 24,  40,  51,  61,
    12, 12, 14, 19, 26,  58,  60,  55,
    14, 13, 16, 24, 40,  57,  69,  56,
    14, 17, 22, 29, 51,  87,  80,  62,
    18, 22, 37, 56, 68,  109, 103, 77,
    24, 35, 55, 64, 81,  104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101,
    72, 92, 95, 98, 112, 100, 103, 99,
};

/// ITU-T T.81 Table K.2 (Chrominance quantization table in natural raster order).
const STD_CHROMA_QUANT: [64]u8 = .{
    17, 18, 24, 47, 99, 99, 99, 99,
    18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99,
    47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
};

// ITU-T T.81 Table K.3 (DC Luminance Huffman).
const STD_DC_LUMA_BITS: [16]u8 = .{ 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0 };
const STD_DC_LUMA_VALS: [12]u8 = .{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };

// ITU-T T.81 Table K.4 (DC Chrominance Huffman).
const STD_DC_CHROMA_BITS: [16]u8 = .{ 0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0 };
const STD_DC_CHROMA_VALS: [12]u8 = .{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };

// ITU-T T.81 Table K.5 (AC Luminance Huffman).
const STD_AC_LUMA_BITS: [16]u8 = .{ 0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125 };
const STD_AC_LUMA_VALS: [162]u8 = .{
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0,
    0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0A, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x25, 0x26, 0x27, 0x28,
    0x29, 0x2A, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
    0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
    0x8A, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7,
    0xA8, 0xA9, 0xAA, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3, 0xC4, 0xC5,
    0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xE1, 0xE2,
    0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8,
    0xF9, 0xFA,
};

// ITU-T T.81 Table K.6 (AC Chrominance Huffman).
const STD_AC_CHROMA_BITS: [16]u8 = .{ 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119 };
const STD_AC_CHROMA_VALS: [162]u8 = .{
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
    0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xA1, 0xB1, 0xC1, 0x09, 0x23, 0x33, 0x52, 0xF0,
    0x15, 0x62, 0x72, 0xD1, 0x0A, 0x16, 0x24, 0x34, 0xE1, 0x25, 0xF1, 0x17, 0x18, 0x19, 0x1A, 0x26,
    0x27, 0x28, 0x29, 0x2A, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
    0x49, 0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
    0x69, 0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
    0x88, 0x89, 0x8A, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5,
    0xA6, 0xA7, 0xA8, 0xA9, 0xAA, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3,
    0xC4, 0xC5, 0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA,
    0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8,
    0xF9, 0xFA,
};

const Vec8f = @Vector(8, f32);

/// Precomputed 8x8 DCT cosine matrix: DCT_COS_V[u][x] = cos((2*x + 1) * u * pi / 16) * alpha(u).
const DCT_COS_V: [8]Vec8f = blk: {
    @setEvalBranchQuota(10_000);
    var m: [8]Vec8f = undefined;
    const inv_sqrt2: f32 = 0.7071067811865475;
    for (0..8) |u| {
        const alpha: f32 = if (u == 0) inv_sqrt2 else 1.0;
        var row: [8]f32 = undefined;
        for (0..8) |x| {
            const angle = @as(f64, @floatFromInt((2 * x + 1) * u)) * std.math.pi / 16.0;
            row[x] = alpha * @as(f32, @floatCast(@cos(angle)));
        }
        m[u] = row;
    }
    break :blk m;
};

/// Transposed DCT cosine matrix: DCT_COS_T[x][u] = DCT_COS_V[u][x].
const DCT_COS_T: [8]Vec8f = blk: {
    var m: [8]Vec8f = undefined;
    for (0..8) |x| {
        var row: [8]f32 = undefined;
        for (0..8) |u| {
            row[u] = DCT_COS_V[u][x];
        }
        m[x] = row;
    }
    break :blk m;
};

fn fdct8x8(in: *const [64]f32, out: *[64]f32) void {
    const half: Vec8f = @splat(0.5);
    var tmp: [8]Vec8f = undefined;

    // 1D DCT along rows using 8-wide SIMD (accumulates all 8 u frequencies per row in parallel)
    inline for (0..8) |y| {
        const row = y * 8;
        var acc: Vec8f = @splat(0.0);
        inline for (0..8) |x| {
            acc += @as(Vec8f, @splat(in[row + x])) * DCT_COS_T[x];
        }
        tmp[y] = acc * half;
    }

    // 1D DCT along columns: each tmp[y] already holds all 8 u lanes, so no transpose is needed
    inline for (0..8) |v| {
        var acc: Vec8f = @splat(0.0);
        inline for (0..8) |y| {
            acc += tmp[y] * @as(Vec8f, @splat(DCT_COS_V[v][y]));
        }
        const res: [8]f32 = acc * half;
        @memcpy(out[v * 8 ..][0..8], &res);
    }
}

fn idct8x8(in: *const [64]f32, out: *[64]u8) void {
    const half: Vec8f = @splat(0.5);
    const bias: Vec8f = @splat(128.0);
    const lo: Vec8f = @splat(0.0);
    const hi: Vec8f = @splat(255.0);
    var tmp: [8]Vec8f = undefined;

    // 1D IDCT along rows using 8-wide SIMD (accumulates all 8 x spatial columns in parallel)
    inline for (0..8) |v| {
        const row = v * 8;
        var acc: Vec8f = @splat(0.0);
        inline for (0..8) |u| {
            const c = in[row + u];
            if (c != 0.0) {
                acc += @as(Vec8f, @splat(c)) * DCT_COS_V[u];
            }
        }
        tmp[v] = acc * half;
    }

    // 1D IDCT along columns + level shift (+128), round, clamp, and 8-byte SIMD store
    inline for (0..8) |y| {
        var acc: Vec8f = @splat(0.0);
        inline for (0..8) |v| {
            acc += tmp[v] * @as(Vec8f, @splat(DCT_COS_V[v][y]));
        }
        const shifted = @round(acc * half + bias);
        const clamped = @max(lo, @min(hi, shifted));
        const px_v: @Vector(8, u8) = @intFromFloat(clamped);
        const px: [8]u8 = px_v;
        @memcpy(out[y * 8 ..][0..8], &px);
    }
}

// ============================================================================
// Parser & Detection
// ============================================================================

/// Check if data begins with a JPEG SOI marker (0xFF 0xD8).
pub fn isJpeg(data: []const u8) bool {
    return data.len >= 2 and data[0] == 0xFF and data[1] == 0xD8;
}

/// MJPEG frame parser.
pub const MjpegParser = struct {
    pub fn parseFrameInfo(data: []const u8) !Mjpeg.FrameInfo {
        if (!isJpeg(data)) return error.NotJpeg;

        var offset: usize = 2;
        while (offset + 1 < data.len) {
            if (data[offset] != 0xFF) return error.InvalidMarker;
            while (offset < data.len and data[offset] == 0xFF) {
                offset += 1;
            }
            if (offset >= data.len) break;

            const marker_byte = data[offset];
            offset += 1;

            if (marker_byte == 0x00 or marker_byte == 0x01 or (marker_byte >= 0xD0 and marker_byte <= 0xD7)) {
                continue;
            }
            if (marker_byte == 0xD9) break; // EOI

            if (offset + 2 > data.len) return error.InsufficientData;
            const segment_length = (@as(u16, data[offset]) << 8) | data[offset + 1];
            if (segment_length < 2 or offset + segment_length > data.len) {
                return error.InsufficientData;
            }

            const marker: u16 = 0xFF00 | @as(u16, marker_byte);
            if (marker == @backingInt(Mjpeg.Marker.sof0) or marker == @backingInt(Mjpeg.Marker.sof2)) {
                return try parseSof(data[offset .. offset + segment_length]);
            }

            offset += segment_length;
        }

        return error.NoFrameInfo;
    }

    fn parseSof(data: []const u8) !Mjpeg.FrameInfo {
        if (data.len < 8) return error.InsufficientData;

        var info = Mjpeg.FrameInfo{
            .width = (@as(u16, data[5]) << 8) | data[6],
            .height = (@as(u16, data[3]) << 8) | data[4],
            .bit_depth = data[2],
            .component_count = data[7],
            .components = .{ .{}, .{}, .{}, .{} },
        };

        if (info.width == 0 or info.height == 0) return error.InvalidDimensions;
        if (info.component_count == 0 or info.component_count > 4) return error.TooManyComponents;

        var offset: usize = 8;
        for (0..info.component_count) |i| {
            if (offset + 3 > data.len) return error.InsufficientData;
            info.components[i].id = data[offset];
            const sampling = data[offset + 1];
            const h: u4 = @truncate(sampling >> 4);
            const v: u4 = @truncate(sampling & 0x0F);
            if (h == 0 or v == 0) return error.InvalidSamplingFactor;
            info.components[i].horizontal_sampling = h;
            info.components[i].vertical_sampling = v;
            info.components[i].quantization_table = data[offset + 2];
            offset += 3;
        }

        return info;
    }

    pub fn isKeyframe(data: []const u8) bool {
        return isJpeg(data);
    }

    pub fn extractFrame(data: []const u8) ![]const u8 {
        if (!isJpeg(data)) return error.NotJpeg;

        var offset: usize = data.len - 2;
        while (offset > 0) : (offset -= 1) {
            if (data[offset] == 0xFF and data[offset + 1] == 0xD9) {
                return data[0 .. offset + 2];
            }
        }
        return data;
    }
};

// ============================================================================
// Huffman Tables (Decode & Encode)
// ============================================================================

const HuffmanDecodeTable = struct {
    valid: bool = false,
    counts: [16]u8 = @splat(0),
    symbols: [256]u8 = @splat(0),
    min_code: [17]i32 = @splat(0),
    max_code: [17]i32 = @splat(-1),
    val_ptr: [17]u16 = @splat(0),

    fn build(bits: *const [16]u8, vals: []const u8) !HuffmanDecodeTable {
        var t = HuffmanDecodeTable{ .valid = true, .counts = bits.* };
        var total: usize = 0;
        for (bits) |c| total += c;
        if (total > 256 or total > vals.len) return error.InvalidHuffmanTable;
        @memcpy(t.symbols[0..total], vals[0..total]);

        var code: i32 = 0;
        var si: u16 = 0;
        for (1..17) |len| {
            const cnt = bits[len - 1];
            if (cnt == 0) {
                t.max_code[len] = -1;
            } else {
                t.val_ptr[len] = si;
                t.min_code[len] = code;
                si += cnt;
                code += cnt;
                t.max_code[len] = code - 1;
            }
            code <<= 1;
        }
        return t;
    }
};

const HuffmanEncodeTable = struct {
    codes: [256]u16 = @splat(0),
    lengths: [256]u8 = @splat(0),

    fn build(bits: *const [16]u8, vals: []const u8) HuffmanEncodeTable {
        var t = HuffmanEncodeTable{};
        var code: u16 = 0;
        var idx: usize = 0;
        for (1..17) |len| {
            const cnt = bits[len - 1];
            for (0..cnt) |_| {
                const sym = vals[idx];
                t.codes[sym] = code;
                t.lengths[sym] = @intCast(len);
                code +%= 1;
                idx += 1;
            }
            code <<= 1;
        }
        return t;
    }
};

// ============================================================================
// Baseline JPEG / MJPEG Decoder
// ============================================================================

const JpegBitReader = struct {
    data: []const u8,
    pos: usize = 0,
    bit_buf: u32 = 0,
    bit_count: u6 = 0,
    hit_marker: bool = false,
    eof_pad_bytes: u8 = 0,

    fn nextByte(self: *JpegBitReader) !u8 {
        if (self.hit_marker or self.pos >= self.data.len) {
            // Allow up to 4 trailing zero-pad bytes so valid Huffman codes at the
            // end of a scan finish, then fail fast on truncated scans instead of
            // spinning through millions of MCUs.
            if (self.eof_pad_bytes >= 4) return error.InsufficientData;
            self.eof_pad_bytes += 1;
            return 0;
        }
        const b = self.data[self.pos];
        self.pos += 1;
        if (b == 0xFF) {
            if (self.pos >= self.data.len) {
                self.hit_marker = true;
                self.eof_pad_bytes += 1;
                return 0;
            }
            const next = self.data[self.pos];
            if (next == 0x00) {
                // Byte-stuffed 0xFF
                self.pos += 1;
                return 0xFF;
            }
            // Marker encountered; rewind so caller can inspect it
            self.pos -= 1;
            self.hit_marker = true;
            self.eof_pad_bytes += 1;
            return 0;
        }
        return b;
    }

    fn ensureBits(self: *JpegBitReader, n: u6) !void {
        while (self.bit_count < n) {
            const b = try self.nextByte();
            self.bit_buf = (self.bit_buf << 8) | b;
            self.bit_count += 8;
        }
    }

    fn readBits(self: *JpegBitReader, n: u5) !u16 {
        if (n == 0) return 0;
        try self.ensureBits(n);
        self.bit_count -= n;
        const mask: u32 = (@as(u32, 1) << n) - 1;
        return @intCast((self.bit_buf >> @intCast(self.bit_count)) & mask);
    }

    fn readBit(self: *JpegBitReader) !u1 {
        try self.ensureBits(1);
        self.bit_count -= 1;
        return @intCast((self.bit_buf >> @intCast(self.bit_count)) & 1);
    }

    fn decodeHuffman(self: *JpegBitReader, table: *const HuffmanDecodeTable) !u8 {
        if (!table.valid) return error.MissingHuffmanTable;
        var code: i32 = 0;
        for (1..17) |len| {
            const bit = try self.readBit();
            code = (code << 1) | @as(i32, bit);
            if (code <= table.max_code[len]) {
                const idx = @as(usize, table.val_ptr[len]) + @as(usize, @intCast(code - table.min_code[len]));
                if (idx >= 256) return error.InvalidHuffmanCode;
                return table.symbols[idx];
            }
        }
        return error.InvalidHuffmanCode;
    }

    fn extendSign(val: u16, bits: u5) i32 {
        if (bits == 0) return 0;
        const vt: i32 = @as(i32, 1) << @as(u5, bits - 1);
        const v: i32 = val;
        if (v < vt) {
            return v - ((@as(i32, 1) << bits) - 1);
        }
        return v;
    }

    fn alignAndConsumeRestart(self: *JpegBitReader) void {
        self.bit_buf = 0;
        self.bit_count = 0;
        self.hit_marker = false;
        self.eof_pad_bytes = 0;
        while (self.pos + 1 < self.data.len) {
            if (self.data[self.pos] == 0xFF) {
                const m = self.data[self.pos + 1];
                if (m >= 0xD0 and m <= 0xD7) {
                    self.pos += 2;
                    return;
                }
                if (m == 0xFF) {
                    self.pos += 1;
                    continue;
                }
                return;
            }
            self.pos += 1;
        }
    }
};

/// Real pure-Zig Baseline DCT MJPEG/JPEG decoder (decodes to RGB24).
pub const MjpegDecoder = struct {
    allocator: std.mem.Allocator,
    frame_info: ?Mjpeg.FrameInfo,

    pub fn init(allocator: std.mem.Allocator) MjpegDecoder {
        return .{
            .allocator = allocator,
            .frame_info = null,
        };
    }

    /// Decode a Baseline DCT JPEG/MJPEG frame into tightly packed RGB24 pixels (width * height * 3).
    pub fn decodeFrame(self: *MjpegDecoder, data: []const u8) ![]u8 {
        if (!isJpeg(data)) return error.NotJpeg;

        var quant_tables: [4][64]u16 = undefined;
        var quant_valid: [4]bool = .{ false, false, false, false };

        // Pre-populate standard Annex K Huffman tables as defaults for DHT-less MJPEG frames
        var dc_tables: [4]HuffmanDecodeTable = .{
            try HuffmanDecodeTable.build(&STD_DC_LUMA_BITS, &STD_DC_LUMA_VALS),
            try HuffmanDecodeTable.build(&STD_DC_CHROMA_BITS, &STD_DC_CHROMA_VALS),
            .{},
            .{},
        };
        var ac_tables: [4]HuffmanDecodeTable = .{
            try HuffmanDecodeTable.build(&STD_AC_LUMA_BITS, &STD_AC_LUMA_VALS),
            try HuffmanDecodeTable.build(&STD_AC_CHROMA_BITS, &STD_AC_CHROMA_VALS),
            .{},
            .{},
        };

        var frame_info: ?Mjpeg.FrameInfo = null;
        var restart_interval: u16 = 0;
        var scan_dc_sel: [4]u2 = .{ 0, 1, 1, 1 };
        var scan_ac_sel: [4]u2 = .{ 0, 1, 1, 1 };
        var scan_start: ?usize = null;

        var offset: usize = 2;
        while (offset + 1 < data.len) {
            if (data[offset] != 0xFF) return error.InvalidMarker;
            while (offset < data.len and data[offset] == 0xFF) {
                offset += 1;
            }
            if (offset >= data.len) break;

            const marker_byte = data[offset];
            offset += 1;

            if (marker_byte == 0xD9) break; // EOI
            if (marker_byte == 0x00 or marker_byte == 0x01 or (marker_byte >= 0xD0 and marker_byte <= 0xD7)) {
                continue;
            }

            if (offset + 2 > data.len) return error.InsufficientData;
            const seg_len: usize = (@as(usize, data[offset]) << 8) | data[offset + 1];
            if (seg_len < 2 or offset + seg_len > data.len) return error.InsufficientData;
            const seg = data[offset .. offset + seg_len];

            switch (marker_byte) {
                0xC0 => { // SOF0 Baseline DCT
                    frame_info = try MjpegParser.parseSof(seg);
                    if (frame_info.?.bit_depth != 8) return error.UnsupportedBitDepth;
                },
                0xC2 => return error.UnsupportedProgressiveJpeg,
                0xDB => { // DQT
                    var p: usize = 2;
                    while (p < seg.len) {
                        const pq_tq = seg[p];
                        p += 1;
                        const precision = pq_tq >> 4;
                        const table_id = pq_tq & 0x0F;
                        if (table_id >= 4) return error.InvalidQuantTable;
                        if (precision == 0) {
                            if (p + 64 > seg.len) return error.InsufficientData;
                            for (0..64) |k| {
                                quant_tables[table_id][k] = seg[p + k];
                            }
                            p += 64;
                        } else if (precision == 1) {
                            if (p + 128 > seg.len) return error.InsufficientData;
                            for (0..64) |k| {
                                quant_tables[table_id][k] = (@as(u16, seg[p + k * 2]) << 8) | seg[p + k * 2 + 1];
                            }
                            p += 128;
                        } else {
                            return error.InvalidQuantTable;
                        }
                        quant_valid[table_id] = true;
                    }
                },
                0xC4 => { // DHT
                    var p: usize = 2;
                    while (p < seg.len) {
                        if (p + 17 > seg.len) return error.InsufficientData;
                        const tc_th = seg[p];
                        p += 1;
                        const table_class = tc_th >> 4;
                        const table_id = tc_th & 0x0F;
                        if (table_class > 1 or table_id >= 4) return error.InvalidHuffmanTable;
                        const bits: *const [16]u8 = @ptrCast(seg[p .. p + 16]);
                        p += 16;
                        var total: usize = 0;
                        for (bits) |c| total += c;
                        if (p + total > seg.len) return error.InsufficientData;
                        const vals = seg[p .. p + total];
                        p += total;
                        const htable = try HuffmanDecodeTable.build(bits, vals);
                        if (table_class == 0) {
                            dc_tables[table_id] = htable;
                        } else {
                            ac_tables[table_id] = htable;
                        }
                    }
                },
                0xDD => { // DRI
                    if (seg.len != 4) return error.InvalidMarker;
                    restart_interval = (@as(u16, seg[2]) << 8) | seg[3];
                },
                0xDA => { // SOS
                    const info = frame_info orelse return error.NoFrameInfo;
                    if (seg.len < 6) return error.InsufficientData;
                    const ns = seg[2];
                    if (ns != info.component_count or seg.len < 6 + @as(usize, ns) * 2) {
                        return error.InvalidScanHeader;
                    }
                    for (0..ns) |i| {
                        const cs = seg[3 + i * 2];
                        const td_ta = seg[4 + i * 2];
                        var comp_idx: usize = i;
                        for (0..info.component_count) |c| {
                            if (info.components[c].id == cs) {
                                comp_idx = c;
                                break;
                            }
                        }
                        const td = td_ta >> 4;
                        const ta = td_ta & 0x0F;
                        if (td >= 4 or ta >= 4) return error.InvalidHuffmanTable;
                        scan_dc_sel[comp_idx] = @intCast(td);
                        scan_ac_sel[comp_idx] = @intCast(ta);
                    }
                    scan_start = offset + seg_len;
                    break;
                },
                else => {},
            }

            offset += seg_len;
        }

        const info = frame_info orelse return error.NoFrameInfo;
        const sos_data_offset = scan_start orelse return error.MissingScanData;
        if (info.component_count != 1 and info.component_count != 3) {
            return error.UnsupportedComponentCount;
        }
        // Guard against absurd fuzz allocations (> 8K x 8K)
        if (@as(u64, info.width) * @as(u64, info.height) > 8192 * 8192) {
            return error.DimensionsTooLarge;
        }
        if (sos_data_offset >= data.len) {
            return error.InsufficientData;
        }

        // Validate quantization tables exist for each component
        var max_h: usize = 1;
        var max_v: usize = 1;
        for (0..info.component_count) |c| {
            const qt_id = info.components[c].quantization_table;
            if (qt_id >= 4 or !quant_valid[qt_id]) return error.MissingQuantTable;
            max_h = @max(max_h, info.components[c].horizontal_sampling);
            max_v = @max(max_v, info.components[c].vertical_sampling);
        }
        if (max_h > 4 or max_v > 4) return error.InvalidSamplingFactor;

        self.frame_info = info;

        const mcu_w = max_h * 8;
        const mcu_h = max_v * 8;
        const mcus_x = (@as(usize, info.width) + mcu_w - 1) / mcu_w;
        const mcus_y = (@as(usize, info.height) + mcu_h - 1) / mcu_h;

        const rgb = try self.allocator.alloc(u8, @as(usize, info.width) * @as(usize, info.height) * 3);
        errdefer self.allocator.free(rgb);

        var br = JpegBitReader{ .data = data[sos_data_offset..] };
        var dc_pred: [4]i32 = .{ 0, 0, 0, 0 };
        var mcu_index: usize = 0;

        // Per-MCU decoded component planes (up to 4x4 blocks = 32x32 max)
        var mcu_comp: [3][32 * 32]u8 = undefined;

        for (0..mcus_y) |my| {
            for (0..mcus_x) |mx| {
                if (restart_interval > 0 and mcu_index > 0 and (mcu_index % restart_interval) == 0) {
                    br.alignAndConsumeRestart();
                    dc_pred = .{ 0, 0, 0, 0 };
                }

                for (0..info.component_count) |c| {
                    const comp = info.components[c];
                    const h_samp: usize = comp.horizontal_sampling;
                    const v_samp: usize = comp.vertical_sampling;
                    const qt = &quant_tables[comp.quantization_table];
                    const dc_tbl = &dc_tables[scan_dc_sel[c]];
                    const ac_tbl = &ac_tables[scan_ac_sel[c]];

                    for (0..v_samp) |bv| {
                        for (0..h_samp) |bh| {
                            var coeffs: [64]f32 = @splat(0.0);

                            // DC coefficient
                            const dc_cat = try br.decodeHuffman(dc_tbl);
                            if (dc_cat > 15) return error.InvalidHuffmanCode;
                            const dc_bits = try br.readBits(@intCast(dc_cat));
                            const dc_diff = JpegBitReader.extendSign(dc_bits, @intCast(dc_cat));
                            dc_pred[c] = std.math.add(i32, dc_pred[c], dc_diff) catch return error.InvalidHuffmanCode;
                            coeffs[0] = @as(f32, @floatFromInt(dc_pred[c])) * @as(f32, @floatFromInt(qt[0]));

                            // AC coefficients
                            var k: usize = 1;
                            var has_ac = false;
                            while (k < 64) {
                                const rs = try br.decodeHuffman(ac_tbl);
                                if (rs == 0x00) break; // EOB
                                const run: usize = rs >> 4;
                                const size: u5 = @intCast(rs & 0x0F);
                                if (size == 0) {
                                    if (rs == 0xF0) {
                                        k += 16; // ZRL
                                        continue;
                                    }
                                    break;
                                }
                                k += run;
                                if (k >= 64) return error.InvalidHuffmanCode;
                                const ac_bits = try br.readBits(size);
                                const ac_val = JpegBitReader.extendSign(ac_bits, size);
                                if (ac_val != 0) has_ac = true;
                                const nat = ZIGZAG_TO_NATURAL[k];
                                coeffs[nat] = @as(f32, @floatFromInt(ac_val)) * @as(f32, @floatFromInt(qt[k]));
                                k += 1;
                            }

                            var block_px: [64]u8 = undefined;
                            if (!has_ac) {
                                // DC-only block fast path: constant value = round(DC / 8 + 128)
                                const dc_px: u8 = @intFromFloat(std.math.clamp(@round(coeffs[0] * 0.125 + 128.0), 0.0, 255.0));
                                @memset(&block_px, dc_px);
                            } else {
                                idct8x8(&coeffs, &block_px);
                            }

                            const comp_stride = h_samp * 8;
                            for (0..8) |by| {
                                const dst_y = bv * 8 + by;
                                const dst_x = bh * 8;
                                @memcpy(
                                    mcu_comp[c][dst_y * comp_stride + dst_x ..][0..8],
                                    block_px[by * 8 ..][0..8],
                                );
                            }
                        }
                    }
                }

                // Write MCU pixels to RGB24 output
                const base_x = mx * mcu_w;
                const base_y = my * mcu_h;
                for (0..mcu_h) |py| {
                    const img_y = base_y + py;
                    if (img_y >= info.height) break;
                    for (0..mcu_w) |px| {
                        const img_x = base_x + px;
                        if (img_x >= info.width) break;

                        const out_idx = (img_y * @as(usize, info.width) + img_x) * 3;
                        if (info.component_count == 1) {
                            const g = mcu_comp[0][py * mcu_w + px];
                            rgb[out_idx] = g;
                            rgb[out_idx + 1] = g;
                            rgb[out_idx + 2] = g;
                        } else {
                            const y_h: usize = info.components[0].horizontal_sampling;
                            const y_v: usize = info.components[0].vertical_sampling;
                            const cb_h: usize = info.components[1].horizontal_sampling;
                            const cb_v: usize = info.components[1].vertical_sampling;
                            const cr_h: usize = info.components[2].horizontal_sampling;
                            const cr_v: usize = info.components[2].vertical_sampling;

                            const y_val: f32 = @floatFromInt(mcu_comp[0][(py * y_v / max_v) * (y_h * 8) + (px * y_h / max_h)]);
                            const cb_val: f32 = @as(f32, @floatFromInt(mcu_comp[1][(py * cb_v / max_v) * (cb_h * 8) + (px * cb_h / max_h)])) - 128.0;
                            const cr_val: f32 = @as(f32, @floatFromInt(mcu_comp[2][(py * cr_v / max_v) * (cr_h * 8) + (px * cr_h / max_h)])) - 128.0;

                            const r = @round(y_val + 1.402 * cr_val);
                            const g = @round(y_val - 0.344136 * cb_val - 0.714136 * cr_val);
                            const b = @round(y_val + 1.772 * cb_val);

                            rgb[out_idx] = @intFromFloat(std.math.clamp(r, 0.0, 255.0));
                            rgb[out_idx + 1] = @intFromFloat(std.math.clamp(g, 0.0, 255.0));
                            rgb[out_idx + 2] = @intFromFloat(std.math.clamp(b, 0.0, 255.0));
                        }
                    }
                }

                mcu_index += 1;
            }
        }

        return rgb;
    }
};

// ============================================================================
// Baseline JPEG / MJPEG Encoder
// ============================================================================

/// MJPEG encoder configuration.
pub const MjpegEncoderConfig = struct {
    quality: u8 = 85, // 1-100
    chroma_subsampling: ChromaSubsampling = .yuv420,

    pub const ChromaSubsampling = enum {
        yuv420, // 4:2:0 (most common)
        yuv422, // 4:2:2
        yuv444, // 4:4:4 (no subsampling)
    };
};

const JpegBitWriter = struct {
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    bit_buf: u32 = 0,
    bit_count: u6 = 0,

    fn writeBits(self: *JpegBitWriter, bits: u16, len: u5) !void {
        if (len == 0) return;
        const mask: u32 = (@as(u32, 1) << len) - 1;
        self.bit_buf = (self.bit_buf << len) | (@as(u32, bits) & mask);
        self.bit_count += len;

        while (self.bit_count >= 8) {
            self.bit_count -= 8;
            const byte: u8 = @truncate(self.bit_buf >> @intCast(self.bit_count));
            try self.out.append(self.allocator, byte);
            if (byte == 0xFF) {
                try self.out.append(self.allocator, 0x00); // Byte-stuffing
            }
        }
    }

    fn flush(self: *JpegBitWriter) !void {
        if (self.bit_count > 0) {
            const pad: u4 = @intCast(8 - self.bit_count);
            const ones: u16 = (@as(u16, 1) << pad) - 1;
            try self.writeBits(ones, @intCast(pad));
        }
    }
};

/// Real pure-Zig Baseline DCT MJPEG/JPEG encoder (encodes RGB24 -> JFIF JPEG bytes).
pub const MjpegEncoder = struct {
    allocator: std.mem.Allocator,
    config: MjpegEncoderConfig,
    luma_qt: [64]u8,
    chroma_qt: [64]u8,
    dc_luma: HuffmanEncodeTable,
    ac_luma: HuffmanEncodeTable,
    dc_chroma: HuffmanEncodeTable,
    ac_chroma: HuffmanEncodeTable,

    pub fn init(allocator: std.mem.Allocator, config: MjpegEncoderConfig) MjpegEncoder {
        const q = std.math.clamp(config.quality, 1, 100);
        return .{
            .allocator = allocator,
            .config = .{ .quality = q, .chroma_subsampling = config.chroma_subsampling },
            .luma_qt = scaleQuantTable(&STD_LUMA_QUANT, q),
            .chroma_qt = scaleQuantTable(&STD_CHROMA_QUANT, q),
            .dc_luma = HuffmanEncodeTable.build(&STD_DC_LUMA_BITS, &STD_DC_LUMA_VALS),
            .ac_luma = HuffmanEncodeTable.build(&STD_AC_LUMA_BITS, &STD_AC_LUMA_VALS),
            .dc_chroma = HuffmanEncodeTable.build(&STD_DC_CHROMA_BITS, &STD_DC_CHROMA_VALS),
            .ac_chroma = HuffmanEncodeTable.build(&STD_AC_CHROMA_BITS, &STD_AC_CHROMA_VALS),
        };
    }

    fn scaleQuantTable(base: *const [64]u8, quality: u8) [64]u8 {
        const scale: u32 = if (quality < 50)
            5000 / @as(u32, quality)
        else
            200 - @as(u32, quality) * 2;

        var out: [64]u8 = undefined;
        for (0..64) |i| {
            const v = (@as(u32, base[i]) * scale + 50) / 100;
            out[i] = @intCast(std.math.clamp(v, 1, 255));
        }
        return out;
    }

    fn categoryAndBits(value: i32) struct { cat: u5, bits: u16 } {
        if (value == 0) return .{ .cat = 0, .bits = 0 };
        const abs_v: u32 = @abs(value);
        const cat: u5 = @intCast(32 - @clz(abs_v));
        const bits: u16 = if (value > 0)
            @intCast(abs_v)
        else
            @intCast(@as(i32, @intCast((@as(u32, 1) << cat) - 1)) + value);
        return .{ .cat = cat, .bits = bits };
    }

    fn encodeBlock(
        bw: *JpegBitWriter,
        samples: *const [64]f32,
        quant: *const [64]u8,
        dc_tbl: *const HuffmanEncodeTable,
        ac_tbl: *const HuffmanEncodeTable,
        dc_pred: *i32,
    ) !void {
        var dct: [64]f32 = undefined;
        fdct8x8(samples, &dct);

        var q_zz: [64]i32 = undefined;
        for (0..64) |k| {
            const nat = ZIGZAG_TO_NATURAL[k];
            const qv: f32 = @floatFromInt(quant[nat]);
            q_zz[k] = @intFromFloat(@round(dct[nat] / qv));
        }

        // DC differential
        const dc_diff = q_zz[0] - dc_pred.*;
        dc_pred.* = q_zz[0];
        const dc_cb = categoryAndBits(dc_diff);
        try bw.writeBits(dc_tbl.codes[dc_cb.cat], @intCast(dc_tbl.lengths[dc_cb.cat]));
        if (dc_cb.cat > 0) {
            try bw.writeBits(dc_cb.bits, dc_cb.cat);
        }

        // AC run-length encoding
        var last_nz: usize = 0;
        for (1..64) |k| {
            if (q_zz[k] != 0) last_nz = k;
        }
        var zero_run: u8 = 0;
        for (1..last_nz + 1) |k| {
            if (q_zz[k] == 0) {
                zero_run += 1;
                if (zero_run == 16) {
                    try bw.writeBits(ac_tbl.codes[0xF0], @intCast(ac_tbl.lengths[0xF0]));
                    zero_run = 0;
                }
            } else {
                const ac_cb = categoryAndBits(q_zz[k]);
                const sym: u8 = (zero_run << 4) | @as(u8, ac_cb.cat);
                try bw.writeBits(ac_tbl.codes[sym], @intCast(ac_tbl.lengths[sym]));
                try bw.writeBits(ac_cb.bits, ac_cb.cat);
                zero_run = 0;
            }
        }
        if (last_nz < 63) {
            try bw.writeBits(ac_tbl.codes[0x00], @intCast(ac_tbl.lengths[0x00])); // EOB
        }
    }

    fn writeDqt(out: *std.ArrayList(u8), allocator: std.mem.Allocator, id: u8, table_natural: *const [64]u8) !void {
        try out.appendSlice(allocator, &.{ 0xFF, 0xDB, 0x00, 67, id });
        for (0..64) |k| {
            try out.append(allocator, table_natural[ZIGZAG_TO_NATURAL[k]]);
        }
    }

    fn writeDht(out: *std.ArrayList(u8), allocator: std.mem.Allocator, class_id: u8, bits: *const [16]u8, vals: []const u8) !void {
        const seg_len: u16 = @intCast(2 + 1 + 16 + vals.len);
        try out.appendSlice(allocator, &.{ 0xFF, 0xC4, @truncate(seg_len >> 8), @truncate(seg_len), class_id });
        try out.appendSlice(allocator, bits);
        try out.appendSlice(allocator, vals);
    }

    /// Encode tightly packed RGB24 pixels into a Baseline DCT JPEG/MJPEG frame.
    pub fn encodeRgb24(self: *const MjpegEncoder, rgb: []const u8, width: u16, height: u16) ![]u8 {
        if (width == 0 or height == 0) return error.InvalidDimensions;
        const needed = @as(usize, width) * @as(usize, height) * 3;
        if (rgb.len < needed) return error.InsufficientData;

        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(self.allocator);

        // SOI + APP0 (JFIF 1.01)
        try out.appendSlice(self.allocator, &.{
            0xFF, 0xD8,
            0xFF, 0xE0,
            0x00, 16,
            'J',  'F',
            'I',  'F',
            0x00, 0x01,
            0x01, 0x00,
            0x00, 0x01,
            0x00, 0x01,
            0x00, 0x00,
        });

        // DQT (Luma=0, Chroma=1)
        try writeDqt(&out, self.allocator, 0, &self.luma_qt);
        try writeDqt(&out, self.allocator, 1, &self.chroma_qt);

        const y_h: u8 = switch (self.config.chroma_subsampling) {
            .yuv444 => 1,
            .yuv422, .yuv420 => 2,
        };
        const y_v: u8 = switch (self.config.chroma_subsampling) {
            .yuv444, .yuv422 => 1,
            .yuv420 => 2,
        };
        const y_hv: u8 = (y_h << 4) | y_v;

        // SOF0 (Baseline DCT, 8-bit, 3 components YCbCr)
        try out.appendSlice(self.allocator, &.{
            0xFF,                   0xC0,              0x00,                  17,               8,
            @truncate(height >> 8), @truncate(height), @truncate(width >> 8), @truncate(width), 3,
            1,                      y_hv,              0,                     2,                0x11,
            1,                      3,                 0x11,                  1,
        });

        // DHT (DC0, AC0, DC1, AC1)
        try writeDht(&out, self.allocator, 0x00, &STD_DC_LUMA_BITS, &STD_DC_LUMA_VALS);
        try writeDht(&out, self.allocator, 0x10, &STD_AC_LUMA_BITS, &STD_AC_LUMA_VALS);
        try writeDht(&out, self.allocator, 0x01, &STD_DC_CHROMA_BITS, &STD_DC_CHROMA_VALS);
        try writeDht(&out, self.allocator, 0x11, &STD_AC_CHROMA_BITS, &STD_AC_CHROMA_VALS);

        // SOS
        try out.appendSlice(self.allocator, &.{
            0xFF, 0xDA, 0x00, 12,
            3,    1,    0x00, 2,
            0x11, 3,    0x11, 0x00,
            0x3F, 0x00,
        });

        // Encode MCUs
        var bw = JpegBitWriter{ .allocator = self.allocator, .out = &out };
        var dc_y: i32 = 0;
        var dc_cb: i32 = 0;
        var dc_cr: i32 = 0;

        const mcu_w: usize = @as(usize, y_h) * 8;
        const mcu_h: usize = @as(usize, y_v) * 8;
        const mcus_x = (@as(usize, width) + mcu_w - 1) / mcu_w;
        const mcus_y = (@as(usize, height) + mcu_h - 1) / mcu_h;

        var y_block: [64]f32 = undefined;
        var cb_block: [64]f32 = undefined;
        var cr_block: [64]f32 = undefined;

        for (0..mcus_y) |my| {
            for (0..mcus_x) |mx| {
                const base_x = mx * mcu_w;
                const base_y = my * mcu_h;

                // Encode Y blocks
                for (0..y_v) |bv| {
                    for (0..y_h) |bh| {
                        for (0..8) |by| {
                            const sy = @min(base_y + bv * 8 + by, @as(usize, height) - 1);
                            for (0..8) |bx| {
                                const sx = @min(base_x + bh * 8 + bx, @as(usize, width) - 1);
                                const idx = (sy * @as(usize, width) + sx) * 3;
                                const r: f32 = @floatFromInt(rgb[idx]);
                                const g: f32 = @floatFromInt(rgb[idx + 1]);
                                const b: f32 = @floatFromInt(rgb[idx + 2]);
                                y_block[by * 8 + bx] = (0.299 * r + 0.587 * g + 0.114 * b) - 128.0;
                            }
                        }
                        try encodeBlock(&bw, &y_block, &self.luma_qt, &self.dc_luma, &self.ac_luma, &dc_y);
                    }
                }

                // Sample and encode Cb and Cr blocks
                const inv_n: f32 = 1.0 / @as(f32, @floatFromInt(@as(usize, y_h) * @as(usize, y_v)));
                for (0..8) |cy| {
                    for (0..8) |cx| {
                        var cb_sum: f32 = 0.0;
                        var cr_sum: f32 = 0.0;
                        for (0..y_v) |dy| {
                            const sy = @min(base_y + cy * y_v + dy, @as(usize, height) - 1);
                            for (0..y_h) |dx| {
                                const sx = @min(base_x + cx * y_h + dx, @as(usize, width) - 1);
                                const idx = (sy * @as(usize, width) + sx) * 3;
                                const r: f32 = @floatFromInt(rgb[idx]);
                                const g: f32 = @floatFromInt(rgb[idx + 1]);
                                const b: f32 = @floatFromInt(rgb[idx + 2]);
                                cb_sum += -0.168736 * r - 0.331264 * g + 0.5 * b;
                                cr_sum += 0.5 * r - 0.418688 * g - 0.081312 * b;
                            }
                        }
                        cb_block[cy * 8 + cx] = cb_sum * inv_n;
                        cr_block[cy * 8 + cx] = cr_sum * inv_n;
                    }
                }
                try encodeBlock(&bw, &cb_block, &self.chroma_qt, &self.dc_chroma, &self.ac_chroma, &dc_cb);
                try encodeBlock(&bw, &cr_block, &self.chroma_qt, &self.dc_chroma, &self.ac_chroma, &dc_cr);
            }
        }

        try bw.flush();
        // EOI
        try out.appendSlice(self.allocator, &.{ 0xFF, 0xD9 });
        return out.toOwnedSlice(self.allocator);
    }
};

// ============================================================================
// Tests
// ============================================================================

test "MJPEG Baseline DCT encode and decode round-trip across subsampling modes" {
    const allocator = std.testing.allocator;
    const width: u16 = 24;
    const height: u16 = 18; // Non-multiple of 16 tests MCU edge padding

    const rgb = try allocator.alloc(u8, @as(usize, width) * @as(usize, height) * 3);
    defer allocator.free(rgb);

    // Smooth RGB color gradient
    for (0..height) |y| {
        for (0..width) |x| {
            const idx = (y * width + x) * 3;
            rgb[idx] = @intCast((x * 255) / (width - 1));
            rgb[idx + 1] = @intCast((y * 255) / (height - 1));
            rgb[idx + 2] = 128;
        }
    }

    for ([_]MjpegEncoderConfig.ChromaSubsampling{ .yuv444, .yuv422, .yuv420 }) |sub| {
        const encoder = MjpegEncoder.init(allocator, .{ .quality = 95, .chroma_subsampling = sub });
        const jpeg_bytes = try encoder.encodeRgb24(rgb, width, height);
        defer allocator.free(jpeg_bytes);

        try std.testing.expect(isJpeg(jpeg_bytes));
        const info = try MjpegParser.parseFrameInfo(jpeg_bytes);
        try std.testing.expectEqual(width, info.width);
        try std.testing.expectEqual(height, info.height);
        try std.testing.expectEqual(@as(u8, 3), info.component_count);

        var decoder = MjpegDecoder.init(allocator);
        const decoded = try decoder.decodeFrame(jpeg_bytes);
        defer allocator.free(decoded);
        try std.testing.expectEqual(rgb.len, decoded.len);

        // Compute MSE / PSNR to verify genuine high-fidelity reconstruction
        var mse: f64 = 0.0;
        for (rgb, decoded) |orig, rec| {
            const diff = @as(f64, @floatFromInt(orig)) - @as(f64, @floatFromInt(rec));
            mse += diff * diff;
        }
        mse /= @as(f64, @floatFromInt(rgb.len));
        const psnr = if (mse < 1e-6) 99.0 else 10.0 * std.math.log10((255.0 * 255.0) / mse);
        try std.testing.expect(psnr > 34.0);
    }
}

test "MJPEG decoder rejects malformed inputs cleanly" {
    const allocator = std.testing.allocator;
    var decoder = MjpegDecoder.init(allocator);
    try std.testing.expectError(error.NotJpeg, decoder.decodeFrame("not a jpeg"));
    try std.testing.expectError(error.NoFrameInfo, decoder.decodeFrame(&.{ 0xFF, 0xD8, 0xFF, 0xD9 }));
}
