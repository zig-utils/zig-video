// Home Video Library - Container Remuxing
// Move streams between containers without re-encoding

const std = @import("std");
const Allocator = std.mem.Allocator;
const types = @import("types.zig");
const nal_convert = @import("nal_convert.zig");
const source_mod = @import("../io/source.zig");
const probe_mod = @import("../util/probe.zig");
const mp4 = @import("../containers/mp4.zig");
const mp4_muxer = @import("../containers/mp4_muxer.zig");
const webm = @import("../containers/webm.zig");
const webm_muxer = @import("../containers/webm_muxer.zig");
const mpegts = @import("../containers/mpegts.zig");
const flv = @import("../containers/flv.zig");
const avi = @import("../containers/avi.zig");
const ogg = @import("../containers/ogg.zig");
const h264 = @import("../codecs/video/h264.zig");
const hevc = @import("../codecs/video/hevc.zig");
const aac = @import("../codecs/audio/aac.zig");

// ============================================================================
// Stream Types
// ============================================================================

pub const StreamType = enum {
    video,
    audio,
    subtitle,
    data,
};

pub const VideoCodec = enum {
    h264,
    h265,
    h266,
    vp8,
    vp9,
    av1,
    mjpeg,
    unknown,
};

pub const AudioCodec = enum {
    aac,
    mp3,
    opus,
    vorbis,
    flac,
    pcm,
    ac3,
    eac3,
    dts,
    unknown,
};

pub const SubtitleCodec = enum {
    srt,
    vtt,
    ass,
    ttml,
    dvd_sub,
    dvb_sub,
    unknown,
};

// ============================================================================
// Stream Metadata
// ============================================================================

/// Represents a demuxed stream
pub const Stream = struct {
    id: u32,
    stream_type: StreamType,
    codec_data: []const u8 = &.{}, // Codec-specific config (avcC, etc.)
    language: ?[3]u8 = null, // ISO 639-2 language code
    title: ?[]const u8 = null,
    default: bool = false,
    forced: bool = false,

    // Video-specific
    video: ?VideoInfo = null,

    // Audio-specific
    audio: ?AudioInfo = null,

    // Subtitle-specific
    subtitle: ?SubtitleInfo = null,

    pub const VideoInfo = struct {
        codec: VideoCodec = .unknown,
        width: u32 = 0,
        height: u32 = 0,
        frame_rate_num: u32 = 0,
        frame_rate_den: u32 = 1,
        bit_depth: u8 = 8,
        color_primaries: u8 = 2, // Unspecified
        transfer_characteristics: u8 = 2,
        matrix_coefficients: u8 = 2,
    };

    pub const AudioInfo = struct {
        codec: AudioCodec = .unknown,
        sample_rate: u32 = 0,
        channels: u8 = 0,
        bit_depth: u8 = 0,
    };

    pub const SubtitleInfo = struct {
        codec: SubtitleCodec = .unknown,
        is_text: bool = true,
    };
};

/// Represents a packet/sample from a stream
pub const Packet = struct {
    stream_id: u32,
    pts: i64 = 0, // Presentation timestamp (in timebase units)
    dts: i64 = 0, // Decode timestamp
    duration: u64 = 0,
    data: []const u8,
    is_keyframe: bool = false,
    is_end_of_stream: bool = false,
};

// ============================================================================
// Container Types
// ============================================================================

pub const ContainerFormat = enum {
    mp4,
    webm,
    mkv,
    ogg,
    avi,
    ts,
    flv,

    /// Get file extension for this container
    pub fn extension(self: ContainerFormat) []const u8 {
        return switch (self) {
            .mp4 => "mp4",
            .webm => "webm",
            .mkv => "mkv",
            .ogg => "ogg",
            .avi => "avi",
            .ts => "ts",
            .flv => "flv",
        };
    }

    /// Check if container supports a video codec
    pub fn supportsVideoCodec(self: ContainerFormat, codec: VideoCodec) bool {
        return switch (self) {
            .mp4 => switch (codec) {
                .h264, .h265, .h266, .av1 => true,
                else => false,
            },
            .webm => switch (codec) {
                .vp8, .vp9, .av1 => true,
                else => false,
            },
            .mkv => true, // MKV supports everything
            .ogg => switch (codec) {
                .vp8 => true, // Theora technically, but rare
                else => false,
            },
            .avi => switch (codec) {
                .h264 => true, // Limited support
                else => false,
            },
            .ts => switch (codec) {
                .h264, .h265 => true,
                else => false,
            },
            .flv => switch (codec) {
                .h264 => true,
                else => false,
            },
        };
    }

    /// Check if container supports an audio codec
    pub fn supportsAudioCodec(self: ContainerFormat, codec: AudioCodec) bool {
        return switch (self) {
            .mp4 => switch (codec) {
                .aac, .mp3, .ac3, .eac3, .flac, .opus => true,
                else => false,
            },
            .webm => switch (codec) {
                .opus, .vorbis => true,
                else => false,
            },
            .mkv => true, // MKV supports everything
            .ogg => switch (codec) {
                .vorbis, .opus, .flac => true,
                else => false,
            },
            .avi => switch (codec) {
                .mp3, .pcm, .ac3 => true,
                else => false,
            },
            .ts => switch (codec) {
                .aac, .ac3, .mp3 => true,
                else => false,
            },
            .flv => switch (codec) {
                .aac, .mp3 => true,
                else => false,
            },
        };
    }
};

// ============================================================================
// Remuxer
// ============================================================================

/// Container-agnostic remuxing context
pub const RemuxContext = struct {
    allocator: Allocator,
    streams: std.ArrayListUnmanaged(Stream) = .empty,
    global_timebase_num: u32 = 1,
    global_timebase_den: u32 = 90000,

    // Container metadata
    title: ?[]const u8 = null,
    artist: ?[]const u8 = null,
    album: ?[]const u8 = null,
    date: ?[]const u8 = null,
    comment: ?[]const u8 = null,

    // Duration in global timebase units
    duration: u64 = 0,

    pub fn init(allocator: Allocator) RemuxContext {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *RemuxContext) void {
        self.streams.deinit(self.allocator);
    }

    /// Add a stream to the context
    pub fn addStream(self: *RemuxContext, stream: Stream) !u32 {
        const id: u32 = @intCast(self.streams.items.len);
        var new_stream = stream;
        new_stream.id = id;
        try self.streams.append(self.allocator, new_stream);
        return id;
    }

    /// Get a stream by ID
    pub fn getStream(self: *const RemuxContext, id: u32) ?*const Stream {
        if (id >= self.streams.items.len) return null;
        return &self.streams.items[id];
    }

    /// Check if all streams can be remuxed to target container
    pub fn canRemuxTo(self: *const RemuxContext, target: ContainerFormat) bool {
        for (self.streams.items) |stream| {
            switch (stream.stream_type) {
                .video => {
                    if (stream.video) |v| {
                        if (!target.supportsVideoCodec(v.codec)) return false;
                    }
                },
                .audio => {
                    if (stream.audio) |a| {
                        if (!target.supportsAudioCodec(a.codec)) return false;
                    }
                },
                else => {},
            }
        }
        return true;
    }

    /// Get streams that need transcoding for target container
    pub fn getIncompatibleStreams(
        self: *const RemuxContext,
        target: ContainerFormat,
        allocator: Allocator,
    ) !std.ArrayListUnmanaged(u32) {
        var incompatible: std.ArrayListUnmanaged(u32) = .empty;
        errdefer incompatible.deinit(allocator);

        for (self.streams.items) |stream| {
            var is_incompatible = false;

            switch (stream.stream_type) {
                .video => {
                    if (stream.video) |v| {
                        if (!target.supportsVideoCodec(v.codec)) {
                            is_incompatible = true;
                        }
                    }
                },
                .audio => {
                    if (stream.audio) |a| {
                        if (!target.supportsAudioCodec(a.codec)) {
                            is_incompatible = true;
                        }
                    }
                },
                else => {},
            }

            if (is_incompatible) {
                try incompatible.append(allocator, stream.id);
            }
        }

        return incompatible;
    }
};

// ============================================================================
// Timestamp Conversion
// ============================================================================

/// Convert timestamp between timebases
pub fn convertTimestamp(
    ts: i64,
    src_num: u32,
    src_den: u32,
    dst_num: u32,
    dst_den: u32,
) i64 {
    // ts * src_num / src_den * dst_den / dst_num
    // = ts * src_num * dst_den / (src_den * dst_num)
    if (src_den == 0 or dst_num == 0) return 0;
    const numerator = @as(i128, ts) * src_num * dst_den;
    const denominator: i128 = @as(i128, src_den) * dst_num;
    const half = @divTrunc(denominator, 2);
    const rounded = if (numerator >= 0)
        @divTrunc(numerator + half, denominator)
    else
        @divTrunc(numerator - half, denominator);
    return @intCast(std.math.clamp(rounded, std.math.minInt(i64), std.math.maxInt(i64)));
}

/// Common timebase conversions
pub const Timebase = struct {
    pub const mpeg_ts = .{ .num = 1, .den = 90000 }; // MPEG-TS (90kHz)
    pub const mp4 = .{ .num = 1, .den = 1000 }; // MP4 (milliseconds)
    pub const webm = .{ .num = 1, .den = 1000000 }; // WebM (microseconds)
    pub const flac = .{ .num = 1, .den = 44100 }; // FLAC (sample rate)
};

// ============================================================================
// Codec String Helpers
// ============================================================================

/// Get codec string for MP4 (codecs parameter)
pub fn getMP4CodecString(stream: *const Stream) ?[]const u8 {
    switch (stream.stream_type) {
        .video => {
            if (stream.video) |v| {
                return switch (v.codec) {
                    .h264 => "avc1.640028", // High profile, level 4.0
                    .h265 => "hev1.1.6.L93.B0",
                    .h266 => "vvc1.1.L93.CQA",
                    .av1 => "av01.0.04M.08",
                    else => null,
                };
            }
        },
        .audio => {
            if (stream.audio) |a| {
                return switch (a.codec) {
                    .aac => "mp4a.40.2",
                    .mp3 => "mp4a.40.34",
                    .opus => "Opus",
                    .flac => "fLaC",
                    .ac3 => "ac-3",
                    .eac3 => "ec-3",
                    else => null,
                };
            }
        },
        else => {},
    }
    return null;
}

/// Get codec string for WebM
pub fn getWebMCodecString(stream: *const Stream) ?[]const u8 {
    switch (stream.stream_type) {
        .video => {
            if (stream.video) |v| {
                return switch (v.codec) {
                    .vp8 => "V_VP8",
                    .vp9 => "V_VP9",
                    .av1 => "V_AV1",
                    else => null,
                };
            }
        },
        .audio => {
            if (stream.audio) |a| {
                return switch (a.codec) {
                    .opus => "A_OPUS",
                    .vorbis => "A_VORBIS",
                    else => null,
                };
            }
        },
        else => {},
    }
    return null;
}

// ============================================================================
// Stream Selection
// ============================================================================

/// Options for selecting streams during remux
pub const StreamSelection = struct {
    video: SelectionMode = .all,
    audio: SelectionMode = .all,
    subtitle: SelectionMode = .all,

    // Specific stream IDs to include (when mode is .specific)
    specific_ids: []const u32 = &.{},

    // Language filter (ISO 639-2 codes)
    preferred_languages: []const [3]u8 = &.{},

    pub const SelectionMode = enum {
        all, // Include all streams of this type
        none, // Exclude all streams of this type
        first, // Only first stream of this type
        default_only, // Only default-flagged streams
        specific, // Specific IDs from specific_ids
    };
};

/// Filter streams based on selection criteria
pub fn selectStreams(
    ctx: *const RemuxContext,
    selection: StreamSelection,
    allocator: Allocator,
) !std.ArrayListUnmanaged(u32) {
    var selected: std.ArrayListUnmanaged(u32) = .empty;
    errdefer selected.deinit(allocator);

    var first_video = true;
    var first_audio = true;
    var first_subtitle = true;

    for (ctx.streams.items) |stream| {
        var include = false;

        switch (stream.stream_type) {
            .video => {
                include = switch (selection.video) {
                    .all => true,
                    .none => false,
                    .first => blk: {
                        if (first_video) {
                            first_video = false;
                            break :blk true;
                        }
                        break :blk false;
                    },
                    .default_only => stream.default,
                    .specific => isInList(stream.id, selection.specific_ids),
                };
            },
            .audio => {
                include = switch (selection.audio) {
                    .all => true,
                    .none => false,
                    .first => blk: {
                        if (first_audio) {
                            first_audio = false;
                            break :blk true;
                        }
                        break :blk false;
                    },
                    .default_only => stream.default,
                    .specific => isInList(stream.id, selection.specific_ids),
                };
            },
            .subtitle => {
                include = switch (selection.subtitle) {
                    .all => true,
                    .none => false,
                    .first => blk: {
                        if (first_subtitle) {
                            first_subtitle = false;
                            break :blk true;
                        }
                        break :blk false;
                    },
                    .default_only => stream.default,
                    .specific => isInList(stream.id, selection.specific_ids),
                };
            },
            .data => include = false, // Skip data streams by default
        }

        // Apply language filter
        if (include and selection.preferred_languages.len > 0) {
            if (stream.language) |lang| {
                var lang_match = false;
                for (selection.preferred_languages) |pref| {
                    if (std.mem.eql(u8, &lang, &pref)) {
                        lang_match = true;
                        break;
                    }
                }
                include = lang_match;
            }
        }

        if (include) {
            try selected.append(allocator, stream.id);
        }
    }

    return selected;
}

fn isInList(id: u32, list: []const u32) bool {
    for (list) |item| {
        if (item == id) return true;
    }
    return false;
}

// ============================================================================
// End-to-End Pure-Zig Container Remuxer
// ============================================================================

pub const RemuxOptions = struct {
    selection: StreamSelection = .{},
};

pub fn containerFromExtension(path: []const u8) ?ContainerFormat {
    const ext = std.fs.path.extension(path);
    var lower_buf: [16]u8 = undefined;
    if (ext.len == 0 or ext.len > lower_buf.len) return null;
    for (ext, 0..) |c, i| lower_buf[i] = std.ascii.toLower(c);
    const lower = lower_buf[0..ext.len];

    if (std.mem.eql(u8, lower, ".mp4") or std.mem.eql(u8, lower, ".m4v") or std.mem.eql(u8, lower, ".mov")) return .mp4;
    if (std.mem.eql(u8, lower, ".webm")) return .webm;
    if (std.mem.eql(u8, lower, ".mkv") or std.mem.eql(u8, lower, ".mka")) return .mkv;
    if (std.mem.eql(u8, lower, ".ts") or std.mem.eql(u8, lower, ".m2ts") or std.mem.eql(u8, lower, ".mts")) return .ts;
    if (std.mem.eql(u8, lower, ".flv")) return .flv;
    if (std.mem.eql(u8, lower, ".avi")) return .avi;
    if (std.mem.eql(u8, lower, ".ogg") or std.mem.eql(u8, lower, ".ogv")) return .ogg;
    return null;
}

const NalWireFormat = enum {
    raw,
    length_prefixed,
    annex_b,
};

const DemuxedTrack = struct {
    stream_type: StreamType,
    video_codec: VideoCodec = .unknown,
    audio_codec: AudioCodec = .unknown,
    width: u32 = 0,
    height: u32 = 0,
    fps_num: u32 = 30,
    fps_den: u32 = 1,
    timescale: u32 = 90_000,
    sample_rate: u32 = 48_000,
    channels: u8 = 2,
    bits_per_sample: u16 = 16,
    codec_config: ?[]u8 = null,
    nal_format: NalWireFormat = .raw,
    aac_adts: bool = false,

    fn deinit(self: *DemuxedTrack, allocator: Allocator) void {
        if (self.codec_config) |cfg| allocator.free(cfg);
    }
};

const DemuxedPacket = struct {
    track_index: usize,
    pts_us: i64,
    dts_us: i64,
    duration_us: u64,
    is_keyframe: bool,
    data: []u8,

    fn deinit(self: *DemuxedPacket, allocator: Allocator) void {
        allocator.free(self.data);
    }
};

const DemuxedMedia = struct {
    tracks: std.ArrayList(DemuxedTrack) = .empty,
    packets: std.ArrayList(DemuxedPacket) = .empty,

    fn deinit(self: *DemuxedMedia, allocator: Allocator) void {
        for (self.tracks.items) |*t| t.deinit(allocator);
        self.tracks.deinit(allocator);
        for (self.packets.items) |*p| p.deinit(allocator);
        self.packets.deinit(allocator);
    }
};

const MAX_REMUX_PACKETS: usize = 250_000;
const MAX_SAMPLE_BYTES: usize = 32 * 1024 * 1024;

/// Remux media bytes from any supported container (MP4/MOV, WebM/MKV, MPEG-TS, FLV, AVI)
/// into `target` in pure Zig, adapting H.264/HEVC NAL framing (AVCC/HVCC <-> Annex-B)
/// and AAC framing (raw <-> ADTS) automatically.
pub fn remuxMemory(
    allocator: Allocator,
    input: []const u8,
    target: ContainerFormat,
    options: RemuxOptions,
) ![]u8 {
    if (input.len == 0) return error.InvalidFormat;
    const detected = probe_mod.detectFormat(input);

    var media = switch (detected) {
        .mp4, .mov => try demuxMp4(allocator, input),
        .webm, .matroska => try demuxWebm(allocator, input),
        .mpegts => try demuxMpegTs(allocator, input),
        .flv => try demuxFlv(allocator, input),
        .avi => try demuxAvi(allocator, input),
        .ogg => try demuxOgg(allocator, input),
        else => return error.UnsupportedFormat,
    };
    defer media.deinit(allocator);

    // Filter tracks according to stream selection
    var keep = try allocator.alloc(bool, media.tracks.items.len);
    defer allocator.free(keep);
    @memset(keep, false);

    var ctx = RemuxContext.init(allocator);
    defer ctx.deinit();
    for (media.tracks.items) |t| {
        _ = try ctx.addStream(.{
            .id = 0,
            .stream_type = t.stream_type,
            .default = true,
            .video = if (t.stream_type == .video) .{ .codec = t.video_codec, .width = t.width, .height = t.height } else null,
            .audio = if (t.stream_type == .audio) .{ .codec = t.audio_codec, .sample_rate = t.sample_rate, .channels = t.channels } else null,
        });
    }
    var selected_ids = try selectStreams(&ctx, options.selection, allocator);
    defer selected_ids.deinit(allocator);
    for (selected_ids.items) |sid| {
        if (sid < keep.len) keep[sid] = true;
    }

    var any_kept = false;
    for (keep) |k| {
        if (k) {
            any_kept = true;
            break;
        }
    }
    if (!any_kept) return error.NoStreams;

    return switch (target) {
        .mp4 => try muxMp4(allocator, &media, keep),
        .ts => try muxMpegTs(allocator, &media, keep),
        .flv => try muxFlv(allocator, &media, keep),
        .webm => try muxWebm(allocator, &media, keep, .webm),
        .mkv => try muxWebm(allocator, &media, keep, .matroska),
        .avi => try muxAvi(allocator, &media, keep),
        .ogg => try muxOgg(allocator, &media, keep),
    };
}

/// Read an input media file, remux into the target container format (inferred from
/// `output_path` extension unless `target_override` is provided), and write output.
pub fn remuxFileWithIo(
    allocator: Allocator,
    io: std.Io,
    input_path: []const u8,
    output_path: []const u8,
    target_override: ?ContainerFormat,
    options: RemuxOptions,
) !void {
    const target = target_override orelse containerFromExtension(output_path) orelse return error.UnsupportedFormat;
    const input = try std.Io.Dir.cwd().readFileAlloc(io, input_path, allocator, .limited(256 * 1024 * 1024));
    defer allocator.free(input);

    const output = try remuxMemory(allocator, input, target, options);
    defer allocator.free(output);

    const out_file = try std.Io.Dir.cwd().createFile(io, output_path, .{});
    defer out_file.close(io);
    try out_file.writePositionalAll(io, output, 0);
}

fn mapTypesVideoCodec(c: types.VideoCodec) VideoCodec {
    return switch (c) {
        .h264 => .h264,
        .hevc => .h265,
        .vp8 => .vp8,
        .vp9 => .vp9,
        .av1 => .av1,
        .mjpeg => .mjpeg,
        else => .unknown,
    };
}

fn mapToTypesVideoCodec(c: VideoCodec) types.VideoCodec {
    return switch (c) {
        .h264 => .h264,
        .h265 => .hevc,
        .vp8 => .vp8,
        .vp9 => .vp9,
        .av1 => .av1,
        .mjpeg => .mjpeg,
        else => .unknown,
    };
}

fn mapTypesAudioCodec(c: types.AudioCodec) AudioCodec {
    return switch (c) {
        .aac => .aac,
        .mp3 => .mp3,
        .opus => .opus,
        .vorbis => .vorbis,
        .flac => .flac,
        .pcm => .pcm,
        .ac3 => .ac3,
        .eac3 => .eac3,
        .dts => .dts,
        else => .unknown,
    };
}

fn mapToTypesAudioCodec(c: AudioCodec) types.AudioCodec {
    return switch (c) {
        .aac => .aac,
        .mp3 => .mp3,
        .opus => .opus,
        .vorbis => .vorbis,
        .flac => .flac,
        .pcm => .pcm,
        .ac3 => .ac3,
        .eac3 => .eac3,
        .dts => .dts,
        else => .unknown,
    };
}

fn extractAscFromEsds(esds_data: []const u8) ?[]const u8 {
    if (esds_data.len < 6) return null;
    var offset: usize = 4; // skip version + flags
    while (offset < esds_data.len) {
        const tag = esds_data[offset];
        offset += 1;

        var length: usize = 0;
        var size_bytes: u8 = 0;
        while (offset < esds_data.len and size_bytes < 4) {
            const b = esds_data[offset];
            offset += 1;
            length = (length << 7) | (b & 0x7F);
            size_bytes += 1;
            if ((b & 0x80) == 0) break;
        }

        if (tag == 0x05) {
            if (length > 0 and length <= esds_data.len - offset) {
                return esds_data[offset .. offset + length];
            }
            return null;
        } else if (tag == 0x03) {
            if (esds_data.len - offset < 3) break;
            offset += 3;
        } else if (tag == 0x04) {
            if (esds_data.len - offset < 13) break;
            offset += 13;
        } else {
            if (length > esds_data.len - offset) break;
            offset += length;
        }
    }
    return null;
}

fn sortPacketsByDts(packets: []DemuxedPacket) void {
    const Ctx = struct {
        fn lessThan(_: void, a: DemuxedPacket, b: DemuxedPacket) bool {
            if (a.dts_us != b.dts_us) return a.dts_us < b.dts_us;
            return a.track_index < b.track_index;
        }
    };
    std.mem.sort(DemuxedPacket, packets, {}, Ctx.lessThan);
}

fn demuxMp4(allocator: Allocator, input: []const u8) !DemuxedMedia {
    var buf_src = source_mod.BufferSource.init(input);
    var src = buf_src.source();
    var reader = mp4.Mp4Reader.init(allocator, &src);
    defer reader.deinit();
    try reader.parse();

    var media = DemuxedMedia{};
    errdefer media.deinit(allocator);

    for (reader.tracks.items, 0..) |*track, src_ti| {
        const st: StreamType = switch (track.info.track_type) {
            .video => .video,
            .audio => .audio,
            else => continue,
        };

        const vcodec = mapTypesVideoCodec(track.info.video_codec);
        const acodec = mapTypesAudioCodec(track.info.audio_codec);
        const ts: u32 = if (track.info.timescale > 0) track.info.timescale else 90_000;

        var cfg_copy: ?[]u8 = null;
        if (track.info.codec_config) |raw_cfg| {
            if (st == .audio and acodec == .aac) {
                const asc = extractAscFromEsds(raw_cfg) orelse raw_cfg;
                cfg_copy = try allocator.dupe(u8, asc);
            } else {
                cfg_copy = try allocator.dupe(u8, raw_cfg);
            }
        }
        errdefer if (cfg_copy) |c| allocator.free(c);

        const out_ti = media.tracks.items.len;
        try media.tracks.append(allocator, .{
            .stream_type = st,
            .video_codec = vcodec,
            .audio_codec = acodec,
            .width = track.info.width,
            .height = track.info.height,
            .timescale = ts,
            .sample_rate = if (track.info.sample_rate > 0) track.info.sample_rate else 48_000,
            .channels = if (track.info.channels > 0) track.info.channels else 2,
            .bits_per_sample = if (track.info.bits_per_sample > 0) track.info.bits_per_sample else 16,
            .codec_config = cfg_copy,
            .nal_format = if (st == .video and (vcodec == .h264 or vcodec == .h265)) .length_prefixed else .raw,
            .aac_adts = false,
        });
        cfg_copy = null;

        const n_samples = @min(track.sample_table.total_samples, @as(u32, @intCast(MAX_REMUX_PACKETS)));
        for (0..n_samples) |si_usize| {
            if (media.packets.items.len >= MAX_REMUX_PACKETS) break;
            const si: u32 = @intCast(si_usize);
            const sz = track.sample_table.getSampleSize(si) orelse continue;
            if (sz == 0 or sz > MAX_SAMPLE_BYTES) continue;

            const buf = try allocator.alloc(u8, sz);
            errdefer allocator.free(buf);
            const got = reader.readSample(src_ti, si, buf) catch {
                allocator.free(buf);
                continue;
            };
            if (got != sz) {
                allocator.free(buf);
                continue;
            }

            const dts_raw = track.sample_table.getSampleDts(si);
            const pts_raw = track.sample_table.getSamplePts(si);
            const next_dts = if (si + 1 < n_samples) track.sample_table.getSampleDts(si + 1) else dts_raw;
            const dur_raw = if (next_dts > dts_raw) next_dts - dts_raw else if (st == .video) ts / 30 else 1024;

            const dts_us = convertTimestamp(@intCast(@min(dts_raw, @as(u64, std.math.maxInt(i64)))), 1, ts, 1, 1_000_000);
            const pts_us = convertTimestamp(@intCast(@min(pts_raw, @as(u64, std.math.maxInt(i64)))), 1, ts, 1, 1_000_000);
            const dur_us_i = convertTimestamp(@intCast(@min(dur_raw, @as(u64, std.math.maxInt(i64)))), 1, ts, 1, 1_000_000);

            try media.packets.append(allocator, .{
                .track_index = out_ti,
                .pts_us = pts_us,
                .dts_us = dts_us,
                .duration_us = if (dur_us_i > 0) @intCast(dur_us_i) else 33_333,
                .is_keyframe = track.sample_table.isSyncSample(si),
                .data = buf,
            });
        }
    }

    sortPacketsByDts(media.packets.items);
    return media;
}

fn demuxWebm(allocator: Allocator, input: []const u8) !DemuxedMedia {
    var reader = try webm.WebmReader.init(allocator, input);
    defer reader.deinit();

    var media = DemuxedMedia{};
    errdefer media.deinit(allocator);

    var track_map = std.AutoHashMap(u64, usize).init(allocator);
    defer track_map.deinit();

    for (reader.tracks.items) |*t| {
        const st: StreamType = switch (t.track_type) {
            .video => .video,
            .audio => .audio,
            else => continue,
        };
        const vcodec: VideoCodec = if (std.mem.eql(u8, t.codec_id, webm.CodecId.V_VP8))
            .vp8
        else if (std.mem.eql(u8, t.codec_id, webm.CodecId.V_VP9))
            .vp9
        else if (std.mem.eql(u8, t.codec_id, webm.CodecId.V_AV1))
            .av1
        else if (std.mem.eql(u8, t.codec_id, webm.CodecId.V_MPEG4_ISO_AVC))
            .h264
        else if (std.mem.eql(u8, t.codec_id, webm.CodecId.V_MPEGH_ISO_HEVC))
            .h265
        else
            .unknown;

        const acodec: AudioCodec = if (std.mem.eql(u8, t.codec_id, webm.CodecId.A_OPUS))
            .opus
        else if (std.mem.eql(u8, t.codec_id, webm.CodecId.A_VORBIS))
            .vorbis
        else if (std.mem.eql(u8, t.codec_id, webm.CodecId.A_AAC))
            .aac
        else if (std.mem.eql(u8, t.codec_id, webm.CodecId.A_FLAC))
            .flac
        else
            .unknown;

        const cfg_copy: ?[]u8 = if (t.codec_private) |cp| try allocator.dupe(u8, cp) else null;
        errdefer if (cfg_copy) |c| allocator.free(c);

        const out_ti = media.tracks.items.len;
        const sr: u32 = if (t.audio) |a| blk: {
            const f = a.sampling_frequency;
            break :blk if (std.math.isFinite(f) and f >= 1.0 and f <= 768_000.0) @intFromFloat(@round(f)) else 48_000;
        } else 48_000;

        try media.tracks.append(allocator, .{
            .stream_type = st,
            .video_codec = vcodec,
            .audio_codec = acodec,
            .width = if (t.video) |v| v.pixel_width else 0,
            .height = if (t.video) |v| v.pixel_height else 0,
            .timescale = if (st == .video) 90_000 else sr,
            .sample_rate = sr,
            .channels = if (t.audio) |a| @max(@as(u8, 1), a.channels) else 2,
            .bits_per_sample = if (t.audio) |a| (a.bit_depth orelse 16) else 16,
            .codec_config = cfg_copy,
            .nal_format = if (st == .video and (vcodec == .h264 or vcodec == .h265)) .length_prefixed else .raw,
            .aac_adts = false,
        });
        try track_map.put(t.track_number, out_ti);
    }

    var pkts = try reader.readPackets(allocator);
    defer pkts.deinit(allocator);

    for (pkts.items) |pkt| {
        if (media.packets.items.len >= MAX_REMUX_PACKETS) break;
        const ti = track_map.get(pkt.track_number) orelse continue;
        if (pkt.data.len == 0 or pkt.data.len > MAX_SAMPLE_BYTES) continue;

        const payload = try allocator.dupe(u8, pkt.data);
        errdefer allocator.free(payload);

        const ts_us = pkt.timestampUs();
        const dur_us: u64 = if (pkt.duration_ns) |dn| dn / 1_000 else 33_333;
        try media.packets.append(allocator, .{
            .track_index = ti,
            .pts_us = ts_us,
            .dts_us = ts_us,
            .duration_us = @max(@as(u64, 1), dur_us),
            .is_keyframe = pkt.is_keyframe,
            .data = payload,
        });
    }

    return media;
}

fn buildAvccFromAnnexB(allocator: Allocator, annex_b: []const u8) !?[]u8 {
    var nals = try nal_convert.parseAnnexB(annex_b, allocator);
    defer nals.deinit(allocator);

    var sps: ?[]const u8 = null;
    var pps: ?[]const u8 = null;
    for (nals.items) |nal| {
        const nt = nal.nal_type;
        if (nt == 7 and sps == null and nal.data.len >= 4) sps = nal.data;
        if (nt == 8 and pps == null and nal.data.len >= 1) pps = nal.data;
    }
    const s = sps orelse return null;
    const p = pps orelse return null;
    if (s.len > std.math.maxInt(u16) or p.len > std.math.maxInt(u16)) return null;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, &.{
        1, // configurationVersion
        s[1], // AVCProfileIndication
        s[2], // profile_compatibility
        s[3], // AVCLevelIndication
        0xFF, // lengthSizeMinusOne = 3 (4-byte lengths)
        0xE1, // numOfSequenceParameterSets = 1
        @truncate(s.len >> 8),
        @truncate(s.len),
    });
    try out.appendSlice(allocator, s);
    try out.appendSlice(allocator, &.{
        1, // numOfPictureParameterSets = 1
        @truncate(p.len >> 8),
        @truncate(p.len),
    });
    try out.appendSlice(allocator, p);
    return try out.toOwnedSlice(allocator);
}

fn annexBHasKeyframe(data: []const u8, codec: VideoCodec) bool {
    var it = nal_convert.NalIterator.init(data, .annex_b, 4) catch return false;
    while (it.next() catch null) |nal| {
        if (nal.len == 0) continue;
        switch (codec) {
            .h264 => if ((nal[0] & 0x1F) == 5) return true,
            .h265 => {
                const nt = (nal[0] >> 1) & 0x3F;
                if (nt >= 16 and nt <= 21) return true;
            },
            else => {},
        }
    }
    return false;
}

fn demuxMpegTs(allocator: Allocator, input: []const u8) !DemuxedMedia {
    var reader = try mpegts.TsReader.init(input, allocator);
    defer reader.deinit();
    try reader.parseTables();

    var pes_list = try reader.readPesPackets(allocator);
    defer {
        for (pes_list.items) |*p| p.deinit(allocator);
        pes_list.deinit(allocator);
    }

    var media = DemuxedMedia{};
    errdefer media.deinit(allocator);

    var pid_to_track = std.AutoHashMap(u16, usize).init(allocator);
    defer pid_to_track.deinit();

    // Register elementary streams from PMT first
    var pmt_it = reader.pmts.valueIterator();
    while (pmt_it.next()) |pmt| {
        for (pmt.streams.items) |es| {
            if (pid_to_track.contains(es.pid)) continue;
            if (es.stream_type.isVideo()) {
                const vc: VideoCodec = switch (es.stream_type) {
                    .h264 => .h264,
                    .h265 => .h265,
                    .h266 => .h266,
                    else => .unknown,
                };
                const ti = media.tracks.items.len;
                try media.tracks.append(allocator, .{
                    .stream_type = .video,
                    .video_codec = vc,
                    .width = 1920,
                    .height = 1080,
                    .timescale = 90_000,
                    .nal_format = if (vc == .h264 or vc == .h265) .annex_b else .raw,
                });
                try pid_to_track.put(es.pid, ti);
            } else if (es.stream_type.isAudio()) {
                const ac: AudioCodec = switch (es.stream_type) {
                    .aac, .aac_latm => .aac,
                    .ac3 => .ac3,
                    .dolby_digital_plus, .dolby_digital_plus_atmos => .eac3,
                    .dts, .dts_hd, .dts_hd_master => .dts,
                    .mpeg1_audio, .mpeg2_audio => .mp3,
                    else => .unknown,
                };
                const ti = media.tracks.items.len;
                try media.tracks.append(allocator, .{
                    .stream_type = .audio,
                    .audio_codec = ac,
                    .timescale = 48_000,
                    .sample_rate = 48_000,
                    .channels = 2,
                    .aac_adts = (ac == .aac),
                });
                try pid_to_track.put(es.pid, ti);
            }
        }
    }

    for (pes_list.items) |pes| {
        if (media.packets.items.len >= MAX_REMUX_PACKETS) break;
        const ti = pid_to_track.get(pes.pid) orelse continue;
        if (pes.data.len == 0) continue;

        const track = &media.tracks.items[ti];
        // Infer codec config and parameters from first H.264 SPS/PPS or ADTS header
        if (track.stream_type == .video and track.video_codec == .h264 and track.codec_config == null) {
            if (try buildAvccFromAnnexB(allocator, pes.data)) |avcc| {
                track.codec_config = avcc;
                var nals = nal_convert.parseAnnexB(pes.data, allocator) catch null;
                if (nals) |*nl| {
                    defer nl.deinit(allocator);
                    for (nl.items) |n| {
                        if (n.nal_type == 7) {
                            if (h264.Sps.parse(n.data)) |sps_parsed| {
                                if (sps_parsed.width() > 0 and sps_parsed.height() > 0) {
                                    track.width = sps_parsed.width();
                                    track.height = sps_parsed.height();
                                }
                            } else |_| {}
                        }
                    }
                }
            }
        } else if (track.stream_type == .audio and track.audio_codec == .aac and track.codec_config == null) {
            if (aac.AdtsHeader.parse(pes.data)) |adts| {
                const sr = adts.getSampleRate();
                const ch = adts.getChannels();
                if (sr > 0) {
                    track.sample_rate = sr;
                    track.timescale = sr;
                }
                if (ch > 0) track.channels = ch;
                const asc = aac.AudioSpecificConfig.defaultLC(track.sample_rate, track.channels);
                track.codec_config = asc.serialize(allocator) catch null;
            } else |_| {}
        }

        const pts_90k: i64 = @intCast(pes.pts orelse 0);
        const dts_90k: i64 = @intCast(pes.dts orelse (pes.pts orelse 0));
        const pts_us = convertTimestamp(pts_90k, 1, 90_000, 1, 1_000_000);
        const dts_us = convertTimestamp(dts_90k, 1, 90_000, 1, 1_000_000);
        const is_kf = if (track.stream_type == .video)
            (pes.random_access or annexBHasKeyframe(pes.data, track.video_codec))
        else
            true;

        const data_copy = try allocator.dupe(u8, pes.data);
        errdefer allocator.free(data_copy);

        try media.packets.append(allocator, .{
            .track_index = ti,
            .pts_us = pts_us,
            .dts_us = dts_us,
            .duration_us = if (track.stream_type == .video) 33_333 else 21_333,
            .is_keyframe = is_kf,
            .data = data_copy,
        });
    }

    sortPacketsByDts(media.packets.items);
    return media;
}

fn demuxFlv(allocator: Allocator, input: []const u8) !DemuxedMedia {
    var demuxer = flv.FlvDemuxer.init(input, allocator) orelse return error.InvalidFormat;
    defer demuxer.deinit();

    var media = DemuxedMedia{};
    errdefer media.deinit(allocator);

    var video_ti: ?usize = null;
    var audio_ti: ?usize = null;

    const meta_w: u32 = if (demuxer.metadata) |m| (if (std.math.isFinite(m.width) and m.width >= 1.0 and m.width <= 16384.0) @intFromFloat(m.width) else 1920) else 1920;
    const meta_h: u32 = if (demuxer.metadata) |m| (if (std.math.isFinite(m.height) and m.height >= 1.0 and m.height <= 16384.0) @intFromFloat(m.height) else 1080) else 1080;

    while (demuxer.readNextTag()) |tag| {
        if (media.packets.items.len >= MAX_REMUX_PACKETS) break;
        switch (tag.tag_type) {
            .video => {
                const vd = flv.FlvVideoData.parse(tag.data) orelse continue;
                const vc: VideoCodec = switch (vd.codec) {
                    .avc => .h264,
                    .hevc => .h265,
                    else => .unknown,
                };
                if (video_ti == null) {
                    video_ti = media.tracks.items.len;
                    try media.tracks.append(allocator, .{
                        .stream_type = .video,
                        .video_codec = vc,
                        .width = meta_w,
                        .height = meta_h,
                        .timescale = 90_000,
                        .nal_format = if (vc == .h264 or vc == .h265) .length_prefixed else .raw,
                    });
                }
                const track = &media.tracks.items[video_ti.?];
                if (vd.isSequenceHeader()) {
                    if (track.codec_config) |old| allocator.free(old);
                    track.codec_config = try allocator.dupe(u8, vd.video_data);
                    continue;
                }
                if (vd.video_data.len == 0) continue;

                const dts_us: i64 = @as(i64, tag.timestamp) * 1_000;
                const pts_us: i64 = dts_us + @as(i64, vd.composition_time) * 1_000;
                const copy = try allocator.dupe(u8, vd.video_data);
                errdefer allocator.free(copy);
                try media.packets.append(allocator, .{
                    .track_index = video_ti.?,
                    .pts_us = pts_us,
                    .dts_us = dts_us,
                    .duration_us = 33_333,
                    .is_keyframe = vd.isKeyframe(),
                    .data = copy,
                });
            },
            .audio => {
                const ad = flv.FlvAudioData.parse(tag.data) orelse continue;
                const ac: AudioCodec = switch (ad.codec) {
                    .aac => .aac,
                    .mp3, .mp3_8k => .mp3,
                    .linear_pcm_le, .linear_pcm_platform => .pcm,
                    else => .unknown,
                };
                if (audio_ti == null) {
                    const sr = ad.getSampleRateHz();
                    audio_ti = media.tracks.items.len;
                    try media.tracks.append(allocator, .{
                        .stream_type = .audio,
                        .audio_codec = ac,
                        .timescale = sr,
                        .sample_rate = sr,
                        .channels = if (ad.channels == 1) 2 else 1,
                        .bits_per_sample = if (ad.sample_size == 1) 16 else 8,
                        .aac_adts = false,
                    });
                }
                const track = &media.tracks.items[audio_ti.?];
                if (ad.isAacSequenceHeader()) {
                    if (track.codec_config) |old| allocator.free(old);
                    track.codec_config = try allocator.dupe(u8, ad.audio_data);
                    if (aac.AudioSpecificConfig.parse(ad.audio_data)) |asc| {
                        if (asc.sampling_frequency > 0) {
                            track.sample_rate = asc.sampling_frequency;
                            track.timescale = asc.sampling_frequency;
                        }
                        if (asc.channels > 0) track.channels = asc.channels;
                    } else |_| {}
                    continue;
                }
                if (ad.audio_data.len == 0) continue;

                const ts_us: i64 = @as(i64, tag.timestamp) * 1_000;
                const copy = try allocator.dupe(u8, ad.audio_data);
                errdefer allocator.free(copy);
                try media.packets.append(allocator, .{
                    .track_index = audio_ti.?,
                    .pts_us = ts_us,
                    .dts_us = ts_us,
                    .duration_us = 21_333,
                    .is_keyframe = true,
                    .data = copy,
                });
            },
            .script_data, _ => {},
        }
    }

    return media;
}

fn aviFourccToVideoCodec(fourcc: [4]u8) VideoCodec {
    if (std.ascii.eqlIgnoreCase(&fourcc, "MJPG") or std.ascii.eqlIgnoreCase(&fourcc, "JPEG")) return .mjpeg;
    if (std.ascii.eqlIgnoreCase(&fourcc, "H264") or std.ascii.eqlIgnoreCase(&fourcc, "AVC1") or std.ascii.eqlIgnoreCase(&fourcc, "X264")) return .h264;
    if (std.ascii.eqlIgnoreCase(&fourcc, "HEVC") or std.ascii.eqlIgnoreCase(&fourcc, "HVC1") or std.ascii.eqlIgnoreCase(&fourcc, "H265")) return .h265;
    if (std.ascii.eqlIgnoreCase(&fourcc, "VP80")) return .vp8;
    if (std.ascii.eqlIgnoreCase(&fourcc, "VP90")) return .vp9;
    if (std.ascii.eqlIgnoreCase(&fourcc, "AV01")) return .av1;
    return .unknown;
}

fn demuxAvi(allocator: Allocator, input: []const u8) !DemuxedMedia {
    var reader = try avi.AviReader.init(allocator, input);
    defer reader.deinit();

    var media = DemuxedMedia{};
    errdefer media.deinit(allocator);

    var video_ti: ?usize = null;
    var audio_ti: ?usize = null;

    const frame_us: u64 = if (reader.main_header) |mh|
        (if (mh.microsec_per_frame > 0) mh.microsec_per_frame else 33_333)
    else
        33_333;

    if (reader.getVideoStream(0)) |vs| {
        const w: u32 = if (vs.format.width > 0) @intCast(vs.format.width) else if (reader.main_header) |mh| mh.width else 0;
        const h: u32 = if (vs.format.height > 0) @intCast(vs.format.height) else if (vs.format.height < 0) @intCast(@abs(vs.format.height)) else if (reader.main_header) |mh| mh.height else 0;
        const vc = aviFourccToVideoCodec(vs.format.compression);
        video_ti = media.tracks.items.len;
        try media.tracks.append(allocator, .{
            .stream_type = .video,
            .video_codec = vc,
            .width = w,
            .height = h,
            .fps_num = if (vs.header.rate > 0 and vs.header.scale > 0) vs.header.rate else 30,
            .fps_den = if (vs.header.rate > 0 and vs.header.scale > 0) vs.header.scale else 1,
            .timescale = 90_000,
            .nal_format = if (vc == .h264 or vc == .h265) .annex_b else .raw,
        });
    }

    if (reader.getAudioStream(0)) |as| {
        const ac: AudioCodec = switch (as.format.format_tag) {
            0x0001, 0x0003 => .pcm,
            0x0055 => .mp3,
            0x00FF => .aac,
            0x2000 => .ac3,
            0x2001 => .dts,
            else => .unknown,
        };
        const sr: u32 = if (as.format.samples_per_sec > 0) as.format.samples_per_sec else 48_000;
        const ch: u8 = @intCast(std.math.clamp(as.format.channels, 1, 8));
        const bps: u16 = if (as.format.bits_per_sample > 0) as.format.bits_per_sample else 16;
        audio_ti = media.tracks.items.len;
        try media.tracks.append(allocator, .{
            .stream_type = .audio,
            .audio_codec = ac,
            .timescale = sr,
            .sample_rate = sr,
            .channels = ch,
            .bits_per_sample = bps,
        });
    }

    var pkts = try reader.readPackets(allocator);
    defer pkts.deinit(allocator);

    var video_frame_idx: u64 = 0;
    var audio_bytes_seen: u64 = 0;
    for (pkts.items) |pkt| {
        if (media.packets.items.len >= MAX_REMUX_PACKETS) break;
        if (pkt.data.len == 0 or pkt.data.len > MAX_SAMPLE_BYTES) continue;

        if (pkt.kind == .video and video_ti != null) {
            const copy = try allocator.dupe(u8, pkt.data);
            errdefer allocator.free(copy);
            const ts_us: i64 = @intCast(@min(video_frame_idx *| frame_us, @as(u64, std.math.maxInt(i64))));
            try media.packets.append(allocator, .{
                .track_index = video_ti.?,
                .pts_us = ts_us,
                .dts_us = ts_us,
                .duration_us = frame_us,
                .is_keyframe = pkt.is_keyframe,
                .data = copy,
            });
            video_frame_idx += 1;
        } else if (pkt.kind == .audio and audio_ti != null) {
            const track = &media.tracks.items[audio_ti.?];
            const copy = try allocator.dupe(u8, pkt.data);
            errdefer allocator.free(copy);
            const bytes_per_sec: u64 = @max(@as(u64, 1), @as(u64, track.sample_rate) * track.channels * @max(@as(u16, 1), track.bits_per_sample / 8));
            const ts_us: i64 = @intCast(@min((@as(u128, audio_bytes_seen) * 1_000_000) / bytes_per_sec, std.math.maxInt(i64)));
            const dur_us: u64 = @max(@as(u64, 1), @as(u64, @intCast(@min((@as(u128, pkt.data.len) * 1_000_000) / bytes_per_sec, std.math.maxInt(u64)))));
            try media.packets.append(allocator, .{
                .track_index = audio_ti.?,
                .pts_us = ts_us,
                .dts_us = ts_us,
                .duration_us = dur_us,
                .is_keyframe = true,
                .data = copy,
            });
            audio_bytes_seen +|= pkt.data.len;
        }
    }

    return media;
}

fn prependParameterSetsAnnexB(
    allocator: Allocator,
    track: *const DemuxedTrack,
    annex_b_payload: []const u8,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    if (track.codec_config) |cfg| {
        if (track.video_codec == .h264) {
            if (h264.AvcDecoderConfigRecord.parse(allocator, cfg)) |rec| {
                var r = rec;
                defer r.deinit();
                for (r.sps_list.items) |sps| {
                    try out.appendSlice(allocator, &.{ 0x00, 0x00, 0x00, 0x01 });
                    try out.appendSlice(allocator, sps);
                }
                for (r.pps_list.items) |pps| {
                    try out.appendSlice(allocator, &.{ 0x00, 0x00, 0x00, 0x01 });
                    try out.appendSlice(allocator, pps);
                }
            } else |_| {}
        } else if (track.video_codec == .h265) {
            if (hevc.HvccRecord.parse(allocator, cfg)) |rec| {
                var r = rec;
                defer r.deinit();
                for (r.nal_arrays.items) |arr| {
                    for (arr.nal_units.items) |nu| {
                        try out.appendSlice(allocator, &.{ 0x00, 0x00, 0x00, 0x01 });
                        try out.appendSlice(allocator, nu);
                    }
                }
            } else |_| {}
        }
    }

    try out.appendSlice(allocator, annex_b_payload);
    return out.toOwnedSlice(allocator);
}

fn adaptPayloadForFormat(
    allocator: Allocator,
    track: *const DemuxedTrack,
    pkt: *const DemuxedPacket,
    want_annex_b: bool,
    want_adts: bool,
) ![]u8 {
    if (track.stream_type == .video and (track.video_codec == .h264 or track.video_codec == .h265)) {
        if (want_annex_b and track.nal_format == .length_prefixed) {
            const converted = try nal_convert.lengthPrefixedToAnnexB(pkt.data, 4, true, allocator);
            if (pkt.is_keyframe and track.codec_config != null) {
                defer allocator.free(converted);
                return try prependParameterSetsAnnexB(allocator, track, converted);
            }
            return converted;
        } else if (!want_annex_b and track.nal_format == .annex_b) {
            return try nal_convert.annexBToLengthPrefixed(pkt.data, 4, allocator);
        }
    } else if (track.stream_type == .audio and track.audio_codec == .aac) {
        if (want_adts and !track.aac_adts) {
            // Wrap raw AAC access unit in a 7-byte ADTS header
            if (pkt.data.len + 7 > 0x1FFF) return allocator.dupe(u8, pkt.data);
            const asc = aac.AudioSpecificConfig.defaultLC(track.sample_rate, track.channels);
            const frame_len: u13 = @intCast(pkt.data.len + 7);
            const profile: u2 = 1; // AAC-LC (AOT 2 - 1)
            const sf_idx: u4 = if (asc.sampling_frequency_index < 13) asc.sampling_frequency_index else 3;
            const ch_cfg: u3 = @intCast(@min(track.channels, 7));

            var out = try allocator.alloc(u8, pkt.data.len + 7);
            out[0] = 0xFF;
            out[1] = 0xF1; // MPEG-4, layer 0, no CRC
            out[2] = (@as(u8, profile) << 6) | (@as(u8, sf_idx) << 2) | ((ch_cfg >> 2) & 0x01);
            out[3] = (@as(u8, ch_cfg & 0x03) << 6) | @as(u8, @truncate(frame_len >> 11));
            out[4] = @truncate(frame_len >> 3);
            out[5] = (@as(u8, @truncate(frame_len & 0x07)) << 5) | 0x1F;
            out[6] = 0xFC;
            @memcpy(out[7..], pkt.data);
            return out;
        } else if (!want_adts and track.aac_adts) {
            // Strip ADTS header if present
            if (aac.AdtsHeader.parse(pkt.data)) |hdr| {
                const start = hdr.headerSize();
                const end = @min(pkt.data.len, @as(usize, hdr.frame_length));
                if (start < end) {
                    return allocator.dupe(u8, pkt.data[start..end]);
                }
            } else |_| {}
        }
    }
    return allocator.dupe(u8, pkt.data);
}

fn muxMp4(allocator: Allocator, media: *const DemuxedMedia, keep: []const bool) ![]u8 {
    var muxer = mp4_muxer.Mp4Muxer.init(allocator);
    defer muxer.deinit();

    var track_ids = try allocator.alloc(?u32, media.tracks.items.len);
    defer allocator.free(track_ids);
    @memset(track_ids, null);

    for (media.tracks.items, 0..) |t, i| {
        if (!keep[i]) continue;
        if (t.stream_type == .video) {
            const w: u16 = @intCast(std.math.clamp(t.width, 1, std.math.maxInt(u16)));
            const h: u16 = @intCast(std.math.clamp(t.height, 1, std.math.maxInt(u16)));
            track_ids[i] = try muxer.addVideoTrack(.{
                .width = w,
                .height = h,
                .codec = mapToTypesVideoCodec(t.video_codec),
                .timescale = if (t.timescale > 0) t.timescale else 90_000,
                .codec_config = t.codec_config,
            });
        } else if (t.stream_type == .audio) {
            const sr: u32 = if (t.sample_rate > 0) t.sample_rate else 48_000;
            track_ids[i] = try muxer.addAudioTrack(.{
                .sample_rate = sr,
                .channels = @max(@as(u8, 1), t.channels),
                .bits_per_sample = if (t.bits_per_sample > 0) t.bits_per_sample else 16,
                .codec = mapToTypesAudioCodec(t.audio_codec),
                .timescale = sr,
                .codec_config = t.codec_config,
            });
        }
    }

    for (media.packets.items) |*pkt| {
        const tid = track_ids[pkt.track_index] orelse continue;
        const t = &media.tracks.items[pkt.track_index];
        const ts: u32 = if (t.stream_type == .video)
            (if (t.timescale > 0) t.timescale else 90_000)
        else
            (if (t.sample_rate > 0) t.sample_rate else 48_000);

        const payload = try adaptPayloadForFormat(allocator, t, pkt, false, false);
        defer allocator.free(payload);

        const dts = convertTimestamp(pkt.dts_us, 1, 1_000_000, 1, ts);
        const pts = convertTimestamp(pkt.pts_us, 1, 1_000_000, 1, ts);
        const dur_i = convertTimestamp(@intCast(@min(pkt.duration_us, @as(u64, std.math.maxInt(i64)))), 1, 1_000_000, 1, ts);
        const dur: u32 = @intCast(std.math.clamp(dur_i, 1, std.math.maxInt(u32)));
        const cto: i32 = @intCast(std.math.clamp(pts - dts, std.math.minInt(i32), std.math.maxInt(i32)));

        try muxer.writeSample(tid, .{
            .data = payload,
            .duration = dur,
            .pts = pts,
            .dts = dts,
            .is_keyframe = pkt.is_keyframe,
            .composition_offset = cto,
        });
    }

    return try muxer.finalize();
}

fn muxMpegTs(allocator: Allocator, media: *const DemuxedMedia, keep: []const bool) ![]u8 {
    var muxer = mpegts.TsMuxer.init(allocator);
    defer muxer.deinit();

    var pids = try allocator.alloc(?u16, media.tracks.items.len);
    defer allocator.free(pids);
    @memset(pids, null);

    for (media.tracks.items, 0..) |t, i| {
        if (!keep[i]) continue;
        const st: ?mpegts.StreamType = switch (t.stream_type) {
            .video => switch (t.video_codec) {
                .h264 => .h264,
                .h265 => .h265,
                .h266 => .h266,
                else => null,
            },
            .audio => switch (t.audio_codec) {
                .aac => .aac,
                .ac3 => .ac3,
                .eac3 => .dolby_digital_plus,
                .dts => .dts,
                .mp3 => .mpeg2_audio,
                else => null,
            },
            else => null,
        };
        if (st) |s| {
            pids[i] = try muxer.addStream(s);
        }
    }

    try muxer.writeTables();

    for (media.packets.items) |*pkt| {
        const pid = pids[pkt.track_index] orelse continue;
        const t = &media.tracks.items[pkt.track_index];

        const payload = try adaptPayloadForFormat(allocator, t, pkt, true, true);
        defer allocator.free(payload);

        const pts_90k_i = convertTimestamp(@max(@as(i64, 0), pkt.pts_us), 1, 1_000_000, 1, 90_000);
        const pts_90k: u64 = @intCast(@max(@as(i64, 0), pts_90k_i));
        try muxer.writePes(pid, pts_90k, payload);
    }

    return try allocator.dupe(u8, muxer.getData());
}

fn muxFlv(allocator: Allocator, media: *const DemuxedMedia, keep: []const bool) ![]u8 {
    var has_video = false;
    var has_audio = false;
    var video_track: ?*const DemuxedTrack = null;
    var audio_track: ?*const DemuxedTrack = null;

    for (media.tracks.items, 0..) |*t, i| {
        if (!keep[i]) continue;
        if (t.stream_type == .video and video_track == null) {
            has_video = true;
            video_track = t;
        } else if (t.stream_type == .audio and audio_track == null) {
            has_audio = true;
            audio_track = t;
        }
    }

    var muxer = flv.FlvMuxer.init(allocator, has_video, has_audio);
    defer muxer.deinit();

    // Emit metadata header
    try muxer.writeMetadata(.{
        .width = if (video_track) |vt| @floatFromInt(vt.width) else 0.0,
        .height = if (video_track) |vt| @floatFromInt(vt.height) else 0.0,
        .video_codec_id = if (video_track) |vt| (if (vt.video_codec == .h265) 12.0 else 7.0) else 0.0,
        .audio_codec_id = if (audio_track) |at| (if (at.audio_codec == .aac) 10.0 else 2.0) else 0.0,
        .audio_sample_rate = if (audio_track) |at| @floatFromInt(at.sample_rate) else 0.0,
        .stereo = if (audio_track) |at| at.channels >= 2 else false,
    });

    // Emit sequence headers
    if (video_track) |vt| {
        if (vt.codec_config) |cfg| {
            const vc: flv.FlvVideoCodec = if (vt.video_codec == .h265) .hevc else .avc;
            try muxer.writeVideoSequenceHeader(vc, 0, cfg);
        }
    }
    if (audio_track) |at| {
        if (at.audio_codec == .aac) {
            const asc = at.codec_config orelse &[_]u8{ 0x11, 0x90 };
            try muxer.writeAudioTag(.aac, .rate_44100, 1, 1, 0, asc, 0);
        }
    }

    for (media.packets.items) |*pkt| {
        if (!keep[pkt.track_index]) continue;
        const t = &media.tracks.items[pkt.track_index];
        const payload = try adaptPayloadForFormat(allocator, t, pkt, false, false);
        defer allocator.free(payload);

        const dts_ms: u32 = @intCast(std.math.clamp(@divTrunc(@max(@as(i64, 0), pkt.dts_us), 1_000), 0, std.math.maxInt(u32)));
        if (t.stream_type == .video) {
            const vc: flv.FlvVideoCodec = if (t.video_codec == .h265) .hevc else .avc;
            const cto_ms: i32 = @intCast(std.math.clamp(@divTrunc(pkt.pts_us - pkt.dts_us, 1_000), -0x7FFFFF, 0x7FFFFF));
            try muxer.writeVideoTag(
                if (pkt.is_keyframe) .keyframe else .inter_frame,
                vc,
                dts_ms,
                payload,
                cto_ms,
            );
        } else if (t.stream_type == .audio) {
            const ac: flv.FlvAudioCodec = switch (t.audio_codec) {
                .aac => .aac,
                .mp3 => .mp3,
                .pcm => .linear_pcm_le,
                else => .aac,
            };
            const aac_pkt: ?u8 = if (ac == .aac) 1 else null;
            try muxer.writeAudioTag(
                ac,
                .rate_44100,
                if (t.bits_per_sample >= 16) 1 else 0,
                if (t.channels >= 2) 1 else 0,
                dts_ms,
                payload,
                aac_pkt,
            );
        }
    }

    return try allocator.dupe(u8, muxer.getData());
}

fn muxWebm(allocator: Allocator, media: *const DemuxedMedia, keep: []const bool, doc_type: webm_muxer.DocType) ![]u8 {
    var muxer = webm_muxer.WebmMuxer.init(allocator, doc_type);
    defer muxer.deinit();

    var track_nums = try allocator.alloc(?u64, media.tracks.items.len);
    defer allocator.free(track_nums);
    @memset(track_nums, null);

    for (media.tracks.items, 0..) |t, i| {
        if (!keep[i]) continue;
        if (t.stream_type == .video) {
            const cid: []const u8 = switch (t.video_codec) {
                .vp8 => webm.CodecId.V_VP8,
                .vp9 => webm.CodecId.V_VP9,
                .av1 => webm.CodecId.V_AV1,
                .h264 => webm.CodecId.V_MPEG4_ISO_AVC,
                .h265 => webm.CodecId.V_MPEGH_ISO_HEVC,
                else => webm.CodecId.V_VP9,
            };
            track_nums[i] = try muxer.addVideoTrack(.{
                .codec_id = cid,
                .width = @max(@as(u32, 1), t.width),
                .height = @max(@as(u32, 1), t.height),
                .codec_private = t.codec_config,
            });
        } else if (t.stream_type == .audio) {
            const cid: []const u8 = switch (t.audio_codec) {
                .opus => webm.CodecId.A_OPUS,
                .vorbis => webm.CodecId.A_VORBIS,
                .aac => webm.CodecId.A_AAC,
                .flac => webm.CodecId.A_FLAC,
                else => webm.CodecId.A_OPUS,
            };
            track_nums[i] = try muxer.addAudioTrack(.{
                .codec_id = cid,
                .sample_rate = @floatFromInt(if (t.sample_rate > 0) t.sample_rate else 48_000),
                .channels = @max(@as(u8, 1), t.channels),
                .bit_depth = @intCast(std.math.clamp(t.bits_per_sample, 8, 32)),
                .codec_private = t.codec_config,
            });
        }
    }

    for (media.packets.items) |*pkt| {
        const tnum = track_nums[pkt.track_index] orelse continue;
        const t = &media.tracks.items[pkt.track_index];
        const payload = try adaptPayloadForFormat(allocator, t, pkt, false, false);
        defer allocator.free(payload);

        const ts_ms: u64 = @intCast(@max(@as(i64, 0), @divTrunc(pkt.pts_us, 1_000)));
        try muxer.writePacket(tnum, ts_ms, payload, pkt.is_keyframe);
    }

    return try muxer.finalize();
}

fn muxAvi(allocator: Allocator, media: *const DemuxedMedia, keep: []const bool) ![]u8 {
    var video_track: ?*const DemuxedTrack = null;
    var audio_track: ?*const DemuxedTrack = null;
    for (media.tracks.items, 0..) |*t, i| {
        if (!keep[i]) continue;
        if (t.stream_type == .video and video_track == null) video_track = t;
        if (t.stream_type == .audio and audio_track == null) audio_track = t;
    }

    const vt = video_track orelse return error.NoVideoTrack;
    const fourcc: [4]u8 = switch (vt.video_codec) {
        .mjpeg => "MJPG".*,
        .h264 => "H264".*,
        .h265 => "HEVC".*,
        .vp8 => "VP80".*,
        .vp9 => "VP90".*,
        .av1 => "AV01".*,
        else => "MJPG".*,
    };
    var writer = avi.AviWriter.init(
        allocator,
        @max(@as(u32, 1), vt.width),
        @max(@as(u32, 1), vt.height),
        @max(@as(u32, 1), vt.fps_num),
        @max(@as(u32, 1), vt.fps_den),
        fourcc,
    );
    defer writer.deinit();

    if (audio_track) |at| {
        writer.enableAudio(
            if (at.sample_rate > 0) at.sample_rate else 48_000,
            @max(@as(u8, 1), at.channels),
            if (at.bits_per_sample > 0) at.bits_per_sample else 16,
        );
    }

    for (media.packets.items) |*pkt| {
        if (!keep[pkt.track_index]) continue;
        const t = &media.tracks.items[pkt.track_index];
        const payload = try adaptPayloadForFormat(allocator, t, pkt, true, false);
        defer allocator.free(payload);

        if (t.stream_type == .video) {
            try writer.writeVideoFrame(payload, pkt.is_keyframe);
        } else if (t.stream_type == .audio and audio_track != null) {
            try writer.writeAudioChunk(payload);
        }
    }

    return try writer.finalize();
}

fn demuxOgg(allocator: Allocator, input: []const u8) !DemuxedMedia {
    var reader = try ogg.OggReader.init(allocator, input);
    defer reader.deinit();

    var all_pkts = try reader.readPackets(allocator, null);
    defer {
        for (all_pkts.items) |*p| p.deinit(allocator);
        all_pkts.deinit(allocator);
    }

    var media = DemuxedMedia{};
    errdefer media.deinit(allocator);

    for (reader.streams.items) |stream| {
        const acodec: AudioCodec = switch (stream.stream_type) {
            .opus => .opus,
            .vorbis => .vorbis,
            .flac => .flac,
            else => continue,
        };

        var sr: u32 = 48_000;
        var ch: u8 = 2;
        var bps: u16 = 16;
        var pre_skip: u64 = 0;
        var cfg: ?[]u8 = null;
        errdefer if (cfg) |c| allocator.free(c);

        // Locate BOS packet for this stream to extract codec metadata
        for (all_pkts.items) |pkt| {
            if (pkt.serial_number != stream.serial_number) continue;
            if (pkt.packet_no == 0) {
                if (acodec == .opus) {
                    if (ogg.OpusHeadInfo.parse(pkt.data)) |oh| {
                        ch = @max(@as(u8, 1), oh.channels);
                        sr = 48_000; // RFC 7845 Opus granule clock is always 48 kHz
                        pre_skip = oh.pre_skip;
                        cfg = try allocator.dupe(u8, pkt.data);
                    } else |_| {}
                } else if (acodec == .vorbis) {
                    if (ogg.VorbisInfo.parse(pkt.data)) |vi| {
                        ch = @max(@as(u8, 1), vi.channels);
                        sr = if (vi.sample_rate > 0) vi.sample_rate else 48_000;
                        cfg = try allocator.dupe(u8, pkt.data);
                    } else |_| {}
                } else if (acodec == .flac) {
                    // OggFLAC BOS packet embeds 34-byte STREAMINFO at bytes 17..51
                    if (pkt.data.len >= 51 and std.mem.eql(u8, pkt.data[9..13], "fLaC")) {
                        const si = pkt.data[17..51];
                        const parsed_sr: u32 = (@as(u32, si[10]) << 12) | (@as(u32, si[11]) << 4) | (@as(u32, si[12]) >> 4);
                        if (parsed_sr > 0) sr = parsed_sr;
                        ch = ((si[12] >> 1) & 0x07) + 1;
                        bps = (((si[12] & 0x01) << 4) | ((si[13] >> 4) & 0x0F)) + 1;
                        cfg = try allocator.dupe(u8, si);
                    }
                }
                break;
            }
        }

        const ti = media.tracks.items.len;
        try media.tracks.append(allocator, .{
            .stream_type = .audio,
            .audio_codec = acodec,
            .timescale = sr,
            .sample_rate = sr,
            .channels = ch,
            .bits_per_sample = bps,
            .codec_config = cfg,
        });
        cfg = null;

        // Skip stream header packets: Opus (2: OpusHead + OpusTags), Vorbis (3), FLAC (BOS + metadata blocks)
        var prev_granule: u64 = 0;
        var audio_index: u64 = 0;
        for (all_pkts.items) |pkt| {
            if (pkt.serial_number != stream.serial_number) continue;
            if (media.packets.items.len >= MAX_REMUX_PACKETS) break;

            if (acodec == .opus and pkt.packet_no < 2) continue;
            if (acodec == .vorbis and pkt.packet_no < 3) continue;
            if (acodec == .flac) {
                if (pkt.packet_no == 0) continue;
                // FLAC audio frames start with 14-bit sync code 0xFF 0xF8..0xF9; skip non-audio metadata packets
                if (pkt.data.len < 2 or pkt.data[0] != 0xFF or (pkt.data[1] & 0xFE) != 0xF8) continue;
            }
            if (pkt.data.len == 0 or pkt.data.len > MAX_SAMPLE_BYTES) continue;

            const has_granule = pkt.granule_position != std.math.maxInt(u64);
            const cur_granule: u64 = if (has_granule) pkt.granule_position else prev_granule + (if (acodec == .opus) @as(u64, 960) else 1024);
            const delta_samples: u64 = if (cur_granule > prev_granule) cur_granule - prev_granule else (if (acodec == .opus) 960 else 1024);
            const start_samples: u64 = if (prev_granule >= pre_skip) prev_granule - pre_skip else audio_index * delta_samples;

            const pts_us = convertTimestamp(@intCast(@min(start_samples, @as(u64, std.math.maxInt(i64)))), 1, sr, 1, 1_000_000);
            const dur_us_i = convertTimestamp(@intCast(@min(delta_samples, @as(u64, std.math.maxInt(i64)))), 1, sr, 1, 1_000_000);

            const copy = try allocator.dupe(u8, pkt.data);
            errdefer allocator.free(copy);
            try media.packets.append(allocator, .{
                .track_index = ti,
                .pts_us = pts_us,
                .dts_us = pts_us,
                .duration_us = if (dur_us_i > 0) @intCast(dur_us_i) else 20_000,
                .is_keyframe = true,
                .data = copy,
            });

            prev_granule = cur_granule;
            audio_index += 1;
        }
    }

    sortPacketsByDts(media.packets.items);
    return media;
}

fn muxOgg(allocator: Allocator, media: *const DemuxedMedia, keep: []const bool) ![]u8 {
    var audio_ti: ?usize = null;
    for (media.tracks.items, 0..) |t, i| {
        if (!keep[i]) continue;
        if (t.stream_type == .audio) {
            audio_ti = i;
            break;
        }
    }
    const ti = audio_ti orelse return error.UnsupportedFormat;
    const track = &media.tracks.items[ti];

    var writer = ogg.OggWriter.init(allocator);
    defer writer.deinit();
    const serial = writer.newStream();

    const clock_hz: u32 = switch (track.audio_codec) {
        .opus => 48_000,
        else => if (track.sample_rate > 0) track.sample_rate else 48_000,
    };

    // Emit RFC-compliant BOS + comment header pages
    switch (track.audio_codec) {
        .opus => {
            if (track.codec_config) |cfg| {
                if (cfg.len >= 19 and std.mem.eql(u8, cfg[0..8], "OpusHead")) {
                    try writer.writePacket(serial, 0, cfg, true, false);
                } else {
                    const head = try ogg.buildOpusHead(allocator, track.channels, 312, track.sample_rate);
                    defer allocator.free(head);
                    try writer.writePacket(serial, 0, head, true, false);
                }
            } else {
                const head = try ogg.buildOpusHead(allocator, track.channels, 312, track.sample_rate);
                defer allocator.free(head);
                try writer.writePacket(serial, 0, head, true, false);
            }
            const tags = try ogg.buildOpusTags(allocator, "zig-video");
            defer allocator.free(tags);
            try writer.writePacket(serial, 0, tags, false, false);
        },
        .flac => {
            var si: [34]u8 = @splat(0);
            if (track.codec_config) |cfg| {
                if (cfg.len >= 34) {
                    @memcpy(&si, cfg[0..34]);
                } else {
                    si[10] = @truncate(clock_hz >> 12);
                    si[11] = @truncate(clock_hz >> 4);
                    const ch_m1: u8 = (@max(@as(u8, 1), track.channels) - 1) & 0x07;
                    const bps_m1: u8 = (@as(u8, @intCast(std.math.clamp(track.bits_per_sample, 8, 32))) - 1) & 0x1F;
                    si[12] = (@as(u8, @truncate(clock_hz & 0x0F)) << 4) | (ch_m1 << 1) | ((bps_m1 >> 4) & 1);
                    si[13] = (bps_m1 & 0x0F) << 4;
                }
            } else {
                si[10] = @truncate(clock_hz >> 12);
                si[11] = @truncate(clock_hz >> 4);
                const ch_m1: u8 = (@max(@as(u8, 1), track.channels) - 1) & 0x07;
                const bps_m1: u8 = (@as(u8, @intCast(std.math.clamp(track.bits_per_sample, 8, 32))) - 1) & 0x1F;
                si[12] = (@as(u8, @truncate(clock_hz & 0x0F)) << 4) | (ch_m1 << 1) | ((bps_m1 >> 4) & 1);
                si[13] = (bps_m1 & 0x0F) << 4;
            }
            const bos = try ogg.buildOggFlacBos(allocator, &si);
            defer allocator.free(bos);
            try writer.writePacket(serial, 0, bos, true, false);
            // Minimal last-metadata VORBIS_COMMENT block (0x84, len 17)
            const vendor = "zig-video";
            const comment = [_]u8{ 0x84, 0x00, 0x00, @intCast(8 + vendor.len), @intCast(vendor.len), 0, 0, 0 } ++ vendor.* ++ [_]u8{ 0, 0, 0, 0 };
            try writer.writePacket(serial, 0, &comment, false, false);
        },
        .vorbis => {
            if (track.codec_config) |cfg| {
                try writer.writePacket(serial, 0, cfg, true, false);
            } else {
                return error.UnsupportedFormat;
            }
        },
        else => return error.UnsupportedFormat,
    }

    // Count matching packets to mark EOS on the final packet
    var total_audio_pkts: usize = 0;
    for (media.packets.items) |pkt| {
        if (pkt.track_index == ti and pkt.data.len > 0) total_audio_pkts += 1;
    }

    var written: usize = 0;
    var granule: u64 = 0;
    for (media.packets.items) |pkt| {
        if (pkt.track_index != ti or pkt.data.len == 0) continue;
        written += 1;
        const delta: u64 = @max(
            @as(u64, 1),
            @as(u64, @intCast(@max(@as(i64, 1), convertTimestamp(@intCast(@min(pkt.duration_us, @as(u64, std.math.maxInt(i64)))), 1, 1_000_000, 1, clock_hz)))),
        );
        granule +|= delta;
        try writer.writePacket(serial, granule, pkt.data, false, written == total_audio_pkts);
    }

    return try writer.generate(allocator);
}

// ============================================================================
// Tests
// ============================================================================

test "Container format properties" {
    const testing = std.testing;

    try testing.expectEqualStrings("mp4", ContainerFormat.mp4.extension());
    try testing.expectEqualStrings("webm", ContainerFormat.webm.extension());

    // MP4 codec support
    try testing.expect(ContainerFormat.mp4.supportsVideoCodec(.h264));
    try testing.expect(ContainerFormat.mp4.supportsVideoCodec(.h265));
    try testing.expect(!ContainerFormat.mp4.supportsVideoCodec(.vp9));

    // WebM codec support
    try testing.expect(ContainerFormat.webm.supportsVideoCodec(.vp9));
    try testing.expect(!ContainerFormat.webm.supportsVideoCodec(.h264));
    try testing.expect(ContainerFormat.webm.supportsAudioCodec(.opus));
}

test "RemuxContext basic operations" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var ctx = RemuxContext.init(allocator);
    defer ctx.deinit();

    // Add a video stream
    const video_id = try ctx.addStream(.{
        .id = 0,
        .stream_type = .video,
        .video = .{
            .codec = .h264,
            .width = 1920,
            .height = 1080,
        },
    });

    try testing.expectEqual(@as(u32, 0), video_id);

    // Add an audio stream
    const audio_id = try ctx.addStream(.{
        .id = 0,
        .stream_type = .audio,
        .audio = .{
            .codec = .aac,
            .sample_rate = 48000,
            .channels = 2,
        },
    });

    try testing.expectEqual(@as(u32, 1), audio_id);
    try testing.expectEqual(@as(usize, 2), ctx.streams.items.len);

    // Check remux compatibility
    try testing.expect(ctx.canRemuxTo(.mp4));
    try testing.expect(!ctx.canRemuxTo(.webm)); // H.264 not supported in WebM
    try testing.expect(ctx.canRemuxTo(.mkv)); // MKV supports everything
}

test "Timestamp conversion" {
    const testing = std.testing;

    // Convert from 90kHz to 1kHz (milliseconds)
    const ts_90khz: i64 = 90000; // 1 second at 90kHz
    const ts_1khz = convertTimestamp(ts_90khz, 1, 90000, 1, 1000);
    try testing.expectEqual(@as(i64, 1000), ts_1khz); // 1000 milliseconds

    // Convert from milliseconds to microseconds
    const ts_ms: i64 = 1500;
    const ts_us = convertTimestamp(ts_ms, 1, 1000, 1, 1000000);
    try testing.expectEqual(@as(i64, 1500000), ts_us);
}

test "Stream selection" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var ctx = RemuxContext.init(allocator);
    defer ctx.deinit();

    _ = try ctx.addStream(.{ .id = 0, .stream_type = .video, .default = true });
    _ = try ctx.addStream(.{ .id = 0, .stream_type = .video, .default = false });
    _ = try ctx.addStream(.{ .id = 0, .stream_type = .audio, .default = true });
    _ = try ctx.addStream(.{ .id = 0, .stream_type = .subtitle, .default = false });

    // Select first video only
    {
        var selected = try selectStreams(&ctx, .{
            .video = .first,
            .audio = .all,
            .subtitle = .none,
        }, allocator);
        defer selected.deinit(allocator);

        try testing.expectEqual(@as(usize, 2), selected.items.len); // 1 video + 1 audio
    }

    // Select defaults only
    {
        var selected = try selectStreams(&ctx, .{
            .video = .default_only,
            .audio = .default_only,
            .subtitle = .default_only,
        }, allocator);
        defer selected.deinit(allocator);

        try testing.expectEqual(@as(usize, 2), selected.items.len); // 1 default video + 1 default audio
    }
}

test "remuxMemory round-trips MP4 -> MPEG-TS -> MP4, MP4 -> FLV -> TS, WebM -> WebM, and AVI -> AVI" {
    const allocator = std.testing.allocator;

    // Build a synthetic H.264 (avcC + length-prefixed IDR & non-IDR) + AAC MP4
    const sps = [_]u8{ 0x67, 0x42, 0x00, 0x1E, 0x9A, 0x74, 0x05, 0x01, 0xED, 0x80 };
    const pps = [_]u8{ 0x68, 0xCE, 0x3C, 0x80 };
    const avcc = [_]u8{
        1,    0x42, 0x00,              0x1E, 0xFF,
        0xE1, 0x00, @intCast(sps.len),
    } ++ sps ++ [_]u8{
        1, 0x00, @intCast(pps.len),
    } ++ pps;

    const idr_lp = [_]u8{ 0x00, 0x00, 0x00, 0x04, 0x65, 0x88, 0x84, 0x21 };
    const p_lp = [_]u8{ 0x00, 0x00, 0x00, 0x04, 0x41, 0x9A, 0x01, 0x02 };
    const aac_raw = [_]u8{ 0x21, 0x10, 0x04, 0x60, 0x8C, 0x1C };

    var mp4_mux = mp4_muxer.Mp4Muxer.init(allocator);
    defer mp4_mux.deinit();
    const vid_id = try mp4_mux.addVideoTrack(.{
        .width = 640,
        .height = 360,
        .codec = .h264,
        .timescale = 90_000,
        .codec_config = &avcc,
    });
    const aud_id = try mp4_mux.addAudioTrack(.{
        .sample_rate = 48_000,
        .channels = 2,
        .codec = .aac,
        .codec_config = &.{ 0x11, 0x90 },
    });
    try mp4_mux.writeSample(vid_id, .{ .data = &idr_lp, .duration = 3000, .pts = 0, .dts = 0, .is_keyframe = true, .composition_offset = 0 });
    try mp4_mux.writeSample(aud_id, .{ .data = &aac_raw, .duration = 1024, .pts = 0, .dts = 0, .is_keyframe = true, .composition_offset = 0 });
    try mp4_mux.writeSample(vid_id, .{ .data = &p_lp, .duration = 3000, .pts = 3000, .dts = 3000, .is_keyframe = false, .composition_offset = 0 });

    const mp4_bytes = try mp4_mux.finalize();
    defer allocator.free(mp4_bytes);

    // 1. MP4 -> MPEG-TS (checks Annex-B start codes, injected SPS/PPS, ADTS AAC)
    const ts_bytes = try remuxMemory(allocator, mp4_bytes, .ts, .{});
    defer allocator.free(ts_bytes);
    try std.testing.expect(mpegts.isMpegTs(ts_bytes));

    var ts_reader = try mpegts.TsReader.init(ts_bytes, allocator);
    defer ts_reader.deinit();
    var ts_pes = try ts_reader.readPesPackets(allocator);
    defer {
        for (ts_pes.items) |*p| p.deinit(allocator);
        ts_pes.deinit(allocator);
    }
    try std.testing.expectEqual(@as(usize, 3), ts_pes.items.len);
    // First video PES should contain Annex-B SPS + PPS + IDR
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x00, 0x00, 0x01, 0x67 }, ts_pes.items[0].data[0..5]);

    // 2. MPEG-TS -> MP4 (rebuilds avcC from Annex-B SPS/PPS, strips ADTS back to raw AAC)
    const mp4_back = try remuxMemory(allocator, ts_bytes, .mp4, .{});
    defer allocator.free(mp4_back);
    var back_src = source_mod.BufferSource.init(mp4_back);
    var back_s = back_src.source();
    var back_reader = mp4.Mp4Reader.init(allocator, &back_s);
    defer back_reader.deinit();
    try back_reader.parse();
    try std.testing.expectEqual(@as(usize, 2), back_reader.getTrackCount());
    try std.testing.expect(back_reader.getVideoTrack().?.info.codec_config != null);

    // 3. MP4 -> FLV -> MPEG-TS
    const flv_bytes = try remuxMemory(allocator, mp4_bytes, .flv, .{});
    defer allocator.free(flv_bytes);
    try std.testing.expectEqual(probe_mod.DetectedFormat.flv, probe_mod.detectFormat(flv_bytes));
    const ts_from_flv = try remuxMemory(allocator, flv_bytes, .ts, .{});
    defer allocator.free(ts_from_flv);
    try std.testing.expect(mpegts.isMpegTs(ts_from_flv));

    // 4. WebM -> WebM
    var wm = webm_muxer.WebmMuxer.init(allocator, .webm);
    defer wm.deinit();
    const wvt = try wm.addVideoTrack(.{ .codec_id = webm.CodecId.V_VP9, .width = 320, .height = 240 });
    try wm.writePacket(wvt, 0, &.{ 0x82, 0x49, 0x83, 0x42 }, true);
    try wm.writePacket(wvt, 33, &.{ 0x86, 0x00, 0x01, 0x02 }, false);
    const webm_in = try wm.finalize();
    defer allocator.free(webm_in);

    const webm_out = try remuxMemory(allocator, webm_in, .webm, .{});
    defer allocator.free(webm_out);
    var wr = try webm.WebmReader.init(allocator, webm_out);
    defer wr.deinit();
    var wpkts = try wr.readPackets(allocator);
    defer wpkts.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 2), wpkts.items.len);

    // 5. AVI -> AVI
    var aw = avi.AviWriter.init(allocator, 160, 120, 24, 1, "MJPG".*);
    defer aw.deinit();
    try aw.writeVideoFrame(&.{ 0xFF, 0xD8, 0xFF, 0xD9 }, true);
    const avi_in = try aw.finalize();
    defer allocator.free(avi_in);
    const avi_out = try remuxMemory(allocator, avi_in, .avi, .{});
    defer allocator.free(avi_out);
    try std.testing.expect(avi.isAvi(avi_out));

    // 6. Fragmented MP4 (fMP4/CMAF) -> MPEG-TS
    var fmux = mp4_muxer.FragmentedMp4Muxer.init(allocator, 90_000);
    defer fmux.deinit();
    const fvid = try fmux.addVideoTrack(.{
        .width = 640,
        .height = 360,
        .codec = .h264,
        .timescale = 90_000,
        .codec_config = &avcc,
    });
    const f_init = try fmux.writeInitSegment();
    defer allocator.free(f_init);
    const f_seg = try fmux.writeFragment(fvid, &.{
        .{ .data = &idr_lp, .duration = 3000, .pts = 0, .dts = 0, .is_keyframe = true, .composition_offset = 0 },
        .{ .data = &p_lp, .duration = 3000, .pts = 3000, .dts = 3000, .is_keyframe = false, .composition_offset = 0 },
    });
    defer allocator.free(f_seg);
    var fmp4_in: std.ArrayList(u8) = .empty;
    defer fmp4_in.deinit(allocator);
    try fmp4_in.appendSlice(allocator, f_init);
    try fmp4_in.appendSlice(allocator, f_seg);

    const ts_from_fmp4 = try remuxMemory(allocator, fmp4_in.items, .ts, .{});
    defer allocator.free(ts_from_fmp4);
    try std.testing.expect(mpegts.isMpegTs(ts_from_fmp4));
    var fts_r = try mpegts.TsReader.init(ts_from_fmp4, allocator);
    defer fts_r.deinit();
    var fts_pes = try fts_r.readPesPackets(allocator);
    defer {
        for (fts_pes.items) |*p| p.deinit(allocator);
        fts_pes.deinit(allocator);
    }
    try std.testing.expectEqual(@as(usize, 2), fts_pes.items.len);

    // Empty / unsupported inputs fail cleanly
    try std.testing.expectError(error.InvalidFormat, remuxMemory(allocator, "", .mp4, .{}));
    try std.testing.expectError(error.UnsupportedFormat, remuxMemory(allocator, "junk", .mp4, .{}));
    try std.testing.expectEqual(ContainerFormat.ts, containerFromExtension("clip.ts").?);
    try std.testing.expectEqual(ContainerFormat.mp4, containerFromExtension("clip.MP4").?);
    try std.testing.expectEqual(ContainerFormat.ogg, containerFromExtension("audio.ogg").?);

    // 7. WebM (Opus) -> Ogg (Opus) -> WebM (Opus) -> MP4 (Opus) round-trip
    const opus_head = try ogg.buildOpusHead(allocator, 2, 312, 48_000);
    defer allocator.free(opus_head);
    var wm_opus = webm_muxer.WebmMuxer.init(allocator, .webm);
    defer wm_opus.deinit();
    const oat = try wm_opus.addAudioTrack(.{
        .codec_id = webm.CodecId.A_OPUS,
        .sample_rate = 48_000.0,
        .channels = 2,
        .codec_private = opus_head,
    });
    const op0 = [_]u8{ 0xF8, 0xFF, 0xFE, 0x01, 0x02 };
    const op1 = [_]u8{ 0xF8, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE };
    try wm_opus.writePacket(oat, 0, &op0, true);
    try wm_opus.writePacket(oat, 20, &op1, true);
    const webm_opus_in = try wm_opus.finalize();
    defer allocator.free(webm_opus_in);

    const ogg_bytes = try remuxMemory(allocator, webm_opus_in, .ogg, .{});
    defer allocator.free(ogg_bytes);
    try std.testing.expect(ogg.isOgg(ogg_bytes));

    var ogg_r = try ogg.OggReader.init(allocator, ogg_bytes);
    defer ogg_r.deinit();
    try std.testing.expectEqual(ogg.StreamType.opus, ogg_r.getStream(0).?.stream_type);

    const webm_from_ogg = try remuxMemory(allocator, ogg_bytes, .webm, .{});
    defer allocator.free(webm_from_ogg);
    var wr_opus = try webm.WebmReader.init(allocator, webm_from_ogg);
    defer wr_opus.deinit();
    var wop_pkts = try wr_opus.readPackets(allocator);
    defer wop_pkts.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 2), wop_pkts.items.len);
    try std.testing.expectEqualSlices(u8, &op0, wop_pkts.items[0].data);
    try std.testing.expectEqualSlices(u8, &op1, wop_pkts.items[1].data);

    const mp4_from_ogg = try remuxMemory(allocator, ogg_bytes, .mp4, .{});
    defer allocator.free(mp4_from_ogg);
    try std.testing.expectEqual(probe_mod.DetectedFormat.mp4, probe_mod.detectFormat(mp4_from_ogg));
}
