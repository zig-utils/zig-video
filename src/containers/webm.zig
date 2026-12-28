// Home Video Library - WebM/Matroska Container
// EBML-based container format for VP8/VP9 video and Opus/Vorbis audio

const std = @import("std");
const types = @import("../core/types.zig");
const err = @import("../core/error.zig");

const VideoError = err.VideoError;

// ============================================================================
// EBML Element IDs
// ============================================================================

pub const ElementId = enum(u32) {
    // EBML Header
    ebml = 0x1A45DFA3,
    ebml_version = 0x4286,
    ebml_read_version = 0x42F7,
    ebml_max_id_length = 0x42F2,
    ebml_max_size_length = 0x42F3,
    doc_type = 0x4282,
    doc_type_version = 0x4287,
    doc_type_read_version = 0x4285,

    // Segment
    segment = 0x18538067,

    // Segment Information
    info = 0x1549A966,
    timecode_scale = 0x2AD7B1,
    duration = 0x4489,
    muxing_app = 0x4D80,
    writing_app = 0x5741,
    date_utc = 0x4461,
    title = 0x7BA9,
    segment_uid = 0x73A4,

    // Tracks
    tracks = 0x1654AE6B,
    track_entry = 0xAE,
    track_number = 0xD7,
    track_uid = 0x73C5,
    track_type = 0x83,
    flag_enabled = 0xB9,
    flag_default = 0x88,
    flag_forced = 0x55AA,
    flag_lacing = 0x9C,
    min_cache = 0x6DE7,
    max_cache = 0x6DF8,
    default_duration = 0x23E383,
    max_block_addition_id = 0x55EE,
    name = 0x536E,
    language = 0x22B59C,
    codec_id = 0x86,
    codec_private = 0x63A2,
    codec_name = 0x258688,
    codec_delay = 0x56AA,
    seek_pre_roll = 0x56BB,

    // Video Track
    video = 0xE0,
    pixel_width = 0xB0,
    pixel_height = 0xBA,
    display_width = 0x54B0,
    display_height = 0x54BA,
    display_unit = 0x54B2,
    aspect_ratio_type = 0x54B3,
    color_space = 0x2EB524,
    stereo_mode = 0x53B8,
    alpha_mode = 0x53C0,
    frame_rate = 0x2383E3,

    // Video Color
    colour = 0x55B0,
    matrix_coefficients = 0x55B1,
    bits_per_channel = 0x55B2,
    chroma_subsampling_horz = 0x55B3,
    chroma_subsampling_vert = 0x55B4,
    cb_subsampling_horz = 0x55B5,
    cb_subsampling_vert = 0x55B6,
    chroma_siting_horz = 0x55B7,
    chroma_siting_vert = 0x55B8,
    range = 0x55B9,
    transfer_characteristics = 0x55BA,
    primaries = 0x55BB,
    max_cll = 0x55BC,
    max_fall = 0x55BD,

    // Audio Track
    audio = 0xE1,
    sampling_frequency = 0xB5,
    output_sampling_frequency = 0x78B5,
    channels = 0x9F,
    bit_depth = 0x6264,

    // Cluster
    cluster = 0x1F43B675,
    timestamp = 0xE7,
    silent_tracks = 0x5854,
    position = 0xA7,
    prev_size = 0xAB,
    simple_block = 0xA3,
    block_group = 0xA0,
    block = 0xA1,
    block_duration = 0x9B,
    reference_block = 0xFB,
    discard_padding = 0x75A2,

    // Cueing Data
    cues = 0x1C53BB6B,
    cue_point = 0xBB,
    cue_time = 0xB3,
    cue_track_positions = 0xB7,
    cue_track = 0xF7,
    cue_cluster_position = 0xF1,
    cue_relative_position = 0xF0,
    cue_duration = 0xB2,
    cue_block_number = 0x5378,

    // Seek Head
    seek_head = 0x114D9B74,
    seek = 0x4DBB,
    seek_id = 0x53AB,
    seek_position = 0x53AC,

    // Tags
    tags = 0x1254C367,
    tag = 0x7373,
    targets = 0x63C0,
    simple_tag = 0x67C8,
    tag_name = 0x45A3,
    tag_string = 0x4487,
    tag_binary = 0x4485,

    // Chapters
    chapters = 0x1043A770,

    // Attachments
    attachments = 0x1941A469,

    // Void element (padding)
    void_element = 0xEC,

    // CRC-32
    crc32 = 0xBF,

    _,

    pub fn isKnown(id: u32) bool {
        return @as(?ElementId, @fromBackingInt(@intCast(id))) != null;
    }
};

// ============================================================================
// Track Types
// ============================================================================

pub const TrackType = enum(u8) {
    video = 1,
    audio = 2,
    complex = 3,
    logo = 16,
    subtitle = 17,
    buttons = 18,
    control = 32,
    metadata = 33,
};

// ============================================================================
// WebM Codec IDs
// ============================================================================

pub const CodecId = struct {
    // Video codecs
    pub const V_VP8 = "V_VP8";
    pub const V_VP9 = "V_VP9";
    pub const V_AV1 = "V_AV1";
    pub const V_MPEG4_ISO_AVC = "V_MPEG4/ISO/AVC";
    pub const V_MPEGH_ISO_HEVC = "V_MPEGH/ISO/HEVC";

    // Audio codecs
    pub const A_VORBIS = "A_VORBIS";
    pub const A_OPUS = "A_OPUS";
    pub const A_AAC = "A_AAC";
    pub const A_FLAC = "A_FLAC";
};

// ============================================================================
// EBML Element
// ============================================================================

pub const Element = struct {
    id: u32,
    size: u64,
    data_offset: u64,
    is_unknown_size: bool,

    pub fn getEndOffset(self: *const Element) u64 {
        if (self.is_unknown_size) {
            return std.math.maxInt(u64);
        }
        return self.data_offset + self.size;
    }
};

// ============================================================================
// Track Info
// ============================================================================

pub const VideoTrackInfo = struct {
    pixel_width: u32,
    pixel_height: u32,
    display_width: ?u32,
    display_height: ?u32,
    frame_rate: ?f64,
    stereo_mode: u8,
    alpha_mode: u8,
};

pub const AudioTrackInfo = struct {
    sampling_frequency: f64,
    output_sampling_frequency: ?f64,
    channels: u8,
    bit_depth: ?u8,
};

pub const TrackInfo = struct {
    track_number: u64,
    track_uid: u64,
    track_type: TrackType,
    codec_id: []const u8,
    codec_private: ?[]const u8,
    codec_delay: u64,
    seek_pre_roll: u64,
    default_duration: ?u64,
    language: ?[]const u8,
    name: ?[]const u8,
    video: ?VideoTrackInfo,
    audio: ?AudioTrackInfo,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *TrackInfo) void {
        if (self.codec_private) |cp| {
            self.allocator.free(cp);
        }
        self.allocator.free(self.codec_id);
        if (self.language) |lang| {
            self.allocator.free(lang);
        }
        if (self.name) |n| {
            self.allocator.free(n);
        }
    }
};

// ============================================================================
// Segment Info
// ============================================================================

pub const SegmentInfo = struct {
    timecode_scale: u64, // nanoseconds per tick (default 1000000 = 1ms)
    duration: ?f64, // duration in timecode scale units
    muxing_app: ?[]const u8,
    writing_app: ?[]const u8,
    title: ?[]const u8,
    date_utc: ?i64,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) SegmentInfo {
        return .{
            .timecode_scale = 1000000, // default 1ms
            .duration = null,
            .muxing_app = null,
            .writing_app = null,
            .title = null,
            .date_utc = null,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *SegmentInfo) void {
        if (self.muxing_app) |s| self.allocator.free(s);
        if (self.writing_app) |s| self.allocator.free(s);
        if (self.title) |s| self.allocator.free(s);
    }

    /// Get duration in seconds
    pub fn getDurationSeconds(self: *const SegmentInfo) ?f64 {
        if (self.duration) |d| {
            return d * @as(f64, @floatFromInt(self.timecode_scale)) / 1_000_000_000.0;
        }
        return null;
    }
};

// ============================================================================
// Cue Point
// ============================================================================

pub const CuePoint = struct {
    time: u64,
    track: u64,
    cluster_position: u64,
    relative_position: ?u64,
    duration: ?u64,
    block_number: ?u64,
};

pub const WebmPacket = struct {
    track_number: u64,
    timestamp_ns: i64,
    duration_ns: ?u64 = null,
    is_keyframe: bool = false,
    invisible: bool = false,
    discardable: bool = false,
    data: []const u8,

    pub fn timestampMs(self: *const WebmPacket) i64 {
        return @divTrunc(self.timestamp_ns, 1_000_000);
    }

    pub fn timestampUs(self: *const WebmPacket) i64 {
        return @divTrunc(self.timestamp_ns, 1_000);
    }
};

// ============================================================================
// WebM Reader
// ============================================================================

pub const WebmReader = struct {
    data: []const u8,
    pos: usize,
    segment_offset: u64,
    segment_end: usize,
    segment_info: SegmentInfo,
    tracks: std.ArrayList(TrackInfo),
    cue_points: std.ArrayList(CuePoint),
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, data: []const u8) !Self {
        var reader = Self{
            .data = data,
            .pos = 0,
            .segment_offset = 0,
            .segment_end = 0,
            .segment_info = SegmentInfo.init(allocator),
            .tracks = .empty,
            .cue_points = .empty,
            .allocator = allocator,
        };
        errdefer reader.deinit();

        try reader.parse();
        return reader;
    }

    pub fn deinit(self: *Self) void {
        self.segment_info.deinit();
        for (self.tracks.items) |*track| {
            track.deinit();
        }
        self.tracks.deinit(self.allocator);
        self.cue_points.deinit(self.allocator);
    }

    fn elementEndBounded(_: *const Self, elem: Element, limit: usize) !usize {
        if (elem.is_unknown_size) return limit;
        if (elem.data_offset > limit) return VideoError.TruncatedData;
        const start: usize = @intCast(elem.data_offset);
        if (elem.size > limit - start) return VideoError.TruncatedData;
        return start + @as(usize, @intCast(elem.size));
    }

    fn parse(self: *Self) !void {
        // Parse EBML header
        const ebml_element = try self.readElement();
        if (ebml_element.id != @backingInt(ElementId.ebml)) {
            return VideoError.InvalidMagicBytes;
        }
        if (ebml_element.is_unknown_size) return VideoError.InvalidHeader;

        // Skip to end of EBML header
        self.pos = try self.elementEndBounded(ebml_element, self.data.len);

        // Parse Segment
        const segment_element = try self.readElement();
        if (segment_element.id != @backingInt(ElementId.segment)) {
            return VideoError.InvalidContainer;
        }

        self.segment_offset = segment_element.data_offset;

        // Parse segment contents
        const segment_end = try self.elementEndBounded(segment_element, self.data.len);
        self.segment_end = segment_end;

        while (self.pos < segment_end) {
            const element = self.readElement() catch break;
            const element_end = self.elementEndBounded(element, segment_end) catch break;

            switch (@as(ElementId, @fromBackingInt(@intCast(element.id)))) {
                .info => try self.parseSegmentInfo(element, element_end),
                .tracks => try self.parseTracks(element, element_end),
                .cues => try self.parseCues(element, element_end),
                else => {
                    self.pos = element_end;
                },
            }
            if (self.pos < element_end) self.pos = element_end;
        }
    }

    fn parseSegmentInfo(self: *Self, _: Element, end: usize) !void {
        while (self.pos < end) {
            const element = try self.readElement();
            const data_end = try self.elementEndBounded(element, end);

            switch (@as(ElementId, @fromBackingInt(@intCast(element.id)))) {
                .timecode_scale => {
                    self.segment_info.timecode_scale = try self.readUint(element.size);
                },
                .duration => {
                    self.segment_info.duration = try self.readFloat(element.size);
                },
                .muxing_app => {
                    const s = try self.readString(element.size);
                    if (self.segment_info.muxing_app) |old| self.allocator.free(old);
                    self.segment_info.muxing_app = s;
                },
                .writing_app => {
                    const s = try self.readString(element.size);
                    if (self.segment_info.writing_app) |old| self.allocator.free(old);
                    self.segment_info.writing_app = s;
                },
                .title => {
                    const s = try self.readString(element.size);
                    if (self.segment_info.title) |old| self.allocator.free(old);
                    self.segment_info.title = s;
                },
                .date_utc => {
                    self.segment_info.date_utc = try self.readInt(element.size);
                },
                else => {
                    self.pos = data_end;
                },
            }
            if (self.pos < data_end) self.pos = data_end;
        }
    }

    fn parseTracks(self: *Self, _: Element, end: usize) !void {
        while (self.pos < end) {
            const element = try self.readElement();
            const elem_end = try self.elementEndBounded(element, end);

            if (@as(ElementId, @fromBackingInt(@intCast(element.id))) == .track_entry) {
                var track = try self.parseTrackEntry(element, elem_end);
                errdefer track.deinit();
                try self.tracks.append(self.allocator, track);
            } else {
                self.pos = elem_end;
            }
            if (self.pos < elem_end) self.pos = elem_end;
        }
    }

    fn parseTrackEntry(self: *Self, _: Element, end: usize) !TrackInfo {
        var track = TrackInfo{
            .track_number = 0,
            .track_uid = 0,
            .track_type = .video,
            .codec_id = &.{},
            .codec_private = null,
            .codec_delay = 0,
            .seek_pre_roll = 0,
            .default_duration = null,
            .language = null,
            .name = null,
            .video = null,
            .audio = null,
            .allocator = self.allocator,
        };
        var codec_id_set = false;
        errdefer {
            if (codec_id_set) self.allocator.free(track.codec_id);
            if (track.codec_private) |cp| self.allocator.free(cp);
            if (track.language) |lang| self.allocator.free(lang);
            if (track.name) |n| self.allocator.free(n);
        }

        while (self.pos < end) {
            const element = try self.readElement();
            const data_end = try self.elementEndBounded(element, end);

            switch (@as(ElementId, @fromBackingInt(@intCast(element.id)))) {
                .track_number => {
                    track.track_number = try self.readUint(element.size);
                },
                .track_uid => {
                    track.track_uid = try self.readUint(element.size);
                },
                .track_type => {
                    const type_val = try self.readUint(element.size);
                    if (type_val > std.math.maxInt(u8)) return VideoError.InvalidHeader;
                    track.track_type = std.enums.fromInt(TrackType, @as(u8, @intCast(type_val))) orelse return VideoError.InvalidHeader;
                },
                .codec_id => {
                    const s = try self.readString(element.size);
                    if (codec_id_set) self.allocator.free(track.codec_id);
                    track.codec_id = s;
                    codec_id_set = true;
                },
                .codec_private => {
                    const b = try self.readBytes(element.size);
                    if (track.codec_private) |old| self.allocator.free(old);
                    track.codec_private = b;
                },
                .codec_delay => {
                    track.codec_delay = try self.readUint(element.size);
                },
                .seek_pre_roll => {
                    track.seek_pre_roll = try self.readUint(element.size);
                },
                .default_duration => {
                    track.default_duration = try self.readUint(element.size);
                },
                .language => {
                    const s = try self.readString(element.size);
                    if (track.language) |old| self.allocator.free(old);
                    track.language = s;
                },
                .name => {
                    const s = try self.readString(element.size);
                    if (track.name) |old| self.allocator.free(old);
                    track.name = s;
                },
                .video => {
                    track.video = try self.parseVideoTrack(element, data_end);
                },
                .audio => {
                    track.audio = try self.parseAudioTrack(element, data_end);
                },
                else => {
                    self.pos = data_end;
                },
            }
            if (self.pos < data_end) self.pos = data_end;
        }

        if (!codec_id_set) {
            track.codec_id = try self.allocator.dupe(u8, "unknown");
        }

        return track;
    }

    fn parseVideoTrack(self: *Self, _: Element, end: usize) !VideoTrackInfo {
        var video = VideoTrackInfo{
            .pixel_width = 0,
            .pixel_height = 0,
            .display_width = null,
            .display_height = null,
            .frame_rate = null,
            .stereo_mode = 0,
            .alpha_mode = 0,
        };

        while (self.pos < end) {
            const element = try self.readElement();
            const data_end = try self.elementEndBounded(element, end);

            switch (@as(ElementId, @fromBackingInt(@intCast(element.id)))) {
                .pixel_width => {
                    const v = try self.readUint(element.size);
                    if (v > std.math.maxInt(u32)) return VideoError.InvalidHeader;
                    video.pixel_width = @intCast(v);
                },
                .pixel_height => {
                    const v = try self.readUint(element.size);
                    if (v > std.math.maxInt(u32)) return VideoError.InvalidHeader;
                    video.pixel_height = @intCast(v);
                },
                .display_width => {
                    const v = try self.readUint(element.size);
                    if (v > std.math.maxInt(u32)) return VideoError.InvalidHeader;
                    video.display_width = @intCast(v);
                },
                .display_height => {
                    const v = try self.readUint(element.size);
                    if (v > std.math.maxInt(u32)) return VideoError.InvalidHeader;
                    video.display_height = @intCast(v);
                },
                .frame_rate => {
                    video.frame_rate = try self.readFloat(element.size);
                },
                .stereo_mode => {
                    const v = try self.readUint(element.size);
                    if (v > std.math.maxInt(u8)) return VideoError.InvalidHeader;
                    video.stereo_mode = @intCast(v);
                },
                .alpha_mode => {
                    const v = try self.readUint(element.size);
                    if (v > std.math.maxInt(u8)) return VideoError.InvalidHeader;
                    video.alpha_mode = @intCast(v);
                },
                else => {
                    self.pos = data_end;
                },
            }
            if (self.pos < data_end) self.pos = data_end;
        }

        return video;
    }

    fn parseAudioTrack(self: *Self, _: Element, end: usize) !AudioTrackInfo {
        var audio = AudioTrackInfo{
            .sampling_frequency = 8000, // Default
            .output_sampling_frequency = null,
            .channels = 1,
            .bit_depth = null,
        };

        while (self.pos < end) {
            const element = try self.readElement();
            const data_end = try self.elementEndBounded(element, end);

            switch (@as(ElementId, @fromBackingInt(@intCast(element.id)))) {
                .sampling_frequency => {
                    audio.sampling_frequency = try self.readFloat(element.size);
                },
                .output_sampling_frequency => {
                    audio.output_sampling_frequency = try self.readFloat(element.size);
                },
                .channels => {
                    const v = try self.readUint(element.size);
                    if (v > std.math.maxInt(u8)) return VideoError.InvalidHeader;
                    audio.channels = @intCast(v);
                },
                .bit_depth => {
                    const v = try self.readUint(element.size);
                    if (v > std.math.maxInt(u8)) return VideoError.InvalidHeader;
                    audio.bit_depth = @intCast(v);
                },
                else => {
                    self.pos = data_end;
                },
            }
            if (self.pos < data_end) self.pos = data_end;
        }

        return audio;
    }

    fn parseCues(self: *Self, _: Element, end: usize) !void {
        while (self.pos < end) {
            const element = try self.readElement();
            const elem_end = try self.elementEndBounded(element, end);

            if (@as(ElementId, @fromBackingInt(@intCast(element.id))) == .cue_point) {
                const cue = try self.parseCuePoint(element, elem_end);
                try self.cue_points.append(self.allocator, cue);
            } else {
                self.pos = elem_end;
            }
            if (self.pos < elem_end) self.pos = elem_end;
        }
    }

    fn parseCuePoint(self: *Self, _: Element, end: usize) !CuePoint {
        var cue = CuePoint{
            .time = 0,
            .track = 0,
            .cluster_position = 0,
            .relative_position = null,
            .duration = null,
            .block_number = null,
        };

        while (self.pos < end) {
            const element = try self.readElement();
            const data_end = try self.elementEndBounded(element, end);

            switch (@as(ElementId, @fromBackingInt(@intCast(element.id)))) {
                .cue_time => {
                    cue.time = try self.readUint(element.size);
                },
                .cue_track_positions => {
                    // Parse nested cue track positions
                    const positions_end = data_end;
                    while (self.pos < positions_end) {
                        const pos_element = try self.readElement();
                        const pos_data_end = try self.elementEndBounded(pos_element, positions_end);

                        switch (@as(ElementId, @fromBackingInt(@intCast(pos_element.id)))) {
                            .cue_track => {
                                cue.track = try self.readUint(pos_element.size);
                            },
                            .cue_cluster_position => {
                                cue.cluster_position = try self.readUint(pos_element.size);
                            },
                            .cue_relative_position => {
                                cue.relative_position = try self.readUint(pos_element.size);
                            },
                            .cue_duration => {
                                cue.duration = try self.readUint(pos_element.size);
                            },
                            .cue_block_number => {
                                cue.block_number = try self.readUint(pos_element.size);
                            },
                            else => {
                                self.pos = pos_data_end;
                            },
                        }
                        if (self.pos < pos_data_end) self.pos = pos_data_end;
                    }
                },
                else => {
                    self.pos = data_end;
                },
            }
            if (self.pos < data_end) self.pos = data_end;
        }

        return cue;
    }

    // EBML reading helpers
    fn readElement(self: *Self) !Element {
        const id = try self.readVint();
        if (id > std.math.maxInt(u32)) return VideoError.InvalidHeader;
        const size_vint = try self.readVintWithUnknown();

        return Element{
            .id = @intCast(id),
            .size = size_vint.value,
            .data_offset = @intCast(self.pos),
            .is_unknown_size = size_vint.is_unknown,
        };
    }

    fn readVint(self: *Self) !u64 {
        if (self.pos >= self.data.len) {
            return VideoError.UnexpectedEof;
        }

        const first_byte = self.data[self.pos];
        if (first_byte == 0) return VideoError.InvalidHeader;
        const length: usize = @as(usize, @clz(first_byte)) + 1;
        if (length > 4) return VideoError.InvalidHeader;

        if (self.pos + length > self.data.len) {
            return VideoError.TruncatedData;
        }

        var value: u64 = first_byte;
        for (1..length) |i| {
            value = (value << 8) | self.data[self.pos + i];
        }

        self.pos += length;
        return value;
    }

    const VintResult = struct {
        value: u64,
        is_unknown: bool,
    };

    fn readVintWithUnknown(self: *Self) !VintResult {
        if (self.pos >= self.data.len) {
            return VideoError.UnexpectedEof;
        }

        const first_byte = self.data[self.pos];
        if (first_byte == 0) return VideoError.InvalidHeader;
        const length: u8 = @as(u8, @clz(first_byte)) + 1;
        if (length > 8) return VideoError.InvalidHeader;

        if (self.pos + length > self.data.len) {
            return VideoError.TruncatedData;
        }

        // Mask for the first byte (removes length indicator bits)
        const mask: u8 = if (length == 8) 0 else @as(u8, 0xFF) >> @intCast(length);
        var value: u64 = first_byte & mask;

        for (1..length) |i| {
            value = (value << 8) | self.data[self.pos + i];
        }

        self.pos += length;

        // Check for unknown size (all bits set after masking)
        const unknown_value: u64 = (@as(u64, 1) << @intCast(7 * @as(u6, @intCast(length)))) - 1;
        const is_unknown = value == unknown_value;

        return .{
            .value = value,
            .is_unknown = is_unknown,
        };
    }

    fn readUint(self: *Self, size: u64) !u64 {
        if (size > 8) return VideoError.InvalidHeader;
        const len: usize = @intCast(size);
        if (self.pos + len > self.data.len) {
            return VideoError.TruncatedData;
        }

        var value: u64 = 0;
        for (0..len) |i| {
            value = (value << 8) | self.data[self.pos + i];
        }

        self.pos += len;
        return value;
    }

    fn readInt(self: *Self, size: u64) !i64 {
        if (size == 0 or size > 8) return VideoError.InvalidHeader;
        const len: usize = @intCast(size);
        if (len > self.data.len - self.pos) {
            return VideoError.TruncatedData;
        }

        // Sign extend via unsigned shifts so negative values never trigger signed shift overflow
        var uval: u64 = @bitCast(@as(i64, @as(i8, @bitCast(self.data[self.pos]))));
        for (1..len) |i| {
            uval = (uval << 8) | self.data[self.pos + i];
        }

        self.pos += len;
        return @bitCast(uval);
    }

    fn readFloat(self: *Self, size: u64) !f64 {
        if (size == 4) {
            if (self.data.len - self.pos < 4) return VideoError.TruncatedData;
            const bytes = self.data[self.pos..][0..4];
            self.pos += 4;
            return @floatCast(@as(f32, @bitCast([4]u8{
                bytes[3],
                bytes[2],
                bytes[1],
                bytes[0],
            })));
        } else if (size == 8) {
            if (self.data.len - self.pos < 8) return VideoError.TruncatedData;
            const bytes = self.data[self.pos..][0..8];
            self.pos += 8;
            return @as(f64, @bitCast([8]u8{
                bytes[7],
                bytes[6],
                bytes[5],
                bytes[4],
                bytes[3],
                bytes[2],
                bytes[1],
                bytes[0],
            }));
        }
        return VideoError.InvalidHeader;
    }

    fn readString(self: *Self, size: u64) ![]u8 {
        if (size > self.data.len - self.pos) {
            return VideoError.TruncatedData;
        }
        const len: usize = @intCast(size);

        const str = try self.allocator.alloc(u8, len);
        @memcpy(str, self.data[self.pos..][0..len]);
        self.pos += len;
        return str;
    }

    fn readBytes(self: *Self, size: u64) ![]u8 {
        return self.readString(size);
    }

    // Public API
    pub fn getVideoTrack(self: *const Self) ?*const TrackInfo {
        for (self.tracks.items) |*track| {
            if (track.track_type == .video) {
                return track;
            }
        }
        return null;
    }

    pub fn getAudioTrack(self: *const Self) ?*const TrackInfo {
        for (self.tracks.items) |*track| {
            if (track.track_type == .audio) {
                return track;
            }
        }
        return null;
    }

    pub fn getDuration(self: *const Self) ?f64 {
        return self.segment_info.getDurationSeconds();
    }

    pub fn getTimecodeScale(self: *const Self) u64 {
        return self.segment_info.timecode_scale;
    }

    /// Demux all SimpleBlock and BlockGroup media frames across all Clusters.
    /// Returned packet payloads borrow slices directly from `self.data`.
    pub fn readPackets(self: *const Self, allocator: std.mem.Allocator) !std.ArrayList(WebmPacket) {
        var packets: std.ArrayList(WebmPacket) = .empty;
        errdefer packets.deinit(allocator);

        if (self.segment_offset >= self.segment_end or self.segment_end > self.data.len) {
            return packets;
        }

        var cursor = Self{
            .data = self.data,
            .pos = @intCast(self.segment_offset),
            .segment_offset = self.segment_offset,
            .segment_end = self.segment_end,
            .segment_info = SegmentInfo.init(allocator),
            .tracks = .empty,
            .cue_points = .empty,
            .allocator = allocator,
        };
        cursor.segment_info.timecode_scale = self.segment_info.timecode_scale;

        while (cursor.pos < self.segment_end) {
            const elem = cursor.readElement() catch break;
            const elem_end = cursor.elementEndBounded(elem, self.segment_end) catch break;

            if (elem.id == @backingInt(ElementId.cluster)) {
                try cursor.parseClusterPackets(elem_end, allocator, &packets);
            }
            cursor.pos = elem_end;
        }

        return packets;
    }

    fn parseClusterPackets(
        self: *Self,
        cluster_end: usize,
        allocator: std.mem.Allocator,
        packets: *std.ArrayList(WebmPacket),
    ) !void {
        var cluster_timecode: u64 = 0;

        while (self.pos < cluster_end) {
            const elem = self.readElement() catch break;
            const elem_end = self.elementEndBounded(elem, cluster_end) catch break;

            switch (@as(ElementId, @fromBackingInt(@intCast(elem.id)))) {
                .timestamp => {
                    cluster_timecode = self.readUint(elem.size) catch break;
                },
                .simple_block => {
                    const block_start: usize = @intCast(elem.data_offset);
                    if (block_start <= elem_end and elem_end <= self.data.len) {
                        try self.parseBlockData(
                            self.data[block_start..elem_end],
                            cluster_timecode,
                            true,
                            null,
                            false,
                            allocator,
                            packets,
                        );
                    }
                },
                .block_group => {
                    try self.parseBlockGroup(elem_end, cluster_timecode, allocator, packets);
                },
                else => {},
            }
            self.pos = elem_end;
        }
    }

    fn parseBlockGroup(
        self: *Self,
        group_end: usize,
        cluster_timecode: u64,
        allocator: std.mem.Allocator,
        packets: *std.ArrayList(WebmPacket),
    ) !void {
        var block_slice: ?[]const u8 = null;
        var block_duration: ?u64 = null;
        var has_reference = false;

        while (self.pos < group_end) {
            const elem = self.readElement() catch break;
            const elem_end = self.elementEndBounded(elem, group_end) catch break;

            switch (@as(ElementId, @fromBackingInt(@intCast(elem.id)))) {
                .block => {
                    const start: usize = @intCast(elem.data_offset);
                    if (start <= elem_end and elem_end <= self.data.len) {
                        block_slice = self.data[start..elem_end];
                    }
                },
                .block_duration => {
                    block_duration = self.readUint(elem.size) catch null;
                },
                .reference_block => {
                    has_reference = true;
                },
                else => {},
            }
            self.pos = elem_end;
        }

        if (block_slice) |slice| {
            const dur_ns: ?u64 = if (block_duration) |d|
                @intCast(@min(@as(u128, d) * self.segment_info.timecode_scale, std.math.maxInt(u64)))
            else
                null;
            try self.parseBlockData(
                slice,
                cluster_timecode,
                false,
                dur_ns,
                !has_reference,
                allocator,
                packets,
            );
        }
    }

    fn parseBlockData(
        self: *const Self,
        block: []const u8,
        cluster_timecode: u64,
        is_simple_block: bool,
        duration_ns: ?u64,
        group_keyframe: bool,
        allocator: std.mem.Allocator,
        packets: *std.ArrayList(WebmPacket),
    ) !void {
        if (block.len < 4) return;
        const first_byte = block[0];
        if (first_byte == 0) return;
        const track_len: u8 = @as(u8, @clz(first_byte)) + 1;
        if (track_len > 8 or @as(usize, track_len) + 3 > block.len) return;

        const mask: u8 = if (track_len == 8) 0 else @as(u8, 0xFF) >> @intCast(track_len);
        var track_num: u64 = first_byte & mask;
        for (1..track_len) |i| {
            track_num = (track_num << 8) | block[i];
        }

        var pos: usize = track_len;
        const rel_ts = std.mem.readInt(i16, block[pos..][0..2], .big);
        pos += 2;
        const flags = block[pos];
        pos += 1;

        const is_keyframe = if (is_simple_block) (flags & 0x80) != 0 else group_keyframe;
        const invisible = (flags & 0x08) != 0;
        const discardable = is_simple_block and (flags & 0x01) != 0;
        const lacing: u2 = @truncate((flags >> 1) & 0x03);

        const ts_ticks: i128 = @as(i128, cluster_timecode) + @as(i128, rel_ts);
        const ts_ns_i128: i128 = ts_ticks * @as(i128, self.segment_info.timecode_scale);
        const ts_ns: i64 = @intCast(std.math.clamp(ts_ns_i128, std.math.minInt(i64), std.math.maxInt(i64)));

        if (lacing == 0) {
            try packets.append(allocator, .{
                .track_number = track_num,
                .timestamp_ns = ts_ns,
                .duration_ns = duration_ns,
                .is_keyframe = is_keyframe,
                .invisible = invisible,
                .discardable = discardable,
                .data = block[pos..],
            });
            return;
        }

        // Laced frames (Xiph=1, Fixed=2, EBML=3)
        if (pos >= block.len) return;
        const num_frames: usize = @as(usize, block[pos]) + 1;
        pos += 1;

        if (lacing == 2) {
            // Fixed-size lacing
            const rem = block.len - pos;
            if (rem % num_frames != 0) return;
            const frame_len = rem / num_frames;
            for (0..num_frames) |fi| {
                const start = pos + fi * frame_len;
                try packets.append(allocator, .{
                    .track_number = track_num,
                    .timestamp_ns = ts_ns,
                    .duration_ns = duration_ns,
                    .is_keyframe = is_keyframe and fi == 0,
                    .invisible = invisible,
                    .discardable = discardable,
                    .data = block[start .. start + frame_len],
                });
            }
            return;
        }

        var sizes: [256]usize = undefined;
        var sum_sizes: usize = 0;

        if (lacing == 1) {
            // Xiph lacing
            for (0..num_frames - 1) |fi| {
                var fsize: usize = 0;
                while (true) {
                    if (pos >= block.len) return;
                    const b = block[pos];
                    pos += 1;
                    fsize = std.math.add(usize, fsize, b) catch return;
                    if (b < 0xFF) break;
                }
                sizes[fi] = fsize;
                sum_sizes = std.math.add(usize, sum_sizes, fsize) catch return;
            }
        } else {
            // EBML lacing
            if (pos >= block.len) return;
            const first_vint = decodeDataVint(block[pos..]) orelse return;
            pos += first_vint.len;
            if (first_vint.value > block.len) return;
            var prev_size: i64 = @intCast(first_vint.value);
            sizes[0] = @intCast(first_vint.value);
            sum_sizes = sizes[0];

            for (1..num_frames - 1) |fi| {
                if (pos >= block.len) return;
                const dv = decodeDataVint(block[pos..]) orelse return;
                pos += dv.len;
                const bias: i64 = (@as(i64, 1) << @intCast(7 * @as(u6, @intCast(dv.len)) - 1)) - 1;
                const signed_delta: i64 = @as(i64, @intCast(@min(dv.value, std.math.maxInt(i64)))) - bias;
                const next_size = std.math.add(i64, prev_size, signed_delta) catch return;
                if (next_size < 0) return;
                prev_size = next_size;
                const u_size: usize = std.math.cast(usize, next_size) orelse return;
                sizes[fi] = u_size;
                sum_sizes = std.math.add(usize, sum_sizes, u_size) catch return;
            }
        }

        const rem_after_hdr = block.len - pos;
        if (sum_sizes > rem_after_hdr) return;
        sizes[num_frames - 1] = rem_after_hdr - sum_sizes;

        var data_pos = pos;
        for (0..num_frames) |fi| {
            const flen = sizes[fi];
            if (flen > block.len - data_pos) return;
            try packets.append(allocator, .{
                .track_number = track_num,
                .timestamp_ns = ts_ns,
                .duration_ns = duration_ns,
                .is_keyframe = is_keyframe and fi == 0,
                .invisible = invisible,
                .discardable = discardable,
                .data = block[data_pos .. data_pos + flen],
            });
            data_pos += flen;
        }
    }

    fn decodeDataVint(buf: []const u8) ?struct { value: u64, len: usize } {
        if (buf.len == 0 or buf[0] == 0) return null;
        const length: u8 = @as(u8, @clz(buf[0])) + 1;
        if (length > 8 or length > buf.len) return null;
        const mask: u8 = if (length == 8) 0 else @as(u8, 0xFF) >> @intCast(length);
        var val: u64 = buf[0] & mask;
        for (1..length) |i| {
            val = (val << 8) | buf[i];
        }
        return .{ .value = val, .len = length };
    }
};

// ============================================================================
// WebM Detection
// ============================================================================

pub fn isWebm(data: []const u8) bool {
    // Check for EBML header
    if (data.len < 4) return false;
    return data[0] == 0x1A and data[1] == 0x45 and data[2] == 0xDF and data[3] == 0xA3;
}

pub fn isMatroska(data: []const u8) bool {
    return isWebm(data); // Same container format
}

// ============================================================================
// Tests
// ============================================================================

test "ElementId values" {
    try std.testing.expectEqual(@as(u32, 0x1A45DFA3), @backingInt(ElementId.ebml));
    try std.testing.expectEqual(@as(u32, 0x18538067), @backingInt(ElementId.segment));
    try std.testing.expectEqual(@as(u32, 0x1654AE6B), @backingInt(ElementId.tracks));
}

test "TrackType values" {
    try std.testing.expectEqual(@as(u8, 1), @backingInt(TrackType.video));
    try std.testing.expectEqual(@as(u8, 2), @backingInt(TrackType.audio));
    try std.testing.expectEqual(@as(u8, 17), @backingInt(TrackType.subtitle));
}

test "isWebm detection" {
    const webm_header = [_]u8{ 0x1A, 0x45, 0xDF, 0xA3, 0x00, 0x00 };
    try std.testing.expect(isWebm(&webm_header));

    const not_webm = [_]u8{ 0x00, 0x00, 0x00, 0x00 };
    try std.testing.expect(!isWebm(&not_webm));
}

test "SegmentInfo initialization" {
    const allocator = std.testing.allocator;
    var info = SegmentInfo.init(allocator);
    defer info.deinit();

    try std.testing.expectEqual(@as(u64, 1000000), info.timecode_scale);
    try std.testing.expect(info.duration == null);
}

test "CodecId constants" {
    try std.testing.expectEqualStrings("V_VP9", CodecId.V_VP9);
    try std.testing.expectEqualStrings("A_OPUS", CodecId.A_OPUS);
}

test "WebmReader demuxes SimpleBlock packets and laced blocks cleanly" {
    const allocator = std.testing.allocator;
    const mux_mod = @import("webm_muxer.zig");

    var muxer = mux_mod.WebmMuxer.init(allocator, .webm);
    defer muxer.deinit();

    const v_track = try muxer.addVideoTrack(.{
        .codec_id = CodecId.V_VP9,
        .width = 640,
        .height = 360,
    });
    const a_track = try muxer.addAudioTrack(.{
        .codec_id = CodecId.A_OPUS,
        .sample_rate = 48_000,
        .channels = 2,
    });

    const v0 = [_]u8{ 0x82, 0x49, 0x83, 0x42, 0x00, 0x11 };
    const a0 = [_]u8{ 0xF8, 0xFF, 0xFE, 0x01 };
    const v1 = [_]u8{ 0x86, 0x00, 0x22, 0x33 };
    try muxer.writePacket(v_track, 0, &v0, true);
    try muxer.writePacket(a_track, 20, &a0, true);
    try muxer.writePacket(v_track, 33, &v1, false);

    const bytes = try muxer.finalize();
    defer allocator.free(bytes);

    var reader = try WebmReader.init(allocator, bytes);
    defer reader.deinit();

    var packets = try reader.readPackets(allocator);
    defer packets.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 3), packets.items.len);
    try std.testing.expectEqual(v_track, packets.items[0].track_number);
    try std.testing.expectEqual(@as(i64, 0), packets.items[0].timestampMs());
    try std.testing.expect(packets.items[0].is_keyframe);
    try std.testing.expectEqualSlices(u8, &v0, packets.items[0].data);

    try std.testing.expectEqual(a_track, packets.items[1].track_number);
    try std.testing.expectEqual(@as(i64, 20), packets.items[1].timestampMs());
    try std.testing.expectEqualSlices(u8, &a0, packets.items[1].data);

    try std.testing.expectEqual(v_track, packets.items[2].track_number);
    try std.testing.expectEqual(@as(i64, 33), packets.items[2].timestampMs());
    try std.testing.expect(!packets.items[2].is_keyframe);
    try std.testing.expectEqualSlices(u8, &v1, packets.items[2].data);

    // Verify Xiph lacing splits frames accurately
    var laced_pkts: std.ArrayList(WebmPacket) = .empty;
    defer laced_pkts.deinit(allocator);
    // Track 1 (0x81), rel_ts=10 (0x000A), flags=0x82 (keyframe + Xiph lacing), num_frames-1=1 (2 frames), size0=2, data="AB"+"CDE"
    const xiph_block = [_]u8{ 0x81, 0x00, 0x0A, 0x82, 0x01, 0x02, 'A', 'B', 'C', 'D', 'E' };
    try reader.parseBlockData(&xiph_block, 100, true, null, false, allocator, &laced_pkts);
    try std.testing.expectEqual(@as(usize, 2), laced_pkts.items.len);
    try std.testing.expectEqual(@as(i64, 110), laced_pkts.items[0].timestampMs());
    try std.testing.expectEqualStrings("AB", laced_pkts.items[0].data);
    try std.testing.expectEqualStrings("CDE", laced_pkts.items[1].data);
}
