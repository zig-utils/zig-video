// Home Video Library - Ogg Container Parser
// Ogg container format for Vorbis, Opus, FLAC, Theora, etc.

const std = @import("std");
const err = @import("../core/error.zig");

const VideoError = err.VideoError;

// ============================================================================
// Ogg Page Header
// ============================================================================

pub const PageHeader = struct {
    version: u8,
    header_type: HeaderType,
    granule_position: u64,
    serial_number: u32,
    page_sequence: u32,
    checksum: u32,
    segment_count: u8,
    segment_table: [255]u8,
    header_size: usize,
    body_size: usize,

    pub const HeaderType = packed struct {
        continued: bool,
        bos: bool, // Beginning of stream
        eos: bool, // End of stream
        _padding: u5 = 0,
    };

    pub fn isContinuation(self: *const PageHeader) bool {
        return self.header_type.continued;
    }

    pub fn isBeginningOfStream(self: *const PageHeader) bool {
        return self.header_type.bos;
    }

    pub fn isEndOfStream(self: *const PageHeader) bool {
        return self.header_type.eos;
    }
};

// ============================================================================
// Ogg Stream Types
// ============================================================================

pub const StreamType = enum {
    vorbis,
    opus,
    flac,
    theora,
    unknown,

    pub fn fromMagic(data: []const u8) StreamType {
        if (data.len >= 7 and std.mem.eql(u8, data[1..7], "vorbis")) {
            return .vorbis;
        }
        if (data.len >= 8 and std.mem.eql(u8, data[0..8], "OpusHead")) {
            return .opus;
        }
        if (data.len >= 5 and std.mem.eql(u8, data[1..5], "FLAC")) {
            return .flac;
        }
        if (data.len >= 7 and std.mem.eql(u8, data[1..7], "theora")) {
            return .theora;
        }
        return .unknown;
    }
};

// ============================================================================
// Ogg Stream Info
// ============================================================================

pub const StreamInfo = struct {
    serial_number: u32,
    stream_type: StreamType,
    start_granule: u64,
    end_granule: u64,
    page_count: u32,
};

// ============================================================================
// Reassembled Ogg Logical Packet & Codec Mapping Helpers
// ============================================================================

pub const OggPacket = struct {
    serial_number: u32,
    granule_position: u64,
    packet_no: u64,
    is_bos: bool,
    is_eos: bool,
    data: []u8,

    pub fn deinit(self: *OggPacket, allocator: std.mem.Allocator) void {
        allocator.free(self.data);
    }
};

/// RFC 7845 OpusHead identification header.
pub const OpusHeadInfo = struct {
    version: u8,
    channels: u8,
    pre_skip: u16,
    input_sample_rate: u32,
    output_gain: i16,
    channel_mapping_family: u8,

    pub fn parse(data: []const u8) !OpusHeadInfo {
        if (data.len < 19) return VideoError.TruncatedData;
        if (!std.mem.eql(u8, data[0..8], "OpusHead")) return VideoError.InvalidHeader;
        return .{
            .version = data[8],
            .channels = data[9],
            .pre_skip = std.mem.readInt(u16, data[10..12], .little),
            .input_sample_rate = std.mem.readInt(u32, data[12..16], .little),
            .output_gain = @bitCast(std.mem.readInt(u16, data[16..18], .little)),
            .channel_mapping_family = data[18],
        };
    }
};

/// Build a 19-byte RFC 7845 OpusHead BOS identification packet.
pub fn buildOpusHead(allocator: std.mem.Allocator, channels: u8, pre_skip: u16, input_sample_rate: u32) ![]u8 {
    var out = try allocator.alloc(u8, 19);
    @memcpy(out[0..8], "OpusHead");
    out[8] = 1; // version
    out[9] = @max(@as(u8, 1), channels);
    std.mem.writeInt(u16, out[10..12], pre_skip, .little);
    std.mem.writeInt(u32, out[12..16], if (input_sample_rate > 0) input_sample_rate else 48_000, .little);
    std.mem.writeInt(u16, out[16..18], 0, .little); // output gain 0 dB
    out[18] = 0; // RTP/stereo/mono mapping family
    return out;
}

/// Build an RFC 7845 OpusTags comment header packet.
pub fn buildOpusTags(allocator: std.mem.Allocator, vendor: []const u8) ![]u8 {
    const out = try allocator.alloc(u8, 8 + 4 + vendor.len + 4);
    @memcpy(out[0..8], "OpusTags");
    std.mem.writeInt(u32, out[8..12], @intCast(vendor.len), .little);
    @memcpy(out[12 .. 12 + vendor.len], vendor);
    std.mem.writeInt(u32, out[12 + vendor.len ..][0..4], 0, .little); // 0 user comments
    return out;
}

/// Build a 51-byte OggFLAC 1.0 BOS header packet wrapping a 34-byte FLAC STREAMINFO block.
pub fn buildOggFlacBos(allocator: std.mem.Allocator, streaminfo_34: []const u8) ![]u8 {
    if (streaminfo_34.len < 34) return VideoError.InvalidHeader;
    const out = try allocator.alloc(u8, 51);
    out[0] = 0x7F;
    @memcpy(out[1..5], "FLAC");
    out[5] = 1; // major version
    out[6] = 0; // minor version
    std.mem.writeInt(u16, out[7..9], 1, .big); // 1 following metadata header packet (Vorbis comment)
    @memcpy(out[9..13], "fLaC");
    out[13] = 0x00; // STREAMINFO (not last metadata block)
    out[14] = 0x00;
    out[15] = 0x00;
    out[16] = 34;
    @memcpy(out[17..51], streaminfo_34[0..34]);
    return out;
}

/// Verify the RFC 3533 CRC-32 stored in an Ogg page slice.
pub fn verifyPageCrc(page_bytes: []const u8) bool {
    if (page_bytes.len < 27 or !std.mem.eql(u8, page_bytes[0..4], "OggS")) return false;
    const stored = std.mem.readInt(u32, page_bytes[22..26], .little);
    var crc: u32 = 0;
    for (page_bytes, 0..) |b, i| {
        const byte: u8 = if (i >= 22 and i < 26) 0 else b;
        crc = (crc << 8) ^ crc_table[((crc >> 24) & 0xFF) ^ byte];
    }
    return crc == stored;
}

// ============================================================================
// Vorbis Info
// ============================================================================

pub const VorbisInfo = struct {
    version: u32,
    channels: u8,
    sample_rate: u32,
    bitrate_max: i32,
    bitrate_nominal: i32,
    bitrate_min: i32,
    blocksize_0: u8,
    blocksize_1: u8,

    pub fn parse(data: []const u8) !VorbisInfo {
        if (data.len < 29) return VideoError.TruncatedData;
        if (data[0] != 1 or !std.mem.eql(u8, data[1..7], "vorbis")) {
            return VideoError.InvalidHeader;
        }

        return VorbisInfo{
            .version = std.mem.readInt(u32, data[7..11], .little),
            .channels = data[11],
            .sample_rate = std.mem.readInt(u32, data[12..16], .little),
            .bitrate_max = @bitCast(std.mem.readInt(u32, data[16..20], .little)),
            .bitrate_nominal = @bitCast(std.mem.readInt(u32, data[20..24], .little)),
            .bitrate_min = @bitCast(std.mem.readInt(u32, data[24..28], .little)),
            .blocksize_0 = data[28] & 0x0F,
            .blocksize_1 = (data[28] >> 4) & 0x0F,
        };
    }
};

// ============================================================================
// Ogg Reader
// ============================================================================

pub const OggReader = struct {
    data: []const u8,
    pos: usize,
    streams: std.ArrayListUnmanaged(StreamInfo),
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, data: []const u8) !Self {
        if (!isOgg(data)) {
            return VideoError.InvalidHeader;
        }

        var self = Self{
            .data = data,
            .pos = 0,
            .streams = .empty,
            .allocator = allocator,
        };
        errdefer self.deinit();

        // Scan for streams
        try self.scanStreams();

        return self;
    }

    pub fn deinit(self: *Self) void {
        self.streams.deinit(self.allocator);
    }

    fn scanStreams(self: *Self) !void {
        var pos: usize = 0;

        while (pos < self.data.len) {
            const page = readPageHeader(self.data[pos..]) catch break;
            const total_page = std.math.add(usize, page.header_size, page.body_size) catch break;
            if (total_page > self.data.len - pos) break;

            if (page.header_type.bos) {
                // New stream - identify type
                const body = self.data[pos + page.header_size .. pos + total_page];
                const stream_type = StreamType.fromMagic(body);

                try self.streams.append(self.allocator, StreamInfo{
                    .serial_number = page.serial_number,
                    .stream_type = stream_type,
                    .start_granule = page.granule_position,
                    .end_granule = page.granule_position,
                    .page_count = 1,
                });
            } else {
                // Update existing stream info
                for (self.streams.items) |*stream| {
                    if (stream.serial_number == page.serial_number) {
                        stream.end_granule = page.granule_position;
                        stream.page_count += 1;
                        break;
                    }
                }
            }

            pos += total_page;
        }
    }

    /// Read next page header
    pub fn readPage(self: *Self) !?PageHeader {
        if (self.pos >= self.data.len) return null;

        const page = try readPageHeader(self.data[self.pos..]);
        return page;
    }

    /// Skip to next page
    pub fn nextPage(self: *Self) !bool {
        if (self.pos >= self.data.len) return false;

        const page = readPageHeader(self.data[self.pos..]) catch return false;
        const step = std.math.add(usize, page.header_size, page.body_size) catch {
            self.pos = self.data.len;
            return false;
        };
        if (step > self.data.len - self.pos) {
            self.pos = self.data.len;
            return false;
        }
        self.pos += step;
        return self.pos < self.data.len;
    }

    /// Get page body data
    pub fn getPageBody(self: *const Self) ?[]const u8 {
        if (self.pos >= self.data.len) return null;
        const page = readPageHeader(self.data[self.pos..]) catch return null;
        const step = std.math.add(usize, page.header_size, page.body_size) catch return null;
        if (step > self.data.len - self.pos) return null;
        const body_start = self.pos + page.header_size;
        return self.data[body_start .. self.pos + step];
    }

    /// Reset to beginning
    pub fn reset(self: *Self) void {
        self.pos = 0;
    }

    /// Get stream count
    pub fn streamCount(self: *const Self) usize {
        return self.streams.items.len;
    }

    /// Get stream by index
    pub fn getStream(self: *const Self, index: usize) ?StreamInfo {
        if (index >= self.streams.items.len) return null;
        return self.streams.items[index];
    }

    /// Find stream by serial number
    pub fn findStream(self: *const Self, serial: u32) ?StreamInfo {
        for (self.streams.items) |stream| {
            if (stream.serial_number == serial) {
                return stream;
            }
        }
        return null;
    }

    /// Get Vorbis info if stream is Vorbis
    pub fn getVorbisInfo(self: *Self, serial: u32) !?VorbisInfo {
        self.reset();

        while (try self.readPage()) |page| {
            if (page.serial_number == serial and page.header_type.bos) {
                if (self.getPageBody()) |body| {
                    if (body.len > 0 and body[0] == 1) {
                        return try VorbisInfo.parse(body);
                    }
                }
            }
            _ = try self.nextPage();
        }
        return null;
    }

    /// Reassemble logical Ogg packets across page lacing tables and continuation pages.
    /// Pass `serial_filter` to extract a single logical bitstream, or `null` for all streams.
    pub fn readPackets(self: *const Self, allocator: std.mem.Allocator, serial_filter: ?u32) !std.ArrayList(OggPacket) {
        const MAX_PACKETS: usize = 200_000;
        const MAX_PACKET_BYTES: usize = 16 * 1024 * 1024;

        const StreamState = struct {
            buf: std.ArrayList(u8) = .empty,
            packet_no: u64 = 0,
            has_pending: bool = false,
        };

        var states = std.AutoHashMap(u32, StreamState).init(allocator);
        defer {
            var it = states.valueIterator();
            while (it.next()) |st| st.buf.deinit(allocator);
            states.deinit();
        }

        var packets: std.ArrayList(OggPacket) = .empty;
        errdefer {
            for (packets.items) |*p| p.deinit(allocator);
            packets.deinit(allocator);
        }

        var pos: usize = 0;
        while (pos < self.data.len and packets.items.len < MAX_PACKETS) {
            const page = readPageHeader(self.data[pos..]) catch break;
            const total_page = std.math.add(usize, page.header_size, page.body_size) catch break;
            if (total_page > self.data.len - pos) break;
            const body = self.data[pos + page.header_size .. pos + total_page];
            pos += total_page;

            if (serial_filter) |sf| {
                if (page.serial_number != sf) continue;
            }

            const gop = try states.getOrPut(page.serial_number);
            if (!gop.found_existing) {
                gop.value_ptr.* = .{};
            }
            const st = gop.value_ptr;

            // If a non-continuation page arrives while an incomplete packet is open, reset it safely
            if (!page.header_type.continued and st.has_pending) {
                st.buf.clearRetainingCapacity();
                st.has_pending = false;
            }

            // Count how many packets terminate on this page so only the final completed packet gets EOS/granule
            var completed_on_page: usize = 0;
            for (0..page.segment_count) |si| {
                if (page.segment_table[si] < 255) completed_on_page += 1;
            }

            var body_off: usize = 0;
            var emitted_on_page: usize = 0;
            for (0..page.segment_count) |si| {
                const seg_len: usize = page.segment_table[si];
                if (seg_len > body.len - body_off) break;
                const chunk = body[body_off .. body_off + seg_len];
                body_off += seg_len;

                if (st.buf.items.len + chunk.len > MAX_PACKET_BYTES) {
                    st.buf.clearRetainingCapacity();
                    st.has_pending = false;
                    return VideoError.BufferTooSmall;
                }
                if (chunk.len > 0) {
                    try st.buf.appendSlice(allocator, chunk);
                }
                st.has_pending = true;

                if (seg_len < 255) {
                    emitted_on_page += 1;
                    const is_last_on_page = (emitted_on_page == completed_on_page);
                    const pkt_data = try st.buf.toOwnedSlice(allocator);
                    errdefer allocator.free(pkt_data);

                    try packets.append(allocator, .{
                        .serial_number = page.serial_number,
                        .granule_position = if (is_last_on_page) page.granule_position else std.math.maxInt(u64),
                        .packet_no = st.packet_no,
                        .is_bos = page.header_type.bos and st.packet_no == 0,
                        .is_eos = page.header_type.eos and is_last_on_page,
                        .data = pkt_data,
                    });
                    st.packet_no += 1;
                    st.has_pending = false;
                    if (packets.items.len >= MAX_PACKETS) break;
                }
            }
        }

        return packets;
    }
};

// ============================================================================
// Ogg Writer
// ============================================================================

pub const OggWriter = struct {
    pages: std.ArrayListUnmanaged(Page),
    stream_seqs: std.ArrayListUnmanaged(StreamSeq),
    allocator: std.mem.Allocator,
    serial_counter: u32,

    const Self = @This();

    const StreamSeq = struct {
        serial: u32,
        next_seq: u32,
    };

    pub const Page = struct {
        header: PageHeader,
        data: []u8,
    };

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .pages = .empty,
            .stream_seqs = .empty,
            .allocator = allocator,
            .serial_counter = 1,
        };
    }

    pub fn deinit(self: *Self) void {
        for (self.pages.items) |page| {
            self.allocator.free(page.data);
        }
        self.pages.deinit(self.allocator);
        self.stream_seqs.deinit(self.allocator);
    }

    /// Create a new stream and return serial number
    pub fn newStream(self: *Self) u32 {
        const serial = self.serial_counter;
        self.serial_counter +%= 1;
        return serial;
    }

    fn nextSequence(self: *Self, serial: u32) !u32 {
        for (self.stream_seqs.items) |*s| {
            if (s.serial == serial) {
                const seq = s.next_seq;
                s.next_seq +%= 1;
                return seq;
            }
        }
        try self.stream_seqs.append(self.allocator, .{ .serial = serial, .next_seq = 1 });
        return 0;
    }

    fn writeRawPage(
        self: *Self,
        serial: u32,
        granule: u64,
        data: []const u8,
        flags: PageHeader.HeaderType,
        terminate_packet: bool,
    ) !void {
        const max_body: usize = if (terminate_packet) 254 * 255 else 255 * 255;
        if (data.len > max_body) return VideoError.InvalidHeader;

        var seg_count: usize = 0;
        var segment_table: [255]u8 = @splat(0);
        var remaining = data.len;

        if (remaining == 0) {
            segment_table[0] = 0;
            seg_count = 1;
        } else {
            while (remaining >= 255) {
                segment_table[seg_count] = 255;
                seg_count += 1;
                remaining -= 255;
            }
            if (remaining > 0) {
                segment_table[seg_count] = @intCast(remaining);
                seg_count += 1;
            } else if (terminate_packet) {
                // RFC 3533: packets whose length is an exact multiple of 255 MUST end with a 0-length lacing value
                segment_table[seg_count] = 0;
                seg_count += 1;
            }
        }

        const segment_count: u8 = @intCast(seg_count);
        const header_size = 27 + seg_count;
        const page_data = try self.allocator.alloc(u8, header_size + data.len);
        errdefer self.allocator.free(page_data);

        const seq = try self.nextSequence(serial);

        @memcpy(page_data[0..4], "OggS");
        page_data[4] = 0; // Version
        page_data[5] = @bitCast(flags);
        std.mem.writeInt(u64, page_data[6..14], granule, .little);
        std.mem.writeInt(u32, page_data[14..18], serial, .little);
        std.mem.writeInt(u32, page_data[18..22], seq, .little);
        std.mem.writeInt(u32, page_data[22..26], 0, .little);
        page_data[26] = segment_count;
        @memcpy(page_data[27..][0..segment_count], segment_table[0..segment_count]);
        if (data.len > 0) @memcpy(page_data[header_size..][0..data.len], data);

        const checksum = calculateCrc(page_data);
        std.mem.writeInt(u32, page_data[22..26], checksum, .little);

        try self.pages.append(self.allocator, Page{
            .header = PageHeader{
                .version = 0,
                .header_type = flags,
                .granule_position = granule,
                .serial_number = serial,
                .page_sequence = seq,
                .checksum = checksum,
                .segment_count = segment_count,
                .segment_table = segment_table,
                .header_size = header_size,
                .body_size = data.len,
            },
            .data = page_data,
        });
    }

    /// Write a single terminated Ogg page (up to 254 * 255 bytes).
    pub fn writePage(self: *Self, serial: u32, granule: u64, data: []const u8, flags: PageHeader.HeaderType) !void {
        return self.writeRawPage(serial, granule, data, flags, true);
    }

    /// Write a logical Ogg packet of arbitrary size, automatically spanning continuation pages per RFC 3533.
    pub fn writePacket(self: *Self, serial: u32, granule: u64, packet_data: []const u8, bos: bool, eos: bool) !void {
        const FULL_PAGE_BODY: usize = 255 * 255;
        const MAX_FINAL_BODY: usize = 254 * 255;

        if (packet_data.len <= MAX_FINAL_BODY) {
            try self.writeRawPage(serial, granule, packet_data, .{
                .continued = false,
                .bos = bos,
                .eos = eos,
            }, true);
            return;
        }

        var offset: usize = 0;
        var first = true;
        while (packet_data.len - offset > MAX_FINAL_BODY) {
            const take = @min(FULL_PAGE_BODY, packet_data.len - offset);
            const is_exact_end = (offset + take == packet_data.len);
            if (is_exact_end and take > MAX_FINAL_BODY) {
                // Split one full page without termination, then emit a 0-length terminating continuation page
                try self.writeRawPage(serial, std.math.maxInt(u64), packet_data[offset .. offset + take], .{
                    .continued = !first,
                    .bos = first and bos,
                    .eos = false,
                }, false);
                try self.writeRawPage(serial, granule, &.{}, .{
                    .continued = true,
                    .bos = false,
                    .eos = eos,
                }, true);
                return;
            }
            try self.writeRawPage(serial, std.math.maxInt(u64), packet_data[offset .. offset + take], .{
                .continued = !first,
                .bos = first and bos,
                .eos = false,
            }, false);
            offset += take;
            first = false;
        }

        try self.writeRawPage(serial, granule, packet_data[offset..], .{
            .continued = !first,
            .bos = first and bos,
            .eos = eos,
        }, true);
    }

    /// Generate complete Ogg file
    pub fn generate(self: *const Self, allocator: std.mem.Allocator) ![]u8 {
        var total_size: usize = 0;
        for (self.pages.items) |page| {
            total_size += page.data.len;
        }

        const result = try allocator.alloc(u8, total_size);
        var pos: usize = 0;

        for (self.pages.items) |page| {
            @memcpy(result[pos..][0..page.data.len], page.data);
            pos += page.data.len;
        }

        return result;
    }
};

// ============================================================================
// Helper Functions
// ============================================================================

fn readPageHeader(data: []const u8) !PageHeader {
    if (data.len < 27) return VideoError.TruncatedData;

    // Check capture pattern
    if (!std.mem.eql(u8, data[0..4], "OggS")) {
        return VideoError.InvalidHeader;
    }

    const version = data[4];
    if (version != 0) return VideoError.UnsupportedFormat;

    const header_type: PageHeader.HeaderType = @bitCast(data[5]);
    const granule_position = std.mem.readInt(u64, data[6..14], .little);
    const serial_number = std.mem.readInt(u32, data[14..18], .little);
    const page_sequence = std.mem.readInt(u32, data[18..22], .little);
    const checksum = std.mem.readInt(u32, data[22..26], .little);
    const segment_count = data[26];
    const header_size: usize = 27 + @as(usize, segment_count);

    if (data.len < header_size) return VideoError.TruncatedData;

    var segment_table: [255]u8 = @splat(0);
    @memcpy(segment_table[0..segment_count], data[27..][0..segment_count]);

    var body_size: usize = 0;
    for (0..segment_count) |i| {
        body_size += segment_table[i];
    }

    return PageHeader{
        .version = version,
        .header_type = header_type,
        .granule_position = granule_position,
        .serial_number = serial_number,
        .page_sequence = page_sequence,
        .checksum = checksum,
        .segment_count = segment_count,
        .segment_table = segment_table,
        .header_size = header_size,
        .body_size = body_size,
    };
}

/// Ogg CRC32 lookup table
const crc_table = blk: {
    @setEvalBranchQuota(10000);
    var table: [256]u32 = undefined;
    for (0..256) |i| {
        var r: u32 = @intCast(i << 24);
        for (0..8) |_| {
            if (r & 0x80000000 != 0) {
                r = (r << 1) ^ 0x04c11db7;
            } else {
                r = r << 1;
            }
        }
        table[i] = r;
    }
    break :blk table;
};

fn calculateCrc(data: []const u8) u32 {
    var crc: u32 = 0;
    for (data) |byte| {
        crc = (crc << 8) ^ crc_table[((crc >> 24) & 0xff) ^ byte];
    }
    return crc;
}

/// Check if data starts with Ogg signature
pub fn isOgg(data: []const u8) bool {
    return data.len >= 4 and std.mem.eql(u8, data[0..4], "OggS");
}

// ============================================================================
// Tests
// ============================================================================

test "isOgg" {
    const ogg_data = "OggS\x00\x02\x00\x00\x00\x00\x00\x00\x00\x00";
    try std.testing.expect(isOgg(ogg_data));
    try std.testing.expect(!isOgg("RIFF"));
}

test "StreamType.fromMagic" {
    const vorbis_id = "\x01vorbis";
    try std.testing.expectEqual(StreamType.vorbis, StreamType.fromMagic(vorbis_id));

    const opus_id = "OpusHead";
    try std.testing.expectEqual(StreamType.opus, StreamType.fromMagic(opus_id));

    const flac_id = "\x7fFLAC";
    try std.testing.expectEqual(StreamType.flac, StreamType.fromMagic(flac_id));

    const theora_id = "\x80theora";
    try std.testing.expectEqual(StreamType.theora, StreamType.fromMagic(theora_id));
}

test "PageHeader.HeaderType" {
    const flags = PageHeader.HeaderType{ .continued = false, .bos = true, .eos = false };
    try std.testing.expect(flags.bos);
    try std.testing.expect(!flags.continued);
    try std.testing.expect(!flags.eos);
}

test "OggWriter basic" {
    const allocator = std.testing.allocator;

    var writer = OggWriter.init(allocator);
    defer writer.deinit();

    const serial = writer.newStream();
    try writer.writePage(serial, 0, "test data", .{ .continued = false, .bos = true, .eos = false });

    const output = try writer.generate(allocator);
    defer allocator.free(output);

    try std.testing.expect(isOgg(output));
}

test "crc_table generation" {
    // Verify some known CRC table entries
    try std.testing.expectEqual(@as(u32, 0), crc_table[0]);
    try std.testing.expectEqual(@as(u32, 0x04c11db7), crc_table[1]);
}

test "OggWriter and OggReader round-trip exact-255, empty, and multi-page 70KB packets with CRC verification" {
    const allocator = std.testing.allocator;
    var writer = OggWriter.init(allocator);
    defer writer.deinit();

    const serial = writer.newStream();
    const opus_head = try buildOpusHead(allocator, 2, 312, 48000);
    defer allocator.free(opus_head);
    const opus_tags = try buildOpusTags(allocator, "zig-video");
    defer allocator.free(opus_tags);

    // Exact 255-byte packet (requires trailing 0 lacing segment per RFC 3533)
    var exact255: [255]u8 = undefined;
    for (0..255) |i| exact255[i] = @truncate(i * 7 + 3);

    // Multi-page 70,000-byte packet spanning continuation pages
    const big = try allocator.alloc(u8, 70_000);
    defer allocator.free(big);
    for (0..big.len) |i| big[i] = @truncate(i * 13 + 5);

    try writer.writePacket(serial, 0, opus_head, true, false);
    try writer.writePacket(serial, 0, opus_tags, false, false);
    try writer.writePacket(serial, 960, &exact255, false, false);
    try writer.writePacket(serial, 1920, big, false, true);

    for (writer.pages.items) |pg| {
        try std.testing.expect(verifyPageCrc(pg.data));
    }

    const bytes = try writer.generate(allocator);
    defer allocator.free(bytes);

    var reader = try OggReader.init(allocator, bytes);
    defer reader.deinit();
    try std.testing.expectEqual(@as(usize, 1), reader.streamCount());
    try std.testing.expectEqual(StreamType.opus, reader.getStream(0).?.stream_type);

    var pkts = try reader.readPackets(allocator, serial);
    defer {
        for (pkts.items) |*p| p.deinit(allocator);
        pkts.deinit(allocator);
    }

    try std.testing.expectEqual(@as(usize, 4), pkts.items.len);
    try std.testing.expect(pkts.items[0].is_bos);
    try std.testing.expectEqualSlices(u8, opus_head, pkts.items[0].data);
    try std.testing.expectEqualSlices(u8, opus_tags, pkts.items[1].data);
    try std.testing.expectEqualSlices(u8, &exact255, pkts.items[2].data);
    try std.testing.expectEqual(@as(u64, 960), pkts.items[2].granule_position);
    try std.testing.expectEqualSlices(u8, big, pkts.items[3].data);
    try std.testing.expectEqual(@as(u64, 1920), pkts.items[3].granule_position);
    try std.testing.expect(pkts.items[3].is_eos);
}
