// Home Video Library - MP4 Container
// ISO Base Media File Format (ISO/IEC 14496-12)
// Supports MP4, MOV, M4A, M4V, 3GP

const std = @import("std");
const types = @import("../core/types.zig");
const frame = @import("../core/frame.zig");
const err = @import("../core/error.zig");
const source = @import("../io/source.zig");
const target = @import("../io/target.zig");

pub const VideoError = err.VideoError;
pub const VideoFrame = frame.VideoFrame;
pub const AudioFrame = frame.AudioFrame;
pub const Timestamp = types.Timestamp;
pub const VideoCodec = types.VideoCodec;
pub const AudioCodec = types.AudioCodec;
pub const Source = source.Source;
pub const Target = target.Target;

// ============================================================================
// MP4 Box Types (FourCC codes)
// ============================================================================

pub const BoxType = enum(u32) {
    // Container boxes
    ftyp = fourcc("ftyp"), // File type
    moov = fourcc("moov"), // Movie (metadata container)
    mdat = fourcc("mdat"), // Media data
    free = fourcc("free"), // Free space
    skip = fourcc("skip"), // Skip
    wide = fourcc("wide"), // Wide (64-bit extension)
    moof = fourcc("moof"), // Movie fragment
    mfra = fourcc("mfra"), // Movie fragment random access

    // Movie boxes (inside moov)
    mvhd = fourcc("mvhd"), // Movie header
    trak = fourcc("trak"), // Track
    mvex = fourcc("mvex"), // Movie extends
    udta = fourcc("udta"), // User data
    meta = fourcc("meta"), // Metadata

    // Track boxes (inside trak)
    tkhd = fourcc("tkhd"), // Track header
    edts = fourcc("edts"), // Edit list container
    elst = fourcc("elst"), // Edit list
    mdia = fourcc("mdia"), // Media

    // Media boxes (inside mdia)
    mdhd = fourcc("mdhd"), // Media header
    hdlr = fourcc("hdlr"), // Handler reference
    minf = fourcc("minf"), // Media information

    // Media info boxes (inside minf)
    vmhd = fourcc("vmhd"), // Video media header
    smhd = fourcc("smhd"), // Sound media header
    hmhd = fourcc("hmhd"), // Hint media header
    nmhd = fourcc("nmhd"), // Null media header
    dinf = fourcc("dinf"), // Data information
    stbl = fourcc("stbl"), // Sample table

    // Data info boxes (inside dinf)
    dref = fourcc("dref"), // Data reference
    url_ = fourcc("url "), // URL

    // Sample table boxes (inside stbl)
    stsd = fourcc("stsd"), // Sample description
    stts = fourcc("stts"), // Time-to-sample
    ctts = fourcc("ctts"), // Composition time-to-sample
    stsc = fourcc("stsc"), // Sample-to-chunk
    stsz = fourcc("stsz"), // Sample size
    stco = fourcc("stco"), // Chunk offset (32-bit)
    co64 = fourcc("co64"), // Chunk offset (64-bit)
    stss = fourcc("stss"), // Sync sample (keyframes)
    sdtp = fourcc("sdtp"), // Sample dependency type

    // Video sample entries
    avc1 = fourcc("avc1"), // H.264/AVC
    avc3 = fourcc("avc3"), // H.264/AVC (in-band parameter sets)
    hev1 = fourcc("hev1"), // HEVC/H.265
    hvc1 = fourcc("hvc1"), // HEVC/H.265
    vp09 = fourcc("vp09"), // VP9
    av01 = fourcc("av01"), // AV1

    // Video config boxes
    avcC = fourcc("avcC"), // AVC decoder config
    hvcC = fourcc("hvcC"), // HEVC decoder config
    vpcC = fourcc("vpcC"), // VP codec config
    av1C = fourcc("av1C"), // AV1 codec config
    colr = fourcc("colr"), // Color info
    pasp = fourcc("pasp"), // Pixel aspect ratio

    // Audio sample entries
    mp4a = fourcc("mp4a"), // AAC/MP4 audio
    ac_3 = fourcc("ac-3"), // AC-3
    ec_3 = fourcc("ec-3"), // E-AC-3
    Opus = fourcc("Opus"), // Opus
    fLaC = fourcc("fLaC"), // FLAC
    alac = fourcc("alac"), // Apple Lossless

    // Audio config boxes
    esds = fourcc("esds"), // Elementary stream descriptor
    dac3 = fourcc("dac3"), // AC-3 config
    dec3 = fourcc("dec3"), // E-AC-3 config
    dOps = fourcc("dOps"), // Opus config
    dfLa = fourcc("dfLa"), // FLAC config

    // Fragment boxes
    trex = fourcc("trex"), // Track extends
    mfhd = fourcc("mfhd"), // Movie fragment header
    traf = fourcc("traf"), // Track fragment
    tfhd = fourcc("tfhd"), // Track fragment header
    tfdt = fourcc("tfdt"), // Track fragment decode time
    trun = fourcc("trun"), // Track run
    saiz = fourcc("saiz"), // Sample auxiliary info sizes
    saio = fourcc("saio"), // Sample auxiliary info offsets

    // Metadata boxes
    ilst = fourcc("ilst"), // iTunes metadata list
    data = fourcc("data"), // Data atom

    // Unknown
    unknown = 0,

    pub fn fromBytes(bytes: [4]u8) BoxType {
        const value = std.mem.readInt(u32, &bytes, .big);
        return std.enums.fromInt(BoxType, value) orelse .unknown;
    }

    pub fn toBytes(self: BoxType) [4]u8 {
        var bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &bytes, @backingInt(self), .big);
        return bytes;
    }
};

fn fourcc(s: *const [4]u8) u32 {
    return std.mem.readInt(u32, s, .big);
}

// ============================================================================
// MP4 Box Header
// ============================================================================

pub const BoxHeader = struct {
    box_type: BoxType,
    size: u64, // Total box size including header
    header_size: u8, // 8 for normal, 16 for extended size
    data_offset: u64, // Offset to box data in file

    const Self = @This();

    pub fn dataSize(self: Self) u64 {
        return self.size - self.header_size;
    }
};

// ============================================================================
// MP4 Track Info
// ============================================================================

pub const TrackType = enum {
    video,
    audio,
    subtitle,
    hint,
    other,
};

pub const TrackInfo = struct {
    track_id: u32,
    track_type: TrackType,
    duration: u64, // In timescale units
    timescale: u32,

    // Video specific
    width: u16,
    height: u16,
    video_codec: VideoCodec,

    // Audio specific
    channels: u8,
    sample_rate: u32,
    bits_per_sample: u16,
    audio_codec: AudioCodec,

    // Codec config
    codec_config: ?[]const u8,

    const Self = @This();

    pub fn durationSeconds(self: Self) f64 {
        if (self.timescale == 0) return 0;
        return @as(f64, @floatFromInt(self.duration)) / @as(f64, @floatFromInt(self.timescale));
    }
};

// ============================================================================
// Sample Table Entries
// ============================================================================

/// Time-to-sample entry
pub const SttsEntry = struct {
    sample_count: u32,
    sample_delta: u32, // Duration in timescale units
};

/// Sample-to-chunk entry
pub const StscEntry = struct {
    first_chunk: u32,
    samples_per_chunk: u32,
    sample_description_index: u32,
};

/// Composition time offset entry
pub const CttsEntry = struct {
    sample_count: u32,
    sample_offset: i32, // Can be negative in version 1
};

/// Sample entry populated from a fragmented MP4 (moof/traf/trun) run.
pub const FragmentSample = struct {
    offset: u64,
    size: u32,
    duration: u32,
    dts: u64,
    composition_offset: i32,
    is_keyframe: bool,
};

/// Default track sample parameters from `mvex`/`trex`.
pub const TrackExtends = struct {
    track_id: u32,
    default_sample_description_index: u32 = 1,
    default_sample_duration: u32 = 0,
    default_sample_size: u32 = 0,
    default_sample_flags: u32 = 0,
};

// ============================================================================
// Sample Table (stbl) - Core of MP4 structure
// ============================================================================

pub const SampleTable = struct {
    // Time-to-sample (stts)
    time_to_sample: std.ArrayList(SttsEntry),

    // Composition time-to-sample (ctts) - optional
    comp_time_to_sample: ?std.ArrayList(CttsEntry),

    // Sample-to-chunk (stsc)
    sample_to_chunk: std.ArrayList(StscEntry),

    // Sample sizes (stsz) - either fixed or per-sample
    sample_size: u32, // If non-zero, all samples have this size
    sample_sizes: ?std.ArrayList(u32), // Per-sample sizes if sample_size == 0

    // Chunk offsets (stco/co64)
    chunk_offsets: std.ArrayList(u64),

    // Sync samples (stss) - keyframes, optional
    sync_samples: ?std.ArrayList(u32),

    // Fragmented MP4 samples appended from `moof`/`traf`/`trun` boxes
    fragment_samples: std.ArrayList(FragmentSample),
    base_sample_count: u32,

    // Cached values
    total_samples: u32,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator) Self {
        return Self{
            .time_to_sample = .empty,
            .comp_time_to_sample = null,
            .sample_to_chunk = .empty,
            .sample_size = 0,
            .sample_sizes = null,
            .chunk_offsets = .empty,
            .sync_samples = null,
            .fragment_samples = .empty,
            .base_sample_count = 0,
            .total_samples = 0,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Self) void {
        self.time_to_sample.deinit(self.allocator);
        if (self.comp_time_to_sample) |*ctts| ctts.deinit(self.allocator);
        self.sample_to_chunk.deinit(self.allocator);
        if (self.sample_sizes) |*sizes| sizes.deinit(self.allocator);
        self.chunk_offsets.deinit(self.allocator);
        if (self.sync_samples) |*ss| ss.deinit(self.allocator);
        self.fragment_samples.deinit(self.allocator);
    }

    fn fragmentSampleAt(self: *const Self, sample_index: u32) ?FragmentSample {
        if (sample_index < self.base_sample_count) return null;
        const frag_idx: usize = sample_index - self.base_sample_count;
        if (frag_idx >= self.fragment_samples.items.len) return null;
        return self.fragment_samples.items[frag_idx];
    }

    /// Get size of a specific sample (0-indexed)
    pub fn getSampleSize(self: *const Self, sample_index: u32) ?u32 {
        if (self.fragmentSampleAt(sample_index)) |fs| return fs.size;
        if (self.sample_size != 0) {
            return self.sample_size;
        }
        if (self.sample_sizes) |sizes| {
            if (sample_index < sizes.items.len) {
                return sizes.items[sample_index];
            }
        }
        return null;
    }

    /// Get file offset of a specific sample (0-indexed)
    pub fn getSampleOffset(self: *const Self, sample_index: u32) ?u64 {
        if (self.fragmentSampleAt(sample_index)) |fs| return fs.offset;
        // Find which chunk contains this sample
        var samples_before: u64 = 0;
        var chunk_index: u32 = 0;
        var samples_in_chunk: u32 = 0;
        var found = false;

        for (self.sample_to_chunk.items, 0..) |entry, i| {
            if (entry.first_chunk == 0 or entry.samples_per_chunk == 0) return null;
            const total_chunks: u64 = self.chunk_offsets.items.len;
            const next_first_chunk: u64 = if (i + 1 < self.sample_to_chunk.items.len)
                self.sample_to_chunk.items[i + 1].first_chunk
            else
                total_chunks + 1;

            if (next_first_chunk < entry.first_chunk) return null;
            const chunks_with_this_count: u64 = next_first_chunk - entry.first_chunk;
            const samples_in_range: u64 = std.math.mul(u64, chunks_with_this_count, entry.samples_per_chunk) catch return null;
            const next_samples_before: u64 = std.math.add(u64, samples_before, samples_in_range) catch return null;

            if (next_samples_before > sample_index) {
                // Sample is in this range
                const sample_in_range: u64 = @as(u64, sample_index) - samples_before;
                const chunk_delta = sample_in_range / entry.samples_per_chunk;
                const ci = std.math.add(u64, entry.first_chunk - 1, chunk_delta) catch return null;
                if (ci >= self.chunk_offsets.items.len) return null;
                chunk_index = @intCast(ci);
                samples_in_chunk = @intCast(sample_in_range % entry.samples_per_chunk);
                found = true;
                break;
            }

            samples_before = next_samples_before;
        }

        if (!found or chunk_index >= self.chunk_offsets.items.len) {
            return null;
        }

        // Get chunk offset
        var offset = self.chunk_offsets.items[chunk_index];

        // Add sizes of samples before this one in the chunk
        if (samples_in_chunk > sample_index) return null;
        const first_sample_in_chunk = sample_index - samples_in_chunk;
        var i: u32 = first_sample_in_chunk;
        while (i < sample_index) : (i += 1) {
            offset = std.math.add(u64, offset, self.getSampleSize(i) orelse 0) catch return null;
        }

        return offset;
    }

    /// Check if sample is a keyframe
    pub fn isSyncSample(self: *const Self, sample_index: u32) bool {
        if (self.fragmentSampleAt(sample_index)) |fs| return fs.is_keyframe;
        if (self.sync_samples) |ss| {
            // sync_samples uses 1-based indexing
            const sync_target: u64 = @as(u64, sample_index) + 1;
            for (ss.items) |sync| {
                if (sync == sync_target) return true;
                if (sync > sync_target) break;
            }
            return false;
        }
        // If no sync sample table, all samples are sync samples
        return true;
    }

    /// Get decode timestamp for a sample
    pub fn getSampleDts(self: *const Self, sample_index: u32) u64 {
        if (self.fragmentSampleAt(sample_index)) |fs| return fs.dts;
        var dts: u64 = 0;
        var sample_count: u64 = 0;

        for (self.time_to_sample.items) |entry| {
            const next_count = std.math.add(u64, sample_count, entry.sample_count) catch break;
            if (next_count > sample_index) {
                dts = dts +| (@as(u64, sample_index) - sample_count) *| entry.sample_delta;
                break;
            }
            dts = dts +| @as(u64, entry.sample_count) *| entry.sample_delta;
            sample_count = next_count;
        }

        return dts;
    }

    /// Get presentation timestamp for a sample (DTS + composition offset)
    pub fn getSamplePts(self: *const Self, sample_index: u32) u64 {
        if (self.fragmentSampleAt(sample_index)) |fs| {
            if (fs.composition_offset >= 0) {
                return fs.dts +| @as(u64, @intCast(fs.composition_offset));
            } else {
                const neg: u64 = @abs(fs.composition_offset);
                return if (fs.dts >= neg) fs.dts - neg else 0;
            }
        }
        const dts = self.getSampleDts(sample_index);

        if (self.comp_time_to_sample) |ctts| {
            var sample_count: u64 = 0;
            for (ctts.items) |entry| {
                const next_count = std.math.add(u64, sample_count, entry.sample_count) catch break;
                if (next_count > sample_index) {
                    if (entry.sample_offset >= 0) {
                        return dts +| @as(u64, @intCast(entry.sample_offset));
                    } else {
                        const neg: u64 = @abs(entry.sample_offset);
                        return if (dts >= neg) dts - neg else 0;
                    }
                }
                sample_count = next_count;
            }
        }

        return dts;
    }
};

// ============================================================================
// MP4 Reader
// ============================================================================

pub const Mp4Reader = struct {
    source: *Source,
    allocator: std.mem.Allocator,

    // Parsed data
    file_size: u64,
    brand: [4]u8,
    compatible_brands: std.ArrayList([4]u8),
    timescale: u32, // Movie timescale
    duration: u64, // Movie duration in timescale units

    // Tracks
    tracks: std.ArrayList(Track),
    track_extends: std.ArrayList(TrackExtends),

    // Fragmentation state (fMP4 / CMAF)
    is_fragmented: bool,
    fragment_count: u32,

    // mdat location
    mdat_offset: u64,
    mdat_size: u64,

    const Self = @This();

    pub const Track = struct {
        info: TrackInfo,
        sample_table: SampleTable,
    };

    pub fn init(allocator: std.mem.Allocator, src: *Source) Self {
        return Self{
            .source = src,
            .allocator = allocator,
            .file_size = 0,
            .brand = [_]u8{ 0, 0, 0, 0 },
            .compatible_brands = .empty,
            .timescale = 0,
            .duration = 0,
            .tracks = .empty,
            .track_extends = .empty,
            .is_fragmented = false,
            .fragment_count = 0,
            .mdat_offset = 0,
            .mdat_size = 0,
        };
    }

    pub fn deinit(self: *Self) void {
        self.compatible_brands.deinit(self.allocator);
        for (self.tracks.items) |*track| {
            track.sample_table.deinit();
            if (track.info.codec_config) |config| {
                self.allocator.free(config);
            }
        }
        self.tracks.deinit(self.allocator);
        self.track_extends.deinit(self.allocator);
    }

    /// Parse the MP4 file structure (including fragmented fMP4/CMAF `mvex` + `moof` boxes)
    pub fn parse(self: *Self) !void {
        // Get file size
        self.file_size = self.source.size() orelse return VideoError.NotSeekable;

        // Parse top-level boxes
        var offset: u64 = 0;
        while (offset < self.file_size) {
            const header = try self.readBoxHeader(offset);

            switch (header.box_type) {
                .ftyp => try self.parseFtyp(header),
                .moov => try self.parseMoov(header),
                .moof => try self.parseMoof(header, offset),
                .mdat => {
                    self.mdat_offset = header.data_offset;
                    self.mdat_size = header.dataSize();
                },
                else => {}, // Skip unknown boxes
            }

            offset += header.size;
            if (header.size == 0) break; // Size 0 means extends to EOF
        }

        // Validate we found required boxes
        if (self.timescale == 0) {
            return VideoError.MissingRequiredAtom;
        }

        // For live/fragmented MP4 where mvhd.duration == 0, derive duration from track fragments
        if (self.duration == 0 and self.is_fragmented) {
            var max_dur_movie: u64 = 0;
            for (self.tracks.items) |*track| {
                if (track.info.timescale > 0 and track.info.duration > 0) {
                    const scaled = (@as(u128, track.info.duration) * self.timescale) / track.info.timescale;
                    max_dur_movie = @max(max_dur_movie, @as(u64, @intCast(@min(scaled, std.math.maxInt(u64)))));
                }
            }
            self.duration = max_dur_movie;
        }
    }

    /// Read box header at given offset
    fn readBoxHeader(self: *Self, offset: u64) !BoxHeader {
        if (offset > self.file_size or self.file_size - offset < 8) {
            return VideoError.TruncatedData;
        }
        try self.source.seekTo(offset);

        // Read size and type
        var header_buf: [8]u8 = undefined;
        const bytes_read = try self.source.read(&header_buf);
        if (bytes_read < 8) return VideoError.TruncatedData;

        var size: u64 = std.mem.readInt(u32, header_buf[0..4], .big);
        const box_type = BoxType.fromBytes(header_buf[4..8].*);
        var header_size: u8 = 8;

        // Handle extended size
        if (size == 1) {
            if (self.file_size - offset < 16) return VideoError.TruncatedData;
            var ext_buf: [8]u8 = undefined;
            const ext_read = try self.source.read(&ext_buf);
            if (ext_read < 8) return VideoError.TruncatedData;
            size = std.mem.readInt(u64, &ext_buf, .big);
            header_size = 16;
        } else if (size == 0) {
            // Box extends to end of file
            size = self.file_size - offset;
        }

        // Validate box size against header and file bounds to prevent underflow/overflow
        if (size < header_size or size > self.file_size - offset) {
            return VideoError.InvalidHeader;
        }

        return BoxHeader{
            .box_type = box_type,
            .size = size,
            .header_size = header_size,
            .data_offset = offset + header_size,
        };
    }

    fn readExact(self: *Self, buf: []u8) !void {
        const n = try self.source.read(buf);
        if (n < buf.len) return VideoError.TruncatedData;
    }

    /// Parse ftyp box
    fn parseFtyp(self: *Self, header: BoxHeader) !void {
        if (header.dataSize() < 8) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [8]u8 = undefined;
        try self.readExact(&buf);

        @memcpy(&self.brand, buf[0..4]);
        // buf[4..8] is minor_version

        // Read compatible brands
        const remaining = header.dataSize() - 8;
        var i: u64 = 0;
        while (i + 4 <= remaining) : (i += 4) {
            var brand: [4]u8 = undefined;
            const read = try self.source.read(&brand);
            if (read < 4) break;
            try self.compatible_brands.append(self.allocator, brand);
        }
    }

    /// Parse moov box (movie container)
    fn parseMoov(self: *Self, header: BoxHeader) !void {
        var offset = header.data_offset;
        const end = header.data_offset + header.dataSize();

        while (offset + 8 <= end) {
            const child = try self.readBoxHeader(offset);
            if (child.size > end - offset) return VideoError.InvalidHeader;

            switch (child.box_type) {
                .mvhd => try self.parseMvhd(child),
                .trak => try self.parseTrak(child),
                .mvex => try self.parseMvex(child),
                .udta => {}, // User data - skip for now
                .meta => {}, // Metadata - skip for now
                else => {},
            }

            offset += child.size;
            if (child.size == 0) break;
        }

        for (self.tracks.items) |*track| {
            track.sample_table.base_sample_count = track.sample_table.total_samples;
        }
    }

    /// Parse mvex box (movie extends, containing per-track trex defaults)
    fn parseMvex(self: *Self, header: BoxHeader) !void {
        self.is_fragmented = true;
        var offset = header.data_offset;
        const end = header.data_offset + header.dataSize();

        while (offset + 8 <= end) {
            const child = try self.readBoxHeader(offset);
            if (child.size > end - offset) return VideoError.InvalidHeader;

            if (child.box_type == .trex and child.dataSize() >= 24) {
                try self.source.seekTo(child.data_offset);
                var buf: [24]u8 = undefined;
                try self.readExact(&buf);
                try self.track_extends.append(self.allocator, .{
                    .track_id = std.mem.readInt(u32, buf[4..8], .big),
                    .default_sample_description_index = std.mem.readInt(u32, buf[8..12], .big),
                    .default_sample_duration = std.mem.readInt(u32, buf[12..16], .big),
                    .default_sample_size = std.mem.readInt(u32, buf[16..20], .big),
                    .default_sample_flags = std.mem.readInt(u32, buf[20..24], .big),
                });
            }

            offset += child.size;
            if (child.size == 0) break;
        }
    }

    fn findTrackById(self: *Self, track_id: u32) ?*Track {
        for (self.tracks.items) |*track| {
            if (track.info.track_id == track_id) return track;
        }
        return null;
    }

    fn findTrexById(self: *const Self, track_id: u32) TrackExtends {
        for (self.track_extends.items) |trex| {
            if (trex.track_id == track_id) return trex;
        }
        return .{ .track_id = track_id };
    }

    /// Parse moof box (movie fragment) and append its track-run samples to matching tracks
    fn parseMoof(self: *Self, header: BoxHeader, moof_offset: u64) !void {
        self.is_fragmented = true;
        self.fragment_count +|= 1;

        var offset = header.data_offset;
        const end = header.data_offset + header.dataSize();

        while (offset + 8 <= end) {
            const child = try self.readBoxHeader(offset);
            if (child.size > end - offset) return VideoError.InvalidHeader;

            if (child.box_type == .traf) {
                try self.parseTraf(child, moof_offset);
            }

            offset += child.size;
            if (child.size == 0) break;
        }
    }

    fn parseTraf(self: *Self, header: BoxHeader, moof_offset: u64) !void {
        var offset = header.data_offset;
        const end = header.data_offset + header.dataSize();

        var track_id: ?u32 = null;
        var base_data_offset: u64 = moof_offset;
        var default_duration: ?u32 = null;
        var default_size: ?u32 = null;
        var default_flags: ?u32 = null;
        var base_dts: ?u64 = null;
        var implicit_data_pos: u64 = moof_offset;

        while (offset + 8 <= end) {
            const child = try self.readBoxHeader(offset);
            if (child.size > end - offset) return VideoError.InvalidHeader;

            switch (child.box_type) {
                .tfhd => {
                    if (child.dataSize() < 8) return VideoError.TruncatedData;
                    try self.source.seekTo(child.data_offset);
                    var hdr_buf: [8]u8 = undefined;
                    try self.readExact(&hdr_buf);
                    const flags: u32 = (@as(u32, hdr_buf[1]) << 16) | (@as(u32, hdr_buf[2]) << 8) | hdr_buf[3];
                    track_id = std.mem.readInt(u32, hdr_buf[4..8], .big);

                    var pos: u64 = 8;
                    const data_len = child.dataSize();

                    if ((flags & 0x000001) != 0) { // base-data-offset-present
                        if (data_len - pos < 8) return VideoError.TruncatedData;
                        var b8: [8]u8 = undefined;
                        try self.readExact(&b8);
                        base_data_offset = std.mem.readInt(u64, &b8, .big);
                        implicit_data_pos = base_data_offset;
                        pos += 8;
                    } else if ((flags & 0x020000) != 0) { // default-base-is-moof
                        base_data_offset = moof_offset;
                        implicit_data_pos = moof_offset;
                    }
                    if ((flags & 0x000002) != 0) { // sample-description-index-present
                        if (data_len - pos < 4) return VideoError.TruncatedData;
                        var skip4: [4]u8 = undefined;
                        try self.readExact(&skip4);
                        pos += 4;
                    }
                    if ((flags & 0x000008) != 0) { // default-sample-duration-present
                        if (data_len - pos < 4) return VideoError.TruncatedData;
                        var b4: [4]u8 = undefined;
                        try self.readExact(&b4);
                        default_duration = std.mem.readInt(u32, &b4, .big);
                        pos += 4;
                    }
                    if ((flags & 0x000010) != 0) { // default-sample-size-present
                        if (data_len - pos < 4) return VideoError.TruncatedData;
                        var b4: [4]u8 = undefined;
                        try self.readExact(&b4);
                        default_size = std.mem.readInt(u32, &b4, .big);
                        pos += 4;
                    }
                    if ((flags & 0x000020) != 0) { // default-sample-flags-present
                        if (data_len - pos < 4) return VideoError.TruncatedData;
                        var b4: [4]u8 = undefined;
                        try self.readExact(&b4);
                        default_flags = std.mem.readInt(u32, &b4, .big);
                        pos += 4;
                    }
                },
                .tfdt => {
                    if (child.dataSize() < 8) return VideoError.TruncatedData;
                    try self.source.seekTo(child.data_offset);
                    var vf: [4]u8 = undefined;
                    try self.readExact(&vf);
                    const ver = vf[0];
                    if (ver == 1) {
                        if (child.dataSize() < 12) return VideoError.TruncatedData;
                        var b8: [8]u8 = undefined;
                        try self.readExact(&b8);
                        base_dts = std.mem.readInt(u64, &b8, .big);
                    } else {
                        var b4: [4]u8 = undefined;
                        try self.readExact(&b4);
                        base_dts = std.mem.readInt(u32, &b4, .big);
                    }
                },
                .trun => {
                    const tid = track_id orelse {
                        offset += child.size;
                        continue;
                    };
                    const track = self.findTrackById(tid) orelse {
                        offset += child.size;
                        continue;
                    };
                    const trex = self.findTrexById(tid);
                    const def_dur = default_duration orelse trex.default_sample_duration;
                    const def_sz = default_size orelse trex.default_sample_size;
                    const def_fl = default_flags orelse trex.default_sample_flags;

                    var cur_dts: u64 = base_dts orelse blk: {
                        if (track.sample_table.fragment_samples.items.len > 0) {
                            const last = track.sample_table.fragment_samples.items[track.sample_table.fragment_samples.items.len - 1];
                            break :blk last.dts +| last.duration;
                        }
                        break :blk track.info.duration;
                    };

                    try self.parseTrun(
                        child,
                        track,
                        base_data_offset,
                        &implicit_data_pos,
                        &cur_dts,
                        def_dur,
                        def_sz,
                        def_fl,
                    );
                    base_dts = cur_dts;
                },
                else => {},
            }

            offset += child.size;
            if (child.size == 0) break;
        }
    }

    fn parseTrun(
        self: *Self,
        header: BoxHeader,
        track: *Track,
        base_data_offset: u64,
        implicit_data_pos: *u64,
        cur_dts: *u64,
        default_duration: u32,
        default_size: u32,
        default_flags: u32,
    ) !void {
        const data_len = header.dataSize();
        if (data_len < 8) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var hdr_buf: [8]u8 = undefined;
        try self.readExact(&hdr_buf);
        const version = hdr_buf[0];
        const flags: u32 = (@as(u32, hdr_buf[1]) << 16) | (@as(u32, hdr_buf[2]) << 8) | hdr_buf[3];
        const sample_count = std.mem.readInt(u32, hdr_buf[4..8], .big);

        var pos: u64 = 8;
        var run_offset: u64 = implicit_data_pos.*;

        if ((flags & 0x000001) != 0) { // data-offset-present
            if (data_len - pos < 4) return VideoError.TruncatedData;
            var b4: [4]u8 = undefined;
            try self.readExact(&b4);
            const rel: i32 = std.mem.readInt(i32, &b4, .big);
            const sum: i128 = @as(i128, base_data_offset) + @as(i128, rel);
            if (sum < 0 or sum > self.file_size) return VideoError.InvalidHeader;
            run_offset = @intCast(sum);
            pos += 4;
        }

        var first_sample_flags: ?u32 = null;
        if ((flags & 0x000004) != 0) { // first-sample-flags-present
            if (data_len - pos < 4) return VideoError.TruncatedData;
            var b4: [4]u8 = undefined;
            try self.readExact(&b4);
            first_sample_flags = std.mem.readInt(u32, &b4, .big);
            pos += 4;
        }

        const has_dur = (flags & 0x000100) != 0;
        const has_size = (flags & 0x000200) != 0;
        const has_flags = (flags & 0x000400) != 0;
        const has_cto = (flags & 0x000800) != 0;

        const per_sample_bytes: u64 = (@as(u64, @intFromBool(has_dur)) +
            @as(u64, @intFromBool(has_size)) +
            @as(u64, @intFromBool(has_flags)) +
            @as(u64, @intFromBool(has_cto))) * 4;

        if (per_sample_bytes > 0) {
            if (@as(u64, sample_count) * per_sample_bytes > data_len - pos) {
                return VideoError.TruncatedData;
            }
        } else if (sample_count > 1_000_000) {
            return VideoError.InvalidHeader;
        }

        const MAX_TRUN_SAMPLES: u32 = 250_000;
        const bounded_count = @min(sample_count, MAX_TRUN_SAMPLES);
        try track.sample_table.fragment_samples.ensureUnusedCapacity(self.allocator, bounded_count);

        var i: u32 = 0;
        while (i < bounded_count) : (i += 1) {
            var dur: u32 = default_duration;
            var sz: u32 = default_size;
            var sflags: u32 = if (i == 0 and first_sample_flags != null) first_sample_flags.? else default_flags;
            var cto: i32 = 0;

            if (has_dur) {
                var b4: [4]u8 = undefined;
                try self.readExact(&b4);
                dur = std.mem.readInt(u32, &b4, .big);
            }
            if (has_size) {
                var b4: [4]u8 = undefined;
                try self.readExact(&b4);
                sz = std.mem.readInt(u32, &b4, .big);
            }
            if (has_flags) {
                var b4: [4]u8 = undefined;
                try self.readExact(&b4);
                sflags = std.mem.readInt(u32, &b4, .big);
            }
            if (has_cto) {
                var b4: [4]u8 = undefined;
                try self.readExact(&b4);
                cto = if (version == 0)
                    @intCast(@min(std.mem.readInt(u32, &b4, .big), @as(u32, std.math.maxInt(i32))))
                else
                    std.mem.readInt(i32, &b4, .big);
            }

            if (run_offset > self.file_size or sz > self.file_size - run_offset) {
                return VideoError.TruncatedData;
            }

            // ISO/IEC 14496-12 sample_flags bit 16 = sample_is_non_sync_sample
            const is_keyframe = (sflags & 0x00010000) == 0;

            try track.sample_table.fragment_samples.append(self.allocator, .{
                .offset = run_offset,
                .size = sz,
                .duration = dur,
                .dts = cur_dts.*,
                .composition_offset = cto,
                .is_keyframe = is_keyframe,
            });

            run_offset += sz;
            cur_dts.* +|= dur;
            track.info.duration +|= dur;
            track.sample_table.total_samples +|= 1;
        }

        implicit_data_pos.* = run_offset;
    }

    /// Parse mvhd box (movie header)
    fn parseMvhd(self: *Self, header: BoxHeader) !void {
        if (header.dataSize() < 20) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var ver_buf: [4]u8 = undefined;
        try self.readExact(&ver_buf);
        const version = ver_buf[0];

        if (version == 0) {
            if (header.dataSize() < 20) return VideoError.TruncatedData;
            var buf: [16]u8 = undefined;
            try self.readExact(&buf);
            // 32-bit times (offsets 12..20 from box data start -> 8..16 here)
            self.timescale = std.mem.readInt(u32, buf[8..12], .big);
            self.duration = std.mem.readInt(u32, buf[12..16], .big);
        } else {
            if (header.dataSize() < 32) return VideoError.TruncatedData;
            var buf: [28]u8 = undefined;
            try self.readExact(&buf);
            // 64-bit times (version 1)
            self.timescale = std.mem.readInt(u32, buf[16..20], .big);
            self.duration = std.mem.readInt(u64, buf[20..28], .big);
        }
    }

    /// Parse trak box (track)
    fn parseTrak(self: *Self, header: BoxHeader) !void {
        var track = Track{
            .info = TrackInfo{
                .track_id = 0,
                .track_type = .other,
                .duration = 0,
                .timescale = 0,
                .width = 0,
                .height = 0,
                .video_codec = .unknown,
                .channels = 0,
                .sample_rate = 0,
                .bits_per_sample = 0,
                .audio_codec = .unknown,
                .codec_config = null,
            },
            .sample_table = SampleTable.init(self.allocator),
        };
        errdefer {
            track.sample_table.deinit();
            if (track.info.codec_config) |cfg| self.allocator.free(cfg);
        }

        var offset = header.data_offset;
        const end = header.data_offset + header.dataSize();

        while (offset + 8 <= end) {
            const child = try self.readBoxHeader(offset);
            if (child.size > end - offset) return VideoError.InvalidHeader;

            switch (child.box_type) {
                .tkhd => try self.parseTkhd(child, &track.info),
                .mdia => try self.parseMdia(child, &track),
                else => {},
            }

            offset += child.size;
            if (child.size == 0) break;
        }

        try self.tracks.append(self.allocator, track);
    }

    /// Parse tkhd box (track header)
    fn parseTkhd(self: *Self, header: BoxHeader, info: *TrackInfo) !void {
        if (header.dataSize() < 84) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var ver_buf: [1]u8 = undefined;
        try self.readExact(&ver_buf);
        const version = ver_buf[0];

        try self.source.seekTo(header.data_offset);
        if (version == 0) {
            var buf: [84]u8 = undefined;
            try self.readExact(&buf);
            info.track_id = std.mem.readInt(u32, buf[12..16], .big);
            info.duration = std.mem.readInt(u32, buf[20..24], .big);
            // Width and height are 16.16 fixed point at bytes 76-84
            info.width = @intCast(std.mem.readInt(u32, buf[76..80], .big) >> 16);
            info.height = @intCast(std.mem.readInt(u32, buf[80..84], .big) >> 16);
        } else {
            if (header.dataSize() < 92) return VideoError.TruncatedData;
            var buf: [92]u8 = undefined;
            try self.readExact(&buf);
            info.track_id = std.mem.readInt(u32, buf[20..24], .big);
            info.duration = std.mem.readInt(u64, buf[28..36], .big);
            info.width = @intCast(std.mem.readInt(u32, buf[84..88], .big) >> 16);
            info.height = @intCast(std.mem.readInt(u32, buf[88..92], .big) >> 16);
        }
    }

    /// Parse mdia box (media)
    fn parseMdia(self: *Self, header: BoxHeader, track: *Track) !void {
        var offset = header.data_offset;
        const end = header.data_offset + header.dataSize();

        while (offset + 8 <= end) {
            const child = try self.readBoxHeader(offset);
            if (child.size > end - offset) return VideoError.InvalidHeader;

            switch (child.box_type) {
                .mdhd => try self.parseMdhd(child, &track.info),
                .hdlr => try self.parseHdlr(child, &track.info),
                .minf => try self.parseMinf(child, track),
                else => {},
            }

            offset += child.size;
            if (child.size == 0) break;
        }
    }

    /// Parse mdhd box (media header)
    fn parseMdhd(self: *Self, header: BoxHeader, info: *TrackInfo) !void {
        if (header.dataSize() < 20) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var ver_buf: [1]u8 = undefined;
        try self.readExact(&ver_buf);
        const version = ver_buf[0];

        try self.source.seekTo(header.data_offset);
        if (version == 0) {
            var buf: [20]u8 = undefined;
            try self.readExact(&buf);
            info.timescale = std.mem.readInt(u32, buf[12..16], .big);
            info.duration = std.mem.readInt(u32, buf[16..20], .big);
        } else {
            if (header.dataSize() < 32) return VideoError.TruncatedData;
            var buf: [32]u8 = undefined;
            try self.readExact(&buf);
            info.timescale = std.mem.readInt(u32, buf[20..24], .big);
            info.duration = std.mem.readInt(u64, buf[24..32], .big);
        }
    }

    /// Parse hdlr box (handler reference)
    fn parseHdlr(self: *Self, header: BoxHeader, info: *TrackInfo) !void {
        if (header.dataSize() < 12) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [12]u8 = undefined;
        try self.readExact(&buf);

        const handler_type = buf[8..12];

        if (std.mem.eql(u8, handler_type, "vide")) {
            info.track_type = .video;
        } else if (std.mem.eql(u8, handler_type, "soun")) {
            info.track_type = .audio;
        } else if (std.mem.eql(u8, handler_type, "subt") or std.mem.eql(u8, handler_type, "text")) {
            info.track_type = .subtitle;
        } else if (std.mem.eql(u8, handler_type, "hint")) {
            info.track_type = .hint;
        }
    }

    /// Parse minf box (media information)
    fn parseMinf(self: *Self, header: BoxHeader, track: *Track) !void {
        var offset = header.data_offset;
        const end = header.data_offset + header.dataSize();

        while (offset + 8 <= end) {
            const child = try self.readBoxHeader(offset);
            if (child.size > end - offset) return VideoError.InvalidHeader;

            switch (child.box_type) {
                .stbl => try self.parseStbl(child, track),
                else => {},
            }

            offset += child.size;
            if (child.size == 0) break;
        }
    }

    /// Parse stbl box (sample table)
    fn parseStbl(self: *Self, header: BoxHeader, track: *Track) !void {
        var offset = header.data_offset;
        const end = header.data_offset + header.dataSize();

        while (offset + 8 <= end) {
            const child = try self.readBoxHeader(offset);
            if (child.size > end - offset) return VideoError.InvalidHeader;

            switch (child.box_type) {
                .stsd => try self.parseStsd(child, &track.info),
                .stts => try self.parseStts(child, &track.sample_table),
                .ctts => try self.parseCtts(child, &track.sample_table),
                .stsc => try self.parseStsc(child, &track.sample_table),
                .stsz => try self.parseStsz(child, &track.sample_table),
                .stco => try self.parseStco(child, &track.sample_table),
                .co64 => try self.parseCo64(child, &track.sample_table),
                .stss => try self.parseStss(child, &track.sample_table),
                else => {},
            }

            offset += child.size;
            if (child.size == 0) break;
        }
    }

    /// Parse stsd box (sample description)
    fn parseStsd(self: *Self, header: BoxHeader, info: *TrackInfo) !void {
        if (header.dataSize() < 8) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [8]u8 = undefined;
        try self.readExact(&buf);

        const entry_count = std.mem.readInt(u32, buf[4..8], .big);
        if (entry_count == 0 or header.dataSize() < 16) return;

        // Read first sample entry
        const entry_header = try self.readBoxHeader(header.data_offset + 8);
        if (entry_header.size > header.dataSize() - 8) return VideoError.InvalidHeader;

        switch (entry_header.box_type) {
            // Video codecs
            .avc1, .avc3 => {
                info.video_codec = .h264;
                try self.parseVisualSampleEntry(entry_header, info);
            },
            .hev1, .hvc1 => {
                info.video_codec = .hevc;
                try self.parseVisualSampleEntry(entry_header, info);
            },
            .vp09 => {
                info.video_codec = .vp9;
                try self.parseVisualSampleEntry(entry_header, info);
            },
            .av01 => {
                info.video_codec = .av1;
                try self.parseVisualSampleEntry(entry_header, info);
            },

            // Audio codecs
            .mp4a => {
                info.audio_codec = .aac;
                try self.parseAudioSampleEntry(entry_header, info);
            },
            .Opus => {
                info.audio_codec = .opus;
                try self.parseAudioSampleEntry(entry_header, info);
            },
            .fLaC => {
                info.audio_codec = .flac;
                try self.parseAudioSampleEntry(entry_header, info);
            },
            .alac => {
                info.audio_codec = .alac;
                try self.parseAudioSampleEntry(entry_header, info);
            },
            else => {},
        }
    }

    fn readCodecConfig(self: *Self, child: BoxHeader, info: *TrackInfo) !void {
        const config_size = child.dataSize();
        if (config_size == 0 or config_size >= 1024 * 1024) return;
        const config = try self.allocator.alloc(u8, @intCast(config_size));
        errdefer self.allocator.free(config);
        try self.source.seekTo(child.data_offset);
        try self.readExact(config);
        if (info.codec_config) |old| self.allocator.free(old);
        info.codec_config = config;
    }

    /// Parse visual sample entry (video codec config)
    fn parseVisualSampleEntry(self: *Self, header: BoxHeader, info: *TrackInfo) !void {
        if (header.dataSize() < 78) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [78]u8 = undefined;
        try self.readExact(&buf);

        // Width and height at bytes 24-28
        info.width = std.mem.readInt(u16, buf[24..26], .big);
        info.height = std.mem.readInt(u16, buf[26..28], .big);

        // Parse child boxes for codec config
        var offset = header.data_offset + 78;
        const end = header.data_offset + header.dataSize();

        while (offset + 8 <= end) {
            const child = try self.readBoxHeader(offset);
            if (child.size > end - offset) return VideoError.InvalidHeader;

            switch (child.box_type) {
                .avcC, .hvcC, .vpcC, .av1C => try self.readCodecConfig(child, info),
                else => {},
            }

            offset += child.size;
            if (child.size == 0) break;
        }
    }

    /// Parse audio sample entry
    fn parseAudioSampleEntry(self: *Self, header: BoxHeader, info: *TrackInfo) !void {
        if (header.dataSize() < 28) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [28]u8 = undefined;
        try self.readExact(&buf);

        // Channels at bytes 16-18, sample rate at 24-28 (16.16 fixed point)
        const channels_u16 = std.mem.readInt(u16, buf[16..18], .big);
        info.channels = @intCast(@min(channels_u16, std.math.maxInt(u8)));
        info.bits_per_sample = std.mem.readInt(u16, buf[18..20], .big);
        info.sample_rate = std.mem.readInt(u32, buf[24..28], .big) >> 16;

        // Parse child boxes for codec config (esds for AAC)
        var offset = header.data_offset + 28;
        const end = header.data_offset + header.dataSize();

        while (offset + 8 <= end) {
            const child = try self.readBoxHeader(offset);
            if (child.size > end - offset) return VideoError.InvalidHeader;

            switch (child.box_type) {
                .esds, .dOps, .dfLa => try self.readCodecConfig(child, info),
                else => {},
            }

            offset += child.size;
            if (child.size == 0) break;
        }
    }

    /// Parse stts box (time-to-sample)
    fn parseStts(self: *Self, header: BoxHeader, stbl: *SampleTable) !void {
        if (header.dataSize() < 8) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [8]u8 = undefined;
        try self.readExact(&buf);

        const entry_count = std.mem.readInt(u32, buf[4..8], .big);
        if (@as(u64, entry_count) * 8 > header.dataSize() - 8) return VideoError.TruncatedData;

        var total_samples: u64 = 0;
        var i: u32 = 0;
        while (i < entry_count) : (i += 1) {
            var entry_buf: [8]u8 = undefined;
            try self.readExact(&entry_buf);

            const entry = SttsEntry{
                .sample_count = std.mem.readInt(u32, entry_buf[0..4], .big),
                .sample_delta = std.mem.readInt(u32, entry_buf[4..8], .big),
            };
            total_samples = std.math.add(u64, total_samples, entry.sample_count) catch return VideoError.InvalidHeader;
            try stbl.time_to_sample.append(self.allocator, entry);
        }
        stbl.total_samples = @intCast(@min(total_samples, std.math.maxInt(u32)));
    }

    /// Parse ctts box (composition time-to-sample)
    fn parseCtts(self: *Self, header: BoxHeader, stbl: *SampleTable) !void {
        if (header.dataSize() < 8) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [8]u8 = undefined;
        try self.readExact(&buf);

        const version = buf[0];
        const entry_count = std.mem.readInt(u32, buf[4..8], .big);
        if (@as(u64, entry_count) * 8 > header.dataSize() - 8) return VideoError.TruncatedData;

        var ctts: std.ArrayList(CttsEntry) = .empty;
        errdefer ctts.deinit(self.allocator);

        var i: u32 = 0;
        while (i < entry_count) : (i += 1) {
            var entry_buf: [8]u8 = undefined;
            try self.readExact(&entry_buf);

            const sample_offset: i32 = if (version == 0) blk: {
                const raw = std.mem.readInt(u32, entry_buf[4..8], .big);
                break :blk @intCast(@min(raw, @as(u32, std.math.maxInt(i32))));
            } else std.mem.readInt(i32, entry_buf[4..8], .big);

            const entry = CttsEntry{
                .sample_count = std.mem.readInt(u32, entry_buf[0..4], .big),
                .sample_offset = sample_offset,
            };
            try ctts.append(self.allocator, entry);
        }
        if (stbl.comp_time_to_sample) |*old| old.deinit(self.allocator);
        stbl.comp_time_to_sample = ctts;
    }

    /// Parse stsc box (sample-to-chunk)
    fn parseStsc(self: *Self, header: BoxHeader, stbl: *SampleTable) !void {
        if (header.dataSize() < 8) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [8]u8 = undefined;
        try self.readExact(&buf);

        const entry_count = std.mem.readInt(u32, buf[4..8], .big);
        if (@as(u64, entry_count) * 12 > header.dataSize() - 8) return VideoError.TruncatedData;

        var i: u32 = 0;
        while (i < entry_count) : (i += 1) {
            var entry_buf: [12]u8 = undefined;
            try self.readExact(&entry_buf);

            const entry = StscEntry{
                .first_chunk = std.mem.readInt(u32, entry_buf[0..4], .big),
                .samples_per_chunk = std.mem.readInt(u32, entry_buf[4..8], .big),
                .sample_description_index = std.mem.readInt(u32, entry_buf[8..12], .big),
            };
            try stbl.sample_to_chunk.append(self.allocator, entry);
        }
    }

    /// Parse stsz box (sample sizes)
    fn parseStsz(self: *Self, header: BoxHeader, stbl: *SampleTable) !void {
        if (header.dataSize() < 12) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [12]u8 = undefined;
        try self.readExact(&buf);

        stbl.sample_size = std.mem.readInt(u32, buf[4..8], .big);
        const sample_count = std.mem.readInt(u32, buf[8..12], .big);

        if (stbl.sample_size == 0) {
            if (@as(u64, sample_count) * 4 > header.dataSize() - 12) return VideoError.TruncatedData;
            // Variable size samples
            var sizes: std.ArrayList(u32) = .empty;
            errdefer sizes.deinit(self.allocator);
            var i: u32 = 0;
            while (i < sample_count) : (i += 1) {
                var size_buf: [4]u8 = undefined;
                try self.readExact(&size_buf);
                try sizes.append(self.allocator, std.mem.readInt(u32, &size_buf, .big));
            }
            if (stbl.sample_sizes) |*old| old.deinit(self.allocator);
            stbl.sample_sizes = sizes;
        }

        if (stbl.total_samples == 0) {
            stbl.total_samples = sample_count;
        }
    }

    /// Parse stco box (chunk offsets 32-bit)
    fn parseStco(self: *Self, header: BoxHeader, stbl: *SampleTable) !void {
        if (header.dataSize() < 8) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [8]u8 = undefined;
        try self.readExact(&buf);

        const entry_count = std.mem.readInt(u32, buf[4..8], .big);
        if (@as(u64, entry_count) * 4 > header.dataSize() - 8) return VideoError.TruncatedData;

        var i: u32 = 0;
        while (i < entry_count) : (i += 1) {
            var offset_buf: [4]u8 = undefined;
            try self.readExact(&offset_buf);
            try stbl.chunk_offsets.append(self.allocator, std.mem.readInt(u32, &offset_buf, .big));
        }
    }

    /// Parse co64 box (chunk offsets 64-bit)
    fn parseCo64(self: *Self, header: BoxHeader, stbl: *SampleTable) !void {
        if (header.dataSize() < 8) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [8]u8 = undefined;
        try self.readExact(&buf);

        const entry_count = std.mem.readInt(u32, buf[4..8], .big);
        if (@as(u64, entry_count) * 8 > header.dataSize() - 8) return VideoError.TruncatedData;

        var i: u32 = 0;
        while (i < entry_count) : (i += 1) {
            var offset_buf: [8]u8 = undefined;
            try self.readExact(&offset_buf);
            try stbl.chunk_offsets.append(self.allocator, std.mem.readInt(u64, &offset_buf, .big));
        }
    }

    /// Parse stss box (sync samples / keyframes)
    fn parseStss(self: *Self, header: BoxHeader, stbl: *SampleTable) !void {
        if (header.dataSize() < 8) return VideoError.TruncatedData;
        try self.source.seekTo(header.data_offset);

        var buf: [8]u8 = undefined;
        try self.readExact(&buf);

        const entry_count = std.mem.readInt(u32, buf[4..8], .big);
        if (@as(u64, entry_count) * 4 > header.dataSize() - 8) return VideoError.TruncatedData;

        var ss: std.ArrayList(u32) = .empty;
        errdefer ss.deinit(self.allocator);
        var i: u32 = 0;
        while (i < entry_count) : (i += 1) {
            var sample_buf: [4]u8 = undefined;
            try self.readExact(&sample_buf);
            try ss.append(self.allocator, std.mem.readInt(u32, &sample_buf, .big));
        }
        if (stbl.sync_samples) |*old| old.deinit(self.allocator);
        stbl.sync_samples = ss;
    }

    // ========================================================================
    // Public API
    // ========================================================================

    /// Get number of tracks
    pub fn getTrackCount(self: *const Self) usize {
        return self.tracks.items.len;
    }

    /// Get track info
    pub fn getTrack(self: *const Self, index: usize) ?*const Track {
        if (index >= self.tracks.items.len) return null;
        return &self.tracks.items[index];
    }

    /// Get video track (first one found)
    pub fn getVideoTrack(self: *const Self) ?*const Track {
        for (self.tracks.items) |*track| {
            if (track.info.track_type == .video) return track;
        }
        return null;
    }

    /// Get audio track (first one found)
    pub fn getAudioTrack(self: *const Self) ?*const Track {
        for (self.tracks.items) |*track| {
            if (track.info.track_type == .audio) return track;
        }
        return null;
    }

    /// Get duration in seconds
    pub fn getDuration(self: *const Self) f64 {
        if (self.timescale == 0) return 0;
        return @as(f64, @floatFromInt(self.duration)) / @as(f64, @floatFromInt(self.timescale));
    }

    /// Read sample data
    pub fn readSample(self: *Self, track_index: usize, sample_index: u32, buffer: []u8) !usize {
        if (track_index >= self.tracks.items.len) return VideoError.InvalidStreamIndex;

        const track = &self.tracks.items[track_index];
        const offset = track.sample_table.getSampleOffset(sample_index) orelse return VideoError.InvalidArgument;
        const size = track.sample_table.getSampleSize(sample_index) orelse return VideoError.InvalidArgument;

        if (buffer.len < size) return VideoError.BufferTooSmall;

        try self.source.seekTo(offset);
        return try self.source.read(buffer[0..size]);
    }
};

// ============================================================================
// Tests
// ============================================================================

test "BoxType fourcc" {
    try std.testing.expectEqual(BoxType.ftyp, BoxType.fromBytes("ftyp".*));
    try std.testing.expectEqual(BoxType.moov, BoxType.fromBytes("moov".*));
    try std.testing.expectEqual(BoxType.mdat, BoxType.fromBytes("mdat".*));
    try std.testing.expectEqual(BoxType.avc1, BoxType.fromBytes("avc1".*));
    try std.testing.expectEqual(BoxType.mp4a, BoxType.fromBytes("mp4a".*));
}

test "BoxType toBytes roundtrip" {
    const types_to_test = [_]BoxType{ .ftyp, .moov, .mdat, .trak, .stbl };
    for (types_to_test) |bt| {
        const bytes = bt.toBytes();
        try std.testing.expectEqual(bt, BoxType.fromBytes(bytes));
    }
}

test "SampleTable init and deinit" {
    var stbl = SampleTable.init(std.testing.allocator);
    defer stbl.deinit();

    try stbl.time_to_sample.append(std.testing.allocator, .{
        .sample_count = 100,
        .sample_delta = 1024,
    });
    try stbl.chunk_offsets.append(std.testing.allocator, 1000);

    try std.testing.expectEqual(@as(usize, 1), stbl.time_to_sample.items.len);

    // Malformed minInt(i32) ctts offset must not panic
    var ctts: std.ArrayList(CttsEntry) = .empty;
    try ctts.append(std.testing.allocator, .{ .sample_count = 1, .sample_offset = std.math.minInt(i32) });
    stbl.comp_time_to_sample = ctts;
    try std.testing.expectEqual(@as(u64, 0), stbl.getSamplePts(0));

    // Malformed MP4 box with size < 8 must return InvalidHeader cleanly
    const bad_mp4 = [_]u8{ 0, 0, 0, 4, 'f', 't', 'y', 'p' };
    var bs = source.BufferSource.init(&bad_mp4);
    var src = bs.source();
    var reader = Mp4Reader.init(std.testing.allocator, &src);
    defer reader.deinit();
    try std.testing.expectError(VideoError.InvalidHeader, reader.parse());
}

test "Mp4Reader demuxes fragmented MP4 (fMP4/CMAF) moof/traf/trun segments cleanly" {
    const allocator = std.testing.allocator;
    const mux_mod = @import("mp4_muxer.zig");

    var fmux = mux_mod.FragmentedMp4Muxer.init(allocator, 90_000);
    defer fmux.deinit();

    const sps = [_]u8{ 0x67, 0x42, 0x00, 0x1E, 0x9A, 0x74, 0x05, 0x01, 0xED, 0x80 };
    const pps = [_]u8{ 0x68, 0xCE, 0x3C, 0x80 };
    const avcc = [_]u8{ 1, 0x42, 0x00, 0x1E, 0xFF, 0xE1, 0x00, @intCast(sps.len) } ++ sps ++ [_]u8{ 1, 0x00, @intCast(pps.len) } ++ pps;

    const vid_id = try fmux.addVideoTrack(.{
        .width = 640,
        .height = 360,
        .codec = .h264,
        .timescale = 90_000,
        .codec_config = &avcc,
    });
    const init_seg = try fmux.writeInitSegment();
    defer allocator.free(init_seg);

    const frame0 = [_]u8{ 0x00, 0x00, 0x00, 0x04, 0x65, 0x88, 0x84, 0x21 };
    const frame1 = [_]u8{ 0x00, 0x00, 0x00, 0x04, 0x41, 0x9A, 0x01, 0x02 };
    const frame2 = [_]u8{ 0x00, 0x00, 0x00, 0x04, 0x65, 0xAA, 0xBB, 0xCC };

    const frag1 = try fmux.writeFragment(vid_id, &.{
        .{ .data = &frame0, .duration = 3000, .pts = 3000, .dts = 0, .is_keyframe = true, .composition_offset = 3000 },
        .{ .data = &frame1, .duration = 3000, .pts = 3000, .dts = 3000, .is_keyframe = false, .composition_offset = 0 },
    });
    defer allocator.free(frag1);
    const frag2 = try fmux.writeFragment(vid_id, &.{
        .{ .data = &frame2, .duration = 3000, .pts = 6000, .dts = 6000, .is_keyframe = true, .composition_offset = 0 },
    });
    defer allocator.free(frag2);

    var combined: std.ArrayList(u8) = .empty;
    defer combined.deinit(allocator);
    try combined.appendSlice(allocator, init_seg);
    try combined.appendSlice(allocator, frag1);
    try combined.appendSlice(allocator, frag2);

    var bs = source.BufferSource.init(combined.items);
    var src = bs.source();
    var reader = Mp4Reader.init(allocator, &src);
    defer reader.deinit();
    try reader.parse();

    try std.testing.expect(reader.is_fragmented);
    try std.testing.expectEqual(@as(u32, 2), reader.fragment_count);
    try std.testing.expectEqual(@as(usize, 1), reader.getTrackCount());

    const track = reader.getVideoTrack() orelse return error.MissingTrack;
    try std.testing.expectEqual(@as(u32, 3), track.sample_table.total_samples);
    try std.testing.expect(track.sample_table.isSyncSample(0));
    try std.testing.expect(!track.sample_table.isSyncSample(1));
    try std.testing.expect(track.sample_table.isSyncSample(2));
    try std.testing.expectEqual(@as(u64, 0), track.sample_table.getSampleDts(0));
    try std.testing.expectEqual(@as(u64, 3000), track.sample_table.getSamplePts(0));
    try std.testing.expectEqual(@as(u64, 6000), track.sample_table.getSampleDts(2));
    try std.testing.expect(reader.getDuration() > 0.09);

    var sample_buf: [16]u8 = undefined;
    const n0 = try reader.readSample(0, 0, &sample_buf);
    try std.testing.expectEqualSlices(u8, &frame0, sample_buf[0..n0]);
    const n1 = try reader.readSample(0, 1, &sample_buf);
    try std.testing.expectEqualSlices(u8, &frame1, sample_buf[0..n1]);
    const n2 = try reader.readSample(0, 2, &sample_buf);
    try std.testing.expectEqualSlices(u8, &frame2, sample_buf[0..n2]);
}
