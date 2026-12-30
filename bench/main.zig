const std = @import("std");
const bench = @import("bench");
const video = @import("video");

const WIDTH = 640;
const HEIGHT = 360;

const MJPEG_W = 320;
const MJPEG_H = 240;

const SCALE_SRC_W = 320;
const SCALE_SRC_H = 180;
const SCALE_DST_W = 160;
const SCALE_DST_H = 90;

var y_plane: [WIDTH * HEIGHT]u8 = undefined;
var u_plane: [(WIDTH / 2) * (HEIGHT / 2)]u8 = undefined;
var v_plane: [(WIDTH / 2) * (HEIGHT / 2)]u8 = undefined;
var yuv_ref_buf: [WIDTH * HEIGHT * 3 / 2]u8 = undefined;
var yuv_dist_buf: [WIDTH * HEIGHT * 3 / 2]u8 = undefined;
var rgb_out: [WIDTH * HEIGHT * 3]u8 = undefined;
var mjpeg_rgb: [MJPEG_W * MJPEG_H * 3]u8 = undefined;
var mjpeg_encoded: []u8 = &.{};
var png_rgb_src: [SCALE_SRC_W * SCALE_SRC_H * 3]u8 = undefined;
var png_encoded: []u8 = &.{};
var webm_fixture: []u8 = &.{};
var mp4_fixture: []u8 = &.{};
var ts_fixture: []u8 = &.{};
var flac_pcm: [4096 * 2]i32 = undefined;
var flac_fixture: []u8 = &.{};
var scale_src_frame: video.VideoFrame = undefined;
var cs_rgba_frame: video.VideoFrame = undefined;
var scenecut_detector: video.ScenecutDetector = undefined;
var lut_rgba_buf: [SCALE_SRC_W * SCALE_SRC_H * 4]u8 = undefined;
var lut3d_fixture: video.Lut3D = undefined;
var bench_alloc: std.mem.Allocator = undefined;
var sink: u64 = 0;

// Minimal valid MP4 ftyp header for fast container probe benchmark.
const sample_mp4 = [_]u8{
    0x00, 0x00, 0x00, 0x14, 'f',  't',  'y',  'p',
    'i',  's',  'o',  'm',  0x00, 0x00, 0x02, 0x00,
    'i',  's',  'o',  'm',
};

fn benchYuv420ToRgb() void {
    const conv = video.yuv_rgb.Conversion.init(.bt709, .limited);
    const src = video.yuv_rgb.I420{
        .width = WIDTH,
        .height = HEIGHT,
        .planes = .{ &y_plane, &u_plane, &v_plane },
        .strides = .{ WIDTH, WIDTH / 2, WIDTH / 2 },
    };
    video.yuv_rgb.decode420(src, conv, &rgb_out, WIDTH * 3) catch return;
    sink +%= rgb_out[0];
}

fn benchRgbToYuv420() void {
    const conv = video.yuv_rgb.Conversion.init(.bt709, .limited);
    video.yuv_rgb.encode420(&rgb_out, WIDTH, HEIGHT, WIDTH * 3, .{ &y_plane, &u_plane, &v_plane }, .{ WIDTH, WIDTH / 2, WIDTH / 2 }, conv) catch return;
    sink +%= y_plane[0] +% u_plane[0];
}

fn benchScaleBilinear() void {
    const filter = video.ScaleFilter.init(bench_alloc, SCALE_DST_W, SCALE_DST_H, .bilinear);
    var dst = filter.apply(&scale_src_frame) catch return;
    defer dst.deinit();
    sink +%= dst.data[0];
}

fn benchScaleBicubic() void {
    const filter = video.ScaleFilter.init(bench_alloc, SCALE_DST_W, SCALE_DST_H, .bicubic);
    var dst = filter.apply(&scale_src_frame) catch return;
    defer dst.deinit();
    sink +%= dst.data[0];
}

fn benchScaleLanczos() void {
    const filter = video.ScaleFilter.init(bench_alloc, SCALE_DST_W, SCALE_DST_H, .lanczos);
    var dst = filter.apply(&scale_src_frame) catch return;
    defer dst.deinit();
    sink +%= dst.data[0];
}

fn benchScaleArea() void {
    const filter = video.ScaleFilter.init(bench_alloc, SCALE_DST_W, SCALE_DST_H, .area);
    var dst = filter.apply(&scale_src_frame) catch return;
    defer dst.deinit();
    sink +%= dst.data[0];
}

fn benchLut3dTetraRgba() void {
    video.LutProcessor.apply3D_rgba_u8(&lut3d_fixture, &lut_rgba_buf, SCALE_SRC_W, SCALE_SRC_H, true);
    sink +%= lut_rgba_buf[0];
}

fn benchColorFilter() void {
    const filter = video.ColorFilter.init(bench_alloc, .{ .brightness = 0.05, .contrast = 1.1, .saturation = 1.25, .gamma = 1.1 });
    var dst = filter.apply(&scale_src_frame) catch return;
    defer dst.deinit();
    sink +%= dst.data[0];
}

fn benchGaussianBlur5x5() void {
    const filter = video.BlurFilter.init(bench_alloc, 3);
    var dst = filter.applyGaussian(&scale_src_frame) catch return;
    defer dst.deinit();
    sink +%= dst.data[0];
}

fn benchMjpegEncode() void {
    const enc = video.MjpegEncoder.init(bench_alloc, .{ .quality = 85, .chroma_subsampling = .yuv420 });
    const bytes = enc.encodeRgb24(&mjpeg_rgb, MJPEG_W, MJPEG_H) catch return;
    defer bench_alloc.free(bytes);
    sink +%= bytes.len;
}

fn benchMjpegDecode() void {
    var dec = video.MjpegDecoder.init(bench_alloc);
    const pixels = dec.decodeFrame(mjpeg_encoded) catch return;
    defer bench_alloc.free(pixels);
    sink +%= pixels[0];
}

fn benchPngEncode() void {
    const out = video.encodePngRgb24(bench_alloc, &png_rgb_src, SCALE_SRC_W, SCALE_SRC_H) catch return;
    defer bench_alloc.free(out);
    sink +%= out.len;
}

fn benchPngDecode() void {
    var dec = video.decodePng(bench_alloc, png_encoded) catch return;
    defer dec.deinit();
    sink +%= dec.pixels[0];
}

fn benchProbeMp4() void {
    const fmt = video.probe.detectFormat(&sample_mp4);
    sink +%= @backingInt(fmt);
}

fn benchWebmDemux() void {
    var reader = video.WebmReader.init(bench_alloc, webm_fixture) catch return;
    defer reader.deinit();
    var pkts = reader.readPackets(bench_alloc) catch return;
    defer pkts.deinit(bench_alloc);
    sink +%= pkts.items.len;
}

fn benchTsPesDemux() void {
    var reader = video.MpegTsReader.init(ts_fixture, bench_alloc) catch return;
    defer reader.deinit();
    var pes = reader.readPesPackets(bench_alloc) catch return;
    defer {
        for (pes.items) |*p| p.deinit(bench_alloc);
        pes.deinit(bench_alloc);
    }
    sink +%= pes.items.len;
}

fn benchRemuxMp4ToTs() void {
    const out = video.remuxMemory(bench_alloc, mp4_fixture, .ts, .{}) catch return;
    defer bench_alloc.free(out);
    sink +%= out.len;
}

fn benchFlacEncode() void {
    const out = video.encodeFlacPcmI32(bench_alloc, .{
        .sample_rate = 48000,
        .channels = 2,
        .bits_per_sample = 16,
        .block_size = 4096,
    }, &flac_pcm) catch return;
    defer bench_alloc.free(out);
    sink +%= out.len;
}

fn benchFlacDecode() void {
    var reader = video.FlacReader.init(bench_alloc, flac_fixture) catch return;
    defer reader.deinit();
    const pcm = reader.decodeAllPcmI32(bench_alloc) catch return;
    defer bench_alloc.free(pcm);
    sink +%= pcm.len;
}

fn benchPsnr640x360() void {
    const res = video.calculatePsnr(&yuv_ref_buf, &yuv_dist_buf, WIDTH, HEIGHT, 8) catch return;
    sink +%= @as(u64, @intFromFloat(@max(0.0, res.y * 100.0)));
}

fn benchSsim640x360() void {
    const res = video.calculateSsim(&yuv_ref_buf, &yuv_dist_buf, WIDTH, HEIGHT, bench_alloc) catch return;
    sink +%= @as(u64, @intFromFloat(@max(0.0, res.y * 1000.0)));
}

fn benchDetectBlackFrame640x360() void {
    const res = video.detectBlackFrame(&yuv_ref_buf, WIDTH, HEIGHT, .{});
    sink +%= @as(u64, res.max_brightness);
}

fn benchColorspaceRgbaToYuv420() void {
    const conv = video.ColorSpaceConverter.init(bench_alloc, .rgba32, .yuv420p, .bt709);
    var out = conv.convert(&cs_rgba_frame) catch return;
    defer out.deinit();
    sink +%= out.data[0];
}

fn benchScenecut640x360() void {
    const res = scenecut_detector.processFrame(&yuv_ref_buf, WIDTH, HEIGHT) catch return;
    if (res) |r| sink +%= r.frame_number;
}

fn benchDeinterlaceBlend640x360() void {
    const filter = video.DeinterlaceFilter.init(bench_alloc, .blend);
    var out = filter.apply(&cs_rgba_frame) catch return;
    defer out.deinit();
    sink +%= out.data[0];
}

var hdr_tonemap_bt2390: video.ToneMapper = undefined;
var hdr_tonemap_aces: video.ToneMapper = undefined;
var hdr_tonemap_out: [WIDTH * HEIGHT * 4]u8 = undefined;

fn benchHdrTonemapBt2390() void {
    hdr_tonemap_bt2390.toneMapRgba8(cs_rgba_frame.data, &hdr_tonemap_out, WIDTH, HEIGHT) catch return;
    sink +%= hdr_tonemap_out[0];
}

fn benchHdrTonemapAces() void {
    hdr_tonemap_aces.toneMapRgba8(cs_rgba_frame.data, &hdr_tonemap_out, WIDTH, HEIGHT) catch return;
    sink +%= hdr_tonemap_out[0];
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const out_path = if (args.len > 1) args[1] else "zig-out/bench.json";
    if (std.fs.path.dirname(out_path)) |dir| try std.Io.Dir.cwd().createDirPath(init.io, dir);

    bench_alloc = init.gpa;
    @memset(&y_plane, 128);
    @memset(&u_plane, 110);
    @memset(&v_plane, 150);
    for (0..yuv_ref_buf.len) |i| {
        const v: u8 = @truncate(i * 7 + 13);
        yuv_ref_buf[i] = v;
        yuv_dist_buf[i] = v +% @as(u8, @intCast(i & 3));
    }
    for (0..WIDTH * HEIGHT) |i| {
        rgb_out[i * 3] = @truncate(i);
        rgb_out[i * 3 + 1] = @truncate(i >> 2);
        rgb_out[i * 3 + 2] = @truncate(i >> 4);
    }
    for (0..MJPEG_W * MJPEG_H) |i| {
        mjpeg_rgb[i * 3] = @truncate(i);
        mjpeg_rgb[i * 3 + 1] = @truncate(i >> 1);
        mjpeg_rgb[i * 3 + 2] = 128;
    }

    const enc = video.MjpegEncoder.init(bench_alloc, .{ .quality = 85, .chroma_subsampling = .yuv420 });
    mjpeg_encoded = try enc.encodeRgb24(&mjpeg_rgb, MJPEG_W, MJPEG_H);
    defer bench_alloc.free(mjpeg_encoded);

    for (0..SCALE_SRC_H) |y| {
        for (0..SCALE_SRC_W) |x| {
            const o = (y * SCALE_SRC_W + x) * 3;
            png_rgb_src[o] = @truncate(x * 2 + y);
            png_rgb_src[o + 1] = @truncate(y * 3 + (x >> 1));
            png_rgb_src[o + 2] = @truncate((x ^ y) & 0xF0);
        }
    }
    png_encoded = try video.encodePngRgb24(bench_alloc, &png_rgb_src, SCALE_SRC_W, SCALE_SRC_H);
    defer bench_alloc.free(png_encoded);

    scale_src_frame = try video.VideoFrame.init(bench_alloc, SCALE_SRC_W, SCALE_SRC_H, .rgba32);
    defer scale_src_frame.deinit();
    @memset(scale_src_frame.data, 160);
    cs_rgba_frame = try video.VideoFrame.init(bench_alloc, WIDTH, HEIGHT, .rgba32);
    defer cs_rgba_frame.deinit();
    @memset(cs_rgba_frame.data, 140);
    scenecut_detector = video.ScenecutDetector.init(bench_alloc, .{ .min_scene_length_frames = 1 });
    defer scenecut_detector.deinit();
    _ = try scenecut_detector.processFrame(&yuv_ref_buf, WIDTH, HEIGHT);
    @memset(&lut_rgba_buf, 128);
    lut3d_fixture = try video.LutGenerator.createIdentity3D(33, bench_alloc);
    defer lut3d_fixture.deinit();
    hdr_tonemap_bt2390 = video.ToneMapper.init(.{ .transfer = .pq, .source_gamut = .bt2020, .operator = .bt2390 });
    hdr_tonemap_aces = video.ToneMapper.init(.{ .transfer = .pq, .source_gamut = .bt2020, .operator = .aces });

    // Build synthetic WebM, MP4, and MPEG-TS fixtures for demux/remux benchmarks
    var wm = video.WebmMuxer.init(bench_alloc, .webm);
    defer wm.deinit();
    const wvt = try wm.addVideoTrack(.{ .codec_id = video.WebmCodecId.V_VP9, .width = 640, .height = 360 });
    var frame_blob: [256]u8 = @splat(0x55);
    for (0..30) |fi| {
        try wm.writePacket(wvt, @intCast(fi * 33), &frame_blob, fi == 0);
    }
    webm_fixture = try wm.finalize();
    defer bench_alloc.free(webm_fixture);

    var mm = video.Mp4Muxer.init(bench_alloc);
    defer mm.deinit();
    const sps = [_]u8{ 0x67, 0x42, 0x00, 0x1E, 0x9A, 0x74, 0x05, 0x01, 0xED, 0x80 };
    const pps = [_]u8{ 0x68, 0xCE, 0x3C, 0x80 };
    const avcc = [_]u8{ 1, 0x42, 0x00, 0x1E, 0xFF, 0xE1, 0x00, @intCast(sps.len) } ++ sps ++ [_]u8{ 1, 0x00, @intCast(pps.len) } ++ pps;
    const mvt = try mm.addVideoTrack(.{ .width = 640, .height = 360, .codec = .h264, .timescale = 90_000, .codec_config = &avcc });
    const lp_idr = [_]u8{ 0x00, 0x00, 0x00, 0x04, 0x65, 0x88, 0x84, 0x21 };
    const lp_p = [_]u8{ 0x00, 0x00, 0x00, 0x04, 0x41, 0x9A, 0x01, 0x02 };
    for (0..20) |fi| {
        const ts: i64 = @intCast(fi * 3000);
        try mm.writeSample(mvt, .{
            .data = if (fi == 0) &lp_idr else &lp_p,
            .duration = 3000,
            .pts = ts,
            .dts = ts,
            .is_keyframe = fi == 0,
            .composition_offset = 0,
        });
    }
    mp4_fixture = try mm.finalize();
    defer bench_alloc.free(mp4_fixture);

    ts_fixture = try video.remuxMemory(bench_alloc, mp4_fixture, .ts, .{});
    defer bench_alloc.free(ts_fixture);

    for (0..4096) |i| {
        const t = @as(f64, @floatFromInt(i)) / 48000.0;
        flac_pcm[i * 2] = @intFromFloat(@round(@sin(t * 440.0 * 2.0 * std.math.pi) * 24000.0));
        flac_pcm[i * 2 + 1] = @intFromFloat(@round(@cos(t * 880.0 * 2.0 * std.math.pi) * 20000.0));
    }
    flac_fixture = try video.encodeFlacPcmI32(bench_alloc, .{
        .sample_rate = 48000,
        .channels = 2,
        .bits_per_sample = 16,
        .block_size = 4096,
    }, &flac_pcm);
    defer bench_alloc.free(flac_fixture);

    var suite = bench.BenchmarkSuite.init(init.gpa, init.io);
    defer suite.deinit();
    try suite.add("yuv420p->rgb24 640x360 BT.709", benchYuv420ToRgb);
    try suite.add("rgb24->yuv420p 640x360 BT.709", benchRgbToYuv420);
    try suite.add("scale bilinear 320x180->160x90 RGBA", benchScaleBilinear);
    try suite.add("scale bicubic 320x180->160x90 RGBA", benchScaleBicubic);
    try suite.add("scale lanczos 320x180->160x90 RGBA", benchScaleLanczos);
    try suite.add("scale area 320x180->160x90 RGBA", benchScaleArea);
    try suite.add("3D LUT 33x33x33 tetrahedral 320x180 RGBA", benchLut3dTetraRgba);
    try suite.add("color filter 320x180 RGBA (sat+gamma)", benchColorFilter);
    try suite.add("gaussian blur 5x5 320x180 RGBA", benchGaussianBlur5x5);
    try suite.add("mjpeg encode 320x240 q85", benchMjpegEncode);
    try suite.add("mjpeg decode 320x240", benchMjpegDecode);
    try suite.add("png encode 320x180 RGB24", benchPngEncode);
    try suite.add("png decode 320x180 RGB24", benchPngDecode);
    try suite.add("probe mp4 header", benchProbeMp4);
    try suite.add("webm demux 30 packets", benchWebmDemux);
    try suite.add("mpegts pes demux 20 frames", benchTsPesDemux);
    try suite.add("remux mp4->mpegts 20 frames", benchRemuxMp4ToTs);
    try suite.add("flac encode 4096 stereo 16-bit", benchFlacEncode);
    try suite.add("flac decode 4096 stereo 16-bit", benchFlacDecode);
    try suite.add("psnr 640x360 YUV420p", benchPsnr640x360);
    try suite.add("ssim 640x360 YUV420p", benchSsim640x360);
    try suite.add("detectBlackFrame 640x360", benchDetectBlackFrame640x360);
    try suite.add("colorspace rgba32->yuv420p 640x360", benchColorspaceRgbaToYuv420);
    try suite.add("scenecut 640x360 luma", benchScenecut640x360);
    try suite.add("deinterlace blend 640x360 RGBA", benchDeinterlaceBlend640x360);
    try suite.add("hdr tonemap BT.2390 640x360 RGBA", benchHdrTonemapBt2390);
    try suite.add("hdr tonemap ACES 640x360 RGBA", benchHdrTonemapAces);
    suite.setBaseline(out_path);
    try suite.run();
    std.mem.doNotOptimizeAway(sink);
}
