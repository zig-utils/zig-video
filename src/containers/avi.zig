const std = @import("std");
const types = @import("../core/types.zig");

/// AVI (Audio Video Interleave) container format
/// Legacy Microsoft RIFF container, includes OpenDML extensions for >2GB files
pub const Avi = struct {
    /// RIFF chunk FourCC codes
    pub const FourCC = enum(u32) {
        riff = 0x46464952, // 'RIFF'
        list = 0x5453494C, // 'LIST'
        junk = 0x4B4E554A, // 'JUNK'
        avi = 0x20495641, // 'AVI '
        hdrl = 0x6C726468, // 'hdrl'
        avih = 0x68697661, // 'avih'
        strl = 0x6C727473, // 'strl'
        strh = 0x68727473, // 'strh'
        strf = 0x66727473, // 'strf'
        strn = 0x6E727473, // 'strn' - stream name
        movi = 0x69766F6D, // 'movi'
        idx1 = 0x31786469, // 'idx1'
        odml = 0x6C6D646F, // 'odml' - OpenDML extension
        dmlh = 0x686C6D64, // 'dmlh'
        indx = 0x78646E69, // 'indx' - OpenDML index
        _,

        pub fn fromBytes(bytes: [4]u8) FourCC {
            return @fromBackingInt(@intCast(@as(u32, bytes[0]) | (@as(u32, bytes[1]) << 8) | (@as(u32, bytes[2]) << 16) | (@as(u32, bytes[3]) << 24)));
        }

        pub fn toBytes(self: FourCC) [4]u8 {
            const val = @backingInt(self);
            return [4]u8{
                @truncate(val),
                @truncate(val >> 8),
                @truncate(val >> 16),
                @truncate(val >> 24),
            };
        }
    };

    /// Main AVI header
    pub const MainHeader = struct {
        microsec_per_frame: u32, // Frame duration in microseconds
        max_bytes_per_sec: u32, // Maximum data rate
        padding_granularity: u32,
        flags: u32,
        total_frames: u32,
        initial_frames: u32,
        streams: u32, // Number of streams
        suggested_buffer_size: u32,
        width: u32,
        height: u32,
        reserved: [4]u32,
    };

    /// Stream header
    pub const StreamHeader = struct {
        fcc_type: [4]u8, // 'vids', 'auds', 'txts'
        fcc_handler: [4]u8, // Codec FourCC
        flags: u32,
        priority: u16,
        language: u16,
        initial_frames: u32,
        scale: u32, // Time scale
        rate: u32, // Rate / Scale = samples/frames per second
        start: u32,
        length: u32, // Number of frames/samples
        suggested_buffer_size: u32,
        quality: u32,
        sample_size: u32,
        frame: struct { left: i16, top: i16, right: i16, bottom: i16 },
    };

    /// Video stream format (BITMAPINFOHEADER)
    pub const VideoFormat = struct {
        size: u32, // Structure size
        width: i32,
        height: i32,
        planes: u16,
        bit_count: u16, // Bits per pixel
        compression: [4]u8, // Codec FourCC
        size_image: u32,
        x_pels_per_meter: i32,
        y_pels_per_meter: i32,
        clr_used: u32,
        clr_important: u32,
    };

    /// Audio stream format (WAVEFORMATEX)
    pub const AudioFormat = struct {
        format_tag: u16, // Audio format code
        channels: u16,
        samples_per_sec: u32,
        avg_bytes_per_sec: u32,
        block_align: u16,
        bits_per_sample: u16,
        cb_size: u16, // Extra format bytes
    };

    /// Index entry (old-style idx1)
    pub const IndexEntry = struct {
        chunk_id: [4]u8,
        flags: u32,
        offset: u32, // Offset from movi
        size: u32,
    };

    /// OpenDML header (for large files)
    pub const DmlHeader = struct {
        total_frames: u32, // Total frames in all RIFF chunks
    };
};

pub const AviPacket = struct {
    stream_index: u8,
    kind: Kind,
    chunk_id: [4]u8,
    is_keyframe: bool,
    data: []const u8,

    pub const Kind = enum {
        video,
        audio,
        other,
    };
};

/// AVI file reader
pub const AviReader = struct {
    allocator: std.mem.Allocator,
    data: []const u8,
    main_header: ?Avi.MainHeader,
    video_streams: std.ArrayList(VideoStream),
    audio_streams: std.ArrayList(AudioStream),
    movi_offset: usize,
    movi_end: usize,
    index_entries: std.ArrayList(Avi.IndexEntry),

    pub const VideoStream = struct {
        header: Avi.StreamHeader,
        format: Avi.VideoFormat,
        name: ?[]const u8,
    };

    pub const AudioStream = struct {
        header: Avi.StreamHeader,
        format: Avi.AudioFormat,
        name: ?[]const u8,
    };

    pub fn init(allocator: std.mem.Allocator, data: []const u8) !AviReader {
        var reader = AviReader{
            .allocator = allocator,
            .data = data,
            .main_header = null,
            .video_streams = .empty,
            .audio_streams = .empty,
            .movi_offset = 0,
            .movi_end = 0,
            .index_entries = .empty,
        };
        errdefer reader.deinit();

        try reader.parse();
        return reader;
    }

    pub fn deinit(self: *AviReader) void {
        self.video_streams.deinit(self.allocator);
        self.audio_streams.deinit(self.allocator);
        self.index_entries.deinit(self.allocator);
    }

    fn parse(self: *AviReader) !void {
        if (self.data.len < 12) return error.InsufficientData;

        // Check RIFF header
        const riff_fourcc = Avi.FourCC.fromBytes(self.data[0..4].*);
        if (riff_fourcc != .riff) return error.InvalidRiffHeader;

        const file_size = std.mem.readInt(u32, self.data[4..8], .little);
        _ = file_size;

        const form_type = Avi.FourCC.fromBytes(self.data[8..12].*);
        if (form_type != .avi) return error.NotAviFile;

        var offset: usize = 12;

        while (offset + 8 <= self.data.len) {
            const chunk_fourcc = Avi.FourCC.fromBytes(self.data[offset..][0..4].*);
            const chunk_size: usize = std.mem.readInt(u32, self.data[offset + 4 ..][0..4], .little);
            offset += 8;

            if (chunk_size > self.data.len - offset) break;

            switch (chunk_fourcc) {
                .list => {
                    if (chunk_size >= 4) {
                        const list_type = Avi.FourCC.fromBytes(self.data[offset..][0..4].*);
                        const list_data = self.data[offset + 4 .. offset + chunk_size];

                        switch (list_type) {
                            .hdrl => try self.parseHdrl(list_data),
                            .movi => {
                                self.movi_offset = offset + 4;
                                self.movi_end = offset + chunk_size;
                            },
                            .strl => try self.parseStrl(list_data),
                            else => {},
                        }
                    }
                },
                .idx1 => try self.parseIdx1(self.data[offset .. offset + chunk_size]),
                else => {},
            }

            offset += chunk_size;
            // Align to word boundary
            if (chunk_size % 2 != 0 and offset < self.data.len) offset += 1;
        }
    }

    fn parseHdrl(self: *AviReader, data: []const u8) !void {
        var offset: usize = 0;

        while (offset + 8 <= data.len) {
            const chunk_fourcc = Avi.FourCC.fromBytes(data[offset..][0..4].*);
            const chunk_size: usize = std.mem.readInt(u32, data[offset + 4 ..][0..4], .little);
            offset += 8;

            if (chunk_size > data.len - offset) break;

            switch (chunk_fourcc) {
                .avih => {
                    if (chunk_size >= 56) {
                        self.main_header = try parseMainHeader(data[offset .. offset + chunk_size]);
                    }
                },
                .list => {
                    if (chunk_size >= 4) {
                        const list_type = Avi.FourCC.fromBytes(data[offset..][0..4].*);
                        if (list_type == .strl) {
                            try self.parseStrl(data[offset + 4 .. offset + chunk_size]);
                        }
                    }
                },
                else => {},
            }

            offset += chunk_size;
            if (chunk_size % 2 != 0 and offset < data.len) offset += 1;
        }
    }

    fn parseStrl(self: *AviReader, data: []const u8) !void {
        var offset: usize = 0;
        var stream_header: ?Avi.StreamHeader = null;
        var video_format: ?Avi.VideoFormat = null;
        var audio_format: ?Avi.AudioFormat = null;
        var stream_name: ?[]const u8 = null;

        while (offset + 8 <= data.len) {
            const chunk_fourcc = Avi.FourCC.fromBytes(data[offset..][0..4].*);
            const chunk_size: usize = std.mem.readInt(u32, data[offset + 4 ..][0..4], .little);
            offset += 8;

            if (chunk_size > data.len - offset) break;

            switch (chunk_fourcc) {
                .strh => {
                    if (chunk_size >= 56) {
                        stream_header = try parseStreamHeader(data[offset .. offset + chunk_size]);
                    }
                },
                .strf => {
                    if (stream_header) |sh| {
                        if (std.mem.eql(u8, &sh.fcc_type, "vids")) {
                            video_format = try parseVideoFormat(data[offset .. offset + chunk_size]);
                        } else if (std.mem.eql(u8, &sh.fcc_type, "auds")) {
                            audio_format = try parseAudioFormat(data[offset .. offset + chunk_size]);
                        }
                    }
                },
                .strn => {
                    stream_name = data[offset .. offset + chunk_size];
                },
                else => {},
            }

            offset += chunk_size;
            if (chunk_size % 2 != 0) offset += 1;
        }

        // Add stream based on type
        if (stream_header) |sh| {
            if (std.mem.eql(u8, &sh.fcc_type, "vids")) {
                if (video_format) |vf| {
                    try self.video_streams.append(self.allocator, .{
                        .header = sh,
                        .format = vf,
                        .name = stream_name,
                    });
                }
            } else if (std.mem.eql(u8, &sh.fcc_type, "auds")) {
                if (audio_format) |af| {
                    try self.audio_streams.append(self.allocator, .{
                        .header = sh,
                        .format = af,
                        .name = stream_name,
                    });
                }
            }
        }
    }

    fn parseIdx1(self: *AviReader, data: []const u8) !void {
        var offset: usize = 0;

        while (offset + 16 <= data.len) {
            const entry = Avi.IndexEntry{
                .chunk_id = data[offset..][0..4].*,
                .flags = std.mem.readInt(u32, data[offset + 4 ..][0..4], .little),
                .offset = std.mem.readInt(u32, data[offset + 8 ..][0..4], .little),
                .size = std.mem.readInt(u32, data[offset + 12 ..][0..4], .little),
            };

            try self.index_entries.append(self.allocator, entry);
            offset += 16;
        }
    }

    pub fn getFrameRate(self: *const AviReader) f64 {
        if (self.main_header) |header| {
            if (header.microsec_per_frame > 0) {
                return 1_000_000.0 / @as(f64, @floatFromInt(header.microsec_per_frame));
            }
        }
        return 0.0;
    }

    pub fn getDuration(self: *const AviReader) u64 {
        if (self.main_header) |header| {
            return @as(u64, header.total_frames) * header.microsec_per_frame;
        }
        return 0;
    }

    pub fn getVideoStream(self: *const AviReader, index: usize) ?VideoStream {
        if (index < self.video_streams.items.len) {
            return self.video_streams.items[index];
        }
        return null;
    }

    pub fn getAudioStream(self: *const AviReader, index: usize) ?AudioStream {
        if (index < self.audio_streams.items.len) {
            return self.audio_streams.items[index];
        }
        return null;
    }

    fn classifyChunkId(id: [4]u8) struct { stream_index: u8, kind: AviPacket.Kind } {
        const d0: u8 = std.fmt.charToDigit(id[0], 16) catch 0;
        const d1: u8 = std.fmt.charToDigit(id[1], 16) catch 0;
        const stream_idx: u8 = d0 * 16 + d1;
        const kind: AviPacket.Kind = if ((id[2] == 'd' and (id[3] == 'c' or id[3] == 'b')) or
            (id[2] == 'D' and (id[3] == 'C' or id[3] == 'B')))
            .video
        else if ((id[2] == 'w' and id[3] == 'b') or (id[2] == 'W' and id[3] == 'B'))
            .audio
        else
            .other;
        return .{ .stream_index = stream_idx, .kind = kind };
    }

    /// Demux video and audio chunks from `idx1` + `movi` (or by scanning `movi` directly).
    /// Returned packet payloads borrow slices directly from `self.data`.
    pub fn readPackets(self: *const AviReader, allocator: std.mem.Allocator) !std.ArrayList(AviPacket) {
        var packets: std.ArrayList(AviPacket) = .empty;
        errdefer packets.deinit(allocator);

        if (self.index_entries.items.len > 0 and self.movi_offset >= 4) {
            const movi_list_fourcc = self.movi_offset - 4;
            for (self.index_entries.items) |entry| {
                const classified = classifyChunkId(entry.chunk_id);
                if (classified.kind == .other) continue;

                // Standard idx1 offsets are relative to the 'movi' FourCC; some files use absolute file offsets.
                var header_off: ?usize = null;
                if (std.math.add(usize, movi_list_fourcc, entry.offset)) |rel_off| {
                    if (rel_off <= self.data.len and self.data.len - rel_off >= 8 and
                        std.mem.eql(u8, self.data[rel_off..][0..4], &entry.chunk_id))
                    {
                        header_off = rel_off;
                    }
                } else |_| {}

                if (header_off == null and entry.offset <= self.data.len and self.data.len - entry.offset >= 8 and
                    std.mem.eql(u8, self.data[entry.offset..][0..4], &entry.chunk_id))
                {
                    header_off = entry.offset;
                }

                const off = header_off orelse continue;
                const payload_start = off + 8;
                const size: usize = entry.size;
                if (payload_start > self.data.len or size > self.data.len - payload_start) continue;

                try packets.append(allocator, .{
                    .stream_index = classified.stream_index,
                    .kind = classified.kind,
                    .chunk_id = entry.chunk_id,
                    .is_keyframe = (entry.flags & 0x10) != 0,
                    .data = self.data[payload_start .. payload_start + size],
                });
            }
            if (packets.items.len > 0) return packets;
        }

        // Fallback: sequentially scan chunks inside the 'movi' LIST
        if (self.movi_offset > 0 and self.movi_offset < self.movi_end and self.movi_end <= self.data.len) {
            try self.scanMoviRange(self.movi_offset, self.movi_end, allocator, &packets, 0);
        }

        return packets;
    }

    fn scanMoviRange(
        self: *const AviReader,
        start: usize,
        end: usize,
        allocator: std.mem.Allocator,
        packets: *std.ArrayList(AviPacket),
        depth: u8,
    ) !void {
        var pos = start;
        while (pos <= end and end - pos >= 8) {
            const id = self.data[pos..][0..4].*;
            const sz: usize = std.mem.readInt(u32, self.data[pos + 4 ..][0..4], .little);
            pos += 8;
            if (sz > end - pos) break;

            if (std.mem.eql(u8, &id, "LIST") and sz >= 4 and depth < 2) {
                if (std.mem.eql(u8, self.data[pos..][0..4], "rec ")) {
                    try self.scanMoviRange(pos + 4, pos + sz, allocator, packets, depth + 1);
                }
            } else {
                const classified = classifyChunkId(id);
                if (classified.kind != .other) {
                    try packets.append(allocator, .{
                        .stream_index = classified.stream_index,
                        .kind = classified.kind,
                        .chunk_id = id,
                        .is_keyframe = true,
                        .data = self.data[pos .. pos + sz],
                    });
                }
            }

            pos += sz;
            if ((sz & 1) != 0 and pos < end) pos += 1;
        }
    }
};

fn parseMainHeader(data: []const u8) !Avi.MainHeader {
    if (data.len < 56) return error.InsufficientData;

    return Avi.MainHeader{
        .microsec_per_frame = std.mem.readInt(u32, data[0..4], .little),
        .max_bytes_per_sec = std.mem.readInt(u32, data[4..8], .little),
        .padding_granularity = std.mem.readInt(u32, data[8..12], .little),
        .flags = std.mem.readInt(u32, data[12..16], .little),
        .total_frames = std.mem.readInt(u32, data[16..20], .little),
        .initial_frames = std.mem.readInt(u32, data[20..24], .little),
        .streams = std.mem.readInt(u32, data[24..28], .little),
        .suggested_buffer_size = std.mem.readInt(u32, data[28..32], .little),
        .width = std.mem.readInt(u32, data[32..36], .little),
        .height = std.mem.readInt(u32, data[36..40], .little),
        .reserved = [4]u32{
            std.mem.readInt(u32, data[40..44], .little),
            std.mem.readInt(u32, data[44..48], .little),
            std.mem.readInt(u32, data[48..52], .little),
            std.mem.readInt(u32, data[52..56], .little),
        },
    };
}

fn parseStreamHeader(data: []const u8) !Avi.StreamHeader {
    if (data.len < 56) return error.InsufficientData;

    return Avi.StreamHeader{
        .fcc_type = data[0..4].*,
        .fcc_handler = data[4..8].*,
        .flags = std.mem.readInt(u32, data[8..12], .little),
        .priority = std.mem.readInt(u16, data[12..14], .little),
        .language = std.mem.readInt(u16, data[14..16], .little),
        .initial_frames = std.mem.readInt(u32, data[16..20], .little),
        .scale = std.mem.readInt(u32, data[20..24], .little),
        .rate = std.mem.readInt(u32, data[24..28], .little),
        .start = std.mem.readInt(u32, data[28..32], .little),
        .length = std.mem.readInt(u32, data[32..36], .little),
        .suggested_buffer_size = std.mem.readInt(u32, data[36..40], .little),
        .quality = std.mem.readInt(u32, data[40..44], .little),
        .sample_size = std.mem.readInt(u32, data[44..48], .little),
        .frame = .{
            .left = std.mem.readInt(i16, data[48..50], .little),
            .top = std.mem.readInt(i16, data[50..52], .little),
            .right = std.mem.readInt(i16, data[52..54], .little),
            .bottom = std.mem.readInt(i16, data[54..56], .little),
        },
    };
}

fn parseVideoFormat(data: []const u8) !Avi.VideoFormat {
    if (data.len < 40) return error.InsufficientData;

    return Avi.VideoFormat{
        .size = std.mem.readInt(u32, data[0..4], .little),
        .width = std.mem.readInt(i32, data[4..8], .little),
        .height = std.mem.readInt(i32, data[8..12], .little),
        .planes = std.mem.readInt(u16, data[12..14], .little),
        .bit_count = std.mem.readInt(u16, data[14..16], .little),
        .compression = data[16..20].*,
        .size_image = std.mem.readInt(u32, data[20..24], .little),
        .x_pels_per_meter = std.mem.readInt(i32, data[24..28], .little),
        .y_pels_per_meter = std.mem.readInt(i32, data[28..32], .little),
        .clr_used = std.mem.readInt(u32, data[32..36], .little),
        .clr_important = std.mem.readInt(u32, data[36..40], .little),
    };
}

fn parseAudioFormat(data: []const u8) !Avi.AudioFormat {
    if (data.len < 16) return error.InsufficientData;

    const cb_size = if (data.len >= 18) std.mem.readInt(u16, data[16..18], .little) else 0;

    return Avi.AudioFormat{
        .format_tag = std.mem.readInt(u16, data[0..2], .little),
        .channels = std.mem.readInt(u16, data[2..4], .little),
        .samples_per_sec = std.mem.readInt(u32, data[4..8], .little),
        .avg_bytes_per_sec = std.mem.readInt(u32, data[8..12], .little),
        .block_align = std.mem.readInt(u16, data[12..14], .little),
        .bits_per_sample = std.mem.readInt(u16, data[14..16], .little),
        .cb_size = cb_size,
    };
}

/// Check if data is AVI file
pub fn isAvi(data: []const u8) bool {
    if (data.len < 12) return false;

    const riff_fourcc = Avi.FourCC.fromBytes(data[0..4].*);
    const form_type = Avi.FourCC.fromBytes(data[8..12].*);

    return riff_fourcc == .riff and form_type == .avi;
}

// ============================================================================
// AVI Muxer / Writer
// ============================================================================

pub const AviWriter = struct {
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    fps_num: u32,
    fps_den: u32,
    video_fourcc: [4]u8,
    has_audio: bool = false,
    audio_sample_rate: u32 = 0,
    audio_channels: u16 = 0,
    audio_bits: u16 = 16,
    video_frames: u32 = 0,
    audio_bytes: u32 = 0,
    movi_payload: std.ArrayList(u8),
    index: std.ArrayList(Avi.IndexEntry),

    pub fn init(
        allocator: std.mem.Allocator,
        width: u32,
        height: u32,
        fps_num: u32,
        fps_den: u32,
        video_fourcc: [4]u8,
    ) AviWriter {
        return .{
            .allocator = allocator,
            .width = width,
            .height = height,
            .fps_num = fps_num,
            .fps_den = fps_den,
            .video_fourcc = video_fourcc,
            .movi_payload = .empty,
            .index = .empty,
        };
    }

    pub fn deinit(self: *AviWriter) void {
        self.movi_payload.deinit(self.allocator);
        self.index.deinit(self.allocator);
    }

    pub fn enableAudio(self: *AviWriter, sample_rate: u32, channels: u16, bits_per_sample: u16) void {
        self.has_audio = true;
        self.audio_sample_rate = sample_rate;
        self.audio_channels = channels;
        self.audio_bits = bits_per_sample;
    }

    pub fn writeVideoFrame(self: *AviWriter, data: []const u8, is_keyframe: bool) !void {
        const chunk_offset: u32 = @intCast(self.movi_payload.items.len + 4); // offset from 'movi'
        try self.movi_payload.appendSlice(self.allocator, "00dc");
        var sz: [4]u8 = undefined;
        std.mem.writeInt(u32, &sz, @intCast(data.len), .little);
        try self.movi_payload.appendSlice(self.allocator, &sz);
        try self.movi_payload.appendSlice(self.allocator, data);
        if ((data.len & 1) != 0) try self.movi_payload.append(self.allocator, 0);

        try self.index.append(self.allocator, .{
            .chunk_id = "00dc".*,
            .flags = if (is_keyframe) 0x10 else 0x00,
            .offset = chunk_offset,
            .size = @intCast(data.len),
        });
        self.video_frames += 1;
    }

    pub fn writeAudioChunk(self: *AviWriter, data: []const u8) !void {
        const chunk_offset: u32 = @intCast(self.movi_payload.items.len + 4);
        try self.movi_payload.appendSlice(self.allocator, "01wb");
        var sz: [4]u8 = undefined;
        std.mem.writeInt(u32, &sz, @intCast(data.len), .little);
        try self.movi_payload.appendSlice(self.allocator, &sz);
        try self.movi_payload.appendSlice(self.allocator, data);
        if ((data.len & 1) != 0) try self.movi_payload.append(self.allocator, 0);

        try self.index.append(self.allocator, .{
            .chunk_id = "01wb".*,
            .flags = 0x10,
            .offset = chunk_offset,
            .size = @intCast(data.len),
        });
        self.audio_bytes += @intCast(data.len);
    }

    fn appendU16Le(allocator: std.mem.Allocator, list: *std.ArrayList(u8), v: u16) !void {
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, v, .little);
        try list.appendSlice(allocator, &b);
    }

    fn appendU32Le(allocator: std.mem.Allocator, list: *std.ArrayList(u8), v: u32) !void {
        var b: [4]u8 = undefined;
        std.mem.writeInt(u32, &b, v, .little);
        try list.appendSlice(allocator, &b);
    }

    fn appendI32Le(allocator: std.mem.Allocator, list: *std.ArrayList(u8), v: i32) !void {
        var b: [4]u8 = undefined;
        std.mem.writeInt(i32, &b, v, .little);
        try list.appendSlice(allocator, &b);
    }

    pub fn finalize(self: *const AviWriter) ![]u8 {
        var hdrl: std.ArrayList(u8) = .empty;
        defer hdrl.deinit(self.allocator);

        // avih (56 bytes)
        const us_per_frame: u32 = if (self.fps_num > 0)
            @intCast((@as(u64, self.fps_den) * 1_000_000) / self.fps_num)
        else
            33_333;
        const stream_count: u32 = if (self.has_audio) 2 else 1;

        try hdrl.appendSlice(self.allocator, "avih");
        try appendU32Le(self.allocator, &hdrl, 56);
        try appendU32Le(self.allocator, &hdrl, us_per_frame);
        try appendU32Le(self.allocator, &hdrl, 0); // max_bytes_per_sec
        try appendU32Le(self.allocator, &hdrl, 0); // padding
        try appendU32Le(self.allocator, &hdrl, 0x10); // AVIF_HASINDEX
        try appendU32Le(self.allocator, &hdrl, self.video_frames);
        try appendU32Le(self.allocator, &hdrl, 0); // initial_frames
        try appendU32Le(self.allocator, &hdrl, stream_count);
        try appendU32Le(self.allocator, &hdrl, 0); // suggested_buffer_size
        try appendU32Le(self.allocator, &hdrl, self.width);
        try appendU32Le(self.allocator, &hdrl, self.height);
        for (0..4) |_| try appendU32Le(self.allocator, &hdrl, 0);

        // Video LIST strl
        var v_strl: std.ArrayList(u8) = .empty;
        defer v_strl.deinit(self.allocator);
        // strh (56 bytes)
        try v_strl.appendSlice(self.allocator, "strh");
        try appendU32Le(self.allocator, &v_strl, 56);
        try v_strl.appendSlice(self.allocator, "vids");
        try v_strl.appendSlice(self.allocator, &self.video_fourcc);
        try appendU32Le(self.allocator, &v_strl, 0); // flags
        try appendU16Le(self.allocator, &v_strl, 0); // priority
        try appendU16Le(self.allocator, &v_strl, 0); // language
        try appendU32Le(self.allocator, &v_strl, 0); // initial_frames
        try appendU32Le(self.allocator, &v_strl, self.fps_den);
        try appendU32Le(self.allocator, &v_strl, self.fps_num);
        try appendU32Le(self.allocator, &v_strl, 0); // start
        try appendU32Le(self.allocator, &v_strl, self.video_frames);
        try appendU32Le(self.allocator, &v_strl, 0); // suggested_buffer_size
        try appendU32Le(self.allocator, &v_strl, 10000); // quality
        try appendU32Le(self.allocator, &v_strl, 0); // sample_size
        try appendU16Le(self.allocator, &v_strl, 0);
        try appendU16Le(self.allocator, &v_strl, 0);
        try appendU16Le(self.allocator, &v_strl, @intCast(self.width));
        try appendU16Le(self.allocator, &v_strl, @intCast(self.height));

        // strf BITMAPINFOHEADER (40 bytes)
        try v_strl.appendSlice(self.allocator, "strf");
        try appendU32Le(self.allocator, &v_strl, 40);
        try appendU32Le(self.allocator, &v_strl, 40);
        try appendI32Le(self.allocator, &v_strl, @intCast(self.width));
        try appendI32Le(self.allocator, &v_strl, @intCast(self.height));
        try appendU16Le(self.allocator, &v_strl, 1); // planes
        try appendU16Le(self.allocator, &v_strl, 24); // bit_count
        try v_strl.appendSlice(self.allocator, &self.video_fourcc);
        try appendU32Le(self.allocator, &v_strl, self.width * self.height * 3);
        try appendI32Le(self.allocator, &v_strl, 0);
        try appendI32Le(self.allocator, &v_strl, 0);
        try appendU32Le(self.allocator, &v_strl, 0);
        try appendU32Le(self.allocator, &v_strl, 0);

        try hdrl.appendSlice(self.allocator, "LIST");
        try appendU32Le(self.allocator, &hdrl, @intCast(4 + v_strl.items.len));
        try hdrl.appendSlice(self.allocator, "strl");
        try hdrl.appendSlice(self.allocator, v_strl.items);

        // Optional Audio LIST strl
        if (self.has_audio) {
            var a_strl: std.ArrayList(u8) = .empty;
            defer a_strl.deinit(self.allocator);
            const block_align: u16 = self.audio_channels * (self.audio_bits / 8);
            const avg_bps: u32 = self.audio_sample_rate * block_align;

            try a_strl.appendSlice(self.allocator, "strh");
            try appendU32Le(self.allocator, &a_strl, 56);
            try a_strl.appendSlice(self.allocator, "auds");
            try a_strl.appendSlice(self.allocator, &.{ 0, 0, 0, 0 });
            try appendU32Le(self.allocator, &a_strl, 0);
            try appendU16Le(self.allocator, &a_strl, 0);
            try appendU16Le(self.allocator, &a_strl, 0);
            try appendU32Le(self.allocator, &a_strl, 0);
            try appendU32Le(self.allocator, &a_strl, block_align);
            try appendU32Le(self.allocator, &a_strl, avg_bps);
            try appendU32Le(self.allocator, &a_strl, 0);
            try appendU32Le(self.allocator, &a_strl, if (block_align > 0) self.audio_bytes / block_align else 0);
            try appendU32Le(self.allocator, &a_strl, 0);
            try appendU32Le(self.allocator, &a_strl, 0);
            try appendU32Le(self.allocator, &a_strl, block_align);
            for (0..4) |_| try appendU16Le(self.allocator, &a_strl, 0);

            try a_strl.appendSlice(self.allocator, "strf");
            try appendU32Le(self.allocator, &a_strl, 18);
            try appendU16Le(self.allocator, &a_strl, 1); // PCM
            try appendU16Le(self.allocator, &a_strl, self.audio_channels);
            try appendU32Le(self.allocator, &a_strl, self.audio_sample_rate);
            try appendU32Le(self.allocator, &a_strl, avg_bps);
            try appendU16Le(self.allocator, &a_strl, block_align);
            try appendU16Le(self.allocator, &a_strl, self.audio_bits);
            try appendU16Le(self.allocator, &a_strl, 0);

            try hdrl.appendSlice(self.allocator, "LIST");
            try appendU32Le(self.allocator, &hdrl, @intCast(4 + a_strl.items.len));
            try hdrl.appendSlice(self.allocator, "strl");
            try hdrl.appendSlice(self.allocator, a_strl.items);
        }

        // Assemble final RIFF AVI file
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(self.allocator);

        const idx_bytes: u32 = @intCast(self.index.items.len * 16);
        const riff_body_size: u32 = @intCast(
            4 + // "AVI "
                8 + 4 + hdrl.items.len +
                8 + 4 + self.movi_payload.items.len +
                8 + idx_bytes,
        );

        try out.appendSlice(self.allocator, "RIFF");
        try appendU32Le(self.allocator, &out, riff_body_size);
        try out.appendSlice(self.allocator, "AVI ");

        // LIST hdrl
        try out.appendSlice(self.allocator, "LIST");
        try appendU32Le(self.allocator, &out, @intCast(4 + hdrl.items.len));
        try out.appendSlice(self.allocator, "hdrl");
        try out.appendSlice(self.allocator, hdrl.items);

        // LIST movi
        try out.appendSlice(self.allocator, "LIST");
        try appendU32Le(self.allocator, &out, @intCast(4 + self.movi_payload.items.len));
        try out.appendSlice(self.allocator, "movi");
        try out.appendSlice(self.allocator, self.movi_payload.items);

        // idx1
        try out.appendSlice(self.allocator, "idx1");
        try appendU32Le(self.allocator, &out, idx_bytes);
        for (self.index.items) |entry| {
            try out.appendSlice(self.allocator, &entry.chunk_id);
            try appendU32Le(self.allocator, &out, entry.flags);
            try appendU32Le(self.allocator, &out, entry.offset);
            try appendU32Le(self.allocator, &out, entry.size);
        }

        return out.toOwnedSlice(self.allocator);
    }
};

test "AviWriter round-trips video and audio streams with AviReader" {
    const allocator = std.testing.allocator;
    var writer = AviWriter.init(allocator, 320, 240, 30, 1, "MJPG".*);
    defer writer.deinit();
    writer.enableAudio(44_100, 2, 16);

    try writer.writeVideoFrame(&.{ 0xFF, 0xD8, 0xFF, 0xD9 }, true);
    try writer.writeAudioChunk(&.{ 0x01, 0x00, 0x02, 0x00 });
    try writer.writeVideoFrame(&.{ 0xFF, 0xD8, 0x00, 0xFF, 0xD9 }, true);

    const bytes = try writer.finalize();
    defer allocator.free(bytes);

    try std.testing.expect(isAvi(bytes));
    var reader = try AviReader.init(allocator, bytes);
    defer reader.deinit();

    const mh = reader.main_header orelse return error.MissingMainHeader;
    try std.testing.expectEqual(@as(u32, 320), mh.width);
    try std.testing.expectEqual(@as(u32, 240), mh.height);
    try std.testing.expectEqual(@as(u32, 2), mh.total_frames);
    try std.testing.expectEqual(@as(usize, 1), reader.video_streams.items.len);
    try std.testing.expectEqual(@as(usize, 1), reader.audio_streams.items.len);
    try std.testing.expectEqualStrings("MJPG", &reader.video_streams.items[0].format.compression);
    try std.testing.expectEqual(@as(u32, 44_100), reader.audio_streams.items[0].format.samples_per_sec);
    try std.testing.expectEqual(@as(usize, 3), reader.index_entries.items.len);

    // Demux packets via idx1 + movi
    var pkts = try reader.readPackets(allocator);
    defer pkts.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 3), pkts.items.len);
    try std.testing.expectEqual(AviPacket.Kind.video, pkts.items[0].kind);
    try std.testing.expect(pkts.items[0].is_keyframe);
    try std.testing.expectEqualSlices(u8, &.{ 0xFF, 0xD8, 0xFF, 0xD9 }, pkts.items[0].data);
    try std.testing.expectEqual(AviPacket.Kind.audio, pkts.items[1].kind);
    try std.testing.expectEqualSlices(u8, &.{ 0x01, 0x00, 0x02, 0x00 }, pkts.items[1].data);
    try std.testing.expectEqual(AviPacket.Kind.video, pkts.items[2].kind);
    try std.testing.expectEqualSlices(u8, &.{ 0xFF, 0xD8, 0x00, 0xFF, 0xD9 }, pkts.items[2].data);

    // Also verify sequential movi fallback when idx1 is cleared
    reader.index_entries.clearRetainingCapacity();
    var fallback_pkts = try reader.readPackets(allocator);
    defer fallback_pkts.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 3), fallback_pkts.items.len);
    try std.testing.expectEqualSlices(u8, &.{ 0xFF, 0xD8, 0x00, 0xFF, 0xD9 }, fallback_pkts.items[2].data);
}
