const std = @import("std");
const bench = @import("bench");
const video = @import("video");

const WIDTH = 640;
const HEIGHT = 360;

var y_plane: [WIDTH * HEIGHT]u8 = undefined;
var u_plane: [(WIDTH / 2) * (HEIGHT / 2)]u8 = undefined;
var v_plane: [(WIDTH / 2) * (HEIGHT / 2)]u8 = undefined;
var rgb_out: [WIDTH * HEIGHT * 3]u8 = undefined;
var sink: u64 = 0;

fn benchYuv420ToRgb() void {
    const conv = video.yuv_rgb.Conversion.init(.bt709, .limited);
    var y_row: usize = 0;
    while (y_row < HEIGHT) : (y_row += 1) {
        const uv_row = y_row >> 1;
        var x: usize = 0;
        while (x < WIDTH) : (x += 1) {
            const y_val = y_plane[y_row * WIDTH + x];
            const uv_idx = uv_row * (WIDTH / 2) + (x >> 1);
            const rgb = conv.toRgb(y_val, u_plane[uv_idx], v_plane[uv_idx]);
            const out_idx = (y_row * WIDTH + x) * 3;
            rgb_out[out_idx] = rgb[0];
            rgb_out[out_idx + 1] = rgb[1];
            rgb_out[out_idx + 2] = rgb[2];
        }
    }
    sink +%= rgb_out[0];
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const out_path = if (args.len > 1) args[1] else "zig-out/bench.json";
    if (std.fs.path.dirname(out_path)) |dir| try std.Io.Dir.cwd().createDirPath(init.io, dir);

    @memset(&y_plane, 128);
    @memset(&u_plane, 110);
    @memset(&v_plane, 150);

    var suite = bench.BenchmarkSuite.init(init.gpa, init.io);
    defer suite.deinit();
    try suite.add("yuv420p->rgb24 640x360 BT.709", benchYuv420ToRgb);
    suite.setBaseline(out_path);
    try suite.run();
    std.mem.doNotOptimizeAway(sink);
}
