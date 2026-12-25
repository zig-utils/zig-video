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

        // 2. Rotate through container, codec, broadcast, subtitle, and streaming parsers
        switch (i % 14) {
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
                _ = video.H264Sps.parse(slice) catch {};
                _ = video.H264Pps.parse(slice) catch {};
                if (video.AvcDecoderConfigRecord.parse(a, slice)) |cfg| {
                    var c = cfg;
                    defer c.deinit();
                    _ = c.getSps() catch {};
                    _ = c.getPps() catch {};
                } else |_| {}
                var hevc_it = video.HevcNalIterator.init(slice);
                while (hevc_it.next()) |_| {}
                _ = video.HevcVps.parse(slice) catch {};
                _ = video.HevcSps.parse(slice) catch {};
                _ = video.HevcPps.parse(slice) catch {};
                if (video.HvccRecord.parse(a, slice)) |cfg| {
                    var c = cfg;
                    c.deinit();
                } else |_| {}
                _ = video.MjpegParser.parseFrameInfo(slice) catch {};
                var mjpeg_dec = video.MjpegDecoder.init(a);
                if (mjpeg_dec.decodeFrame(slice)) |px| a.free(px) else |_| {}
            },
            7 => {
                var obu_it = video.Av1ObuIterator.init(slice);
                while (obu_it.next() catch null) |_| {}
                _ = video.av1.Av1CRecord.parse(slice) catch {};
                _ = video.vp9.VpcCRecord.parse(slice) catch {};
                _ = video.parseSuperframeIndex(slice) catch {};
                var vp9_p = video.Vp9FrameParser.init(slice);
                _ = vp9_p.parseUncompressedHeader() catch {};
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
            10 => {
                _ = video.Mpeg2Parser.parseSequenceHeader(slice) catch {};
                _ = video.Mpeg2Parser.parsePictureHeader(slice) catch {};
                _ = video.Mpeg2Parser.parseGopHeader(slice) catch {};
                _ = video.Vp8FrameParser.parseFrameHeader(slice) catch {};
                _ = video.ProResParser.parseFrameHeader(slice) catch {};
                _ = video.DnxParser.parseFrameHeader(slice) catch {};
            },
            11 => {
                var scte_p = video.Scte35Parser.init(a);
                if (scte_p.parse(slice)) |s| {
                    var sec = s;
                    scte_p.deinit(&sec);
                } else |_| {}
                _ = video.AfdParser.parseFromSeiUserData(slice) catch {};
                _ = video.WssDecoder.decodeFromVbi(slice) catch {};
                if (video.TeletextDecoder.init(a)) |d| {
                    var dec = d;
                    defer dec.deinit();
                    if (dec.decodePacket(slice) catch null) |pkt| {
                        dec.processPacket(pkt) catch {};
                    }
                } else |_| {}
            },
            12 => {
                var pgs_dec = video.PgsDecoder.init(a);
                defer pgs_dec.deinit();
                if (pgs_dec.decodeEvent(slice)) |e| {
                    var ev = e;
                    ev.deinit(a);
                } else |_| {}
                _ = video.VobSubParser.parsePacket(slice) catch {};
                var idx = video.VobSubIdx.init(a);
                defer idx.deinit();
                idx.parse(slice) catch {};
            },
            13 => {
                _ = video.Mp3Parser.parseFrameHeader(slice) catch {};
                _ = video.Mp3Parser.parseXingHeader(slice) catch {};
                _ = video.Ac3Parser.parseSyncFrame(slice) catch {};
                _ = video.Ac3Parser.parseEac3Frame(slice) catch {};
                _ = video.DtsParser.parseCoreFrameHeader(slice) catch {};
                var vp = video.VorbisParser.init(a);
                _ = vp.parseIdentificationHeader(slice) catch {};
                if (vp.parseCommentHeader(slice)) |cmt| a.free(cmt.comments) else |_| {}
            },
            else => unreachable,
        }
    }
    std.debug.print("fuzz: {d} cases, seed {d}, ok\n", .{ iterations, seed });
}
