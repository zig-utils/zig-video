// Home Video Library - MPEG Transport Stream Parser
// MPEG-TS container support for broadcast and streaming

const std = @import("std");
const Allocator = std.mem.Allocator;

// ============================================================================
// MPEG-TS Constants
// ============================================================================

pub const TS_PACKET_SIZE: usize = 188;
pub const TS_SYNC_BYTE: u8 = 0x47;

// Well-known PIDs
pub const PID = struct {
    pub const PAT: u16 = 0x0000; // Program Association Table
    pub const CAT: u16 = 0x0001; // Conditional Access Table
    pub const TSDT: u16 = 0x0002; // Transport Stream Description Table
    pub const NULL: u16 = 0x1FFF; // Null packet
};

// Stream types
pub const StreamType = enum(u8) {
    mpeg1_video = 0x01,
    mpeg2_video = 0x02,
    mpeg1_audio = 0x03,
    mpeg2_audio = 0x04,
    private_sections = 0x05,
    private_pes = 0x06,
    mheg = 0x07,
    mpeg2_dsmcc = 0x08,
    h222_aux = 0x09,
    mpeg2_dsmcc_a = 0x0A,
    mpeg2_dsmcc_b = 0x0B,
    mpeg2_dsmcc_c = 0x0C,
    mpeg2_dsmcc_d = 0x0D,
    mpeg2_aux = 0x0E,
    aac = 0x0F,
    mpeg4_visual = 0x10,
    aac_latm = 0x11,
    mpeg4_flexmux_pes = 0x12,
    mpeg4_flexmux_sections = 0x13,
    synchronized_download = 0x14,
    metadata_pes = 0x15,
    metadata_sections = 0x16,
    metadata_data_carousel = 0x17,
    metadata_object_carousel = 0x18,
    metadata_synchronized_download = 0x19,
    mpeg2_ipmp = 0x1A,
    h264 = 0x1B,
    h265 = 0x24,
    h266 = 0x33,
    vvc_sei = 0x34,
    ac3 = 0x81,
    dts = 0x82,
    truehd = 0x83,
    dolby_digital_plus = 0x84,
    dts_hd = 0x85,
    dts_hd_master = 0x86,
    dolby_digital_plus_atmos = 0x87,
    unknown = 0xFF,
    _,

    pub fn isVideo(self: StreamType) bool {
        return switch (self) {
            .mpeg1_video, .mpeg2_video, .mpeg4_visual, .h264, .h265, .h266 => true,
            else => false,
        };
    }

    pub fn isAudio(self: StreamType) bool {
        return switch (self) {
            .mpeg1_audio, .mpeg2_audio, .aac, .aac_latm, .ac3, .dts, .truehd, .dolby_digital_plus, .dts_hd, .dts_hd_master, .dolby_digital_plus_atmos => true,
            else => false,
        };
    }
};

// ============================================================================
// TS Packet Header
// ============================================================================

pub const TsPacketHeader = struct {
    sync_byte: u8,
    transport_error: bool,
    payload_unit_start: bool,
    transport_priority: bool,
    pid: u16,
    scrambling_control: u2,
    adaptation_field_control: u2,
    continuity_counter: u4,

    pub fn parse(data: *const [4]u8) TsPacketHeader {
        return .{
            .sync_byte = data[0],
            .transport_error = (data[1] & 0x80) != 0,
            .payload_unit_start = (data[1] & 0x40) != 0,
            .transport_priority = (data[1] & 0x20) != 0,
            .pid = (@as(u16, data[1] & 0x1F) << 8) | data[2],
            .scrambling_control = @truncate((data[3] >> 6) & 0x03),
            .adaptation_field_control = @truncate((data[3] >> 4) & 0x03),
            .continuity_counter = @truncate(data[3] & 0x0F),
        };
    }

    pub fn hasAdaptationField(self: *const TsPacketHeader) bool {
        return (self.adaptation_field_control & 0x02) != 0;
    }

    pub fn hasPayload(self: *const TsPacketHeader) bool {
        return (self.adaptation_field_control & 0x01) != 0;
    }
};

// ============================================================================
// Adaptation Field
// ============================================================================

pub const AdaptationField = struct {
    length: u8,
    discontinuity: bool = false,
    random_access: bool = false,
    es_priority: bool = false,
    pcr_flag: bool = false,
    opcr_flag: bool = false,
    splicing_point_flag: bool = false,
    transport_private_data_flag: bool = false,
    adaptation_extension_flag: bool = false,
    pcr: ?u64 = null, // 90kHz clock
    opcr: ?u64 = null,

    pub fn parse(data: []const u8) AdaptationField {
        if (data.len == 0) return .{ .length = 0 };

        const length = data[0];
        if (length == 0 or data.len < 2) return .{ .length = length };
        const af_end = @min(1 + @as(usize, length), data.len);
        if (af_end < 2) return .{ .length = length };

        var af = AdaptationField{
            .length = length,
            .discontinuity = (data[1] & 0x80) != 0,
            .random_access = (data[1] & 0x40) != 0,
            .es_priority = (data[1] & 0x20) != 0,
            .pcr_flag = (data[1] & 0x10) != 0,
            .opcr_flag = (data[1] & 0x08) != 0,
            .splicing_point_flag = (data[1] & 0x04) != 0,
            .transport_private_data_flag = (data[1] & 0x02) != 0,
            .adaptation_extension_flag = (data[1] & 0x01) != 0,
        };

        var offset: usize = 2;

        // PCR (6 bytes)
        if (af.pcr_flag and offset + 6 <= af_end) {
            const pcr_base = (@as(u64, data[offset]) << 25) |
                (@as(u64, data[offset + 1]) << 17) |
                (@as(u64, data[offset + 2]) << 9) |
                (@as(u64, data[offset + 3]) << 1) |
                ((data[offset + 4] >> 7) & 0x01);
            const pcr_ext = (@as(u64, data[offset + 4] & 0x01) << 8) | data[offset + 5];
            af.pcr = pcr_base * 300 + pcr_ext;
            offset += 6;
        }

        // OPCR (6 bytes)
        if (af.opcr_flag and offset + 6 <= af_end) {
            const opcr_base = (@as(u64, data[offset]) << 25) |
                (@as(u64, data[offset + 1]) << 17) |
                (@as(u64, data[offset + 2]) << 9) |
                (@as(u64, data[offset + 3]) << 1) |
                ((data[offset + 4] >> 7) & 0x01);
            const opcr_ext = (@as(u64, data[offset + 4] & 0x01) << 8) | data[offset + 5];
            af.opcr = opcr_base * 300 + opcr_ext;
        }

        return af;
    }
};

// ============================================================================
// Program Association Table (PAT)
// ============================================================================

pub const PatEntry = struct {
    program_number: u16,
    pid: u16, // PMT PID for this program (or NIT if program_number == 0)
};

pub const Pat = struct {
    transport_stream_id: u16,
    version: u5,
    current_next: bool,
    programs: std.ArrayListUnmanaged(PatEntry) = .empty,

    pub fn deinit(self: *Pat, allocator: Allocator) void {
        self.programs.deinit(allocator);
    }
};

// ============================================================================
// Program Map Table (PMT)
// ============================================================================

pub const ElementaryStream = struct {
    stream_type: StreamType,
    pid: u16,
    descriptors: []const u8 = &.{},
};

pub const Pmt = struct {
    program_number: u16,
    version: u5,
    current_next: bool,
    pcr_pid: u16,
    program_info: []const u8 = &.{},
    streams: std.ArrayListUnmanaged(ElementaryStream) = .empty,

    pub fn deinit(self: *Pmt, allocator: Allocator) void {
        self.streams.deinit(allocator);
    }

    pub fn getVideoStream(self: *const Pmt) ?*const ElementaryStream {
        for (self.streams.items) |*stream| {
            if (stream.stream_type.isVideo()) return stream;
        }
        return null;
    }

    pub fn getAudioStreams(self: *const Pmt, allocator: Allocator) !std.ArrayListUnmanaged(*const ElementaryStream) {
        var audio: std.ArrayListUnmanaged(*const ElementaryStream) = .empty;
        for (self.streams.items) |*stream| {
            if (stream.stream_type.isAudio()) {
                try audio.append(allocator, stream);
            }
        }
        return audio;
    }
};

// ============================================================================
// PES Packet (Demuxed Elementary Stream Access Unit)
// ============================================================================

pub const PesPacket = struct {
    pid: u16,
    stream_id: u8,
    stream_type: StreamType,
    pts: ?u64 = null,
    dts: ?u64 = null,
    random_access: bool = false,
    data: []u8,

    pub fn deinit(self: *PesPacket, allocator: Allocator) void {
        allocator.free(self.data);
    }
};

// ============================================================================
// MPEG-TS Reader
// ============================================================================

pub const TsReader = struct {
    data: []const u8,
    offset: usize,
    allocator: Allocator,
    pat: ?Pat = null,
    pmts: std.AutoHashMap(u16, Pmt),

    pub fn init(data: []const u8, allocator: Allocator) !TsReader {
        var reader = TsReader{
            .data = data,
            .offset = 0,
            .allocator = allocator,
            .pmts = std.AutoHashMap(u16, Pmt).init(allocator),
        };

        // Find sync
        try reader.findSync();

        return reader;
    }

    pub fn deinit(self: *TsReader) void {
        if (self.pat) |*pat| pat.deinit(self.allocator);
        var it = self.pmts.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.deinit(self.allocator);
        }
        self.pmts.deinit();
    }

    fn findSync(self: *TsReader) !void {
        while (self.offset < self.data.len) {
            if (self.data[self.offset] == TS_SYNC_BYTE) {
                // Verify next packet also has sync byte
                if (self.offset + TS_PACKET_SIZE < self.data.len) {
                    if (self.data[self.offset + TS_PACKET_SIZE] == TS_SYNC_BYTE) {
                        return;
                    }
                } else {
                    return; // At end of file, accept
                }
            }
            self.offset += 1;
        }
        return error.NoSyncFound;
    }

    /// Read next TS packet
    pub fn nextPacket(self: *TsReader) ?*const [TS_PACKET_SIZE]u8 {
        if (self.offset + TS_PACKET_SIZE > self.data.len) return null;

        const packet: *const [TS_PACKET_SIZE]u8 = @ptrCast(self.data[self.offset..][0..TS_PACKET_SIZE]);
        self.offset += TS_PACKET_SIZE;

        // Verify sync byte
        if (packet[0] != TS_SYNC_BYTE) return null;

        return packet;
    }

    /// Parse tables (PAT and PMT)
    pub fn parseTables(self: *TsReader) !void {
        const saved_offset = self.offset;
        self.offset = 0;
        try self.findSync();

        while (self.nextPacket()) |packet| {
            const header = TsPacketHeader.parse(packet[0..4]);

            if (header.pid == PID.PAT) {
                try self.parsePat(packet);
            } else if (self.pat) |pat| {
                for (pat.programs.items) |prog| {
                    if (prog.program_number != 0 and prog.pid == header.pid) {
                        try self.parsePmt(packet, prog.program_number);
                    }
                }
            }

            // Stop once we have all PMTs
            if (self.pat) |pat| {
                var all_found = true;
                for (pat.programs.items) |prog| {
                    if (prog.program_number != 0 and !self.pmts.contains(prog.pid)) {
                        all_found = false;
                        break;
                    }
                }
                if (all_found) break;
            }
        }

        self.offset = saved_offset;
    }

    fn parsePat(self: *TsReader, packet: *const [TS_PACKET_SIZE]u8) !void {
        const header = TsPacketHeader.parse(packet[0..4]);
        if (!header.payload_unit_start or !header.hasPayload()) return;

        var offset: usize = 4;

        // Skip adaptation field
        if (header.hasAdaptationField()) {
            if (offset >= TS_PACKET_SIZE) return;
            offset += 1 + @as(usize, packet[offset]);
        }

        // Skip pointer field
        if (offset >= TS_PACKET_SIZE) return;
        offset += 1 + @as(usize, packet[offset]);

        if (offset + 8 > TS_PACKET_SIZE) return;

        // PAT header
        const table_id = packet[offset];
        if (table_id != 0x00) return;

        const section_length = ((@as(u16, packet[offset + 1] & 0x0F) << 8) | packet[offset + 2]);
        if (section_length < 9) return;
        const transport_stream_id = (@as(u16, packet[offset + 3]) << 8) | packet[offset + 4];
        const version_info = packet[offset + 5];

        if (self.pat) |*pat| pat.deinit(self.allocator);

        self.pat = Pat{
            .transport_stream_id = transport_stream_id,
            .version = @truncate((version_info >> 1) & 0x1F),
            .current_next = (version_info & 0x01) != 0,
        };

        // Parse program entries (4 bytes each, skip first 5 header bytes and last 4 CRC bytes)
        offset += 8;
        const programs_end = @min(offset + @as(usize, section_length - 9), TS_PACKET_SIZE);

        while (offset + 4 <= programs_end) {
            const program_number = (@as(u16, packet[offset]) << 8) | packet[offset + 1];
            const pid = (@as(u16, packet[offset + 2] & 0x1F) << 8) | packet[offset + 3];

            try self.pat.?.programs.append(self.allocator, .{
                .program_number = program_number,
                .pid = pid,
            });

            offset += 4;
        }
    }

    fn parsePmt(self: *TsReader, packet: *const [TS_PACKET_SIZE]u8, program_number: u16) !void {
        const header = TsPacketHeader.parse(packet[0..4]);
        if (!header.payload_unit_start or !header.hasPayload()) return;

        var offset: usize = 4;

        if (header.hasAdaptationField()) {
            if (offset >= TS_PACKET_SIZE) return;
            offset += 1 + @as(usize, packet[offset]);
        }

        if (offset >= TS_PACKET_SIZE) return;
        offset += 1 + @as(usize, packet[offset]);

        if (offset + 12 > TS_PACKET_SIZE) return;

        const section_start = offset;
        const table_id = packet[offset];
        if (table_id != 0x02) return;

        const section_length = (@as(u16, packet[offset + 1] & 0x0F) << 8) | packet[offset + 2];
        if (section_length < 13) return;
        const version_info = packet[offset + 5];
        const pcr_pid = (@as(u16, packet[offset + 8] & 0x1F) << 8) | packet[offset + 9];
        const program_info_length = (@as(u16, packet[offset + 10] & 0x0F) << 8) | packet[offset + 11];

        var pmt = Pmt{
            .program_number = program_number,
            .version = @truncate((version_info >> 1) & 0x1F),
            .current_next = (version_info & 0x01) != 0,
            .pcr_pid = pcr_pid,
        };
        errdefer pmt.deinit(self.allocator);

        offset += 12 + @as(usize, program_info_length);
        const section_end = @min(section_start + 3 + @as(usize, section_length - 4), TS_PACKET_SIZE);

        // Parse elementary streams bounded strictly by section_end (before CRC-32)
        while (offset + 5 <= section_end) {
            const stream_type_raw = packet[offset];
            const es_pid = (@as(u16, packet[offset + 1] & 0x1F) << 8) | packet[offset + 2];
            const es_info_length = (@as(u16, packet[offset + 3] & 0x0F) << 8) | packet[offset + 4];
            if (offset + 5 + es_info_length > section_end) break;

            try pmt.streams.append(self.allocator, .{
                .stream_type = @fromBackingInt(@intCast(stream_type_raw)),
                .pid = es_pid,
            });

            offset += 5 + @as(usize, es_info_length);
        }

        if (self.pmts.fetchRemove(header.pid)) |old| {
            var prev = old.value;
            prev.deinit(self.allocator);
        }
        try self.pmts.put(header.pid, pmt);
    }

    /// Get duration estimate (from PCR values)
    pub fn getDurationMs(self: *TsReader) ?u64 {
        var first_pcr: ?u64 = null;
        var last_pcr: ?u64 = null;

        const saved = self.offset;
        self.offset = 0;
        self.findSync() catch return null;

        while (self.nextPacket()) |packet| {
            const header = TsPacketHeader.parse(packet[0..4]);

            if (header.hasAdaptationField() and packet[4] > 0) {
                const af = AdaptationField.parse(packet[4..]);
                if (af.pcr) |pcr| {
                    if (first_pcr == null) first_pcr = pcr;
                    last_pcr = pcr;
                }
            }
        }

        self.offset = saved;

        if (first_pcr != null and last_pcr != null) {
            const pcr_diff = last_pcr.? -| first_pcr.?;
            return pcr_diff / 27000; // PCR is 27MHz, convert to ms
        }

        return null;
    }

    const MAX_PES_BYTES: usize = 16 * 1024 * 1024;

    const PendingPes = struct {
        buf: std.ArrayList(u8) = .empty,
        random_access: bool = false,

        fn deinit(self: *PendingPes, allocator: Allocator) void {
            self.buf.deinit(allocator);
        }
    };

    /// Demux and reassemble all elementary stream PES packets across the transport stream.
    /// Caller owns each returned `PesPacket` (`deinit` each item and the list).
    pub fn readPesPackets(self: *TsReader, allocator: Allocator) !std.ArrayList(PesPacket) {
        if (self.pat == null) {
            self.parseTables() catch {};
        }

        var pid_types = std.AutoHashMap(u16, StreamType).init(allocator);
        defer pid_types.deinit();
        var pmt_pids = std.AutoHashMap(u16, void).init(allocator);
        defer pmt_pids.deinit();

        if (self.pat) |pat| {
            for (pat.programs.items) |prog| {
                if (prog.program_number != 0) {
                    try pmt_pids.put(prog.pid, {});
                }
            }
        }
        var pmt_it = self.pmts.valueIterator();
        while (pmt_it.next()) |pmt| {
            for (pmt.streams.items) |es| {
                try pid_types.put(es.pid, es.stream_type);
            }
        }

        var pending = std.AutoHashMap(u16, PendingPes).init(allocator);
        defer {
            var it = pending.valueIterator();
            while (it.next()) |p| p.deinit(allocator);
            pending.deinit();
        }

        var out: std.ArrayList(PesPacket) = .empty;
        errdefer {
            for (out.items) |*pkt| pkt.deinit(allocator);
            out.deinit(allocator);
        }

        const saved = self.offset;
        defer self.offset = saved;
        self.offset = 0;
        self.findSync() catch return out;

        while (self.nextPacket()) |pkt| {
            const header = TsPacketHeader.parse(pkt[0..4]);
            if (header.transport_error or !header.hasPayload()) continue;
            if (header.pid == PID.PAT or header.pid == PID.CAT or header.pid == PID.TSDT or header.pid == PID.NULL) continue;
            if (pmt_pids.contains(header.pid)) continue;

            var payload_start: usize = 4;
            var random_access = false;
            if (header.hasAdaptationField()) {
                const af_len = pkt[4];
                if (af_len > 0 and 5 < TS_PACKET_SIZE) {
                    random_access = (pkt[5] & 0x40) != 0;
                }
                payload_start = 5 + @as(usize, af_len);
            }
            if (payload_start >= TS_PACKET_SIZE) continue;
            const payload = pkt[payload_start..TS_PACKET_SIZE];

            if (header.payload_unit_start) {
                if (pending.getPtr(header.pid)) |existing| {
                    if (existing.buf.items.len > 0) {
                        const st = pid_types.get(header.pid) orelse .unknown;
                        if (try parsePesBuffer(allocator, header.pid, st, existing.buf.items, existing.random_access)) |parsed| {
                            try out.append(allocator, parsed);
                        }
                        existing.buf.clearRetainingCapacity();
                    }
                    existing.random_access = random_access;
                    try existing.buf.appendSlice(allocator, payload);
                } else {
                    var entry = PendingPes{ .random_access = random_access };
                    errdefer entry.deinit(allocator);
                    try entry.buf.appendSlice(allocator, payload);
                    try pending.put(header.pid, entry);
                }
            } else if (pending.getPtr(header.pid)) |existing| {
                if (existing.buf.items.len > 0 and existing.buf.items.len + payload.len <= MAX_PES_BYTES) {
                    try existing.buf.appendSlice(allocator, payload);
                }
            }
        }

        // Flush remaining active PES buffers in deterministic PID order
        var pids: std.ArrayList(u16) = .empty;
        defer pids.deinit(allocator);
        var key_it = pending.keyIterator();
        while (key_it.next()) |k| try pids.append(allocator, k.*);
        std.mem.sort(u16, pids.items, {}, std.sort.asc(u16));

        for (pids.items) |pid| {
            if (pending.getPtr(pid)) |existing| {
                if (existing.buf.items.len > 0) {
                    const st = pid_types.get(pid) orelse .unknown;
                    if (try parsePesBuffer(allocator, pid, st, existing.buf.items, existing.random_access)) |parsed| {
                        try out.append(allocator, parsed);
                    }
                }
            }
        }

        return out;
    }

    fn decodePesTimestamp(bytes: *const [5]u8) u64 {
        const p32_30: u64 = (bytes[0] >> 1) & 0x07;
        const p29_22: u64 = bytes[1];
        const p21_15: u64 = (bytes[2] >> 1) & 0x7F;
        const p14_7: u64 = bytes[3];
        const p6_0: u64 = (bytes[4] >> 1) & 0x7F;
        return (p32_30 << 30) | (p29_22 << 22) | (p21_15 << 15) | (p14_7 << 7) | p6_0;
    }

    fn parsePesBuffer(
        allocator: Allocator,
        pid: u16,
        stream_type: StreamType,
        raw: []const u8,
        random_access: bool,
    ) !?PesPacket {
        if (raw.len < 9) return null;
        if (raw[0] != 0x00 or raw[1] != 0x00 or raw[2] != 0x01) return null;

        const stream_id = raw[3];
        const pes_len: usize = std.mem.readInt(u16, raw[4..6], .big);
        if ((raw[6] & 0xC0) != 0x80) return null;

        const pts_dts_flags = (raw[7] >> 6) & 0x03;
        const hdr_data_len: usize = raw[8];
        const payload_start = 9 + hdr_data_len;
        if (payload_start > raw.len) return null;

        var pts: ?u64 = null;
        var dts: ?u64 = null;
        if (pts_dts_flags == 2 and hdr_data_len >= 5) {
            pts = decodePesTimestamp(raw[9..14]);
        } else if (pts_dts_flags == 3 and hdr_data_len >= 10) {
            pts = decodePesTimestamp(raw[9..14]);
            dts = decodePesTimestamp(raw[14..19]);
        }

        const pes_end: usize = if (pes_len > 0)
            @min(raw.len, 6 + pes_len)
        else
            raw.len;
        if (pes_end < payload_start) return null;

        const payload = try allocator.dupe(u8, raw[payload_start..pes_end]);
        return PesPacket{
            .pid = pid,
            .stream_id = stream_id,
            .stream_type = stream_type,
            .pts = pts,
            .dts = dts,
            .random_access = random_access,
            .data = payload,
        };
    }
};

/// Check if data is MPEG-TS
pub fn isMpegTs(data: []const u8) bool {
    if (data.len < TS_PACKET_SIZE * 2) return false;

    // Look for sync bytes
    var sync_count: usize = 0;
    var i: usize = 0;
    while (i < data.len and sync_count < 5) {
        if (data[i] == TS_SYNC_BYTE) {
            if (i + TS_PACKET_SIZE < data.len and data[i + TS_PACKET_SIZE] == TS_SYNC_BYTE) {
                sync_count += 1;
            }
        }
        i += 1;
    }

    return sync_count >= 3;
}

// ============================================================================
// MPEG-TS Muxer (ISO/IEC 13818-1)
// ============================================================================

/// ISO/IEC 13818-1 MPEG-2 CRC-32 (polynomial 0x04C11DB7, MSB-first, init 0xFFFFFFFF).
pub fn mpeg2Crc32(data: []const u8) u32 {
    var crc: u32 = 0xFFFFFFFF;
    for (data) |byte| {
        crc ^= @as(u32, byte) << 24;
        for (0..8) |_| {
            if ((crc & 0x80000000) != 0) {
                crc = (crc << 1) ^ 0x04C11DB7;
            } else {
                crc <<= 1;
            }
        }
    }
    return crc;
}

pub const TsMuxer = struct {
    allocator: Allocator,
    buffer: std.ArrayList(u8),
    pmt_pid: u16 = 0x1000,
    pcr_pid: u16 = 0x0100,
    program_number: u16 = 1,
    streams: std.ArrayList(MuxStream),
    pat_cc: u4 = 0,
    pmt_cc: u4 = 0,

    pub const MuxStream = struct {
        pid: u16,
        stream_type: StreamType,
        stream_id: u8,
        cc: u4 = 0,
    };

    pub fn init(allocator: Allocator) TsMuxer {
        return .{
            .allocator = allocator,
            .buffer = .empty,
            .streams = .empty,
        };
    }

    pub fn deinit(self: *TsMuxer) void {
        self.buffer.deinit(self.allocator);
        self.streams.deinit(self.allocator);
    }

    pub fn addStream(self: *TsMuxer, stream_type: StreamType) !u16 {
        const pid: u16 = @intCast(0x0100 + self.streams.items.len);
        const stream_id: u8 = if (stream_type.isVideo()) 0xE0 else 0xC0;
        if (self.streams.items.len == 0) self.pcr_pid = pid;
        try self.streams.append(self.allocator, .{
            .pid = pid,
            .stream_type = stream_type,
            .stream_id = stream_id,
        });
        return pid;
    }

    /// Emit PAT (PID 0x0000) and PMT (PID pmt_pid) 188-byte TS packets.
    pub fn writeTables(self: *TsMuxer) !void {
        // PAT section
        var pat_sec: [64]u8 = undefined;
        const pat_section_len: u16 = 5 + 4 + 4; // header after length (5) + 1 program (4) + CRC (4)
        pat_sec[0] = 0x00; // table_id = PAT
        pat_sec[1] = 0xB0 | @as(u8, @truncate(pat_section_len >> 8));
        pat_sec[2] = @truncate(pat_section_len);
        pat_sec[3] = 0x00;
        pat_sec[4] = 0x01; // transport_stream_id
        pat_sec[5] = 0xC1; // version=0, current_next=1
        pat_sec[6] = 0x00; // section_number
        pat_sec[7] = 0x00; // last_section_number
        pat_sec[8] = @truncate(self.program_number >> 8);
        pat_sec[9] = @truncate(self.program_number);
        pat_sec[10] = 0xE0 | @as(u8, @truncate(self.pmt_pid >> 8));
        pat_sec[11] = @truncate(self.pmt_pid);
        const pat_crc = mpeg2Crc32(pat_sec[0..12]);
        std.mem.writeInt(u32, pat_sec[12..16], pat_crc, .big);

        try self.emitSectionPacket(PID.PAT, pat_sec[0..16], &self.pat_cc);

        // PMT section
        var pmt_sec: [180]u8 = undefined;
        const streams_bytes: usize = self.streams.items.len * 5;
        const pmt_section_len: u16 = @intCast(9 + streams_bytes + 4);
        pmt_sec[0] = 0x02; // table_id = PMT
        pmt_sec[1] = 0xB0 | @as(u8, @truncate(pmt_section_len >> 8));
        pmt_sec[2] = @truncate(pmt_section_len);
        pmt_sec[3] = @truncate(self.program_number >> 8);
        pmt_sec[4] = @truncate(self.program_number);
        pmt_sec[5] = 0xC1; // version=0, current_next=1
        pmt_sec[6] = 0x00;
        pmt_sec[7] = 0x00;
        pmt_sec[8] = 0xE0 | @as(u8, @truncate(self.pcr_pid >> 8));
        pmt_sec[9] = @truncate(self.pcr_pid);
        pmt_sec[10] = 0xF0; // program_info_length = 0
        pmt_sec[11] = 0x00;

        var pos: usize = 12;
        for (self.streams.items) |s| {
            pmt_sec[pos] = @backingInt(s.stream_type);
            pmt_sec[pos + 1] = 0xE0 | @as(u8, @truncate(s.pid >> 8));
            pmt_sec[pos + 2] = @truncate(s.pid);
            pmt_sec[pos + 3] = 0xF0; // es_info_length = 0
            pmt_sec[pos + 4] = 0x00;
            pos += 5;
        }
        const pmt_crc = mpeg2Crc32(pmt_sec[0..pos]);
        std.mem.writeInt(u32, pmt_sec[pos..][0..4], pmt_crc, .big);
        pos += 4;

        try self.emitSectionPacket(self.pmt_pid, pmt_sec[0..pos], &self.pmt_cc);
    }

    fn emitSectionPacket(self: *TsMuxer, pid: u16, section: []const u8, cc: *u4) !void {
        var pkt: [TS_PACKET_SIZE]u8 = @splat(0xFF);
        pkt[0] = TS_SYNC_BYTE;
        pkt[1] = 0x40 | @as(u8, @truncate(pid >> 8)); // PUSI = 1
        pkt[2] = @truncate(pid);
        pkt[3] = 0x10 | @as(u8, cc.*); // payload only
        cc.* +%= 1;
        pkt[4] = 0x00; // pointer_field = 0
        const copy_len = @min(section.len, TS_PACKET_SIZE - 5);
        @memcpy(pkt[5 .. 5 + copy_len], section[0..copy_len]);
        try self.buffer.appendSlice(self.allocator, &pkt);
    }

    /// Packetize an elementary stream payload into PES + 188-byte TS packets.
    pub fn writePes(self: *TsMuxer, pid: u16, pts_90khz: u64, payload: []const u8) !void {
        const stream = blk: {
            for (self.streams.items) |*s| {
                if (s.pid == pid) break :blk s;
            }
            return error.UnknownPid;
        };

        // Build PES header (14 bytes: 6-byte start + 3-byte flags + 5-byte PTS)
        var pes_hdr: [14]u8 = undefined;
        pes_hdr[0] = 0x00;
        pes_hdr[1] = 0x00;
        pes_hdr[2] = 0x01;
        pes_hdr[3] = stream.stream_id;
        const pes_len: u16 = if (payload.len + 8 <= 0xFFFF) @intCast(payload.len + 8) else 0;
        std.mem.writeInt(u16, pes_hdr[4..6], pes_len, .big);
        pes_hdr[6] = 0x80; // marker bits '10'
        pes_hdr[7] = 0x80; // PTS present
        pes_hdr[8] = 5; // PES_header_data_length
        const pts: u33 = @truncate(pts_90khz);
        pes_hdr[9] = 0x21 | @as(u8, @truncate((pts >> 29) & 0x0E));
        pes_hdr[10] = @truncate(pts >> 22);
        pes_hdr[11] = 0x01 | @as(u8, @truncate((pts >> 14) & 0xFE));
        pes_hdr[12] = @truncate(pts >> 7);
        pes_hdr[13] = 0x01 | @as(u8, @truncate((pts << 1) & 0xFE));

        var pes_buf = try self.allocator.alloc(u8, pes_hdr.len + payload.len);
        defer self.allocator.free(pes_buf);
        @memcpy(pes_buf[0..pes_hdr.len], &pes_hdr);
        @memcpy(pes_buf[pes_hdr.len..], payload);

        var offset: usize = 0;
        var first = true;
        while (offset < pes_buf.len) {
            var pkt: [TS_PACKET_SIZE]u8 = @splat(0xFF);
            const rem = pes_buf.len - offset;
            pkt[0] = TS_SYNC_BYTE;
            pkt[1] = (if (first) @as(u8, 0x40) else 0x00) | @as(u8, @truncate(pid >> 8));
            pkt[2] = @truncate(pid);

            if (rem >= TS_PACKET_SIZE - 4) {
                pkt[3] = 0x10 | @as(u8, stream.cc);
                @memcpy(pkt[4..], pes_buf[offset .. offset + (TS_PACKET_SIZE - 4)]);
                offset += TS_PACKET_SIZE - 4;
            } else {
                const pad_total = (TS_PACKET_SIZE - 4) - rem;
                pkt[3] = 0x30 | @as(u8, stream.cc); // adaptation + payload
                pkt[4] = @intCast(pad_total - 1);
                if (pad_total >= 2) pkt[5] = 0x00; // adaptation flags
                @memcpy(pkt[TS_PACKET_SIZE - rem ..], pes_buf[offset..]);
                offset += rem;
            }

            stream.cc +%= 1;
            first = false;
            try self.buffer.appendSlice(self.allocator, &pkt);
        }
    }

    pub fn getData(self: *const TsMuxer) []const u8 {
        return self.buffer.items;
    }
};

// ============================================================================
// Tests
// ============================================================================

test "TsMuxer round-trips PAT, PMT, and PES streams with TsReader" {
    const allocator = std.testing.allocator;
    var muxer = TsMuxer.init(allocator);
    defer muxer.deinit();

    const vid_pid = try muxer.addStream(.h264);
    const aud_pid = try muxer.addStream(.aac);
    try muxer.writeTables();
    try muxer.writePes(vid_pid, 90_000, &.{ 0x00, 0x00, 0x00, 0x01, 0x65, 0x88 });
    try muxer.writePes(aud_pid, 90_000, &.{ 0xFF, 0xF1, 0x50, 0x80, 0x00, 0x1F, 0xFC });

    const data = muxer.getData();
    try std.testing.expectEqual(@as(usize, 0), data.len % TS_PACKET_SIZE);
    try std.testing.expect(isMpegTs(data));

    var reader = try TsReader.init(data, allocator);
    defer reader.deinit();
    try reader.parseTables();

    const pat = reader.pat orelse return error.MissingPat;
    try std.testing.expectEqual(@as(usize, 1), pat.programs.items.len);
    const pmt = reader.pmts.get(pat.programs.items[0].pid) orelse return error.MissingPmt;
    try std.testing.expectEqual(@as(usize, 2), pmt.streams.items.len);
    try std.testing.expectEqual(StreamType.h264, pmt.streams.items[0].stream_type);
    try std.testing.expectEqual(StreamType.aac, pmt.streams.items[1].stream_type);

    // Also test multi-packet PES reassembly (> 188 bytes) and exact PTS decoding
    var large_nal: [600]u8 = undefined;
    large_nal[0] = 0x00;
    large_nal[1] = 0x00;
    large_nal[2] = 0x00;
    large_nal[3] = 0x01;
    large_nal[4] = 0x65;
    for (5..large_nal.len) |idx| large_nal[idx] = @truncate(idx * 7 + 3);
    try muxer.writePes(vid_pid, 180_000, &large_nal);

    var reader2 = try TsReader.init(muxer.getData(), allocator);
    defer reader2.deinit();
    var pes_list = try reader2.readPesPackets(allocator);
    defer {
        for (pes_list.items) |*p| p.deinit(allocator);
        pes_list.deinit(allocator);
    }

    try std.testing.expectEqual(@as(usize, 3), pes_list.items.len);
    // First video PES flushed when second video PES starts
    try std.testing.expectEqual(vid_pid, pes_list.items[0].pid);
    try std.testing.expectEqual(StreamType.h264, pes_list.items[0].stream_type);
    try std.testing.expectEqual(@as(?u64, 90_000), pes_list.items[0].pts);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x00, 0x00, 0x01, 0x65, 0x88 }, pes_list.items[0].data);

    // Remaining video + audio PES flushed at EOF in PID order
    try std.testing.expectEqual(vid_pid, pes_list.items[1].pid);
    try std.testing.expectEqual(@as(?u64, 180_000), pes_list.items[1].pts);
    try std.testing.expectEqualSlices(u8, &large_nal, pes_list.items[1].data);

    try std.testing.expectEqual(aud_pid, pes_list.items[2].pid);
    try std.testing.expectEqual(StreamType.aac, pes_list.items[2].stream_type);
    try std.testing.expectEqual(@as(?u64, 90_000), pes_list.items[2].pts);
    try std.testing.expectEqualSlices(u8, &.{ 0xFF, 0xF1, 0x50, 0x80, 0x00, 0x1F, 0xFC }, pes_list.items[2].data);
}

test "TS packet header parsing" {
    const testing = std.testing;

    // PAT packet header: sync=0x47, PID=0, PUSI=1
    const header_data = [4]u8{ 0x47, 0x40, 0x00, 0x10 };
    const header = TsPacketHeader.parse(&header_data);

    try testing.expectEqual(@as(u8, 0x47), header.sync_byte);
    try testing.expectEqual(@as(u16, 0), header.pid);
    try testing.expect(header.payload_unit_start);
    try testing.expect(header.hasPayload());
    try testing.expect(!header.hasAdaptationField());
}

test "Stream type classification" {
    const testing = std.testing;

    try testing.expect(StreamType.h264.isVideo());
    try testing.expect(StreamType.h265.isVideo());
    try testing.expect(!StreamType.h264.isAudio());

    try testing.expect(StreamType.aac.isAudio());
    try testing.expect(StreamType.ac3.isAudio());
    try testing.expect(!StreamType.aac.isVideo());
}

test "MPEG-TS detection" {
    const testing = std.testing;

    // Valid TS packets (sync bytes at 188-byte intervals)
    var data: [TS_PACKET_SIZE * 5]u8 = undefined;
    @memset(&data, 0);
    data[0] = TS_SYNC_BYTE;
    data[TS_PACKET_SIZE] = TS_SYNC_BYTE;
    data[TS_PACKET_SIZE * 2] = TS_SYNC_BYTE;
    data[TS_PACKET_SIZE * 3] = TS_SYNC_BYTE;
    data[TS_PACKET_SIZE * 4] = TS_SYNC_BYTE;

    try testing.expect(isMpegTs(&data));

    // Invalid data
    var invalid: [TS_PACKET_SIZE * 2]u8 = undefined;
    @memset(&invalid, 0);
    try testing.expect(!isMpegTs(&invalid));
}
