const std = @import("std");
const video = @import("video");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var stdout_buf: [4096]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(io, &stdout_buf);
    const out = &stdout_w.interface;

    if (args.len < 2 or std.mem.eql(u8, args[1], "-h") or std.mem.eql(u8, args[1], "--help")) {
        try out.print("zig-video {f} (cpu: {s})\nUsage: zig-video <probe|version> [file]\n", .{ video.version, @tagName(video.cpu.detect()) });
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "version") or std.mem.eql(u8, args[1], "--version") or std.mem.eql(u8, args[1], "-V")) {
        try out.print("zig-video {f} (cpu: {s})\n", .{ video.version, @tagName(video.cpu.detect()) });
        try out.flush();
        return;
    }

    if (std.mem.eql(u8, args[1], "probe") and args.len >= 3) {
        const info = try video.probe.probeFileWithIo(gpa, io, args[2]);
        try out.print("format={s} width={d} height={d} video_tracks={d} audio_tracks={d} sample_rate={d} channels={d} duration_us={d}\n", .{
            @tagName(info.format),
            info.width,
            info.height,
            info.video_tracks,
            info.audio_tracks,
            info.sample_rate,
            info.audio_channels,
            info.duration_us,
        });
        try out.flush();
        return;
    }

    try out.print("zig-video {f}: unknown command '{s}'\n", .{ video.version, args[1] });
    try out.flush();
    std.process.exit(2);
}

test "main imports video library cleanly" {
    try std.testing.expect(video.version.major == 0);
}
