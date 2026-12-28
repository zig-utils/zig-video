const std = @import("std");
const types = @import("../core/types.zig");
const VideoFrame = @import("../core/frame.zig").VideoFrame;
const AudioFrame = @import("../core/frame.zig").AudioFrame;

/// Timeline - Non-linear editing container
pub const Timeline = struct {
    allocator: std.mem.Allocator,
    video_tracks: std.ArrayList(Track),
    audio_tracks: std.ArrayList(Track),
    subtitle_tracks: std.ArrayList(Track),
    frame_rate: types.Rational,
    duration_us: u64,
    width: u32,
    height: u32,

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32, frame_rate: types.Rational) Timeline {
        return .{
            .allocator = allocator,
            .video_tracks = .empty,
            .audio_tracks = .empty,
            .subtitle_tracks = .empty,
            .frame_rate = frame_rate,
            .duration_us = 0,
            .width = width,
            .height = height,
        };
    }

    pub fn deinit(self: *Timeline) void {
        for (self.video_tracks.items) |*track| track.deinit();
        for (self.audio_tracks.items) |*track| track.deinit();
        for (self.subtitle_tracks.items) |*track| track.deinit();
        self.video_tracks.deinit(self.allocator);
        self.audio_tracks.deinit(self.allocator);
        self.subtitle_tracks.deinit(self.allocator);
    }

    pub fn addVideoTrack(self: *Timeline, name: []const u8) !*Track {
        const track = Track.init(self.allocator, .video, name);
        try self.video_tracks.append(self.allocator, track);
        return &self.video_tracks.items[self.video_tracks.items.len - 1];
    }

    pub fn addAudioTrack(self: *Timeline, name: []const u8) !*Track {
        const track = Track.init(self.allocator, .audio, name);
        try self.audio_tracks.append(self.allocator, track);
        return &self.audio_tracks.items[self.audio_tracks.items.len - 1];
    }

    pub fn getDuration(self: *const Timeline) u64 {
        var max_duration: u64 = 0;
        for (self.video_tracks.items) |*track| {
            max_duration = @max(max_duration, track.getDuration());
        }
        for (self.audio_tracks.items) |*track| {
            max_duration = @max(max_duration, track.getDuration());
        }
        return max_duration;
    }
};

/// Track - Single lane in timeline
pub const Track = struct {
    allocator: std.mem.Allocator,
    track_type: TrackType,
    name: []const u8,
    clips: std.ArrayList(Clip),
    enabled: bool,
    muted: bool,
    opacity: f32,
    blend_mode: BlendMode,

    pub const TrackType = enum {
        video,
        audio,
        subtitle,
    };

    pub const BlendMode = enum {
        normal,
        multiply,
        screen,
        overlay,
        add,
        subtract,
    };

    pub fn init(allocator: std.mem.Allocator, track_type: TrackType, name: []const u8) Track {
        return .{
            .allocator = allocator,
            .track_type = track_type,
            .name = name,
            .clips = .empty,
            .enabled = true,
            .muted = false,
            .opacity = 1.0,
            .blend_mode = .normal,
        };
    }

    pub fn deinit(self: *Track) void {
        for (self.clips.items) |*clip| clip.deinit();
        self.clips.deinit(self.allocator);
    }

    pub fn insertClip(self: *Track, clip: Clip, position_us: u64) !void {
        var new_clip = clip;
        new_clip.timeline_in = position_us;
        new_clip.timeline_out = position_us +| (clip.source_out -| clip.source_in);

        // Find insertion point
        var insert_idx: usize = 0;
        for (self.clips.items, 0..) |*existing, i| {
            if (existing.timeline_in > position_us) break;
            insert_idx = i + 1;
        }

        try self.clips.insert(self.allocator, insert_idx, new_clip);
    }

    pub fn overwriteClip(self: *Track, clip: Clip, position_us: u64) !void {
        const clip_duration = clip.source_out -| clip.source_in;
        const clip_end = position_us +| clip_duration;

        // Remove overlapping clips
        var i: usize = 0;
        while (i < self.clips.items.len) {
            const existing = &self.clips.items[i];
            if (existing.timeline_out > position_us and existing.timeline_in < clip_end) {
                var removed = self.clips.orderedRemove(i);
                removed.deinit();
            } else {
                i += 1;
            }
        }

        var new_clip = clip;
        new_clip.timeline_in = position_us;
        new_clip.timeline_out = clip_end;
        try self.clips.append(self.allocator, new_clip);
    }

    pub fn rippleDelete(self: *Track, clip_index: usize) !void {
        if (clip_index >= self.clips.items.len) return error.InvalidIndex;

        const removed_clip = self.clips.items[clip_index];
        const clip_duration = removed_clip.timeline_out -| removed_clip.timeline_in;

        var removed = self.clips.orderedRemove(clip_index);
        removed.deinit();

        // Shift all subsequent clips
        for (self.clips.items[clip_index..]) |*clip| {
            clip.timeline_in -|= clip_duration;
            clip.timeline_out -|= clip_duration;
        }
    }

    pub fn splitClip(self: *Track, clip_index: usize, split_time_us: u64) !void {
        if (clip_index >= self.clips.items.len) return error.InvalidIndex;

        const clip = &self.clips.items[clip_index];
        if (split_time_us <= clip.timeline_in or split_time_us >= clip.timeline_out) {
            return error.InvalidSplitTime;
        }

        const offset_in_clip = split_time_us - clip.timeline_in;
        const new_source_in = clip.source_in +| offset_in_clip;

        // Create second half
        const second_half = Clip{
            .allocator = self.allocator,
            .source_path = clip.source_path,
            .source_in = new_source_in,
            .source_out = clip.source_out,
            .timeline_in = split_time_us,
            .timeline_out = clip.timeline_out,
            .speed = clip.speed,
            .volume = clip.volume,
            .transition_in = null,
            .transition_out = null,
        };

        // Modify first half
        clip.source_out = new_source_in;
        clip.timeline_out = split_time_us;

        try self.clips.insert(self.allocator, clip_index + 1, second_half);
    }

    pub fn getDuration(self: *const Track) u64 {
        var max: u64 = 0;
        for (self.clips.items) |*clip| {
            max = @max(max, clip.timeline_out);
        }
        return max;
    }
};

/// Clip - Media segment on a track
pub const Clip = struct {
    allocator: std.mem.Allocator,
    source_path: []const u8,
    source_in: u64, // microseconds
    source_out: u64,
    timeline_in: u64,
    timeline_out: u64,
    speed: f32,
    volume: f32,
    transition_in: ?Transition,
    transition_out: ?Transition,

    pub fn deinit(self: *Clip) void {
        _ = self;
    }

    pub fn getDuration(self: *const Clip) u64 {
        return self.timeline_out -| self.timeline_in;
    }

    pub fn getSourceDuration(self: *const Clip) u64 {
        return self.source_out -| self.source_in;
    }
};

/// Transition - Effect between clips
pub const Transition = struct {
    transition_type: TransitionType,
    duration_us: u64,
    easing: EasingFunction,

    pub const TransitionType = enum {
        cut,
        fade,
        crossfade,
        dissolve,
        wipe_left,
        wipe_right,
        wipe_up,
        wipe_down,
        slide,
        push,
    };

    pub const EasingFunction = enum {
        linear,
        ease_in,
        ease_out,
        ease_in_out,
        cubic_bezier,
    };

    pub fn apply(self: *const Transition, progress: f32) f32 {
        return switch (self.easing) {
            .linear => progress,
            .ease_in => progress * progress,
            .ease_out => 1.0 - (1.0 - progress) * (1.0 - progress),
            .ease_in_out => if (progress < 0.5)
                2.0 * progress * progress
            else
                1.0 - std.math.pow(f32, -2.0 * progress + 2.0, 2.0) / 2.0,
            .cubic_bezier => progress, // Simplified
        };
    }
};

/// Timeline renderer
pub const TimelineRenderer = struct {
    allocator: std.mem.Allocator,
    timeline: *Timeline,
    video_source: ?VideoClipSource = null,
    audio_source: ?AudioClipSource = null,
    source_ctx: ?*anyopaque = null,
    sample_rate: u32 = 48000,
    audio_channels: u8 = 2,

    pub const VideoClipSource = *const fn (
        ctx: ?*anyopaque,
        source_path: []const u8,
        source_time_us: u64,
        allocator: std.mem.Allocator,
    ) anyerror!?VideoFrame;

    pub const AudioClipSource = *const fn (
        ctx: ?*anyopaque,
        source_path: []const u8,
        start_us: u64,
        duration_us: u64,
        allocator: std.mem.Allocator,
    ) anyerror!?AudioFrame;

    pub fn init(allocator: std.mem.Allocator, timeline: *Timeline) TimelineRenderer {
        return .{
            .allocator = allocator,
            .timeline = timeline,
        };
    }

    pub fn setVideoSource(self: *TimelineRenderer, source: VideoClipSource, ctx: ?*anyopaque) void {
        self.video_source = source;
        self.source_ctx = ctx;
    }

    pub fn setAudioSource(self: *TimelineRenderer, source: AudioClipSource, ctx: ?*anyopaque) void {
        self.audio_source = source;
        self.source_ctx = ctx;
    }

    pub fn renderFrame(self: *TimelineRenderer, timestamp_us: u64) !?VideoFrame {
        const provider = self.video_source orelse return null;
        if (self.timeline.width == 0 or self.timeline.height == 0) return null;

        var canvas = try VideoFrame.init(self.allocator, self.timeline.width, self.timeline.height, .rgba32);
        errdefer canvas.deinit();
        canvas.pts = types.Timestamp.fromMicroseconds(@intCast(@min(timestamp_us, @as(u64, std.math.maxInt(i64)))));

        var rendered_any = false;
        for (self.timeline.video_tracks.items) |*track| {
            if (!track.enabled or !std.math.isFinite(track.opacity) or track.opacity <= 0.0) continue;

            for (track.clips.items) |*clip| {
                if (timestamp_us < clip.timeline_in or timestamp_us >= clip.timeline_out) continue;

                const offset_us = timestamp_us - clip.timeline_in;
                const safe_speed: f64 = if (std.math.isFinite(clip.speed) and clip.speed > 0.0) @as(f64, clip.speed) else 0.0;
                const scaled_f = @as(f64, @floatFromInt(offset_us)) * safe_speed;
                const max_u64_f: f64 = @floatFromInt(std.math.maxInt(u64));
                const scaled_us: u64 = if (!std.math.isFinite(scaled_f) or scaled_f <= 0.0)
                    0
                else if (scaled_f >= max_u64_f)
                    std.math.maxInt(u64)
                else
                    @intFromFloat(scaled_f);
                const source_time_us = clip.source_in +| scaled_us;

                var clip_frame = (try provider(self.source_ctx, clip.source_path, source_time_us, self.allocator)) orelse continue;
                defer clip_frame.deinit();

                const transition_eval = evaluateClipTransition(clip, timestamp_us);
                const layer_opacity = std.math.clamp(track.opacity * transition_eval.opacity, 0.0, 1.0);
                if (layer_opacity <= 0.0) continue;

                compositeRgbaFrame(&canvas, &clip_frame, track.blend_mode, layer_opacity, transition_eval.wipe_type, transition_eval.wipe_progress);
                rendered_any = true;
            }
        }

        if (!rendered_any) {
            canvas.deinit();
            return null;
        }
        return canvas;
    }

    pub fn renderAudio(self: *TimelineRenderer, start_us: u64, duration_us: u64) !?AudioFrame {
        const provider = self.audio_source orelse return null;
        if (duration_us == 0 or self.sample_rate == 0 or self.audio_channels == 0) return null;

        const raw_samples: u128 = @max(@as(u128, 1), (@as(u128, duration_us) * self.sample_rate) / 1_000_000);
        if (raw_samples > std.math.maxInt(u32)) return error.InvalidDuration;
        const num_samples: u32 = @intCast(raw_samples);
        var mix = try AudioFrame.init(self.allocator, num_samples, .f32le, self.audio_channels, self.sample_rate);
        errdefer mix.deinit();
        mix.pts = types.Timestamp.fromMicroseconds(@intCast(@min(start_us, @as(u64, std.math.maxInt(i64)))));

        const end_us = start_us +| duration_us;
        var mixed_any = false;

        for (self.timeline.audio_tracks.items) |*track| {
            if (!track.enabled or track.muted) continue;

            for (track.clips.items) |*clip| {
                if (clip.timeline_out <= start_us or clip.timeline_in >= end_us) continue;
                if (!std.math.isFinite(clip.volume) or clip.volume <= 0.0) continue;

                const overlap_start = @max(start_us, clip.timeline_in);
                const overlap_end = @min(end_us, clip.timeline_out);
                if (overlap_end <= overlap_start) continue;
                const overlap_dur = overlap_end - overlap_start;
                const clip_src_start = clip.source_in +| (overlap_start -| clip.timeline_in);

                var clip_audio = (try provider(self.source_ctx, clip.source_path, clip_src_start, overlap_dur, self.allocator)) orelse continue;
                defer clip_audio.deinit();

                if (clip_audio.format != .f32le or clip_audio.channels == 0) continue;
                const dst_offset_u128 = (@as(u128, overlap_start - start_us) * self.sample_rate) / 1_000_000;
                if (dst_offset_u128 >= num_samples) continue;
                const dst_frame_offset: usize = @intCast(dst_offset_u128);
                const frames_to_mix = @min(
                    @as(usize, clip_audio.num_samples),
                    @as(usize, num_samples) -| dst_frame_offset,
                );
                const ch_count: usize = @min(self.audio_channels, clip_audio.channels);

                for (0..frames_to_mix) |f| {
                    for (0..ch_count) |ch| {
                        const dst_idx = (dst_frame_offset + f) * self.audio_channels + ch;
                        const src_idx = f * clip_audio.channels + ch;
                        const dst_byte = dst_idx * 4;
                        const src_byte = src_idx * 4;
                        if (dst_byte + 4 <= mix.data.len and src_byte + 4 <= clip_audio.data.len) {
                            const cur: f32 = @bitCast(std.mem.readInt(u32, mix.data[dst_byte..][0..4], .little));
                            const src_s: f32 = @bitCast(std.mem.readInt(u32, clip_audio.data[src_byte..][0..4], .little));
                            const sum = cur + (if (std.math.isFinite(src_s)) src_s * clip.volume else 0.0);
                            std.mem.writeInt(u32, mix.data[dst_byte..][0..4], @bitCast(sum), .little);
                        }
                    }
                }
                mixed_any = true;
            }
        }

        if (!mixed_any) {
            mix.deinit();
            return null;
        }

        var byte_idx: usize = 0;
        while (byte_idx + 4 <= mix.data.len) : (byte_idx += 4) {
            const val: f32 = @bitCast(std.mem.readInt(u32, mix.data[byte_idx..][0..4], .little));
            const clamped: f32 = if (std.math.isFinite(val)) std.math.clamp(val, -1.0, 1.0) else 0.0;
            std.mem.writeInt(u32, mix.data[byte_idx..][0..4], @bitCast(clamped), .little);
        }
        return mix;
    }

    const TransitionEval = struct {
        opacity: f32 = 1.0,
        wipe_type: ?Transition.TransitionType = null,
        wipe_progress: f32 = 1.0,
    };

    fn evaluateClipTransition(clip: *const Clip, timestamp_us: u64) TransitionEval {
        var result: TransitionEval = .{};
        if (clip.transition_in) |t| {
            if (t.duration_us > 0 and timestamp_us < clip.timeline_in +| t.duration_us) {
                const raw = @as(f32, @floatFromInt(timestamp_us -| clip.timeline_in)) / @as(f32, @floatFromInt(t.duration_us));
                const p = std.math.clamp(t.apply(std.math.clamp(raw, 0.0, 1.0)), 0.0, 1.0);
                switch (t.transition_type) {
                    .fade, .crossfade, .dissolve => result.opacity *= p,
                    .wipe_left, .wipe_right, .wipe_up, .wipe_down => {
                        result.wipe_type = t.transition_type;
                        result.wipe_progress = p;
                    },
                    else => {},
                }
            }
        }
        if (clip.transition_out) |t| {
            if (t.duration_us > 0 and timestamp_us +| t.duration_us > clip.timeline_out) {
                const rem = clip.timeline_out -| timestamp_us;
                const raw = @as(f32, @floatFromInt(rem)) / @as(f32, @floatFromInt(t.duration_us));
                const p = std.math.clamp(t.apply(std.math.clamp(raw, 0.0, 1.0)), 0.0, 1.0);
                switch (t.transition_type) {
                    .fade, .crossfade, .dissolve => result.opacity *= p,
                    else => {},
                }
            }
        }
        return result;
    }

    fn blendChannel(base: f32, top: f32, mode: Track.BlendMode) f32 {
        return switch (mode) {
            .normal => top,
            .multiply => base * top,
            .screen => 1.0 - (1.0 - base) * (1.0 - top),
            .overlay => if (base < 0.5) 2.0 * base * top else 1.0 - 2.0 * (1.0 - base) * (1.0 - top),
            .add => @min(1.0, base + top),
            .subtract => @max(0.0, base - top),
        };
    }

    fn compositeRgbaFrame(
        dst: *VideoFrame,
        src: *const VideoFrame,
        mode: Track.BlendMode,
        opacity: f32,
        wipe_type: ?Transition.TransitionType,
        wipe_progress: f32,
    ) void {
        if (dst.format != .rgba32 or src.format != .rgba32) return;
        const dst_plane = dst.getPlane(0) orelse return;
        const src_plane = src.getPlane(0) orelse return;
        const w = @min(dst.width, src.width);
        const h = @min(dst.height, src.height);
        const dst_stride = dst.strides[0];
        const src_stride = src.strides[0];

        const safe_wipe: f32 = if (std.math.isFinite(wipe_progress)) std.math.clamp(wipe_progress, 0.0, 1.0) else 0.0;
        const wipe_x: u32 = @intFromFloat(@as(f32, @floatFromInt(w)) * safe_wipe);
        const wipe_y: u32 = @intFromFloat(@as(f32, @floatFromInt(h)) * safe_wipe);

        for (0..h) |y| {
            for (0..w) |x| {
                if (wipe_type) |wt| {
                    const visible = switch (wt) {
                        .wipe_left => x < wipe_x,
                        .wipe_right => x >= w -| wipe_x,
                        .wipe_up => y < wipe_y,
                        .wipe_down => y >= h -| wipe_y,
                        else => true,
                    };
                    if (!visible) continue;
                }

                const di = y * dst_stride + x * 4;
                const si = y * src_stride + x * 4;
                if (di + 3 >= dst_plane.len or si + 3 >= src_plane.len) continue;

                const sa = (@as(f32, @floatFromInt(src_plane[si + 3])) / 255.0) * opacity;
                const da = @as(f32, @floatFromInt(dst_plane[di + 3])) / 255.0;
                const out_a = sa + da * (1.0 - sa);

                for (0..3) |c| {
                    const sc = @as(f32, @floatFromInt(src_plane[si + c])) / 255.0;
                    const dc = @as(f32, @floatFromInt(dst_plane[di + c])) / 255.0;
                    const blended = blendChannel(dc, sc, mode);
                    const out_c = blended * sa + dc * (1.0 - sa);
                    dst_plane[di + c] = @intFromFloat(std.math.clamp(out_c * 255.0 + 0.5, 0.0, 255.0));
                }
                dst_plane[di + 3] = @intFromFloat(std.math.clamp(out_a * 255.0 + 0.5, 0.0, 255.0));
            }
        }
    }
};

/// EDL (Edit Decision List) export
pub const EdlExporter = struct {
    pub fn exportEdl(timeline: *const Timeline, allocator: std.mem.Allocator) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(allocator);
        errdefer aw.deinit();
        const writer = &aw.writer;

        try writer.writeAll("TITLE: Timeline Export\n");
        try writer.writeAll("FCM: NON-DROP FRAME\n\n");

        var event_num: u32 = 1;
        for (timeline.video_tracks.items) |*track| {
            for (track.clips.items) |*clip| {
                try writer.print("{d:0>6}  001      V     C        ", .{event_num});
                try writeTimecode(writer, clip.source_in);
                try writer.writeAll(" ");
                try writeTimecode(writer, clip.source_out);
                try writer.writeAll(" ");
                try writeTimecode(writer, clip.timeline_in);
                try writer.writeAll(" ");
                try writeTimecode(writer, clip.timeline_out);
                try writer.writeAll("\n");
                event_num += 1;
            }
        }

        return aw.toOwnedSlice();
    }

    fn writeTimecode(writer: anytype, time_us: u64) !void {
        const hours = time_us / 3600000000;
        const minutes = (time_us / 60000000) % 60;
        const seconds = (time_us / 1000000) % 60;
        const frames = ((time_us % 1000000) * 30) / 1000000; // Assuming 30fps
        try writer.print("{d:0>2}:{d:0>2}:{d:0>2}:{d:0>2}", .{ hours, minutes, seconds, frames });
    }
};

fn fpsInt(fps: types.Rational) u64 {
    if (fps.denom <= 0 or fps.num <= 0) return 30;
    return @intCast(@divTrunc(fps.num, fps.denom));
}

fn usToFrames(us: u64, fps: types.Rational) u64 {
    if (fps.denom <= 0 or fps.num <= 0) return 0;
    const num: u128 = @intCast(fps.num);
    const den: u128 = @intCast(fps.denom);
    const frames = (@as(u128, us) * num) / (den * 1_000_000);
    return @intCast(@min(frames, std.math.maxInt(u64)));
}

fn jsonToFloat(val: std.json.Value) !f32 {
    return switch (val) {
        .float => |f| if (std.math.isFinite(f)) @floatCast(f) else return error.InvalidJson,
        .integer => |i| @floatFromInt(i),
        else => error.InvalidJson,
    };
}

fn jsonExpectObject(val: std.json.Value) !std.json.ObjectMap {
    return switch (val) {
        .object => |obj| obj,
        else => error.InvalidJson,
    };
}

fn jsonExpectArray(val: std.json.Value) !std.json.Array {
    return switch (val) {
        .array => |arr| arr,
        else => error.InvalidJson,
    };
}

fn jsonExpectString(val: std.json.Value) ![]const u8 {
    return switch (val) {
        .string => |s| s,
        else => error.InvalidJson,
    };
}

fn jsonExpectBool(val: std.json.Value) !bool {
    return switch (val) {
        .bool => |b| b,
        else => error.InvalidJson,
    };
}

fn jsonExpectInt(comptime T: type, val: std.json.Value) !T {
    const raw: i64 = switch (val) {
        .integer => |i| i,
        else => return error.InvalidJson,
    };
    return std.math.cast(T, raw) orelse return error.InvalidJson;
}

/// Final Cut Pro XML export (FCPXML 1.11)
pub const FcpXmlExporter = struct {
    pub fn exportFcpXml(timeline: *const Timeline, allocator: std.mem.Allocator, options: FcpXmlOptions) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(allocator);
        errdefer aw.deinit();
        const writer = &aw.writer;

        // XML declaration
        try writer.writeAll("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
        try writer.writeAll("<!DOCTYPE fcpxml>\n");
        try writer.writeAll("<fcpxml version=\"1.11\">\n");

        // Resources section
        try writer.writeAll("  <resources>\n");

        // Format resource
        try writer.print("    <format id=\"r1\" name=\"FFVideoFormat{d}p{d}\" frameDuration=\"{d}/{d}s\" width=\"{d}\" height=\"{d}\"/>\n", .{
            timeline.height,
            fpsInt(timeline.frame_rate),
            timeline.frame_rate.denom,
            timeline.frame_rate.num,
            timeline.width,
            timeline.height,
        });

        // Asset resources for each unique media file
        var asset_id: u32 = 2;
        var assets = std.StringHashMap(u32).init(allocator);
        defer assets.deinit();

        for (timeline.video_tracks.items) |*track| {
            for (track.clips.items) |*clip| {
                if (!assets.contains(clip.source_path)) {
                    try assets.put(clip.source_path, asset_id);
                    try writer.print("    <asset id=\"r{d}\" name=\"{s}\" src=\"file://{s}\" hasVideo=\"1\" hasAudio=\"1\" format=\"r1\"/>\n", .{
                        asset_id,
                        std.fs.path.basename(clip.source_path),
                        clip.source_path,
                    });
                    asset_id += 1;
                }
            }
        }

        for (timeline.audio_tracks.items) |*track| {
            for (track.clips.items) |*clip| {
                if (!assets.contains(clip.source_path)) {
                    try assets.put(clip.source_path, asset_id);
                    try writer.print("    <asset id=\"r{d}\" name=\"{s}\" src=\"file://{s}\" hasVideo=\"0\" hasAudio=\"1\" format=\"r1\"/>\n", .{
                        asset_id,
                        std.fs.path.basename(clip.source_path),
                        clip.source_path,
                    });
                    asset_id += 1;
                }
            }
        }

        try writer.writeAll("  </resources>\n");

        // Library
        try writer.print("  <library location=\"file:///Users/Shared/Library.fcpbundle\">\n", .{});

        // Event
        try writer.print("    <event name=\"{s}\">\n", .{options.event_name});

        // Project
        try writer.print("      <project name=\"{s}\">\n", .{options.project_name});

        // Sequence
        const fps_i = fpsInt(timeline.frame_rate);
        const duration_frames = usToFrames(timeline.getDuration(), timeline.frame_rate);
        try writer.print("        <sequence format=\"r1\" duration=\"{d}/{d}s\">\n", .{
            duration_frames,
            fps_i,
        });

        // Spine (primary storyline)
        try writer.writeAll("          <spine>\n");

        // Export video clips from first video track as spine
        if (timeline.video_tracks.items.len > 0) {
            const track = &timeline.video_tracks.items[0];
            for (track.clips.items) |*clip| {
                const clip_asset_id = assets.get(clip.source_path) orelse 2;
                const start_frames = usToFrames(clip.timeline_in, timeline.frame_rate);
                const duration_clip = usToFrames(clip.timeline_out -| clip.timeline_in, timeline.frame_rate);
                const in_frames = usToFrames(clip.source_in, timeline.frame_rate);

                try writer.print("            <asset-clip ref=\"r{d}\" offset=\"{d}/{d}s\" name=\"{s}\" start=\"{d}/{d}s\" duration=\"{d}/{d}s\"/>\n", .{
                    clip_asset_id,
                    start_frames,
                    fps_i,
                    std.fs.path.basename(clip.source_path),
                    in_frames,
                    fps_i,
                    duration_clip,
                    fps_i,
                });
            }
        }

        try writer.writeAll("          </spine>\n");

        // Additional video tracks as connected clips
        for (timeline.video_tracks.items[1..], 1..) |*track, track_idx| {
            for (track.clips.items) |*clip| {
                const clip_asset_id = assets.get(clip.source_path) orelse 2;
                const offset_frames = usToFrames(clip.timeline_in, timeline.frame_rate);
                const duration_clip = usToFrames(clip.timeline_out -| clip.timeline_in, timeline.frame_rate);

                try writer.print("          <asset-clip ref=\"r{d}\" lane=\"{d}\" offset=\"{d}/{d}s\" duration=\"{d}/{d}s\"/>\n", .{
                    clip_asset_id,
                    track_idx,
                    offset_frames,
                    fps_i,
                    duration_clip,
                    fps_i,
                });
            }
        }

        // Audio tracks
        for (timeline.audio_tracks.items, 0..) |*track, track_idx| {
            for (track.clips.items) |*clip| {
                const clip_asset_id = assets.get(clip.source_path) orelse 2;
                const offset_frames = usToFrames(clip.timeline_in, timeline.frame_rate);
                const duration_clip = usToFrames(clip.timeline_out -| clip.timeline_in, timeline.frame_rate);

                try writer.print("          <audio ref=\"r{d}\" lane=\"-{d}\" offset=\"{d}/{d}s\" duration=\"{d}/{d}s\"/>\n", .{
                    clip_asset_id,
                    track_idx + 1,
                    offset_frames,
                    fps_i,
                    duration_clip,
                    fps_i,
                });
            }
        }

        try writer.writeAll("        </sequence>\n");
        try writer.writeAll("      </project>\n");
        try writer.writeAll("    </event>\n");
        try writer.writeAll("  </library>\n");
        try writer.writeAll("</fcpxml>\n");

        return aw.toOwnedSlice();
    }

    pub const FcpXmlOptions = struct {
        project_name: []const u8 = "Untitled Project",
        event_name: []const u8 = "Exported Event",
        library_name: []const u8 = "Library",
    };

    pub fn exportXml(timeline: *const Timeline, allocator: std.mem.Allocator, format: XmlFormat, options: anytype) ![]u8 {
        return switch (format) {
            .fcpxml => exportFcpXml(timeline, allocator, options),
            .premiere_xml => exportPremiereXml(timeline, allocator, options),
            .davinci_xml => exportDavinciXml(timeline, allocator, options),
        };
    }

    pub const XmlFormat = enum {
        fcpxml, // Final Cut Pro XML
        premiere_xml, // Adobe Premiere Pro XML
        davinci_xml, // DaVinci Resolve XML
    };

    /// Export to Adobe Premiere Pro XML format
    pub fn exportPremiereXml(timeline: *const Timeline, allocator: std.mem.Allocator, options: PremiereXmlOptions) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(allocator);
        errdefer aw.deinit();
        const writer = &aw.writer;

        try writer.writeAll("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
        try writer.writeAll("<xmeml version=\"5\">\n");
        try writer.writeAll("  <project>\n");
        try writer.print("    <name>{s}</name>\n", .{options.project_name});
        try writer.writeAll("    <children>\n");
        try writer.writeAll("      <sequence>\n");
        try writer.print("        <name>{s}</name>\n", .{options.sequence_name});
        try writer.print("        <duration>{d}</duration>\n", .{usToFrames(timeline.getDuration(), timeline.frame_rate)});

        // Timecode
        try writer.writeAll("        <timecode>\n");
        try writer.print("          <rate><timebase>{d}</timebase></rate>\n", .{fpsInt(timeline.frame_rate)});
        try writer.writeAll("          <string>00:00:00:00</string>\n");
        try writer.writeAll("          <frame>0</frame>\n");
        try writer.writeAll("        </timecode>\n");

        // Video tracks
        try writer.writeAll("        <media>\n");
        try writer.writeAll("          <video>\n");

        for (timeline.video_tracks.items, 0..) |*track, track_idx| {
            try writer.print("            <track TL.SQTrackAudioKeyframeStyle=\"0\" TL.SQTrackShy=\"0\" TL.SQTrackExpandedHeight=\"25\" TL.SQTrackExpanded=\"0\" MZ.TrackTargeted=\"1\">\n", .{});

            for (track.clips.items) |*clip| {
                try writer.writeAll("              <clipitem>\n");
                try writer.print("                <name>{s}</name>\n", .{std.fs.path.basename(clip.source_path)});
                try writer.print("                <duration>{d}</duration>\n", .{usToFrames(clip.timeline_out -| clip.timeline_in, timeline.frame_rate)});
                try writer.print("                <start>{d}</start>\n", .{usToFrames(clip.timeline_in, timeline.frame_rate)});
                try writer.print("                <end>{d}</end>\n", .{usToFrames(clip.timeline_out, timeline.frame_rate)});
                try writer.print("                <in>{d}</in>\n", .{usToFrames(clip.source_in, timeline.frame_rate)});
                try writer.print("                <out>{d}</out>\n", .{usToFrames(clip.source_out, timeline.frame_rate)});
                try writer.writeAll("                <file>\n");
                try writer.print("                  <pathurl>file://localhost{s}</pathurl>\n", .{clip.source_path});
                try writer.writeAll("                </file>\n");
                try writer.writeAll("              </clipitem>\n");
            }

            try writer.print("            </track>\n", .{});
            _ = track_idx;
        }

        try writer.writeAll("          </video>\n");

        // Audio tracks
        try writer.writeAll("          <audio>\n");

        for (timeline.audio_tracks.items) |*track| {
            try writer.writeAll("            <track>\n");

            for (track.clips.items) |*clip| {
                try writer.writeAll("              <clipitem>\n");
                try writer.print("                <name>{s}</name>\n", .{std.fs.path.basename(clip.source_path)});
                try writer.print("                <duration>{d}</duration>\n", .{usToFrames(clip.timeline_out -| clip.timeline_in, timeline.frame_rate)});
                try writer.print("                <start>{d}</start>\n", .{usToFrames(clip.timeline_in, timeline.frame_rate)});
                try writer.print("                <end>{d}</end>\n", .{usToFrames(clip.timeline_out, timeline.frame_rate)});
                try writer.writeAll("                <file>\n");
                try writer.print("                  <pathurl>file://localhost{s}</pathurl>\n", .{clip.source_path});
                try writer.writeAll("                </file>\n");
                try writer.writeAll("              </clipitem>\n");
            }

            try writer.writeAll("            </track>\n");
        }

        try writer.writeAll("          </audio>\n");
        try writer.writeAll("        </media>\n");
        try writer.writeAll("      </sequence>\n");
        try writer.writeAll("    </children>\n");
        try writer.writeAll("  </project>\n");
        try writer.writeAll("</xmeml>\n");

        return aw.toOwnedSlice();
    }

    pub const PremiereXmlOptions = struct {
        project_name: []const u8 = "Untitled Project",
        sequence_name: []const u8 = "Sequence 01",
    };

    /// Export to DaVinci Resolve XML format
    pub fn exportDavinciXml(timeline: *const Timeline, allocator: std.mem.Allocator, options: DavinciXmlOptions) ![]u8 {
        // DaVinci Resolve uses similar format to Premiere XML
        return exportPremiereXml(timeline, allocator, .{
            .project_name = options.project_name,
            .sequence_name = options.timeline_name,
        });
    }

    pub const DavinciXmlOptions = struct {
        project_name: []const u8 = "Untitled Project",
        timeline_name: []const u8 = "Timeline 1",
    };
};

/// Project serialization
pub const TimelineProject = struct {
    timeline: Timeline,
    project_name: []const u8,
    created_date: i64,
    owns_strings: bool = false,

    pub fn deinit(self: *TimelineProject, allocator: std.mem.Allocator) void {
        if (self.owns_strings) {
            allocator.free(self.project_name);
            for (self.timeline.video_tracks.items) |*track| freeTrackStrings(allocator, track);
            for (self.timeline.audio_tracks.items) |*track| freeTrackStrings(allocator, track);
            for (self.timeline.subtitle_tracks.items) |*track| freeTrackStrings(allocator, track);
        }
        self.timeline.deinit();
    }

    fn freeTrackStrings(allocator: std.mem.Allocator, track: *Track) void {
        allocator.free(track.name);
        for (track.clips.items) |*clip| {
            allocator.free(clip.source_path);
        }
    }

    pub fn save(self: *const TimelineProject, allocator: std.mem.Allocator) ![]u8 {
        // Serialize timeline project to JSON
        var aw: std.Io.Writer.Allocating = .init(allocator);
        errdefer aw.deinit();
        const writer = &aw.writer;

        try writer.writeAll("{");

        // Project metadata
        try writer.print("\"project_name\":\"{s}\",", .{self.project_name});
        try writer.print("\"created_date\":{d},", .{self.created_date});

        // Timeline properties
        try writer.writeAll("\"timeline\":{");
        try writer.print("\"frame_rate\":{{\"num\":{d},\"den\":{d}}},", .{ self.timeline.frame_rate.num, self.timeline.frame_rate.denom });
        try writer.print("\"duration_us\":{d},", .{self.timeline.duration_us});
        try writer.print("\"width\":{d},", .{self.timeline.width});
        try writer.print("\"height\":{d},", .{self.timeline.height});

        // Video tracks
        try writer.writeAll("\"video_tracks\":[");
        for (self.timeline.video_tracks.items, 0..) |*track, i| {
            if (i > 0) try writer.writeAll(",");
            try serializeTrack(writer, track);
        }
        try writer.writeAll("],");

        // Audio tracks
        try writer.writeAll("\"audio_tracks\":[");
        for (self.timeline.audio_tracks.items, 0..) |*track, i| {
            if (i > 0) try writer.writeAll(",");
            try serializeTrack(writer, track);
        }
        try writer.writeAll("],");

        // Subtitle tracks
        try writer.writeAll("\"subtitle_tracks\":[");
        for (self.timeline.subtitle_tracks.items, 0..) |*track, i| {
            if (i > 0) try writer.writeAll(",");
            try serializeTrack(writer, track);
        }
        try writer.writeAll("]");

        try writer.writeAll("}"); // End timeline
        try writer.writeAll("}"); // End project

        return aw.toOwnedSlice();
    }

    fn serializeTrack(writer: anytype, track: *const Track) !void {
        try writer.writeAll("{");
        try writer.print("\"name\":\"{s}\",", .{track.name});
        try writer.print("\"track_type\":\"{s}\",", .{@tagName(track.track_type)});
        try writer.print("\"enabled\":{},", .{track.enabled});
        try writer.print("\"muted\":{},", .{track.muted});
        try writer.print("\"opacity\":{d},", .{track.opacity});
        try writer.print("\"blend_mode\":\"{s}\",", .{@tagName(track.blend_mode)});

        try writer.writeAll("\"clips\":[");
        for (track.clips.items, 0..) |*clip, i| {
            if (i > 0) try writer.writeAll(",");
            try writer.writeAll("{");
            try writer.print("\"source_path\":\"{s}\",", .{clip.source_path});
            try writer.print("\"source_in\":{d},", .{clip.source_in});
            try writer.print("\"source_out\":{d},", .{clip.source_out});
            try writer.print("\"timeline_in\":{d},", .{clip.timeline_in});
            try writer.print("\"timeline_out\":{d},", .{clip.timeline_out});
            try writer.print("\"speed\":{d},", .{clip.speed});
            try writer.print("\"volume\":{d}", .{clip.volume});
            try writer.writeAll("}");
        }
        try writer.writeAll("]");

        try writer.writeAll("}");
    }

    pub fn load(data: []const u8, allocator: std.mem.Allocator) !TimelineProject {
        // Parse JSON timeline project
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, data, .{});
        defer parsed.deinit();

        const root = try jsonExpectObject(parsed.value);

        // Extract project metadata
        const project_name_str = try jsonExpectString(root.get("project_name") orelse return error.InvalidJson);
        const created_date = try jsonExpectInt(i64, root.get("created_date") orelse return error.InvalidJson);

        // Extract timeline
        const timeline_obj = try jsonExpectObject(root.get("timeline") orelse return error.InvalidJson);

        // Parse frame rate
        const frame_rate_obj = try jsonExpectObject(timeline_obj.get("frame_rate") orelse return error.InvalidJson);
        const frame_rate = types.Rational{
            .num = try jsonExpectInt(i64, frame_rate_obj.get("num") orelse return error.InvalidJson),
            .denom = try jsonExpectInt(i64, frame_rate_obj.get("den") orelse return error.InvalidJson),
        };

        const width = try jsonExpectInt(u32, timeline_obj.get("width") orelse return error.InvalidJson);
        const height = try jsonExpectInt(u32, timeline_obj.get("height") orelse return error.InvalidJson);
        const duration_us = try jsonExpectInt(u64, timeline_obj.get("duration_us") orelse return error.InvalidJson);

        const project_name = try allocator.dupe(u8, project_name_str);
        var project = TimelineProject{
            .timeline = Timeline.init(allocator, width, height, frame_rate),
            .project_name = project_name,
            .created_date = created_date,
            .owns_strings = true,
        };
        errdefer project.deinit(allocator);

        project.timeline.duration_us = duration_us;

        // Load video tracks
        const video_tracks_arr = try jsonExpectArray(timeline_obj.get("video_tracks") orelse return error.InvalidJson);
        for (video_tracks_arr.items) |track_val| {
            var track = try deserializeTrack(allocator, try jsonExpectObject(track_val));
            errdefer {
                freeTrackStrings(allocator, &track);
                track.deinit();
            }
            try project.timeline.video_tracks.append(allocator, track);
        }

        // Load audio tracks
        const audio_tracks_arr = try jsonExpectArray(timeline_obj.get("audio_tracks") orelse return error.InvalidJson);
        for (audio_tracks_arr.items) |track_val| {
            var track = try deserializeTrack(allocator, try jsonExpectObject(track_val));
            errdefer {
                freeTrackStrings(allocator, &track);
                track.deinit();
            }
            try project.timeline.audio_tracks.append(allocator, track);
        }

        // Load subtitle tracks
        const subtitle_tracks_arr = try jsonExpectArray(timeline_obj.get("subtitle_tracks") orelse return error.InvalidJson);
        for (subtitle_tracks_arr.items) |track_val| {
            var track = try deserializeTrack(allocator, try jsonExpectObject(track_val));
            errdefer {
                freeTrackStrings(allocator, &track);
                track.deinit();
            }
            try project.timeline.subtitle_tracks.append(allocator, track);
        }

        return project;
    }

    fn deserializeTrack(allocator: std.mem.Allocator, track_obj: std.json.ObjectMap) !Track {
        const name_str = try jsonExpectString(track_obj.get("name") orelse return error.InvalidJson);
        const track_type_str = try jsonExpectString(track_obj.get("track_type") orelse return error.InvalidJson);
        const track_type: Track.TrackType = if (std.mem.eql(u8, track_type_str, "video"))
            .video
        else if (std.mem.eql(u8, track_type_str, "audio"))
            .audio
        else
            .subtitle;

        const name = try allocator.dupe(u8, name_str);
        var track = Track.init(allocator, track_type, name);
        errdefer {
            freeTrackStrings(allocator, &track);
            track.deinit();
        }

        track.enabled = try jsonExpectBool(track_obj.get("enabled") orelse return error.InvalidJson);
        track.muted = try jsonExpectBool(track_obj.get("muted") orelse return error.InvalidJson);

        const opacity_val = track_obj.get("opacity") orelse return error.InvalidJson;
        track.opacity = try jsonToFloat(opacity_val);

        const blend_mode_str = try jsonExpectString(track_obj.get("blend_mode") orelse return error.InvalidJson);
        track.blend_mode = std.meta.stringToEnum(Track.BlendMode, blend_mode_str) orelse .normal;

        // Load clips
        const clips_arr = try jsonExpectArray(track_obj.get("clips") orelse return error.InvalidJson);
        for (clips_arr.items) |clip_val| {
            const clip_obj = try jsonExpectObject(clip_val);

            const source_path_str = try jsonExpectString(clip_obj.get("source_path") orelse return error.InvalidJson);
            const source_in = try jsonExpectInt(u64, clip_obj.get("source_in") orelse return error.InvalidJson);
            const source_out = try jsonExpectInt(u64, clip_obj.get("source_out") orelse return error.InvalidJson);
            const timeline_in = try jsonExpectInt(u64, clip_obj.get("timeline_in") orelse return error.InvalidJson);
            const timeline_out = try jsonExpectInt(u64, clip_obj.get("timeline_out") orelse return error.InvalidJson);
            const speed = try jsonToFloat(clip_obj.get("speed") orelse return error.InvalidJson);
            const volume = try jsonToFloat(clip_obj.get("volume") orelse return error.InvalidJson);

            const source_path = try allocator.dupe(u8, source_path_str);
            errdefer allocator.free(source_path);

            const clip = Clip{
                .allocator = allocator,
                .source_path = source_path,
                .source_in = source_in,
                .source_out = source_out,
                .timeline_in = timeline_in,
                .timeline_out = timeline_out,
                .speed = speed,
                .volume = volume,
                .transition_in = null,
                .transition_out = null,
            };

            try track.clips.append(allocator, clip);
        }

        return track;
    }
};

test "Timeline EDL, XML, and project JSON export/load" {
    const allocator = std.testing.allocator;
    var tl = Timeline.init(allocator, 1920, 1080, types.Rational.FPS_30);
    defer tl.deinit();

    const vtrack = try tl.addVideoTrack("V1");
    try vtrack.insertClip(.{
        .allocator = allocator,
        .source_path = "/media/clip01.mp4",
        .source_in = 0,
        .source_out = 2_000_000,
        .timeline_in = 0,
        .timeline_out = 2_000_000,
        .speed = 1.0,
        .volume = 1.0,
        .transition_in = null,
        .transition_out = null,
    }, 0);

    const edl = try EdlExporter.exportEdl(&tl, allocator);
    defer allocator.free(edl);
    try std.testing.expect(std.mem.indexOf(u8, edl, "TITLE: Timeline Export") != null);
    try std.testing.expect(std.mem.indexOf(u8, edl, "00:00:02:00") != null);

    const fcpxml = try FcpXmlExporter.exportFcpXml(&tl, allocator, .{ .project_name = "Demo" });
    defer allocator.free(fcpxml);
    try std.testing.expect(std.mem.indexOf(u8, fcpxml, "FFVideoFormat1080p30") != null);
    try std.testing.expect(std.mem.indexOf(u8, fcpxml, "clip01.mp4") != null);

    const premiere = try FcpXmlExporter.exportPremiereXml(&tl, allocator, .{ .project_name = "Demo" });
    defer allocator.free(premiere);
    try std.testing.expect(std.mem.indexOf(u8, premiere, "<xmeml version=\"5\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, premiere, "<duration>60</duration>") != null);

    const project = TimelineProject{
        .timeline = tl,
        .project_name = "DemoProject",
        .created_date = 1700000000,
    };
    const saved = try project.save(allocator);
    defer allocator.free(saved);

    var loaded = try TimelineProject.load(saved, allocator);
    defer loaded.deinit(allocator);
    try std.testing.expectEqualStrings("DemoProject", loaded.project_name);
    try std.testing.expectEqual(@as(usize, 1), loaded.timeline.video_tracks.items.len);
    try std.testing.expectEqualStrings("/media/clip01.mp4", loaded.timeline.video_tracks.items[0].clips.items[0].source_path);
}

test "TimelineRenderer composites video tracks with blend modes and wipes, and mixes audio" {
    const allocator = std.testing.allocator;
    var tl = Timeline.init(allocator, 4, 2, types.Rational.FPS_30);
    defer tl.deinit();

    const base_track = try tl.addVideoTrack("Base");
    try base_track.insertClip(.{
        .allocator = allocator,
        .source_path = "red",
        .source_in = 0,
        .source_out = 2_000_000,
        .timeline_in = 0,
        .timeline_out = 2_000_000,
        .speed = 1.0,
        .volume = 1.0,
        .transition_in = null,
        .transition_out = null,
    }, 0);

    const top_track = try tl.addVideoTrack("Overlay");
    top_track.blend_mode = .add;
    top_track.opacity = 1.0;
    try top_track.insertClip(.{
        .allocator = allocator,
        .source_path = "green",
        .source_in = 0,
        .source_out = 2_000_000,
        .timeline_in = 0,
        .timeline_out = 2_000_000,
        .speed = 1.0,
        .volume = 1.0,
        .transition_in = .{ .transition_type = .wipe_left, .duration_us = 1_000_000, .easing = .linear },
        .transition_out = null,
    }, 0);

    const a1 = try tl.addAudioTrack("A1");
    try a1.insertClip(.{
        .allocator = allocator,
        .source_path = "tone_a",
        .source_in = 0,
        .source_out = 1_000_000,
        .timeline_in = 0,
        .timeline_out = 1_000_000,
        .speed = 1.0,
        .volume = 0.5,
        .transition_in = null,
        .transition_out = null,
    }, 0);

    const a2 = try tl.addAudioTrack("A2");
    try a2.insertClip(.{
        .allocator = allocator,
        .source_path = "tone_b",
        .source_in = 0,
        .source_out = 1_000_000,
        .timeline_in = 0,
        .timeline_out = 1_000_000,
        .speed = 1.0,
        .volume = 1.0,
        .transition_in = null,
        .transition_out = null,
    }, 0);

    const Providers = struct {
        fn video(_: ?*anyopaque, path: []const u8, _: u64, alloc: std.mem.Allocator) !?VideoFrame {
            var f = try VideoFrame.init(alloc, 4, 2, .rgba32);
            const plane = f.getPlane(0).?;
            const is_red = std.mem.eql(u8, path, "red");
            var i: usize = 0;
            while (i + 3 < plane.len) : (i += 4) {
                plane[i] = if (is_red) 200 else 0;
                plane[i + 1] = if (is_red) 0 else 150;
                plane[i + 2] = 0;
                plane[i + 3] = 255;
            }
            return f;
        }

        fn audio(_: ?*anyopaque, path: []const u8, _: u64, duration_us: u64, alloc: std.mem.Allocator) !?AudioFrame {
            const samples: u32 = @intCast(@max(1, (@as(u128, duration_us) * 48000) / 1_000_000));
            const f = try AudioFrame.init(alloc, samples, .f32le, 2, 48000);
            const val: f32 = if (std.mem.eql(u8, path, "tone_a")) 0.4 else 0.9;
            var bi: usize = 0;
            while (bi + 4 <= f.data.len) : (bi += 4) {
                std.mem.writeInt(u32, f.data[bi..][0..4], @bitCast(val), .little);
            }
            return f;
        }
    };

    var renderer = TimelineRenderer.init(allocator, &tl);
    renderer.setVideoSource(Providers.video, null);
    renderer.setAudioSource(Providers.audio, null);

    // At 500ms (halfway through 1s wipe_left on 4px width), x=0..1 get red+green, x=2..3 stay red
    var frame = (try renderer.renderFrame(500_000)).?;
    defer frame.deinit();
    const pixels = frame.getPlane(0).?;
    try std.testing.expectEqual(@as(u8, 200), pixels[0]);
    try std.testing.expectEqual(@as(u8, 150), pixels[1]);
    try std.testing.expectEqual(@as(u8, 200), pixels[2 * 4]);
    try std.testing.expectEqual(@as(u8, 0), pixels[2 * 4 + 1]);

    // Mix audio: 0.4 * 0.5 + 0.9 * 1.0 = 1.1 -> clamped to 1.0
    var audio = (try renderer.renderAudio(0, 10_000)).?;
    defer audio.deinit();
    const first_sample: f32 = @bitCast(std.mem.readInt(u32, audio.data[0..4], .little));
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), first_sample, 0.001);
}

test "TimelineProject.load rejects malformed JSON without panic or leaks" {
    const allocator = std.testing.allocator;
    const cases = [_][]const u8{
        "[]",
        "42",
        "{\"project_name\":123}",
        "{\"project_name\":\"x\",\"created_date\":\"bad\"}",
        "{\"project_name\":\"x\",\"created_date\":1,\"timeline\":{\"frame_rate\":{\"num\":30,\"den\":1},\"width\":-5,\"height\":10,\"duration_us\":0,\"video_tracks\":[],\"audio_tracks\":[],\"subtitle_tracks\":[]}}",
        "{\"project_name\":\"x\",\"created_date\":1,\"timeline\":{\"frame_rate\":{\"num\":30,\"den\":1},\"width\":10,\"height\":10,\"duration_us\":0,\"video_tracks\":[{\"name\":\"V1\",\"track_type\":\"video\",\"enabled\":true,\"muted\":false,\"opacity\":1.0,\"blend_mode\":\"normal\",\"clips\":[{\"source_path\":\"a\",\"source_in\":-1,\"source_out\":1,\"timeline_in\":0,\"timeline_out\":1,\"speed\":1,\"volume\":1}]}],\"audio_tracks\":[],\"subtitle_tracks\":[]}}",
    };
    for (cases) |bad| {
        try std.testing.expectError(error.InvalidJson, TimelineProject.load(bad, allocator));
    }
}
