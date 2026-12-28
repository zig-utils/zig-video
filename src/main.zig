const std = @import("std");
const video = @import("video");

fn writeProbeLine(writer: anytype, info: video.ProbeInfo) !void {
    try writer.print("format={s} width={d} height={d} fps={d}/{d} video_tracks={d} audio_tracks={d} subtitle_tracks={d} sample_rate={d} channels={d} duration_us={d}\n", .{
        @tagName(info.format),
        info.width,
        info.height,
        info.fps_num,
        info.fps_den,
        info.video_tracks,
        info.audio_tracks,
        info.subtitle_tracks,
        info.sample_rate,
        info.audio_channels,
        info.duration_us,
    });
}

fn writeProbeJson(writer: anytype, info: video.ProbeInfo) !void {
    try writer.print(
        "{{\"format\":\"{s}\",\"width\":{d},\"height\":{d},\"fps_num\":{d},\"fps_den\":{d},\"video_tracks\":{d},\"audio_tracks\":{d},\"subtitle_tracks\":{d},\"sample_rate\":{d},\"audio_channels\":{d},\"duration_us\":{d}}}\n",
        .{
            @tagName(info.format),
            info.width,
            info.height,
            info.fps_num,
            info.fps_den,
            info.video_tracks,
            info.audio_tracks,
            info.subtitle_tracks,
            info.sample_rate,
            info.audio_channels,
            info.duration_us,
        },
    );
}

fn writeFormatsList(writer: anytype) !void {
    for (std.enums.values(video.DetectedFormat)) |fmt| {
        if (fmt != .unknown) {
            try writer.print("{s}\n", .{@tagName(fmt)});
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var stdout_buf: [4096]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(io, &stdout_buf);
    const out = &stdout_w.interface;

    if (args.len < 2 or std.mem.eql(u8, args[1], "-h") or std.mem.eql(u8, args[1], "--help")) {
        try out.print(
            "zig-video {f} (cpu: {s})\nUsage: zig-video <probe [--json] <file>|formats|version>\n",
            .{ video.version, @tagName(video.cpu.detect()) },
        );
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "version") or std.mem.eql(u8, args[1], "--version") or std.mem.eql(u8, args[1], "-V")) {
        try out.print("zig-video {f} (cpu: {s})\n", .{ video.version, @tagName(video.cpu.detect()) });
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "formats")) {
        try writeFormatsList(out);
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "probe")) {
        var json_mode = false;
        var file_path: ?[]const u8 = null;
        for (args[2..]) |arg| {
            if (std.mem.eql(u8, arg, "--json") or std.mem.eql(u8, arg, "-j")) {
                json_mode = true;
            } else if (file_path == null) {
                file_path = arg;
            }
        }
        const path = file_path orelse {
            try out.writeAll("zig-video probe: missing file path\n");
            try out.flush();
            std.process.exit(2);
        };
        const info = try video.probe.probeFileWithIo(gpa, io, path);
        if (json_mode) {
            try writeProbeJson(out, info);
        } else {
            try writeProbeLine(out, info);
        }
        try out.flush();
        return;
    }

    try out.print("zig-video {f}: unknown command '{s}'\n", .{ video.version, args[1] });
    try out.flush();
    std.process.exit(2);
}

test "main imports video library cleanly and formats probe output" {
    try std.testing.expect(video.version.major == 0);

    const info = video.ProbeInfo{
        .format = .mp4,
        .width = 1920,
        .height = 1080,
        .fps_num = 30,
        .fps_den = 1,
        .video_tracks = 1,
        .audio_tracks = 1,
        .subtitle_tracks = 0,
        .sample_rate = 48000,
        .audio_channels = 2,
        .duration_us = 10_000_000,
    };

    var line_aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer line_aw.deinit();
    try writeProbeLine(&line_aw.writer, info);
    const line = line_aw.written();
    try std.testing.expect(std.mem.indexOf(u8, line, "format=mp4") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "width=1920") != null);

    var json_aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer json_aw.deinit();
    try writeProbeJson(&json_aw.writer, info);
    const json = json_aw.written();
    try std.testing.expect(std.mem.indexOf(u8, json, "\"format\":\"mp4\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"duration_us\":10000000") != null);

    var fmt_aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer fmt_aw.deinit();
    try writeFormatsList(&fmt_aw.writer);
    try std.testing.expect(std.mem.indexOf(u8, fmt_aw.written(), "mp4\n") != null);
}
