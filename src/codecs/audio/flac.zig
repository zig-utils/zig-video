// Home Video Library - FLAC Audio Codec
// Free Lossless Audio Codec parsing
// Reference: FLAC format specification

const std = @import("std");
const types = @import("../../core/types.zig");
const frame_mod = @import("../../core/frame.zig");
const err = @import("../../core/error.zig");

const VideoError = err.VideoError;

// ============================================================================
// FLAC Block Types
// ============================================================================

pub const BlockType = enum(u7) {
    streaminfo = 0,
    padding = 1,
    application = 2,
    seektable = 3,
    vorbis_comment = 4,
    cuesheet = 5,
    picture = 6,
    _,

    pub fn isValid(self: BlockType) bool {
        return @backingInt(self) <= 6 or @backingInt(self) >= 127;
    }
};

// ============================================================================
// FLAC Stream Info
// ============================================================================

pub const StreamInfo = struct {
    min_block_size: u16,
    max_block_size: u16,
    min_frame_size: u24,
    max_frame_size: u24,
    sample_rate: u32,
    channels: u8,
    bits_per_sample: u8,
    total_samples: u64,
    md5_signature: [16]u8,

    pub fn parse(data: []const u8) !StreamInfo {
        if (data.len < 34) {
            return VideoError.TruncatedData;
        }

        const min_block_size = std.mem.readInt(u16, data[0..2], .big);
        const max_block_size = std.mem.readInt(u16, data[2..4], .big);

        // 24-bit values
        const min_frame_size: u24 = (@as(u24, data[4]) << 16) | (@as(u24, data[5]) << 8) | @as(u24, data[6]);
        const max_frame_size: u24 = (@as(u24, data[7]) << 16) | (@as(u24, data[8]) << 8) | @as(u24, data[9]);

        // Sample rate (20 bits), channels (3 bits), bits per sample (5 bits), total samples (36 bits)
        const sample_rate: u32 = (@as(u32, data[10]) << 12) | (@as(u32, data[11]) << 4) | (@as(u32, data[12]) >> 4);
        const channels: u8 = ((data[12] >> 1) & 0x07) + 1;
        const bits_per_sample: u8 = (((data[12] & 0x01) << 4) | ((data[13] >> 4) & 0x0F)) + 1;

        // Total samples (36 bits)
        const total_samples: u64 = (@as(u64, data[13] & 0x0F) << 32) |
            (@as(u64, data[14]) << 24) |
            (@as(u64, data[15]) << 16) |
            (@as(u64, data[16]) << 8) |
            (@as(u64, data[17]));

        var md5: [16]u8 = undefined;
        @memcpy(&md5, data[18..34]);

        return StreamInfo{
            .min_block_size = min_block_size,
            .max_block_size = max_block_size,
            .min_frame_size = min_frame_size,
            .max_frame_size = max_frame_size,
            .sample_rate = sample_rate,
            .channels = channels,
            .bits_per_sample = bits_per_sample,
            .total_samples = total_samples,
            .md5_signature = md5,
        };
    }

    /// Get duration in seconds
    pub fn getDuration(self: *const StreamInfo) f64 {
        if (self.sample_rate == 0) return 0;
        return @as(f64, @floatFromInt(self.total_samples)) / @as(f64, @floatFromInt(self.sample_rate));
    }

    /// Get bitrate estimate
    pub fn getBitrate(self: *const StreamInfo) u32 {
        return self.sample_rate * @as(u32, self.channels) * @as(u32, self.bits_per_sample);
    }
};

// ============================================================================
// FLAC Seek Point
// ============================================================================

pub const SeekPoint = struct {
    sample_number: u64,
    stream_offset: u64,
    frame_samples: u16,

    pub fn parse(data: []const u8) !SeekPoint {
        if (data.len < 18) {
            return VideoError.TruncatedData;
        }

        return SeekPoint{
            .sample_number = std.mem.readInt(u64, data[0..8], .big),
            .stream_offset = std.mem.readInt(u64, data[8..16], .big),
            .frame_samples = std.mem.readInt(u16, data[16..18], .big),
        };
    }

    pub fn isPlaceholder(self: *const SeekPoint) bool {
        return self.sample_number == 0xFFFFFFFFFFFFFFFF;
    }
};

// ============================================================================
// FLAC Metadata Block Header
// ============================================================================

pub const MetadataBlockHeader = struct {
    is_last: bool,
    block_type: BlockType,
    length: u24,

    pub fn parse(data: []const u8) !MetadataBlockHeader {
        if (data.len < 4) {
            return VideoError.TruncatedData;
        }

        const is_last = (data[0] & 0x80) != 0;
        const block_type: BlockType = @fromBackingInt(@intCast(@as(u7, @truncate(data[0] & 0x7F))));
        const length: u24 = (@as(u24, data[1]) << 16) | (@as(u24, data[2]) << 8) | @as(u24, data[3]);

        return MetadataBlockHeader{
            .is_last = is_last,
            .block_type = block_type,
            .length = length,
        };
    }
};

// ============================================================================
// FLAC Picture
// ============================================================================

pub const PictureType = enum(u32) {
    other = 0,
    file_icon_32x32 = 1,
    other_file_icon = 2,
    cover_front = 3,
    cover_back = 4,
    leaflet_page = 5,
    media = 6,
    lead_artist = 7,
    artist = 8,
    conductor = 9,
    band = 10,
    composer = 11,
    lyricist = 12,
    recording_location = 13,
    during_recording = 14,
    during_performance = 15,
    screen_capture = 16,
    bright_fish = 17, // A bright coloured fish
    illustration = 18,
    band_logotype = 19,
    publisher_logotype = 20,
    _,
};

pub const Picture = struct {
    picture_type: PictureType,
    mime_type: []const u8,
    description: []const u8,
    width: u32,
    height: u32,
    color_depth: u32,
    colors_used: u32,
    data: []const u8,
    allocator: std.mem.Allocator,

    pub fn parse(allocator: std.mem.Allocator, data: []const u8) !Picture {
        if (data.len < 32) {
            return VideoError.TruncatedData;
        }

        var pos: usize = 0;

        const picture_type: PictureType = @fromBackingInt(@intCast(std.mem.readInt(u32, data[pos..][0..4], .big)));
        pos += 4;

        const mime_len = std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += 4;

        if (mime_len > data.len - pos) return VideoError.TruncatedData;
        const mime_type = try allocator.dupe(u8, data[pos..][0..mime_len]);
        errdefer allocator.free(mime_type);
        pos += mime_len;

        if (data.len - pos < 4) return VideoError.TruncatedData;
        const desc_len = std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += 4;

        if (desc_len > data.len - pos) return VideoError.TruncatedData;
        const description = try allocator.dupe(u8, data[pos..][0..desc_len]);
        errdefer allocator.free(description);
        pos += desc_len;

        if (data.len - pos < 20) {
            return VideoError.TruncatedData;
        }

        const width = std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += 4;
        const height = std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += 4;
        const color_depth = std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += 4;
        const colors_used = std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += 4;
        const pic_data_len = std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += 4;

        if (pic_data_len > data.len - pos) {
            return VideoError.TruncatedData;
        }
        const pic_data = try allocator.dupe(u8, data[pos..][0..pic_data_len]);

        return Picture{
            .picture_type = picture_type,
            .mime_type = mime_type,
            .description = description,
            .width = width,
            .height = height,
            .color_depth = color_depth,
            .colors_used = colors_used,
            .data = pic_data,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Picture) void {
        self.allocator.free(self.mime_type);
        self.allocator.free(self.description);
        self.allocator.free(self.data);
    }
};

// ============================================================================
// FLAC Frame Header
// ============================================================================

pub const ChannelAssignment = enum(u4) {
    independent = 0, // 1-8 channels
    left_side = 8, // left/side stereo
    side_right = 9, // side/right stereo
    mid_side = 10, // mid/side stereo
    _,
};

pub const FrameHeader = struct {
    blocking_strategy: bool, // false = fixed, true = variable
    block_size: u32,
    sample_rate: u32,
    channel_assignment: ChannelAssignment,
    channels: u8,
    sample_size: u8,
    frame_or_sample_number: u64,
    crc8: u8,

    pub fn getBlockSize(code: u4, extended_data: []const u8) u32 {
        return switch (code) {
            0 => 0, // reserved
            1 => 192,
            2 => 576,
            3 => 1152,
            4 => 2304,
            5 => 4608,
            6 => if (extended_data.len >= 1) @as(u32, extended_data[0]) + 1 else 0,
            7 => if (extended_data.len >= 2) @as(u32, std.mem.readInt(u16, extended_data[0..2], .big)) + 1 else 0,
            8 => 256,
            9 => 512,
            10 => 1024,
            11 => 2048,
            12 => 4096,
            13 => 8192,
            14 => 16384,
            15 => 32768,
        };
    }

    pub fn getSampleRate(code: u4, stream_info_rate: u32, extended_data: []const u8) u32 {
        return switch (code) {
            0 => stream_info_rate,
            1 => 88200,
            2 => 176400,
            3 => 192000,
            4 => 8000,
            5 => 16000,
            6 => 22050,
            7 => 24000,
            8 => 32000,
            9 => 44100,
            10 => 48000,
            11 => 96000,
            12 => if (extended_data.len >= 1) @as(u32, extended_data[0]) * 1000 else 0,
            13 => if (extended_data.len >= 2) std.mem.readInt(u16, extended_data[0..2], .big) else 0,
            14 => if (extended_data.len >= 2) @as(u32, std.mem.readInt(u16, extended_data[0..2], .big)) * 10 else 0,
            15 => 0, // invalid
        };
    }

    pub fn getSampleSize(code: u3, stream_info_bits: u8) u8 {
        return switch (code) {
            0 => stream_info_bits,
            1 => 8,
            2 => 12,
            3 => 0, // reserved
            4 => 16,
            5 => 20,
            6 => 24,
            7 => 32, // RFC 9639 32-bit PCM
        };
    }
};

// ============================================================================
// FLAC CRC-8 (poly 0x07) & CRC-16 (poly 0x8005)
// ============================================================================

pub fn crc8(data: []const u8) u8 {
    var crc: u8 = 0;
    for (data) |byte| {
        crc ^= byte;
        for (0..8) |_| {
            if ((crc & 0x80) != 0) {
                crc = (crc << 1) ^ 0x07;
            } else {
                crc <<= 1;
            }
        }
    }
    return crc;
}

pub fn crc16(data: []const u8) u16 {
    var crc: u16 = 0;
    for (data) |byte| {
        crc ^= @as(u16, byte) << 8;
        for (0..8) |_| {
            if ((crc & 0x8000) != 0) {
                crc = (crc << 1) ^ 0x8005;
            } else {
                crc <<= 1;
            }
        }
    }
    return crc;
}

// ============================================================================
// Decoded FLAC Audio Frame
// ============================================================================

pub const DecodedFrame = struct {
    header: FrameHeader,
    /// Interleaved signed PCM samples (`header.block_size * header.channels`).
    samples: []i32,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *DecodedFrame) void {
        self.allocator.free(self.samples);
    }
};

const FlacBitReader = struct {
    data: []const u8,
    byte_pos: usize = 0,
    bit_pos: u3 = 0, // 0..7 MSB-first within data[byte_pos]

    fn readBit(self: *FlacBitReader) !u1 {
        if (self.byte_pos >= self.data.len) return VideoError.TruncatedData;
        const shift: u3 = 7 - self.bit_pos;
        const b: u1 = @truncate(self.data[self.byte_pos] >> shift);
        if (self.bit_pos == 7) {
            self.bit_pos = 0;
            self.byte_pos += 1;
        } else {
            self.bit_pos += 1;
        }
        return b;
    }

    fn readBits(self: *FlacBitReader, n: u6) !u64 {
        if (n == 0) return 0;
        if (n > 64) return VideoError.InvalidHeader;
        var val: u64 = 0;
        var rem: u6 = n;
        while (rem > 0) {
            if (self.byte_pos >= self.data.len) return VideoError.TruncatedData;
            const avail: u6 = @as(u6, 8) - self.bit_pos;
            const take: u6 = @min(rem, avail);
            const shift: u3 = @intCast(avail - take);
            const mask: u8 = if (take == 8) 0xFF else (@as(u8, 1) << @intCast(take)) - 1;
            const chunk: u64 = (self.data[self.byte_pos] >> shift) & mask;
            val = (val << @intCast(take)) | chunk;
            rem -= take;
            if (take == avail) {
                self.bit_pos = 0;
                self.byte_pos += 1;
            } else {
                self.bit_pos += @intCast(take);
            }
        }
        return val;
    }

    fn readSignedBits(self: *FlacBitReader, n: u6) !i64 {
        if (n == 0) return 0;
        const raw = try self.readBits(n);
        if (n >= 64) return @bitCast(raw);
        const sign_bit: u64 = @as(u64, 1) << (n - 1);
        if ((raw & sign_bit) != 0) {
            const ext_mask: u64 = ~((@as(u64, 1) << n) - 1);
            return @bitCast(raw | ext_mask);
        }
        return @intCast(raw);
    }

    fn readUnaryZeroCount(self: *FlacBitReader) !u32 {
        var zeros: u32 = 0;
        while (true) {
            if (self.byte_pos >= self.data.len) return VideoError.TruncatedData;
            const b = self.data[self.byte_pos];
            if (self.bit_pos == 0 and b == 0) {
                zeros = std.math.add(u32, zeros, 8) catch return VideoError.CorruptFrame;
                if (zeros > 1_000_000) return VideoError.CorruptFrame;
                self.byte_pos += 1;
                continue;
            }
            const bit = try self.readBit();
            if (bit == 1) return zeros;
            zeros = std.math.add(u32, zeros, 1) catch return VideoError.CorruptFrame;
            if (zeros > 1_000_000) return VideoError.CorruptFrame;
        }
    }

    fn alignToByte(self: *FlacBitReader) void {
        if (self.bit_pos != 0) {
            self.bit_pos = 0;
            self.byte_pos += 1;
        }
    }
};

fn decodeUtf8CodedNumber(data: []const u8) !struct { value: u64, len: usize } {
    if (data.len == 0) return VideoError.TruncatedData;
    const b0 = data[0];
    if ((b0 & 0x80) == 0) return .{ .value = b0, .len = 1 };
    const leading_ones: u8 = @clz(~b0);
    if (leading_ones < 2 or leading_ones > 7) return VideoError.InvalidHeader;
    const total_bytes: usize = leading_ones;
    if (total_bytes > data.len) return VideoError.TruncatedData;

    const first_mask: u8 = if (leading_ones == 7) 0 else (@as(u8, 1) << @intCast(7 - leading_ones)) - 1;
    var val: u64 = b0 & first_mask;
    for (1..total_bytes) |i| {
        const cb = data[i];
        if ((cb & 0xC0) != 0x80) return VideoError.InvalidHeader;
        val = (val << 6) | (cb & 0x3F);
    }
    return .{ .value = val, .len = total_bytes };
}

// ============================================================================
// FLAC Reader
// ============================================================================

pub const FlacReader = struct {
    data: []const u8,
    pos: usize,
    stream_info: ?StreamInfo,
    seek_points: std.ArrayList(SeekPoint),
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, data: []const u8) !Self {
        var reader = Self{
            .data = data,
            .pos = 0,
            .stream_info = null,
            .seek_points = .empty,
            .allocator = allocator,
        };
        errdefer reader.deinit();

        try reader.parse();
        return reader;
    }

    pub fn deinit(self: *Self) void {
        self.seek_points.deinit(self.allocator);
    }

    fn parse(self: *Self) !void {
        // Check magic number "fLaC"
        if (self.data.len < 4 or !std.mem.eql(u8, self.data[0..4], "fLaC")) {
            return VideoError.InvalidMagicBytes;
        }
        self.pos = 4;

        // Parse metadata blocks
        var is_last = false;
        while (!is_last and self.pos < self.data.len) {
            const header = try MetadataBlockHeader.parse(self.data[self.pos..]);
            self.pos += 4;

            is_last = header.is_last;

            if (header.length > self.data.len - self.pos) {
                return VideoError.TruncatedData;
            }
            const block_end = self.pos + header.length;

            const block_data = self.data[self.pos..block_end];

            switch (header.block_type) {
                .streaminfo => {
                    self.stream_info = try StreamInfo.parse(block_data);
                },
                .seektable => {
                    try self.parseSeekTable(block_data);
                },
                else => {},
            }

            self.pos = block_end;
        }

        if (self.stream_info == null) {
            return VideoError.InvalidHeader;
        }
    }

    fn parseSeekTable(self: *Self, data: []const u8) !void {
        var offset: usize = 0;
        while (offset + 18 <= data.len) {
            const seek_point = try SeekPoint.parse(data[offset..]);
            if (!seek_point.isPlaceholder()) {
                try self.seek_points.append(self.allocator, seek_point);
            }
            offset += 18;
        }
    }

    /// Get stream duration in seconds
    pub fn getDuration(self: *const Self) ?f64 {
        if (self.stream_info) |info| {
            return info.getDuration();
        }
        return null;
    }

    /// Get sample rate
    pub fn getSampleRate(self: *const Self) ?u32 {
        if (self.stream_info) |info| {
            return info.sample_rate;
        }
        return null;
    }

    /// Get number of channels
    pub fn getChannels(self: *const Self) ?u8 {
        if (self.stream_info) |info| {
            return info.channels;
        }
        return null;
    }

    /// Get bits per sample
    pub fn getBitsPerSample(self: *const Self) ?u8 {
        if (self.stream_info) |info| {
            return info.bits_per_sample;
        }
        return null;
    }

    /// Reset frame decode cursor back to the first audio frame after metadata blocks.
    pub fn resetToAudioStart(self: *Self) !void {
        self.pos = 0;
        self.seek_points.clearRetainingCapacity();
        try self.parse();
    }

    /// Decode the next RFC 9639 FLAC audio frame starting at `self.pos`.
    /// Returns `null` cleanly at EOF.
    pub fn decodeNextFrame(self: *Self) !?DecodedFrame {
        if (self.pos >= self.data.len) return null;
        const si = self.stream_info orelse return VideoError.InvalidHeader;
        const frame_start = self.pos;
        if (self.data.len - frame_start < 6) return VideoError.TruncatedData;

        // Frame sync code: 14 bits 0b11111111111110, 1 reserved bit (0), 1 blocking strategy bit
        const b0 = self.data[frame_start];
        const b1 = self.data[frame_start + 1];
        if (b0 != 0xFF or (b1 & 0xFE) != 0xF8) return VideoError.InvalidMagicBytes;
        const blocking_strategy = (b1 & 0x01) != 0;

        const b2 = self.data[frame_start + 2];
        const b3 = self.data[frame_start + 3];
        const bs_code: u4 = @truncate(b2 >> 4);
        const sr_code: u4 = @truncate(b2 & 0x0F);
        const ch_raw: u4 = @truncate(b3 >> 4);
        const ss_code: u3 = @truncate((b3 >> 1) & 0x07);
        if ((b3 & 0x01) != 0) return VideoError.InvalidHeader;

        if (ch_raw > 10) return VideoError.InvalidHeader;
        const channels: u8 = if (ch_raw < 8) @as(u8, ch_raw) + 1 else 2;
        const ch_assign: ChannelAssignment = if (ch_raw < 8)
            .independent
        else
            @fromBackingInt(ch_raw);

        const sample_size = FrameHeader.getSampleSize(ss_code, si.bits_per_sample);
        if (sample_size < 4 or sample_size > 32) return VideoError.InvalidHeader;

        var hdr_pos = frame_start + 4;
        const coded_num = try decodeUtf8CodedNumber(self.data[hdr_pos..]);
        hdr_pos += coded_num.len;

        // Extended block size
        var bs_ext_len: usize = 0;
        if (bs_code == 6) bs_ext_len = 1 else if (bs_code == 7) bs_ext_len = 2;
        if (bs_ext_len > self.data.len - hdr_pos) return VideoError.TruncatedData;
        const block_size = FrameHeader.getBlockSize(bs_code, self.data[hdr_pos .. hdr_pos + bs_ext_len]);
        hdr_pos += bs_ext_len;
        if (block_size == 0 or block_size > 65535) return VideoError.InvalidHeader;

        // Extended sample rate
        var sr_ext_len: usize = 0;
        if (sr_code == 12) sr_ext_len = 1 else if (sr_code == 13 or sr_code == 14) sr_ext_len = 2;
        if (sr_ext_len > self.data.len - hdr_pos) return VideoError.TruncatedData;
        const sample_rate = FrameHeader.getSampleRate(sr_code, si.sample_rate, self.data[hdr_pos .. hdr_pos + sr_ext_len]);
        hdr_pos += sr_ext_len;
        if (sample_rate == 0) return VideoError.InvalidSampleRate;

        // Header CRC-8 verification
        if (hdr_pos >= self.data.len) return VideoError.TruncatedData;
        const expected_crc8 = self.data[hdr_pos];
        if (crc8(self.data[frame_start..hdr_pos]) != expected_crc8) {
            return VideoError.CorruptFrame;
        }
        hdr_pos += 1;

        const header = FrameHeader{
            .blocking_strategy = blocking_strategy,
            .block_size = block_size,
            .sample_rate = sample_rate,
            .channel_assignment = ch_assign,
            .channels = channels,
            .sample_size = sample_size,
            .frame_or_sample_number = coded_num.value,
            .crc8 = expected_crc8,
        };

        // Allocate planar i64 scratch channels for exact lossless restoration
        const bs_usize: usize = block_size;
        const ch_usize: usize = channels;
        const planar = try self.allocator.alloc(i64, bs_usize * ch_usize);
        defer self.allocator.free(planar);

        var br = FlacBitReader{ .data = self.data[hdr_pos..] };
        for (0..ch_usize) |ch| {
            const is_side = switch (ch_assign) {
                .left_side => ch == 1,
                .side_right => ch == 0,
                .mid_side => ch == 1,
                else => false,
            };
            const base_bps: u8 = sample_size + @as(u8, @intFromBool(is_side));
            try decodeSubframe(&br, planar[ch * bs_usize .. (ch + 1) * bs_usize], base_bps);
        }

        // Byte-align and verify 16-bit frame footer CRC-16
        br.alignToByte();
        const footer_off = hdr_pos + br.byte_pos;
        if (footer_off + 2 > self.data.len) return VideoError.TruncatedData;
        const expected_crc16 = std.mem.readInt(u16, self.data[footer_off..][0..2], .big);
        if (crc16(self.data[frame_start..footer_off]) != expected_crc16) {
            return VideoError.CorruptFrame;
        }

        // Channel decorrelation (RFC 9639 Section 4.2)
        if (ch_usize == 2) {
            const c0 = planar[0..bs_usize];
            const c1 = planar[bs_usize .. 2 * bs_usize];
            switch (ch_assign) {
                .left_side => {
                    for (0..bs_usize) |i| c1[i] = c0[i] -% c1[i];
                },
                .side_right => {
                    for (0..bs_usize) |i| c0[i] = c0[i] +% c1[i];
                },
                .mid_side => {
                    for (0..bs_usize) |i| {
                        const side = c1[i];
                        const mid = (c0[i] *% 2) | (side & 1);
                        c0[i] = (mid +% side) >> 1;
                        c1[i] = (mid -% side) >> 1;
                    }
                },
                else => {},
            }
        }

        // Interleave into owned i32 PCM output
        const out_samples = try self.allocator.alloc(i32, bs_usize * ch_usize);
        errdefer self.allocator.free(out_samples);
        for (0..bs_usize) |i| {
            for (0..ch_usize) |ch| {
                const v = std.math.clamp(planar[ch * bs_usize + i], std.math.minInt(i32), std.math.maxInt(i32));
                out_samples[i * ch_usize + ch] = @intCast(v);
            }
        }

        self.pos = footer_off + 2;
        return DecodedFrame{
            .header = header,
            .samples = out_samples,
            .allocator = self.allocator,
        };
    }

    /// Decode all audio frames into interleaved `i32` PCM samples.
    pub fn decodeAllPcmI32(self: *Self, allocator: std.mem.Allocator) ![]i32 {
        var all: std.ArrayList(i32) = .empty;
        errdefer all.deinit(allocator);

        const MAX_TOTAL_SAMPLES: usize = 64 * 1024 * 1024;
        while (try self.decodeNextFrame()) |f| {
            var frame = f;
            defer frame.deinit();
            if (all.items.len + frame.samples.len > MAX_TOTAL_SAMPLES) {
                return VideoError.OutOfMemory;
            }
            try all.appendSlice(allocator, frame.samples);
        }
        return all.toOwnedSlice(allocator);
    }

    /// Decode all audio frames into normalized interleaved `f32` PCM samples in `[-1.0, 1.0]`.
    pub fn decodeAllPcmF32(self: *Self, allocator: std.mem.Allocator) ![]f32 {
        const si = self.stream_info orelse return VideoError.InvalidHeader;
        if (si.bits_per_sample < 4 or si.bits_per_sample > 32) return VideoError.InvalidHeader;
        const pcm_i32 = try self.decodeAllPcmI32(allocator);
        defer allocator.free(pcm_i32);

        const scale: f64 = @floatFromInt(@as(u64, 1) << @intCast(si.bits_per_sample - 1));
        const out = try allocator.alloc(f32, pcm_i32.len);
        for (pcm_i32, 0..) |s, i| {
            out[i] = @floatCast(std.math.clamp(@as(f64, @floatFromInt(s)) / scale, -1.0, 1.0));
        }
        return out;
    }

    fn decodeSubframe(br: *FlacBitReader, out: []i64, base_bps: u8) !void {
        const hdr_byte = try br.readBits(8);
        if ((hdr_byte & 0x80) != 0) return VideoError.InvalidHeader;
        const sf_type: u6 = @truncate((hdr_byte >> 1) & 0x3F);
        const has_wasted = (hdr_byte & 0x01) != 0;

        var wasted_bits: u6 = 0;
        if (has_wasted) {
            const k = (try br.readUnaryZeroCount()) + 1;
            if (k >= base_bps) return VideoError.InvalidHeader;
            wasted_bits = @intCast(k);
        }
        const bps: u6 = @intCast(base_bps - wasted_bits);
        if (bps == 0 or bps > 33) return VideoError.InvalidHeader;

        if (sf_type == 0) {
            // CONSTANT
            const v = try br.readSignedBits(bps);
            @memset(out, v);
        } else if (sf_type == 1) {
            // VERBATIM
            for (out) |*dst| {
                dst.* = try br.readSignedBits(bps);
            }
        } else if (sf_type >= 8 and sf_type <= 12) {
            // FIXED (orders 0..4)
            const order: usize = sf_type - 8;
            if (order > out.len) return VideoError.InvalidHeader;
            for (0..order) |i| {
                out[i] = try br.readSignedBits(bps);
            }
            try decodeResidual(br, out[order..], out.len, order);
            for (order..out.len) |i| {
                const pred: i64 = switch (order) {
                    0 => 0,
                    1 => out[i - 1],
                    2 => 2 *% out[i - 1] -% out[i - 2],
                    3 => 3 *% out[i - 1] -% 3 *% out[i - 2] +% out[i - 3],
                    4 => 4 *% out[i - 1] -% 6 *% out[i - 2] +% 4 *% out[i - 3] -% out[i - 4],
                    else => unreachable,
                };
                out[i] = pred +% out[i];
            }
        } else if (sf_type >= 32) {
            // LPC (orders 1..32)
            const order: usize = @as(usize, sf_type) - 31;
            if (order == 0 or order > 32 or order > out.len) return VideoError.InvalidHeader;
            for (0..order) |i| {
                out[i] = try br.readSignedBits(bps);
            }
            const prec_raw: u4 = @truncate(try br.readBits(4));
            if (prec_raw == 15) return VideoError.InvalidHeader;
            const qlp_prec: u6 = @as(u6, prec_raw) + 1;
            const qlp_shift = try br.readSignedBits(5);
            if (qlp_shift < 0) return VideoError.InvalidHeader;
            const shift: u6 = @intCast(qlp_shift);

            var coefs: [32]i64 = undefined;
            for (0..order) |j| {
                coefs[j] = try br.readSignedBits(qlp_prec);
            }
            try decodeResidual(br, out[order..], out.len, order);
            for (order..out.len) |i| {
                var sum: i64 = 0;
                for (0..order) |j| {
                    sum +%= coefs[j] *% out[i - 1 - j];
                }
                out[i] = (sum >> shift) +% out[i];
            }
        } else {
            return VideoError.InvalidHeader;
        }

        if (wasted_bits > 0) {
            for (out) |*dst| {
                dst.* = dst.* << wasted_bits;
            }
        }
    }

    fn decodeResidual(br: *FlacBitReader, residuals: []i64, block_size: usize, predictor_order: usize) !void {
        const method: u2 = @truncate(try br.readBits(2));
        if (method > 1) return VideoError.InvalidHeader;
        const param_bits: u6 = if (method == 0) 4 else 5;
        const escape_code: u64 = if (method == 0) 15 else 31;

        const part_order: u4 = @truncate(try br.readBits(4));
        const num_parts: usize = @as(usize, 1) << part_order;
        if (num_parts > block_size or (block_size % num_parts) != 0) return VideoError.InvalidHeader;
        const base_part_samples = block_size / num_parts;
        if (base_part_samples < predictor_order) return VideoError.InvalidHeader;

        var out_idx: usize = 0;
        for (0..num_parts) |p| {
            const count = base_part_samples - (if (p == 0) predictor_order else 0);
            if (out_idx + count > residuals.len) return VideoError.InvalidHeader;

            const param = try br.readBits(param_bits);
            if (param == escape_code) {
                const raw_bps: u6 = @intCast(try br.readBits(5));
                if (raw_bps > 33) return VideoError.InvalidHeader;
                for (0..count) |_| {
                    residuals[out_idx] = if (raw_bps == 0) 0 else try br.readSignedBits(raw_bps);
                    out_idx += 1;
                }
            } else {
                const k: u6 = @intCast(param);
                for (0..count) |_| {
                    const q: u64 = try br.readUnaryZeroCount();
                    const r: u64 = try br.readBits(k);
                    const shifted_q = std.math.shlExact(u64, q, k) catch return VideoError.CorruptFrame;
                    const u = shifted_q | r;
                    const half: i64 = @intCast(u >> 1);
                    residuals[out_idx] = if ((u & 1) == 0) half else -half - 1;
                    out_idx += 1;
                }
            }
        }
    }
};

// ============================================================================
// FLAC Encoder (RFC 9639 Lossless Writer)
// ============================================================================

pub const FlacEncoderConfig = struct {
    sample_rate: u32 = 44100,
    channels: u8 = 2,
    bits_per_sample: u8 = 16,
    block_size: u16 = 4096,
    use_mid_side: bool = true,
    /// Maximum LPC predictor order (0 disables LPC; 1..12 enables Levinson-Durbin LPC).
    lpc_order: u5 = 8,
    /// Maximum Rice partition order (0..4 => up to 16 partitions per subframe).
    max_partition_order: u4 = 4,
};

const FlacBitWriter = struct {
    allocator: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,
    cur: u8 = 0,
    bits: u4 = 0,

    fn deinit(self: *FlacBitWriter) void {
        self.bytes.deinit(self.allocator);
    }

    fn clearRetainingCapacity(self: *FlacBitWriter) void {
        self.bytes.clearRetainingCapacity();
        self.cur = 0;
        self.bits = 0;
    }

    fn writeBits(self: *FlacBitWriter, val: u64, n: u6) !void {
        if (n == 0) return;
        var rem: u6 = n;
        while (rem > 0) {
            const space: u6 = @as(u6, 8) - self.bits;
            const take: u6 = @min(rem, space);
            const shift: u6 = rem - take;
            const mask: u64 = if (take == 64) std.math.maxInt(u64) else (@as(u64, 1) << take) - 1;
            const chunk: u8 = @truncate((val >> shift) & mask);
            if (take == 8) {
                self.cur = chunk;
            } else {
                self.cur = (self.cur << @intCast(take)) | chunk;
            }
            self.bits += @intCast(take);
            rem -= take;
            if (self.bits == 8) {
                try self.bytes.append(self.allocator, self.cur);
                self.cur = 0;
                self.bits = 0;
            }
        }
    }

    fn writeSignedBits(self: *FlacBitWriter, val: i64, n: u6) !void {
        if (n == 0) return;
        const mask: u64 = if (n >= 64) std.math.maxInt(u64) else (@as(u64, 1) << n) - 1;
        try self.writeBits(@as(u64, @bitCast(val)) & mask, n);
    }

    fn writeUnaryZerosThenOne(self: *FlacBitWriter, zeros: u64) !void {
        var rem = zeros;
        while (rem >= 8) : (rem -= 8) {
            try self.writeBits(0, 8);
        }
        if (rem > 0) {
            try self.writeBits(0, @intCast(rem));
        }
        try self.writeBits(1, 1);
    }

    fn writeRice(self: *FlacBitWriter, u: u64, k: u6) !void {
        const q = u >> k;
        try self.writeUnaryZerosThenOne(q);
        if (k > 0) try self.writeBits(u, k);
    }

    fn alignZero(self: *FlacBitWriter) !void {
        if (self.bits > 0) {
            const rem: u4 = 8 - self.bits;
            self.cur <<= @intCast(rem);
            try self.bytes.append(self.allocator, self.cur);
            self.cur = 0;
            self.bits = 0;
        }
    }
};

fn encodeUtf8CodedNumber(val: u64, out: *[7]u8) usize {
    if (val < 0x80) {
        out[0] = @intCast(val);
        return 1;
    } else if (val < 0x800) {
        out[0] = @intCast(0xC0 | (val >> 6));
        out[1] = @intCast(0x80 | (val & 0x3F));
        return 2;
    } else if (val < 0x10000) {
        out[0] = @intCast(0xE0 | (val >> 12));
        out[1] = @intCast(0x80 | ((val >> 6) & 0x3F));
        out[2] = @intCast(0x80 | (val & 0x3F));
        return 3;
    } else if (val < 0x200000) {
        out[0] = @intCast(0xF0 | (val >> 18));
        out[1] = @intCast(0x80 | ((val >> 12) & 0x3F));
        out[2] = @intCast(0x80 | ((val >> 6) & 0x3F));
        out[3] = @intCast(0x80 | (val & 0x3F));
        return 4;
    } else if (val < 0x4000000) {
        out[0] = @intCast(0xF8 | (val >> 24));
        out[1] = @intCast(0x80 | ((val >> 18) & 0x3F));
        out[2] = @intCast(0x80 | ((val >> 12) & 0x3F));
        out[3] = @intCast(0x80 | ((val >> 6) & 0x3F));
        out[4] = @intCast(0x80 | (val & 0x3F));
        return 5;
    } else if (val < 0x80000000) {
        out[0] = @intCast(0xFC | (val >> 30));
        out[1] = @intCast(0x80 | ((val >> 24) & 0x3F));
        out[2] = @intCast(0x80 | ((val >> 18) & 0x3F));
        out[3] = @intCast(0x80 | ((val >> 12) & 0x3F));
        out[4] = @intCast(0x80 | ((val >> 6) & 0x3F));
        out[5] = @intCast(0x80 | (val & 0x3F));
        return 6;
    } else {
        out[0] = 0xFE;
        out[1] = @intCast(0x80 | ((val >> 30) & 0x3F));
        out[2] = @intCast(0x80 | ((val >> 24) & 0x3F));
        out[3] = @intCast(0x80 | ((val >> 18) & 0x3F));
        out[4] = @intCast(0x80 | ((val >> 12) & 0x3F));
        out[5] = @intCast(0x80 | ((val >> 6) & 0x3F));
        out[6] = @intCast(0x80 | (val & 0x3F));
        return 7;
    }
}

fn foldSignedResidual(r: i64) u64 {
    if (r >= 0) return @as(u64, @intCast(r)) << 1;
    // Avoid overflow when r == minInt(i64)
    const mag: u64 = @intCast(-(r + 1));
    return (mag << 1) | 1;
}

/// Pure-Zig RFC 9639 lossless FLAC stream encoder.
/// Supports 1-8 channels, 4-32 bits/sample, CONSTANT/VERBATIM/FIXED(0..4)
/// subframes with Rice/Rice2 residual coding, optional mid-side stereo,
/// CRC-8/CRC-16 frame integrity, and STREAMINFO MD5 signatures.
pub const FlacWriter = struct {
    allocator: std.mem.Allocator,
    config: FlacEncoderConfig,
    output: std.ArrayList(u8),
    pending: std.ArrayList(i32),
    md5: std.crypto.hash.Md5,
    total_samples: u64 = 0,
    frame_number: u64 = 0,
    min_block_size: u16 = std.math.maxInt(u16),
    max_block_size: u16 = 0,
    min_frame_size: u32 = std.math.maxInt(u32),
    max_frame_size: u32 = 0,
    finalized: bool = false,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, config: FlacEncoderConfig) !Self {
        if (config.channels == 0 or config.channels > 8) return VideoError.InvalidChannelLayout;
        if (config.bits_per_sample < 4 or config.bits_per_sample > 32) return VideoError.UnsupportedSampleFormat;
        if (config.sample_rate == 0 or config.sample_rate > 655350) return VideoError.InvalidSampleRate;
        if (config.block_size < 16) return VideoError.InvalidHeader;

        var output: std.ArrayList(u8) = .empty;
        errdefer output.deinit(allocator);

        // "fLaC" magic + last metadata block STREAMINFO (34 bytes placeholder)
        try output.appendSlice(allocator, "fLaC");
        try output.appendSlice(allocator, &.{ 0x80, 0x00, 0x00, 34 });
        try output.appendNTimes(allocator, 0, 34);

        return .{
            .allocator = allocator,
            .config = config,
            .output = output,
            .pending = .empty,
            .md5 = std.crypto.hash.Md5.init(.{}),
        };
    }

    pub fn deinit(self: *Self) void {
        self.output.deinit(self.allocator);
        self.pending.deinit(self.allocator);
    }

    /// Write interleaved signed PCM samples (each value sign-extended to i32).
    pub fn writeSamplesI32(self: *Self, interleaved: []const i32) !void {
        if (self.finalized) return VideoError.InvalidState;
        const ch: usize = self.config.channels;
        if (interleaved.len % ch != 0) return VideoError.InvalidHeader;
        if (interleaved.len == 0) return;

        // Update STREAMINFO MD5 with raw little-endian signed PCM bytes
        const bytes_per_sample: usize = (@as(usize, self.config.bits_per_sample) + 7) / 8;
        var md5_buf: [512]u8 = undefined;
        var md5_len: usize = 0;
        for (interleaved) |s| {
            const raw: u32 = @bitCast(s);
            if (md5_len + bytes_per_sample > md5_buf.len) {
                self.md5.update(md5_buf[0..md5_len]);
                md5_len = 0;
            }
            for (0..bytes_per_sample) |b| {
                md5_buf[md5_len + b] = @truncate(raw >> @intCast(b * 8));
            }
            md5_len += bytes_per_sample;
        }
        if (md5_len > 0) self.md5.update(md5_buf[0..md5_len]);

        try self.pending.appendSlice(self.allocator, interleaved);
        self.total_samples += interleaved.len / ch;

        const block_elems: usize = @as(usize, self.config.block_size) * ch;
        var consumed: usize = 0;
        while (self.pending.items.len - consumed >= block_elems) {
            try self.encodeFrame(self.pending.items[consumed .. consumed + block_elems], self.config.block_size, false);
            consumed += block_elems;
        }
        if (consumed > 0) {
            const remaining = self.pending.items.len - consumed;
            if (remaining > 0) {
                std.mem.copyForwards(i32, self.pending.items[0..remaining], self.pending.items[consumed..]);
            }
            self.pending.items.len = remaining;
        }
    }

    /// Write interleaved signed 16-bit PCM samples.
    pub fn writeSamplesI16(self: *Self, interleaved: []const i16) !void {
        var chunk: [1024]i32 = undefined;
        const ch: usize = self.config.channels;
        const max_elems = (chunk.len / ch) * ch;
        var offset: usize = 0;
        while (offset < interleaved.len) {
            const take = @min(max_elems, interleaved.len - offset);
            for (0..take) |i| chunk[i] = interleaved[offset + i];
            try self.writeSamplesI32(chunk[0..take]);
            offset += take;
        }
    }

    /// Write samples from an AudioFrame (converts unsigned 8-bit, signed PCM, or float).
    pub fn writeAudioFrame(self: *Self, af: *const frame_mod.AudioFrame) !void {
        if (self.finalized) return VideoError.InvalidState;
        if (af.channels != self.config.channels) return VideoError.InvalidChannelLayout;
        if (af.sample_rate != self.config.sample_rate) return VideoError.InvalidSampleRate;

        const ch: usize = af.channels;
        const total_elems = @as(usize, af.num_samples) * ch;
        const pcm = try self.allocator.alloc(i32, total_elems);
        defer self.allocator.free(pcm);

        switch (af.format) {
            .s8 => {
                if (af.data.len < total_elems) return VideoError.TruncatedData;
                for (0..total_elems) |i| {
                    pcm[i] = @as(i8, @bitCast(af.data[i]));
                }
            },
            .u8 => {
                if (af.data.len < total_elems) return VideoError.TruncatedData;
                for (0..total_elems) |i| {
                    pcm[i] = @as(i32, af.data[i]) - 128;
                }
            },
            .s16le => {
                if (af.data.len < total_elems * 2) return VideoError.TruncatedData;
                for (0..total_elems) |i| {
                    pcm[i] = std.mem.readInt(i16, af.data[i * 2 ..][0..2], .little);
                }
            },
            .s24le => {
                if (af.data.len < total_elems * 3) return VideoError.TruncatedData;
                for (0..total_elems) |i| {
                    const b0: u32 = af.data[i * 3];
                    const b1: u32 = af.data[i * 3 + 1];
                    const b2: u32 = af.data[i * 3 + 2];
                    const raw: u32 = b0 | (b1 << 8) | (b2 << 16);
                    pcm[i] = if ((raw & 0x800000) != 0) @bitCast(raw | 0xFF000000) else @intCast(raw);
                }
            },
            .s32le => {
                if (af.data.len < total_elems * 4) return VideoError.TruncatedData;
                for (0..total_elems) |i| {
                    pcm[i] = std.mem.readInt(i32, af.data[i * 4 ..][0..4], .little);
                }
            },
            .f32le, .f64le, .s16p, .s32p, .f32p, .f64p => {
                const max_mag: f64 = @floatFromInt((@as(u64, 1) << @intCast(self.config.bits_per_sample - 1)) - 1);
                const min_mag: f64 = -@as(f64, @floatFromInt(@as(u64, 1) << @intCast(self.config.bits_per_sample - 1)));
                for (0..af.num_samples) |s| {
                    for (0..ch) |c| {
                        const fval = af.getSampleF32(@intCast(c), @intCast(s)) orelse 0.0;
                        const scaled = std.math.clamp(@round(@as(f64, fval) * max_mag), min_mag, max_mag);
                        pcm[s * ch + c] = @intFromFloat(scaled);
                    }
                }
            },
            else => return VideoError.UnsupportedSampleFormat,
        }

        try self.writeSamplesI32(pcm);
    }

    /// Flush remaining buffered samples, finalize STREAMINFO metadata, and return owned FLAC bytes.
    pub fn finalize(self: *Self) ![]u8 {
        if (self.finalized) return VideoError.InvalidState;
        const ch: usize = self.config.channels;
        if (self.pending.items.len > 0) {
            const tail_samples: u16 = @intCast(self.pending.items.len / ch);
            try self.encodeFrame(self.pending.items, tail_samples, true);
            self.pending.clearRetainingCapacity();
        }

        // Patch STREAMINFO payload at bytes 8..42
        const si = self.output.items[8..42];
        const min_bs: u16 = if (self.min_block_size == std.math.maxInt(u16)) self.config.block_size else self.min_block_size;
        const max_bs: u16 = if (self.max_block_size == 0) min_bs else self.max_block_size;
        const min_fs: u32 = if (self.min_frame_size == std.math.maxInt(u32)) 0 else @min(self.min_frame_size, 0xFFFFFF);
        const max_fs: u32 = @min(self.max_frame_size, 0xFFFFFF);

        std.mem.writeInt(u16, si[0..2], min_bs, .big);
        std.mem.writeInt(u16, si[2..4], max_bs, .big);
        si[4] = @truncate(min_fs >> 16);
        si[5] = @truncate(min_fs >> 8);
        si[6] = @truncate(min_fs);
        si[7] = @truncate(max_fs >> 16);
        si[8] = @truncate(max_fs >> 8);
        si[9] = @truncate(max_fs);

        const sr = self.config.sample_rate;
        const ch_m1: u8 = (self.config.channels - 1) & 0x07;
        const bps_m1: u8 = (self.config.bits_per_sample - 1) & 0x1F;
        si[10] = @truncate(sr >> 12);
        si[11] = @truncate(sr >> 4);
        si[12] = (@as(u8, @truncate(sr & 0x0F)) << 4) | (ch_m1 << 1) | ((bps_m1 >> 4) & 1);
        si[13] = ((bps_m1 & 0x0F) << 4) | @as(u8, @truncate((self.total_samples >> 32) & 0x0F));
        std.mem.writeInt(u32, si[14..18], @truncate(self.total_samples), .big);

        var digest: [16]u8 = undefined;
        self.md5.final(&digest);
        @memcpy(si[18..34], &digest);

        self.finalized = true;
        return self.output.toOwnedSlice(self.allocator);
    }

    fn blockSizeCode(bs: u16) u4 {
        return switch (bs) {
            192 => 1,
            576 => 2,
            1152 => 3,
            2304 => 4,
            4608 => 5,
            256 => 8,
            512 => 9,
            1024 => 10,
            2048 => 11,
            4096 => 12,
            8192 => 13,
            16384 => 14,
            32768 => 15,
            else => if (bs <= 256) 6 else 7,
        };
    }

    fn sampleRateCode(sr: u32) u4 {
        return switch (sr) {
            88200 => 1,
            176400 => 2,
            192000 => 3,
            8000 => 4,
            16000 => 5,
            22050 => 6,
            24000 => 7,
            32000 => 8,
            44100 => 9,
            48000 => 10,
            96000 => 11,
            else => 0, // Get from STREAMINFO
        };
    }

    fn sampleSizeCode(bps: u8) u3 {
        return switch (bps) {
            8 => 1,
            12 => 2,
            16 => 4,
            20 => 5,
            24 => 6,
            32 => 7,
            else => 0, // Get from STREAMINFO
        };
    }

    fn encodeFrame(self: *Self, interleaved: []const i32, block_size: u16, is_last_short: bool) !void {
        const bs: usize = block_size;
        const ch: usize = self.config.channels;
        const bps: u6 = @intCast(self.config.bits_per_sample);

        // Deinterleave channels into planar i64
        const planar = try self.allocator.alloc(i64, bs * ch);
        defer self.allocator.free(planar);
        for (0..bs) |i| {
            for (0..ch) |c| {
                planar[c * bs + i] = interleaved[i * ch + c];
            }
        }

        // Encode independent subframes
        var bw_ind = FlacBitWriter{ .allocator = self.allocator };
        defer bw_ind.deinit();
        for (0..ch) |c| {
            try encodeSubframe(self.allocator, &bw_ind, planar[c * bs .. (c + 1) * bs], bps, self.config.lpc_order, self.config.max_partition_order);
        }
        try bw_ind.alignZero();

        var chosen_ch_code: u4 = @intCast(ch - 1);
        var chosen_payload: []const u8 = bw_ind.bytes.items;

        // Optionally test mid-side stereo encoding and pick the smaller frame
        var bw_ms = FlacBitWriter{ .allocator = self.allocator };
        defer bw_ms.deinit();
        if (ch == 2 and self.config.use_mid_side) {
            const ms_buf = try self.allocator.alloc(i64, bs * 2);
            defer self.allocator.free(ms_buf);
            const left = planar[0..bs];
            const right = planar[bs .. 2 * bs];
            const mid = ms_buf[0..bs];
            const side = ms_buf[bs .. 2 * bs];
            for (0..bs) |i| {
                mid[i] = (left[i] + right[i]) >> 1;
                side[i] = left[i] - right[i];
            }
            try encodeSubframe(self.allocator, &bw_ms, mid, bps, self.config.lpc_order, self.config.max_partition_order);
            try encodeSubframe(self.allocator, &bw_ms, side, bps + 1, self.config.lpc_order, self.config.max_partition_order);
            try bw_ms.alignZero();
            if (bw_ms.bytes.items.len < bw_ind.bytes.items.len) {
                chosen_ch_code = 10; // mid-side stereo
                chosen_payload = bw_ms.bytes.items;
            }
        }

        const frame_start = self.output.items.len;
        const bs_code = blockSizeCode(block_size);
        const sr_code = sampleRateCode(self.config.sample_rate);
        const ss_code = sampleSizeCode(self.config.bits_per_sample);

        // Frame header
        try self.output.appendSlice(self.allocator, &.{
            0xFF,
            0xF8, // fixed-blocksize strategy (0)
            (@as(u8, bs_code) << 4) | @as(u8, sr_code),
            (@as(u8, chosen_ch_code) << 4) | (@as(u8, ss_code) << 1),
        });

        var utf8_buf: [7]u8 = undefined;
        const utf8_len = encodeUtf8CodedNumber(self.frame_number, &utf8_buf);
        try self.output.appendSlice(self.allocator, utf8_buf[0..utf8_len]);

        if (bs_code == 6) {
            try self.output.append(self.allocator, @intCast(block_size - 1));
        } else if (bs_code == 7) {
            var ext: [2]u8 = undefined;
            std.mem.writeInt(u16, &ext, block_size - 1, .big);
            try self.output.appendSlice(self.allocator, &ext);
        }

        const hdr_crc = crc8(self.output.items[frame_start..]);
        try self.output.append(self.allocator, hdr_crc);

        // Subframe bitstream
        try self.output.appendSlice(self.allocator, chosen_payload);

        // Frame footer CRC-16
        var crc16_bytes: [2]u8 = undefined;
        std.mem.writeInt(u16, &crc16_bytes, crc16(self.output.items[frame_start..]), .big);
        try self.output.appendSlice(self.allocator, &crc16_bytes);

        const frame_len: u32 = @intCast(self.output.items.len - frame_start);
        if (!is_last_short or self.frame_number == 0) {
            if (block_size < self.min_block_size) self.min_block_size = block_size;
            if (block_size > self.max_block_size) self.max_block_size = block_size;
        }
        if (frame_len < self.min_frame_size) self.min_frame_size = frame_len;
        if (frame_len > self.max_frame_size) self.max_frame_size = frame_len;
        self.frame_number += 1;
    }

    const RicePlan = struct {
        total_bits: u64,
        part_order: u4,
        method: u2,
        ks: [16]u6,
    };

    fn scorePartitionedRice(residuals: []const i64, n: usize, order: usize, max_po: u4, header_bits: u64, limit_bits: u64) ?RicePlan {
        const po_cap: u4 = @min(max_po, 4);
        var best: ?RicePlan = null;
        var best_bits = limit_bits;

        var po: u4 = 0;
        while (true) {
            const num_parts: usize = @as(usize, 1) << po;
            if (num_parts <= n and (n % num_parts) == 0) {
                const base_cnt = n / num_parts;
                if (base_cnt > order or (po == 0 and base_cnt >= order)) {
                    var ks: [16]u6 = @splat(0);
                    var max_k: u6 = 0;
                    var part_bits_sum: u64 = 0;
                    var valid = true;
                    var r_idx: usize = 0;

                    for (0..num_parts) |p| {
                        const count = base_cnt - (if (p == 0) order else 0);
                        if (count == 0) {
                            ks[p] = 0;
                            continue;
                        }
                        const slice = residuals[r_idx .. r_idx + count];
                        r_idx += count;

                        var sum_u: u64 = 0;
                        var max_u: u64 = 0;
                        for (slice) |r| {
                            const u = foldSignedResidual(r);
                            sum_u +|= u;
                            if (u > max_u) max_u = u;
                        }

                        const mean_u = sum_u / count;
                        var k_cand: u6 = if (mean_u == 0) 0 else @intCast(63 - @clz(mean_u));
                        while (k_cand < 30 and (max_u >> k_cand) > 128) : (k_cand += 1) {}
                        if ((max_u >> k_cand) > 1024) {
                            valid = false;
                            break;
                        }

                        const k_lo: u6 = if (k_cand > 0) k_cand - 1 else 0;
                        const k_hi: u6 = @min(k_cand + 1, 30);
                        var part_best_bits: u64 = std.math.maxInt(u64);
                        var part_best_k: u6 = k_cand;

                        var k: u6 = k_lo;
                        while (k <= k_hi) : (k += 1) {
                            var bits: u64 = 0;
                            var overflow = false;
                            for (slice) |r| {
                                const u = foldSignedResidual(r);
                                const q = u >> k;
                                if (q > 4096) {
                                    overflow = true;
                                    break;
                                }
                                bits += q + 1 + k;
                                if (bits >= part_best_bits) break;
                            }
                            if (!overflow and bits < part_best_bits) {
                                part_best_bits = bits;
                                part_best_k = k;
                            }
                        }

                        if (part_best_bits == std.math.maxInt(u64)) {
                            valid = false;
                            break;
                        }
                        ks[p] = part_best_k;
                        if (part_best_k > max_k) max_k = part_best_k;
                        part_bits_sum += part_best_bits;
                        if (header_bits + 6 + part_bits_sum >= best_bits) {
                            valid = false;
                            break;
                        }
                    }

                    if (valid) {
                        const method: u2 = if (max_k < 15) 0 else 1;
                        const param_bits: u64 = if (method == 0) 4 else 5;
                        const total_bits = header_bits + 6 + @as(u64, num_parts) * param_bits + part_bits_sum;
                        if (total_bits < best_bits) {
                            best_bits = total_bits;
                            best = .{
                                .total_bits = total_bits,
                                .part_order = po,
                                .method = method,
                                .ks = ks,
                            };
                        }
                    }
                }
            }
            if (po == po_cap) break;
            po += 1;
        }
        return best;
    }

    fn writePartitionedRice(bw: *FlacBitWriter, residuals: []const i64, n: usize, order: usize, plan: RicePlan) !void {
        try bw.writeBits(plan.method, 2); // 0=RICE (4-bit), 1=RICE2 (5-bit)
        try bw.writeBits(plan.part_order, 4);
        const param_bits: u6 = if (plan.method == 0) 4 else 5;
        const num_parts: usize = @as(usize, 1) << plan.part_order;
        const base_cnt = n / num_parts;
        var r_idx: usize = 0;
        for (0..num_parts) |p| {
            const count = base_cnt - (if (p == 0) order else 0);
            const k = plan.ks[p];
            try bw.writeBits(k, param_bits);
            for (0..count) |_| {
                try bw.writeRice(foldSignedResidual(residuals[r_idx]), k);
                r_idx += 1;
            }
        }
    }

    fn encodeSubframe(allocator: std.mem.Allocator, bw: *FlacBitWriter, samples: []const i64, bps: u6, max_lpc_order: u5, max_po: u4) !void {
        const n = samples.len;
        if (n == 0) return;

        // 1. Check CONSTANT
        const first = samples[0];
        var is_constant = true;
        for (samples[1..]) |s| {
            if (s != first) {
                is_constant = false;
                break;
            }
        }
        if (is_constant) {
            try bw.writeBits(0x00, 8); // sf_type = 0 (CONSTANT), wasted = 0
            try bw.writeSignedBits(first, bps);
            return;
        }

        const residuals = try allocator.alloc(i64, n);
        defer allocator.free(residuals);

        const CandidateKind = enum { verbatim, fixed, lpc };
        const verbatim_bits: u64 = 8 + @as(u64, n) * bps;
        var best_kind: CandidateKind = .verbatim;
        var best_bits: u64 = verbatim_bits;
        var best_order: usize = 0;
        var best_plan: RicePlan = undefined;
        var best_lpc_coefs: [12]i64 = @splat(0);
        var best_lpc_shift: u6 = 0;
        const qlp_prec: u6 = 12;

        // 2. Evaluate FIXED orders 0..4 with partitioned Rice/Rice2
        const max_fixed: usize = @min(4, n - 1);
        for (0..max_fixed + 1) |order| {
            for (order..n) |i| {
                const pred: i64 = switch (order) {
                    0 => 0,
                    1 => samples[i - 1],
                    2 => 2 *% samples[i - 1] -% samples[i - 2],
                    3 => 3 *% samples[i - 1] -% 3 *% samples[i - 2] +% samples[i - 3],
                    4 => 4 *% samples[i - 1] -% 6 *% samples[i - 2] +% 4 *% samples[i - 3] -% samples[i - 4],
                    else => unreachable,
                };
                residuals[i - order] = samples[i] -% pred;
            }
            const hdr_bits: u64 = 8 + @as(u64, order) * bps;
            if (scorePartitionedRice(residuals[0 .. n - order], n, order, max_po, hdr_bits, best_bits)) |plan| {
                best_kind = .fixed;
                best_bits = plan.total_bits;
                best_order = order;
                best_plan = plan;
            }
        }

        // 3. Evaluate Hann-windowed Levinson-Durbin LPC orders 1..min(max_lpc_order, 12)
        const max_lpc: usize = @min(@as(usize, max_lpc_order), @min(12, n - 1));
        if (max_lpc > 0 and n >= 32) {
            const windowed = try allocator.alloc(f64, n);
            defer allocator.free(windowed);

            const denom: f64 = @floatFromInt(n - 1);
            const two_pi = 2.0 * std.math.pi;
            for (0..n) |i| {
                const w = 0.5 * (1.0 - @cos(two_pi * @as(f64, @floatFromInt(i)) / denom));
                windowed[i] = @as(f64, @floatFromInt(samples[i])) * w;
            }

            var autocorr: [13]f64 = @splat(0.0);
            for (0..max_lpc + 1) |lag| {
                var acc: f64 = 0.0;
                for (lag..n) |i| {
                    acc += windowed[i] * windowed[i - lag];
                }
                autocorr[lag] = acc;
            }

            if (autocorr[0] > 1e-9) {
                var a_cur: [12]f64 = @splat(0.0);
                var a_prev: [12]f64 = @splat(0.0);
                var lpc_err: f64 = autocorr[0];

                for (1..max_lpc + 1) |order| {
                    var sum_r: f64 = autocorr[order];
                    for (1..order) |j| {
                        sum_r -= a_prev[j - 1] * autocorr[order - j];
                    }
                    const k_refl = sum_r / lpc_err;
                    if (!std.math.isFinite(k_refl) or @abs(k_refl) >= 0.9999) break;

                    a_cur[order - 1] = k_refl;
                    for (0..order - 1) |j| {
                        a_cur[j] = a_prev[j] - k_refl * a_prev[order - 2 - j];
                    }
                    lpc_err *= (1.0 - k_refl * k_refl);
                    a_prev = a_cur;
                    if (!std.math.isFinite(lpc_err) or lpc_err <= 1e-12) break;

                    // Quantize coefficients to 12-bit signed integers with optimal non-negative shift
                    var max_abs: f64 = 0.0;
                    for (0..order) |j| {
                        max_abs = @max(max_abs, @abs(a_cur[j]));
                    }
                    if (max_abs <= 1e-12) continue;

                    const log2_max = std.math.log2(max_abs);
                    const raw_shift: i32 = @as(i32, qlp_prec - 1) - @as(i32, @intFromFloat(@floor(log2_max))) - 1;
                    const shift_u: u6 = @intCast(std.math.clamp(raw_shift, 0, 15));
                    const q_scale: f64 = @floatFromInt(@as(u64, 1) << shift_u);

                    var qcoefs: [12]i64 = @splat(0);
                    const q_max: f64 = @floatFromInt((@as(i64, 1) << (qlp_prec - 1)) - 1);
                    const q_min: f64 = @floatFromInt(-(@as(i64, 1) << (qlp_prec - 1)));
                    for (0..order) |j| {
                        qcoefs[j] = @intFromFloat(std.math.clamp(@round(a_cur[j] * q_scale), q_min, q_max));
                    }

                    // Exact integer LPC residual calculation (matches FlacReader decodeSubframe)
                    for (order..n) |i| {
                        var sum: i64 = 0;
                        for (0..order) |j| {
                            sum +%= qcoefs[j] *% samples[i - 1 - j];
                        }
                        residuals[i - order] = samples[i] -% (sum >> shift_u);
                    }

                    const hdr_bits: u64 = 8 + @as(u64, order) * bps + 4 + 5 + @as(u64, order) * qlp_prec;
                    if (scorePartitionedRice(residuals[0 .. n - order], n, order, max_po, hdr_bits, best_bits)) |plan| {
                        best_kind = .lpc;
                        best_bits = plan.total_bits;
                        best_order = order;
                        best_plan = plan;
                        best_lpc_coefs = qcoefs;
                        best_lpc_shift = shift_u;
                    }
                }
            }
        }

        // 4. Emit winning subframe encoding
        switch (best_kind) {
            .fixed => {
                const order = best_order;
                const sf_type: u8 = @intCast(8 + order);
                try bw.writeBits(sf_type << 1, 8);
                for (0..order) |i| {
                    try bw.writeSignedBits(samples[i], bps);
                }
                for (order..n) |i| {
                    const pred: i64 = switch (order) {
                        0 => 0,
                        1 => samples[i - 1],
                        2 => 2 *% samples[i - 1] -% samples[i - 2],
                        3 => 3 *% samples[i - 1] -% 3 *% samples[i - 2] +% samples[i - 3],
                        4 => 4 *% samples[i - 1] -% 6 *% samples[i - 2] +% 4 *% samples[i - 3] -% samples[i - 4],
                        else => unreachable,
                    };
                    residuals[i - order] = samples[i] -% pred;
                }
                try writePartitionedRice(bw, residuals[0 .. n - order], n, order, best_plan);
            },
            .lpc => {
                const order = best_order;
                const sf_type: u8 = @intCast(31 + order);
                try bw.writeBits(sf_type << 1, 8);
                for (0..order) |i| {
                    try bw.writeSignedBits(samples[i], bps);
                }
                try bw.writeBits(qlp_prec - 1, 4);
                try bw.writeSignedBits(@intCast(best_lpc_shift), 5);
                for (0..order) |j| {
                    try bw.writeSignedBits(best_lpc_coefs[j], qlp_prec);
                }
                for (order..n) |i| {
                    var sum: i64 = 0;
                    for (0..order) |j| {
                        sum +%= best_lpc_coefs[j] *% samples[i - 1 - j];
                    }
                    residuals[i - order] = samples[i] -% (sum >> best_lpc_shift);
                }
                try writePartitionedRice(bw, residuals[0 .. n - order], n, order, best_plan);
            },
            .verbatim => {
                try bw.writeBits(0x02, 8); // sf_type = 1 (VERBATIM), wasted = 0
                for (samples) |s| {
                    try bw.writeSignedBits(s, bps);
                }
            },
        }
    }
};

/// One-shot convenience encoder from interleaved i32 PCM to an owned FLAC byte slice.
pub fn encodePcmI32(allocator: std.mem.Allocator, config: FlacEncoderConfig, samples: []const i32) ![]u8 {
    var writer = try FlacWriter.init(allocator, config);
    defer writer.deinit();
    try writer.writeSamplesI32(samples);
    return writer.finalize();
}

// ============================================================================
// FLAC Detection
// ============================================================================

pub fn isFlac(data: []const u8) bool {
    return data.len >= 4 and std.mem.eql(u8, data[0..4], "fLaC");
}

// ============================================================================
// Tests
// ============================================================================

test "BlockType validity" {
    try std.testing.expect(BlockType.streaminfo.isValid());
    try std.testing.expect(BlockType.seektable.isValid());
    try std.testing.expect(BlockType.picture.isValid());
}

test "MetadataBlockHeader parsing" {
    const data = [_]u8{ 0x00, 0x00, 0x00, 0x22 }; // streaminfo, not last, length 34
    const header = try MetadataBlockHeader.parse(&data);

    try std.testing.expectEqual(BlockType.streaminfo, header.block_type);
    try std.testing.expect(!header.is_last);
    try std.testing.expectEqual(@as(u24, 34), header.length);

    const last_data = [_]u8{ 0x83, 0x00, 0x00, 0x10 }; // seektable (3), is last, length 16
    const last_header = try MetadataBlockHeader.parse(&last_data);

    try std.testing.expect(last_header.is_last);
    try std.testing.expectEqual(BlockType.seektable, last_header.block_type);
}

test "SeekPoint parsing" {
    const data = [_]u8{
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, // sample 4096
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // offset 0
        0x10, 0x00, // 4096 samples
    };

    const point = try SeekPoint.parse(&data);
    try std.testing.expectEqual(@as(u64, 4096), point.sample_number);
    try std.testing.expectEqual(@as(u64, 0), point.stream_offset);
    try std.testing.expectEqual(@as(u16, 4096), point.frame_samples);
    try std.testing.expect(!point.isPlaceholder());
}

test "SeekPoint placeholder" {
    const data = [_]u8{
        0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00,
    };

    const point = try SeekPoint.parse(&data);
    try std.testing.expect(point.isPlaceholder());
}

test "isFlac detection" {
    const flac_header = [_]u8{ 'f', 'L', 'a', 'C', 0x00 };
    try std.testing.expect(isFlac(&flac_header));

    const not_flac = [_]u8{ 'R', 'I', 'F', 'F' };
    try std.testing.expect(!isFlac(&not_flac));
}

test "FrameHeader block size" {
    try std.testing.expectEqual(@as(u32, 192), FrameHeader.getBlockSize(1, &[_]u8{}));
    try std.testing.expectEqual(@as(u32, 4096), FrameHeader.getBlockSize(12, &[_]u8{}));
    try std.testing.expectEqual(@as(u32, 65536), FrameHeader.getBlockSize(7, &[_]u8{ 0xFF, 0xFF }));
}

test "Picture parse truncated does not double-free" {
    const allocator = std.testing.allocator;
    // Valid type(4) + mime_len=4 + "img/" + desc_len=2 + "hi" + truncated header (< 20 bytes)
    var buf: [32]u8 = @splat(0);
    buf[7] = 4; // mime_len = 4
    @memcpy(buf[8..12], "img/");
    buf[15] = 2; // desc_len = 2
    @memcpy(buf[16..18], "hi");
    try std.testing.expectError(VideoError.TruncatedData, Picture.parse(allocator, &buf));
}

test "FrameHeader sample rate" {
    try std.testing.expectEqual(@as(u32, 44100), FrameHeader.getSampleRate(9, 0, &[_]u8{}));
    try std.testing.expectEqual(@as(u32, 48000), FrameHeader.getSampleRate(10, 0, &[_]u8{}));
}

test "FrameHeader sample size" {
    try std.testing.expectEqual(@as(u8, 16), FrameHeader.getSampleSize(4, 0));
    try std.testing.expectEqual(@as(u8, 24), FrameHeader.getSampleSize(6, 0));
}

test "PictureType values" {
    try std.testing.expectEqual(@as(u32, 3), @backingInt(PictureType.cover_front));
    try std.testing.expectEqual(@as(u32, 4), @backingInt(PictureType.cover_back));
}

const TestBitWriter = struct {
    allocator: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,
    cur: u8 = 0,
    bits: u4 = 0,

    fn deinit(self: *TestBitWriter) void {
        self.bytes.deinit(self.allocator);
    }

    fn writeBits(self: *TestBitWriter, val: u64, n: u6) !void {
        var i: u6 = n;
        while (i > 0) {
            i -= 1;
            const bit: u8 = @truncate((val >> i) & 1);
            self.cur = (self.cur << 1) | bit;
            self.bits += 1;
            if (self.bits == 8) {
                try self.bytes.append(self.allocator, self.cur);
                self.cur = 0;
                self.bits = 0;
            }
        }
    }

    fn writeSignedBits(self: *TestBitWriter, val: i64, n: u6) !void {
        const mask: u64 = if (n >= 64) std.math.maxInt(u64) else (@as(u64, 1) << n) - 1;
        try self.writeBits(@as(u64, @bitCast(val)) & mask, n);
    }

    fn writeRice(self: *TestBitWriter, residual: i64, k: u6) !void {
        const u: u64 = if (residual >= 0) @as(u64, @intCast(residual)) << 1 else (@as(u64, @intCast(-residual - 1)) << 1) | 1;
        const q = u >> k;
        for (0..q) |_| try self.writeBits(0, 1);
        try self.writeBits(1, 1);
        try self.writeBits(u, k);
    }

    fn flushZero(self: *TestBitWriter) !void {
        if (self.bits > 0) {
            const rem: u4 = 8 - self.bits;
            self.cur <<= @intCast(rem);
            try self.bytes.append(self.allocator, self.cur);
            self.cur = 0;
            self.bits = 0;
        }
    }
};

fn buildTestFlacHeader(allocator: std.mem.Allocator, out: *std.ArrayList(u8), sample_rate: u32, channels: u8, bps: u8, total_samples: u64) !void {
    try out.appendSlice(allocator, "fLaC");
    // Last metadata block (0x80) | STREAMINFO (0), length 34
    try out.appendSlice(allocator, &.{ 0x80, 0x00, 0x00, 34 });
    var si: [34]u8 = @splat(0);
    std.mem.writeInt(u16, si[0..2], 16, .big); // min block size
    std.mem.writeInt(u16, si[2..4], 16, .big); // max block size
    si[10] = @truncate(sample_rate >> 12);
    si[11] = @truncate(sample_rate >> 4);
    const ch_bits: u8 = (channels - 1) & 0x07;
    const bps_m1: u8 = (bps - 1) & 0x1F;
    si[12] = (@as(u8, @truncate(sample_rate & 0x0F)) << 4) | (ch_bits << 1) | ((bps_m1 >> 4) & 1);
    si[13] = ((bps_m1 & 0x0F) << 4) | @as(u8, @truncate((total_samples >> 32) & 0x0F));
    std.mem.writeInt(u32, si[14..18], @truncate(total_samples), .big);
    try out.appendSlice(allocator, &si);
}

test "FlacReader decodes CONSTANT, VERBATIM, FIXED, LPC, wasted bits, and mid-side frames bit-exact" {
    const allocator = std.testing.allocator;

    // 1. Frame 0: stereo mid-side (assign=10), 16-bit, 48kHz, block_size=8
    //    L = [100, 102, 106, 112, 120, 130, 142, 156]
    //    R = [ 90,  94,  98, 102, 106, 110, 114, 118]
    //    Mid = (L + R) >> 1 = [95, 98, 102, 107, 113, 120, 128, 137] (FIXED order 2: d2 = [1, 1, 1, 1, 1, 1])
    //    Side = L - R       = [10,  8,   8,  10,  14,  20,  28,  38] (VERBATIM 17-bit)
    const expected_l = [_]i32{ 100, 102, 106, 112, 120, 130, 142, 156 };
    const expected_r = [_]i32{ 90, 94, 98, 102, 106, 110, 114, 118 };

    var stream: std.ArrayList(u8) = .empty;
    defer stream.deinit(allocator);
    try buildTestFlacHeader(allocator, &stream, 48_000, 2, 16, 16);

    // Frame 0: mid-side stereo with FIXED order 2 (Rice k=1) + VERBATIM side
    {
        const frame_start = stream.items.len;
        // Sync 0xFFF8 (fixed blocking), bs_code=6 (8-bit ext=7 -> 8), sr_code=10 (48kHz), ch=10 (mid-side), ss=4 (16-bit)
        try stream.appendSlice(allocator, &.{ 0xFF, 0xF8, 0x6A, 0xA8, 0x00, 0x07 });
        try stream.append(allocator, crc8(stream.items[frame_start..]));

        var bw = TestBitWriter{ .allocator = allocator };
        defer bw.deinit();

        // Channel 0 (Mid): FIXED order 2 -> type = 8+2 = 10 -> byte = (10 << 1) = 0x14
        try bw.writeBits(0x14, 8);
        try bw.writeSignedBits(95, 16);
        try bw.writeSignedBits(98, 16);
        try bw.writeBits(0, 2); // RICE (4-bit)
        try bw.writeBits(0, 4); // partition_order = 0
        try bw.writeBits(1, 4); // Rice param k = 1
        // Mid residuals for order 2: s[i] - (2*s[i-1] - s[i-2]) -> all 1
        for (0..6) |_| try bw.writeRice(1, 1);

        // Channel 1 (Side, 17 bits): VERBATIM -> type = 1 -> byte = 0x02
        try bw.writeBits(0x02, 8);
        for (0..8) |i| {
            try bw.writeSignedBits(expected_l[i] - expected_r[i], 17);
        }
        try bw.flushZero();
        try stream.appendSlice(allocator, bw.bytes.items);
        var c16: [2]u8 = undefined;
        std.mem.writeInt(u16, &c16, crc16(stream.items[frame_start..]), .big);
        try stream.appendSlice(allocator, &c16);
    }

    // Frame 1: stereo left-side (assign=8), block_size=8
    //   Ch 0 (Left): LPC order 1, coef=[2], shift=1 (pred = s[i-1]), residuals = [4, 4, ...], with 1 wasted bit!
    //     Unshifted sequence: [10, 14, 18, 22, 26, 30, 34, 38] -> shifted << 1 = [20, 28, 36, 44, 52, 60, 68, 76]
    //   Ch 1 (Side): CONSTANT = 4 -> Right = Left - 4 = [16, 24, 32, 40, 48, 56, 64, 72]
    {
        const frame_start = stream.items.len;
        try stream.appendSlice(allocator, &.{ 0xFF, 0xF8, 0x6A, 0x88, 0x01, 0x07 });
        try stream.append(allocator, crc8(stream.items[frame_start..]));

        var bw = TestBitWriter{ .allocator = allocator };
        defer bw.deinit();

        // Channel 0: LPC order 1 -> sf_type = 32 (31 + 1), wasted_bits flag = 1 -> (32 << 1) | 1 = 0x41
        try bw.writeBits(0x41, 8);
        try bw.writeBits(1, 1); // unary 0 -> k = 1 wasted bit (effective bps = 15)
        try bw.writeSignedBits(10, 15); // warmup[0] = 10
        try bw.writeBits(3, 4); // qlp_precision - 1 = 3 -> 4-bit coeffs
        try bw.writeSignedBits(1, 5); // qlp_shift = 1
        try bw.writeSignedBits(2, 4); // coef[0] = 2 -> (2 * s[i-1]) >> 1 == s[i-1]
        try bw.writeBits(1, 2); // RICE2 (5-bit)
        try bw.writeBits(0, 4); // partition_order = 0
        try bw.writeBits(2, 5); // Rice2 param k = 2
        for (0..7) |_| try bw.writeRice(4, 2);

        // Channel 1 (Side, 17 bits): CONSTANT = 4 -> sf_type = 0 -> byte = 0x00
        try bw.writeBits(0x00, 8);
        try bw.writeSignedBits(4, 17);
        try bw.flushZero();
        try stream.appendSlice(allocator, bw.bytes.items);
        var c16: [2]u8 = undefined;
        std.mem.writeInt(u16, &c16, crc16(stream.items[frame_start..]), .big);
        try stream.appendSlice(allocator, &c16);
    }

    var reader = try FlacReader.init(allocator, stream.items);
    defer reader.deinit();

    const pcm = try reader.decodeAllPcmI32(allocator);
    defer allocator.free(pcm);
    try std.testing.expectEqual(@as(usize, 32), pcm.len); // 16 stereo frames

    for (0..8) |i| {
        try std.testing.expectEqual(expected_l[i], pcm[i * 2]);
        try std.testing.expectEqual(expected_r[i], pcm[i * 2 + 1]);
    }
    for (0..8) |i| {
        const exp_l: i32 = @intCast(20 + i * 8);
        try std.testing.expectEqual(exp_l, pcm[(8 + i) * 2]);
        try std.testing.expectEqual(exp_l - 4, pcm[(8 + i) * 2 + 1]);
    }

    // Verify normalized f32 decoding too
    try reader.resetToAudioStart();
    const f32_pcm = try reader.decodeAllPcmF32(allocator);
    defer allocator.free(f32_pcm);
    try std.testing.expectEqual(@as(usize, 32), f32_pcm.len);
    try std.testing.expectApproxEqAbs(@as(f32, 100.0 / 32768.0), f32_pcm[0], 1e-5);

    // Flipping a bit in the frame triggers CRC-16 CorruptedData rejection
    var corrupted = try allocator.dupe(u8, stream.items);
    defer allocator.free(corrupted);
    corrupted[corrupted.len - 1] ^= 0x01;
    var bad_reader = try FlacReader.init(allocator, corrupted);
    defer bad_reader.deinit();
    if (try bad_reader.decodeNextFrame()) |f| {
        var frame0 = f;
        frame0.deinit();
    }
    try std.testing.expectError(VideoError.CorruptFrame, bad_reader.decodeNextFrame());
}

test "FlacWriter RFC 9639 lossless round-trip across 16-bit stereo, 24-bit mono, constant, and tail blocks" {
    const allocator = std.testing.allocator;

    // 1. Stereo 16-bit 48kHz sine + ramp across multiple blocks + short tail (300 samples, block_size=128)
    const num_frames: usize = 300;
    const stereo = try allocator.alloc(i32, num_frames * 2);
    defer allocator.free(stereo);
    for (0..num_frames) |i| {
        const t = @as(f64, @floatFromInt(i)) / 48000.0;
        const l: i32 = @intFromFloat(@round(@sin(t * 440.0 * 2.0 * std.math.pi) * 20000.0));
        const r: i32 = @intFromFloat(@round(@cos(t * 440.0 * 2.0 * std.math.pi) * 18000.0));
        stereo[i * 2] = l;
        stereo[i * 2 + 1] = r;
    }

    const encoded = try encodePcmI32(allocator, .{
        .sample_rate = 48000,
        .channels = 2,
        .bits_per_sample = 16,
        .block_size = 128,
        .use_mid_side = true,
    }, stereo);
    defer allocator.free(encoded);

    // Must achieve real lossless compression over raw PCM (300 * 2 * 2 = 1200 bytes)
    try std.testing.expect(encoded.len < num_frames * 4);
    try std.testing.expect(isFlac(encoded));

    // Verify STREAMINFO metadata and exact MD5 digest
    var reader = try FlacReader.init(allocator, encoded);
    defer reader.deinit();
    const si = reader.stream_info.?;
    try std.testing.expectEqual(@as(u32, 48000), si.sample_rate);
    try std.testing.expectEqual(@as(u8, 2), si.channels);
    try std.testing.expectEqual(@as(u8, 16), si.bits_per_sample);
    try std.testing.expectEqual(@as(u64, num_frames), si.total_samples);

    var md5_calc = std.crypto.hash.Md5.init(.{});
    for (stereo) |s| {
        var b: [2]u8 = undefined;
        std.mem.writeInt(i16, &b, @intCast(s), .little);
        md5_calc.update(&b);
    }
    var expected_md5: [16]u8 = undefined;
    md5_calc.final(&expected_md5);
    try std.testing.expectEqualSlices(u8, &expected_md5, &si.md5_signature);

    // Bit-exact sample verification
    const decoded = try reader.decodeAllPcmI32(allocator);
    defer allocator.free(decoded);
    try std.testing.expectEqualSlices(i32, stereo, decoded);

    // 2. Mono 24-bit with silence/constant block + high-amplitude noise
    const mono24 = try allocator.alloc(i32, 200);
    defer allocator.free(mono24);
    for (0..64) |i| mono24[i] = 123456; // CONSTANT block
    for (64..200) |i| {
        const v: i32 = @as(i32, @intCast(i * 65537)) - 6_000_000;
        mono24[i] = std.math.clamp(v, -8_388_608, 8_388_607);
    }

    const encoded24 = try encodePcmI32(allocator, .{
        .sample_rate = 96000,
        .channels = 1,
        .bits_per_sample = 24,
        .block_size = 64,
    }, mono24);
    defer allocator.free(encoded24);

    var r24 = try FlacReader.init(allocator, encoded24);
    defer r24.deinit();
    try std.testing.expectEqual(@as(u8, 24), r24.getBitsPerSample().?);
    const decoded24 = try r24.decodeAllPcmI32(allocator);
    defer allocator.free(decoded24);
    try std.testing.expectEqualSlices(i32, mono24, decoded24);
}

test "FlacWriter Levinson-Durbin LPC and partitioned Rice beat FIXED-only and round-trip bit-exact" {
    const allocator = std.testing.allocator;
    const n: usize = 1024;
    const pcm = try allocator.alloc(i32, n);
    defer allocator.free(pcm);

    // Rich multi-harmonic musical signal with amplitude envelope (benefits strongly from LPC + Rice partitions)
    for (0..n) |i| {
        const t = @as(f64, @floatFromInt(i)) / 48000.0;
        const env: f64 = if (i < 512) 0.25 else 1.0;
        const s = (@sin(t * 1400.0 * 2.0 * std.math.pi) * 0.5 +
            @sin(t * 3100.0 * 2.0 * std.math.pi) * 0.3 +
            @cos(t * 5300.0 * 2.0 * std.math.pi) * 0.2) * 24000.0 * env;
        pcm[i] = @intFromFloat(@round(s));
    }

    const fixed_only = try encodePcmI32(allocator, .{
        .sample_rate = 48000,
        .channels = 1,
        .bits_per_sample = 16,
        .block_size = 1024,
        .lpc_order = 0,
        .max_partition_order = 0,
    }, pcm);
    defer allocator.free(fixed_only);

    const lpc_part = try encodePcmI32(allocator, .{
        .sample_rate = 48000,
        .channels = 1,
        .bits_per_sample = 16,
        .block_size = 1024,
        .lpc_order = 8,
        .max_partition_order = 4,
    }, pcm);
    defer allocator.free(lpc_part);

    // LPC + partitioned Rice must strictly outperform FIXED-only on multi-harmonic signal
    try std.testing.expect(lpc_part.len < fixed_only.len);

    var r = try FlacReader.init(allocator, lpc_part);
    defer r.deinit();
    const decoded = try r.decodeAllPcmI32(allocator);
    defer allocator.free(decoded);
    try std.testing.expectEqualSlices(i32, pcm, decoded);
}
