const std = @import("std");
const video = @import("video");

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const iterations = if (args.len > 1) try std.fmt.parseInt(usize, args[1], 10) else 10_000;
    const seed = if (args.len > 2) try std.fmt.parseInt(u64, args[2], 10) else 0x5eed_5eed;

    var prng = std.Random.DefaultPrng.init(seed);
    const rng = prng.random();
    var buf: [512]u8 = undefined;

    for (0..iterations) |i| {
        const len = rng.uintLessThan(usize, buf.len + 1);
        rng.bytes(buf[0..len]);
        const slice = buf[0..len];

        // 1. Format detection and probing
        _ = video.probe.detectFormat(slice);
        _ = video.probe.probeMemory(a, slice) catch {};

        // 2. Rotate through container, codec, subtitle, and streaming parsers
        switch (i % 10) {
            0 => {
                var buf_src = video.BufferSource.init(slice);
                var src = buf_src.source();
                var reader = video.Mp4Reader.init(a, &src);
                defer reader.deinit();
                reader.parse() catch {};
            },
            1 => {
                if (video.WebmReader.init(a, slice)) |r| {
                    var reader = r;
                    reader.deinit();
                } else |_| {}
            },
            2 => {
                if (video.FlvDemuxer.init(slice, a)) |d| {
                    var demuxer = d;
                    defer demuxer.deinit();
                    while (demuxer.readNextTag()) |_| {}
                }
            },
            3 => {
                if (video.MpegTsReader.init(slice, a)) |r| {
                    var reader = r;
                    defer reader.deinit();
                    reader.parseTables() catch {};
                } else |_| {}
            },
            4 => {
                if (video.AviReader.init(a, slice)) |r| {
                    var reader = r;
                    reader.deinit();
                } else |_| {}
            },
            5 => {
                if (video.GifReader.init(a, slice)) |r| {
                    var reader = r;
                    reader.deinit();
                } else |_| {}
            },
            6 => {
                var nal_it = video.H264NalIterator.init(slice);
                while (nal_it.next()) |_| {}
                var hevc_it = video.HevcNalIterator.init(slice);
                while (hevc_it.next()) |_| {}
                _ = video.MjpegParser.parseFrameInfo(slice) catch {};
                var mjpeg_dec = video.MjpegDecoder.init(a);
                if (mjpeg_dec.decodeFrame(slice)) |px| a.free(px) else |_| {}
            },
            7 => {
                var obu_it = video.Av1ObuIterator.init(slice);
                while (obu_it.next() catch null) |_| {}
                _ = video.parseSuperframeIndex(slice) catch {};
            },
            8 => {
                var srt_p = video.SrtParser.init(a);
                defer srt_p.deinit();
                srt_p.parse(slice) catch {};

                var vtt_p = video.VttParser.init(a);
                defer vtt_p.deinit();
                vtt_p.parse(slice) catch {};
            },
            9 => {
                var hls_p = video.HlsPlaylist.init(a);
                defer hls_p.deinit();
                hls_p.parse(slice) catch {};
                _ = video.RtpPacket.parse(slice) catch {};
            },
            else => unreachable,
        }
    }
    std.debug.print("fuzz: {d} cases, seed {d}, ok\n", .{ iterations, seed });
}
