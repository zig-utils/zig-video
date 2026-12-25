//! Pure-Zig WebM / Matroska (EBML) container muxer.
//! Writes spec-compliant EBML Header, Segment, Info, Tracks, Clusters (SimpleBlocks),
//! and Cues, round-tripping cleanly with `WebmReader` and `probeMemory`.

const std = @import("std");
const webm = @import("webm.zig");

pub const DocType = enum {
    webm,
    matroska,

    pub fn asSlice(self: DocType) []const u8 {
        return switch (self) {
            .webm => "webm",
            .matroska => "matroska",
        };
    }
};

pub const VideoTrackSpec = struct {
    codec_id: []const u8 = webm.CodecId.V_VP9,
    width: u32,
    height: u32,
    codec_private: ?[]const u8 = null,
};

pub const AudioTrackSpec = struct {
    codec_id: []const u8 = webm.CodecId.A_OPUS,
    sample_rate: f64 = 48_000.0,
    channels: u8 = 2,
    bit_depth: u8 = 16,
    codec_private: ?[]const u8 = null,
};

pub const WebmMuxer = struct {
    allocator: std.mem.Allocator,
    doc_type: DocType = .webm,
    timecode_scale: u64 = 1_000_000, // 1 ms ticks
    cluster_max_duration_ms: u64 = 2_000,
    tracks: std.ArrayList(TrackEntry),
    clusters: std.ArrayList(Cluster),
    max_timestamp_ms: u64 = 0,

    const Self = @This();

    const TrackEntry = struct {
        number: u64,
        uid: u64,
        track_type: webm.TrackType,
        codec_id: []const u8,
        codec_private: ?[]const u8,
        width: u32 = 0,
        height: u32 = 0,
        sample_rate: f64 = 0.0,
        channels: u8 = 0,
        bit_depth: u8 = 0,
    };

    const SimpleBlock = struct {
        track_number: u64,
        relative_time_ms: i16,
        is_keyframe: bool,
        payload: []u8,
    };

    const Cluster = struct {
        timecode_ms: u64,
        blocks: std.ArrayList(SimpleBlock),
        has_keyframe: bool,
        keyframe_track: u64,
    };

    pub fn init(allocator: std.mem.Allocator, doc_type: DocType) Self {
        return .{
            .allocator = allocator,
            .doc_type = doc_type,
            .tracks = .empty,
            .clusters = .empty,
        };
    }

    pub fn deinit(self: *Self) void {
        for (self.tracks.items) |t| {
            self.allocator.free(t.codec_id);
            if (t.codec_private) |cp| self.allocator.free(cp);
        }
        self.tracks.deinit(self.allocator);

        for (self.clusters.items) |*c| {
            for (c.blocks.items) |b| self.allocator.free(b.payload);
            c.blocks.deinit(self.allocator);
        }
        self.clusters.deinit(self.allocator);
    }

    /// Add a video track and return its 1-based Matroska track number.
    pub fn addVideoTrack(self: *Self, spec: VideoTrackSpec) !u64 {
        const track_num: u64 = @intCast(self.tracks.items.len + 1);
        const codec_id = try self.allocator.dupe(u8, spec.codec_id);
        errdefer self.allocator.free(codec_id);
        const codec_priv = if (spec.codec_private) |cp| try self.allocator.dupe(u8, cp) else null;
        errdefer if (codec_priv) |cp| self.allocator.free(cp);

        try self.tracks.append(self.allocator, .{
            .number = track_num,
            .uid = track_num * 0x1001,
            .track_type = .video,
            .codec_id = codec_id,
            .codec_private = codec_priv,
            .width = spec.width,
            .height = spec.height,
        });
        return track_num;
    }

    /// Add an audio track and return its 1-based Matroska track number.
    pub fn addAudioTrack(self: *Self, spec: AudioTrackSpec) !u64 {
        const track_num: u64 = @intCast(self.tracks.items.len + 1);
        const codec_id = try self.allocator.dupe(u8, spec.codec_id);
        errdefer self.allocator.free(codec_id);
        const codec_priv = if (spec.codec_private) |cp| try self.allocator.dupe(u8, cp) else null;
        errdefer if (codec_priv) |cp| self.allocator.free(cp);

        try self.tracks.append(self.allocator, .{
            .number = track_num,
            .uid = track_num * 0x2002,
            .track_type = .audio,
            .codec_id = codec_id,
            .codec_private = codec_priv,
            .sample_rate = spec.sample_rate,
            .channels = spec.channels,
            .bit_depth = spec.bit_depth,
        });
        return track_num;
    }

    /// Append a media packet to the current (or newly started) Cluster.
    pub fn writePacket(self: *Self, track_number: u64, timestamp_ms: u64, data: []const u8, is_keyframe: bool) !void {
        if (track_number == 0 or track_number > self.tracks.items.len) return error.InvalidTrackNumber;

        const need_new_cluster = blk: {
            if (self.clusters.items.len == 0) break :blk true;
            const last = &self.clusters.items[self.clusters.items.len - 1];
            if (timestamp_ms < last.timecode_ms) break :blk true;
            const delta = timestamp_ms - last.timecode_ms;
            if (delta > 32767) break :blk true;
            if (is_keyframe and delta >= self.cluster_max_duration_ms) break :blk true;
            break :blk false;
        };

        if (need_new_cluster) {
            try self.clusters.append(self.allocator, .{
                .timecode_ms = timestamp_ms,
                .blocks = .empty,
                .has_keyframe = is_keyframe,
                .keyframe_track = track_number,
            });
        }

        const cluster = &self.clusters.items[self.clusters.items.len - 1];
        if (is_keyframe and !cluster.has_keyframe) {
            cluster.has_keyframe = true;
            cluster.keyframe_track = track_number;
        }

        const rel_ms: i16 = @intCast(timestamp_ms - cluster.timecode_ms);
        const payload = try self.allocator.dupe(u8, data);
        errdefer self.allocator.free(payload);

        try cluster.blocks.append(self.allocator, .{
            .track_number = track_number,
            .relative_time_ms = rel_ms,
            .is_keyframe = is_keyframe,
            .payload = payload,
        });

        if (timestamp_ms > self.max_timestamp_ms) {
            self.max_timestamp_ms = timestamp_ms;
        }
    }

    /// Finalize and serialize the complete WebM/Matroska container to an owned byte slice.
    pub fn finalize(self: *const Self) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(self.allocator);

        // 1. EBML Header
        var ebml_body: std.ArrayList(u8) = .empty;
        defer ebml_body.deinit(self.allocator);
        try writeUintElement(self.allocator, &ebml_body, 0x4286, 1); // EBMLVersion
        try writeUintElement(self.allocator, &ebml_body, 0x42F7, 1); // EBMLReadVersion
        try writeUintElement(self.allocator, &ebml_body, 0x42F2, 4); // EBMLMaxIDLength
        try writeUintElement(self.allocator, &ebml_body, 0x42F3, 8); // EBMLMaxSizeLength
        try writeStringElement(self.allocator, &ebml_body, 0x4282, self.doc_type.asSlice()); // DocType
        try writeUintElement(self.allocator, &ebml_body, 0x4287, 4); // DocTypeVersion
        try writeUintElement(self.allocator, &ebml_body, 0x4285, 2); // DocTypeReadVersion
        try writeMasterElement(self.allocator, &out, 0x1A45DFA3, ebml_body.items);

        // 2. Build Segment body (Info + Tracks + Clusters + Cues)
        var seg_body: std.ArrayList(u8) = .empty;
        defer seg_body.deinit(self.allocator);

        // 2a. Segment Info
        var info_body: std.ArrayList(u8) = .empty;
        defer info_body.deinit(self.allocator);
        try writeUintElement(self.allocator, &info_body, 0x2AD7B1, self.timecode_scale);
        try writeStringElement(self.allocator, &info_body, 0x4D80, "zig-video");
        try writeStringElement(self.allocator, &info_body, 0x5741, "zig-video");
        const dur_ticks: f64 = @floatFromInt(self.max_timestamp_ms);
        try writeFloat64Element(self.allocator, &info_body, 0x4489, dur_ticks);
        try writeMasterElement(self.allocator, &seg_body, 0x1549A966, info_body.items);

        // 2b. Tracks
        var tracks_body: std.ArrayList(u8) = .empty;
        defer tracks_body.deinit(self.allocator);
        for (self.tracks.items) |track| {
            var entry_body: std.ArrayList(u8) = .empty;
            defer entry_body.deinit(self.allocator);

            try writeUintElement(self.allocator, &entry_body, 0xD7, track.number);
            try writeUintElement(self.allocator, &entry_body, 0x73C5, track.uid);
            try writeUintElement(self.allocator, &entry_body, 0x83, @backingInt(track.track_type));
            try writeStringElement(self.allocator, &entry_body, 0x86, track.codec_id);
            if (track.codec_private) |cp| {
                try writeMasterElement(self.allocator, &entry_body, 0x63A2, cp);
            }

            if (track.track_type == .video) {
                var v_body: std.ArrayList(u8) = .empty;
                defer v_body.deinit(self.allocator);
                try writeUintElement(self.allocator, &v_body, 0xB0, track.width);
                try writeUintElement(self.allocator, &v_body, 0xBA, track.height);
                try writeMasterElement(self.allocator, &entry_body, 0xE0, v_body.items);
            } else if (track.track_type == .audio) {
                var a_body: std.ArrayList(u8) = .empty;
                defer a_body.deinit(self.allocator);
                try writeFloat64Element(self.allocator, &a_body, 0xB5, track.sample_rate);
                try writeUintElement(self.allocator, &a_body, 0x9F, track.channels);
                try writeUintElement(self.allocator, &a_body, 0x6264, track.bit_depth);
                try writeMasterElement(self.allocator, &entry_body, 0xE1, a_body.items);
            }

            try writeMasterElement(self.allocator, &tracks_body, 0xAE, entry_body.items);
        }
        try writeMasterElement(self.allocator, &seg_body, 0x1654AE6B, tracks_body.items);

        // 2c. Clusters (record relative offsets for Cues)
        var cue_points: std.ArrayList(struct { time: u64, track: u64, cluster_pos: u64 }) = .empty;
        defer cue_points.deinit(self.allocator);

        for (self.clusters.items) |cluster| {
            const cluster_pos: u64 = @intCast(seg_body.items.len);
            if (cluster.has_keyframe) {
                try cue_points.append(self.allocator, .{
                    .time = cluster.timecode_ms,
                    .track = cluster.keyframe_track,
                    .cluster_pos = cluster_pos,
                });
            }

            var cl_body: std.ArrayList(u8) = .empty;
            defer cl_body.deinit(self.allocator);
            try writeUintElement(self.allocator, &cl_body, 0xE7, cluster.timecode_ms);

            for (cluster.blocks.items) |blk| {
                var sb: std.ArrayList(u8) = .empty;
                defer sb.deinit(self.allocator);
                try writeVintSize(self.allocator, &sb, blk.track_number);
                var ts_bytes: [2]u8 = undefined;
                std.mem.writeInt(i16, &ts_bytes, blk.relative_time_ms, .big);
                try sb.appendSlice(self.allocator, &ts_bytes);
                try sb.append(self.allocator, if (blk.is_keyframe) 0x80 else 0x00);
                try sb.appendSlice(self.allocator, blk.payload);
                try writeMasterElement(self.allocator, &cl_body, 0xA3, sb.items);
            }

            try writeMasterElement(self.allocator, &seg_body, 0x1F43B675, cl_body.items);
        }

        // 2d. Cues
        if (cue_points.items.len > 0) {
            var cues_body: std.ArrayList(u8) = .empty;
            defer cues_body.deinit(self.allocator);
            for (cue_points.items) |cp| {
                var point_body: std.ArrayList(u8) = .empty;
                defer point_body.deinit(self.allocator);
                try writeUintElement(self.allocator, &point_body, 0xB3, cp.time);

                var pos_body: std.ArrayList(u8) = .empty;
                defer pos_body.deinit(self.allocator);
                try writeUintElement(self.allocator, &pos_body, 0xF7, cp.track);
                try writeUintElement(self.allocator, &pos_body, 0xF1, cp.cluster_pos);
                try writeMasterElement(self.allocator, &point_body, 0xB7, pos_body.items);

                try writeMasterElement(self.allocator, &cues_body, 0xBB, point_body.items);
            }
            try writeMasterElement(self.allocator, &seg_body, 0x1C53BB6B, cues_body.items);
        }

        try writeMasterElement(self.allocator, &out, 0x18538067, seg_body.items);
        return out.toOwnedSlice(self.allocator);
    }
};

// ============================================================================
// EBML Encoding Helpers
// ============================================================================

fn writeElementId(allocator: std.mem.Allocator, out: *std.ArrayList(u8), id: u32) !void {
    if (id <= 0xFF) {
        try out.append(allocator, @truncate(id));
    } else if (id <= 0xFFFF) {
        try out.appendSlice(allocator, &.{ @truncate(id >> 8), @truncate(id) });
    } else if (id <= 0xFFFFFF) {
        try out.appendSlice(allocator, &.{ @truncate(id >> 16), @truncate(id >> 8), @truncate(id) });
    } else {
        try out.appendSlice(allocator, &.{
            @truncate(id >> 24),
            @truncate(id >> 16),
            @truncate(id >> 8),
            @truncate(id),
        });
    }
}

fn writeVintSize(allocator: std.mem.Allocator, out: *std.ArrayList(u8), val: u64) !void {
    if (val < 0x7F) {
        try out.append(allocator, @as(u8, @truncate(val)) | 0x80);
    } else if (val < 0x3FFF) {
        try out.appendSlice(allocator, &.{
            @as(u8, @truncate(val >> 8)) | 0x40,
            @truncate(val),
        });
    } else if (val < 0x1FFFFF) {
        try out.appendSlice(allocator, &.{
            @as(u8, @truncate(val >> 16)) | 0x20,
            @truncate(val >> 8),
            @truncate(val),
        });
    } else if (val < 0x0FFFFFFF) {
        try out.appendSlice(allocator, &.{
            @as(u8, @truncate(val >> 24)) | 0x10,
            @truncate(val >> 16),
            @truncate(val >> 8),
            @truncate(val),
        });
    } else if (val < (@as(u64, 1) << 56) - 1) {
        try out.appendSlice(allocator, &.{
            0x01,
            @truncate(val >> 48),
            @truncate(val >> 40),
            @truncate(val >> 32),
            @truncate(val >> 24),
            @truncate(val >> 16),
            @truncate(val >> 8),
            @truncate(val),
        });
    } else {
        return error.ValueTooLarge;
    }
}

fn writeMasterElement(allocator: std.mem.Allocator, out: *std.ArrayList(u8), id: u32, payload: []const u8) !void {
    try writeElementId(allocator, out, id);
    try writeVintSize(allocator, out, payload.len);
    try out.appendSlice(allocator, payload);
}

fn writeUintElement(allocator: std.mem.Allocator, out: *std.ArrayList(u8), id: u32, val: u64) !void {
    try writeElementId(allocator, out, id);
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, val, .big);
    var start: usize = 0;
    while (start < 7 and buf[start] == 0) : (start += 1) {}
    const slice = buf[start..];
    try writeVintSize(allocator, out, slice.len);
    try out.appendSlice(allocator, slice);
}

fn writeFloat64Element(allocator: std.mem.Allocator, out: *std.ArrayList(u8), id: u32, val: f64) !void {
    try writeElementId(allocator, out, id);
    try writeVintSize(allocator, out, 8);
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, @bitCast(val), .big);
    try out.appendSlice(allocator, &buf);
}

fn writeStringElement(allocator: std.mem.Allocator, out: *std.ArrayList(u8), id: u32, s: []const u8) !void {
    try writeMasterElement(allocator, out, id, s);
}

// ============================================================================
// Tests
// ============================================================================

test "WebmMuxer round-trips with WebmReader for VP9 + Opus" {
    const allocator = std.testing.allocator;
    var muxer = WebmMuxer.init(allocator, .webm);
    defer muxer.deinit();

    const vid = try muxer.addVideoTrack(.{
        .codec_id = webm.CodecId.V_VP9,
        .width = 1280,
        .height = 720,
    });
    const aud = try muxer.addAudioTrack(.{
        .codec_id = webm.CodecId.A_OPUS,
        .sample_rate = 48_000.0,
        .channels = 2,
        .bit_depth = 16,
    });

    try muxer.writePacket(vid, 0, &.{ 0x82, 0x49, 0x83, 0x42 }, true);
    try muxer.writePacket(aud, 0, &.{ 0xFC, 0x01, 0x02 }, true);
    try muxer.writePacket(vid, 33, &.{ 0x86, 0x00, 0x11 }, false);
    try muxer.writePacket(vid, 2500, &.{ 0x82, 0x49, 0x83, 0x42 }, true);

    const bytes = try muxer.finalize();
    defer allocator.free(bytes);

    try std.testing.expect(webm.isWebm(bytes));

    var reader = try webm.WebmReader.init(allocator, bytes);
    defer reader.deinit();

    try std.testing.expectEqual(@as(usize, 2), reader.tracks.items.len);
    const vtrack = reader.getVideoTrack().?;
    try std.testing.expectEqualStrings("V_VP9", vtrack.codec_id);
    try std.testing.expectEqual(@as(u32, 1280), vtrack.video.?.pixel_width);
    try std.testing.expectEqual(@as(u32, 720), vtrack.video.?.pixel_height);

    const atrack = reader.getAudioTrack().?;
    try std.testing.expectEqualStrings("A_OPUS", atrack.codec_id);
    try std.testing.expectEqual(@as(u8, 2), atrack.audio.?.channels);
    try std.testing.expectApproxEqAbs(@as(f64, 48_000.0), atrack.audio.?.sampling_frequency, 0.01);
    try std.testing.expectApproxEqAbs(@as(f64, 2.5), reader.getDuration().?, 0.01);
    try std.testing.expectEqual(@as(usize, 2), reader.cue_points.items.len);
}
