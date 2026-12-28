// Home Video Library - FLAC Audio Codec
// Free Lossless Audio Codec parsing
// Reference: FLAC format specification

const std = @import("std");
const types = @import("../../core/types.zig");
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
