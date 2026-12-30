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

        // 2. Rotate through container, codec, broadcast, subtitle, metadata, HDR, and streaming parsers
        switch (i % 30) {
            0 => {
                var buf_src = video.BufferSource.init(slice);
                var src = buf_src.source();
                var reader = video.Mp4Reader.init(a, &src);
                defer reader.deinit();
                if (reader.parse()) |_| {
                    var sample_buf: [256]u8 = undefined;
                    for (0..@min(reader.getTrackCount(), 4)) |ti| {
                        _ = reader.readSample(ti, 0, &sample_buf) catch {};
                    }
                } else |_| {}
            },
            1 => {
                if (video.WebmReader.init(a, slice)) |r| {
                    var reader = r;
                    defer reader.deinit();
                    if (reader.readPackets(a)) |pkts| {
                        var list = pkts;
                        list.deinit(a);
                    } else |_| {}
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
                    if (reader.readPesPackets(a)) |pkts| {
                        var list = pkts;
                        for (list.items) |*p| p.deinit(a);
                        list.deinit(a);
                    } else |_| {}
                } else |_| {}
            },
            4 => {
                if (video.AviReader.init(a, slice)) |r| {
                    var reader = r;
                    defer reader.deinit();
                    if (reader.readPackets(a)) |pkts| {
                        var list = pkts;
                        list.deinit(a);
                    } else |_| {}
                } else |_| {}
            },
            5 => {
                if (video.GifReader.init(a, slice)) |r| {
                    var reader = r;
                    reader.deinit();
                } else |_| {}
                if (video.decodePng(a, slice)) |p| {
                    var img = p;
                    img.deinit();
                } else |_| {}
                if (video.extractThumbnailsFromMemory(a, slice, 2, .{})) |ts| {
                    var list = ts;
                    for (list.items) |*t| t.deinit();
                    list.deinit(a);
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
                if (video.segmentMemory(a, slice, .{ .target_duration_secs = 2.0 })) |pkg| {
                    var p = pkg;
                    p.deinit();
                } else |_| {}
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
            14 => {
                if (video.MxfDemuxer.init(slice, a)) |d| {
                    var demuxer = d;
                    demuxer.deinit();
                }
                if (video.MxfPartitionPack.parse(slice, a)) |p| {
                    var pack = p;
                    pack.deinit(a);
                }
                var mp4_meta = video.Mp4MetadataParser.init(slice, a);
                defer mp4_meta.deinit();
                mp4_meta.parse() catch {};
                var mkv_tags = video.MatroskaTagsParser.init(slice, a);
                defer mkv_tags.deinit();
                mkv_tags.parse() catch {};
            },
            15 => {
                if (video.Id3v2Parser.init(slice, a)) |p| {
                    var parser = p;
                    if (parser.getAllFrames()) |m| {
                        var map = m;
                        var it = map.iterator();
                        while (it.next()) |entry| {
                            a.free(entry.key_ptr.*);
                            a.free(entry.value_ptr.*);
                        }
                        map.deinit();
                    } else |_| {}
                } else |_| {}
                _ = video.parseId3v1(slice);
                var ass_p = video.AssParser.init(a);
                defer ass_p.deinit();
                ass_p.parse(slice) catch {};
                var ttml_p = video.TtmlParser.init(a);
                defer ttml_p.deinit();
                ttml_p.parse(slice) catch {};
            },
            16 => {
                if (video.FlacReader.init(a, slice)) |r| {
                    var reader = r;
                    defer reader.deinit();
                    if (reader.decodeNextFrame() catch null) |f| {
                        var frame = f;
                        frame.deinit();
                    }
                } else |_| {}
                if (video.FlacPicture.parse(a, slice)) |p| {
                    var pic = p;
                    pic.deinit();
                } else |_| {}
                if (video.OggReader.init(a, slice)) |r| {
                    var reader = r;
                    defer reader.deinit();
                    if (reader.readPackets(a, null)) |pkts| {
                        var list = pkts;
                        for (list.items) |*p| p.deinit(a);
                        list.deinit(a);
                    } else |_| {}
                } else |_| {}
                if (video.remuxMemory(a, slice, .ogg, .{})) |out| a.free(out) else |_| {}
                _ = video.OggOpusHeadInfo.parse(slice) catch {};
                _ = video.OggVorbisInfo.parse(slice) catch {};
                if (video.WavReader.fromMemory(a, slice)) |r| {
                    var reader = r;
                    reader.deinit();
                } else |_| {}
            },
            17 => {
                _ = video.OpusIdHeader.parse(slice) catch {};
                _ = video.OpusDOpsBox.parse(slice) catch {};
                if (video.OpusCommentHeader.parse(a, slice)) |c| {
                    var hdr = c;
                    hdr.deinit();
                } else |_| {}
                _ = video.AudioSpecificConfig.parse(slice) catch {};
                _ = video.AdtsHeader.parse(slice) catch {};
                var vvc_it = video.VvcNalIterator.init(slice);
                while (vvc_it.next()) |_| {}
                _ = video.VvcVps.parse(slice) catch {};
                _ = video.VvcSps.parse(slice) catch {};
                _ = video.VvcPps.parse(slice) catch {};
                if (video.VvcCRecord.parse(a, slice)) |rec| {
                    var r = rec;
                    r.deinit();
                } else |_| {}
            },
            18 => {
                var dash_m = video.dash.Manifest.init(a);
                defer dash_m.deinit();
                dash_m.parse(slice) catch {};
                var rtmp_c = video.rtmp.RtmpConnection.init(a);
                defer rtmp_c.deinit();
                if (rtmp_c.decodeChunk(slice) catch null) |msg| {
                    var m = msg;
                    m.deinit(a);
                }
                if (video.rtp.RtspRequest.parse(slice, a)) |req| {
                    var r = req;
                    r.deinit();
                } else |_| {}
                if (video.rtp.RtspResponse.parse(slice, a)) |resp| {
                    var r = resp;
                    r.deinit();
                } else |_| {}
                if (video.nal_convert.addEmulationPrevention(slice, a)) |ep| {
                    a.free(ep);
                } else |_| {}
            },
            19 => {
                if (video.lut.parseCube(slice, a)) |res| {
                    switch (res) {
                        .lut_1d => |*l| {
                            var lut = l.*;
                            _ = lut.apply(0.5, 0.25, 0.75);
                            lut.deinit();
                        },
                        .lut_3d => |*l| {
                            var lut = l.*;
                            _ = lut.apply(0.5, 0.25, 0.75);
                            _ = lut.applyTetrahedral(0.5, 0.25, 0.75);
                            lut.deinit();
                        },
                    }
                } else |_| {}
                if (video.lut.parse3dl(slice, a)) |l| {
                    var lut = l;
                    lut.deinit();
                } else |_| {}
                if (video.lut.parseCsp(slice, a)) |l| {
                    var lut = l;
                    lut.deinit();
                } else |_| {}
            },
            20 => {
                var mp4_ch = video.Mp4ChapterParser.init(slice, a);
                if (mp4_ch.parse()) |ed| {
                    var edition = ed;
                    edition.deinit(a);
                } else |_| {}
                var mkv_ch = video.MkvChapterParser.init(slice, a);
                if (mkv_ch.parse()) |eds| {
                    var editions = eds;
                    for (editions.items) |*e| e.deinit(a);
                    editions.deinit(a);
                } else |_| {}
                _ = video.hdr.parseHdr10Plus(slice);
                _ = video.hdr.parseDolbyVisionConfig(slice);
                _ = video.hdr.parseMasteringDisplaySei(slice);
                _ = video.hdr.parseContentLightLevelSei(slice);
            },
            21 => {
                var dec608 = video.Cea608Decoder.init(a);
                var pos: usize = 0;
                while (pos + 1 < slice.len) : (pos += 2) {
                    if (dec608.decode(slice[pos], slice[pos + 1]) catch null) |ev| {
                        switch (ev) {
                            .caption_ready => |txt| a.free(txt),
                            else => {},
                        }
                    }
                }
                if (dec608.getDisplayedText()) |txt| a.free(txt) else |_| {}
                _ = video.cea608.Line21Extractor.extractFromLine21(slice);
                _ = video.cea608.Cea608UserData.extractFromUserData(slice);

                var dec708 = video.Cea708Decoder.init(a);
                if (dec708.decodePacket(slice)) |evs| {
                    dec708.deinitEvents(evs);
                } else |_| {}
            },
            22 => {
                _ = video.subtitle_convert.detectFormat(slice);
                if (video.subtitle_convert.convert(slice, .vtt, a)) |out| a.free(out) else |_| {}
                if (video.rtp.SdpSession.parse(slice, a)) |s| {
                    var sess = s;
                    sess.deinit();
                } else |_| {}
                var h264_sps = video.SpsParser.init(a);
                _ = h264_sps.parse(slice) catch {};
                var h264_pps = video.PpsParser.init(a);
                _ = h264_pps.parse(slice) catch {};
                var hevc_vps = video.HevcVpsParser.init(a);
                _ = hevc_vps.parse(slice) catch {};
                var hevc_sps = video.HevcSpsParser.init(a);
                _ = hevc_sps.parse(slice) catch {};
                var hevc_pps = video.HevcPpsParser.init(a);
                _ = hevc_pps.parse(slice) catch {};
            },
            23 => {
                var cenc = video.CencParser.init(slice, a);
                if (cenc.parsePssh(slice)) |p| {
                    var pssh = p;
                    pssh.deinit(a);
                } else |_| {}
                _ = cenc.parseTenc(slice) catch {};
                if (cenc.findPsshBoxes()) |boxes| {
                    var list = boxes;
                    for (list.items) |*b| b.deinit(a);
                    list.deinit(a);
                } else |_| {}
                _ = video.drm.parseWidevineData(slice);
                _ = video.drm.parsePlayReadyData(slice, a) catch {};
            },
            24 => {
                _ = video.AvcFrameParser.getFrameType(slice);
                _ = video.HevcFrameParser.getFrameType(slice);
                _ = video.Mpeg2FrameParser.getFrameType(slice);
                _ = video.Mpeg2FrameParser.findGopHeader(slice);
                _ = video.Vp9SeekFrameParser.getFrameType(slice);
                _ = video.Av1FrameParser.getFrameType(slice);
                _ = video.Timecode.parse(slice);
                _ = video.LtcFrame.decode(slice);
            },
            25 => {
                if (video.parseAnnexB(slice, a)) |nals| {
                    var list = nals;
                    list.deinit(a);
                } else |_| {}
                if (video.parseLengthPrefixed(slice, 4, a)) |nals| {
                    var list = nals;
                    list.deinit(a);
                } else |_| {}
                if (video.annexBToLengthPrefixed(slice, 4, a)) |out| a.free(out) else |_| {}
                if (video.lengthPrefixedToAnnexB(slice, 4, true, a)) |out| a.free(out) else |_| {}
                if (video.nal_convert.removeEmulationPrevention(slice, a)) |out| a.free(out) else |_| {}
                _ = video.extractParameterSets(slice, .h264, a) catch {};
                _ = video.extractParameterSets(slice, .h265, a) catch {};
                if (video.rtmp.RtmpUrl.parse(slice, a)) |u| {
                    var url = u;
                    url.deinit(a);
                } else |_| {}
            },
            26 => {
                _ = video.rtp_packetizer.hevcProfile(slice) catch {};
                const rtp_cfg = video.rtp_packetizer.Config{
                    .codec = .h264,
                    .format = .annex_b,
                    .mtu = 128,
                    .sequence = 1,
                    .timestamp = 90000,
                    .ssrc = 1,
                };
                if (video.RtpPacketizer.init(rtp_cfg, slice, .{ .max_packets = 64 })) |pktz| {
                    var p = pktz;
                    var pkt_buf: [128]u8 = undefined;
                    while ((p.next(&pkt_buf) catch 0) > 0) {}
                } else |_| {}
                _ = video.imf.ImfUuid.parse(slice) catch {};
                _ = video.ImfUtils.timecodeToEditUnits(slice, .{ .numerator = 24, .denominator = 1 }) catch {};
                const kdm = video.dcp.DcpEncryption.Kdm{
                    .id = "k",
                    .annotation = null,
                    .issue_date = slice,
                    .cpl_id = "c",
                    .content_title = "t",
                    .keys = &.{},
                    .not_valid_before = slice,
                    .not_valid_after = slice,
                };
                _ = kdm.isValid(1700000000);
            },
            27 => {
                var cap = video.CaptionHandler.init(a);
                defer cap.deinit();
                cap.extractFromSei(slice, 1000) catch {};
                _ = video.SmptTimecode.fromString(slice);
                var corr = video.CorruptionHandler.init(a);
                defer corr.deinit();
                _ = corr.findNextSyncPoint(slice, 0);
            },
            28 => {
                if (video.TimelineProject.load(slice, a)) |proj| {
                    var p = proj;
                    p.deinit(a);
                } else |_| {}
                if (video.remuxMemory(a, slice, .ts, .{})) |out| a.free(out) else |_| {}
                if (video.remuxMemory(a, slice, .mp4, .{})) |out| a.free(out) else |_| {}
            },
            29 => {
                _ = video.parseHdr10Plus(slice);
                _ = video.parseDolbyVisionConfig(slice);
                _ = video.parseMasteringDisplaySei(slice);
                _ = video.parseContentLightLevelSei(slice);
                if (slice.len >= 16) {
                    const tr: video.HdrTransfer = switch (slice[0] % 3) {
                        0 => .pq,
                        1 => .hlg,
                        else => .linear,
                    };
                    const gm: video.ColorGamut = switch (slice[1] % 3) {
                        0 => .bt2020,
                        1 => .dci_p3,
                        else => .bt709,
                    };
                    const op: video.ToneMapOperator = switch (slice[2] % 5) {
                        0 => .bt2390,
                        1 => .aces,
                        2 => .hable,
                        3 => .reinhard,
                        else => .mobius,
                    };
                    const tm = video.ToneMapper.init(.{
                        .transfer = tr,
                        .source_gamut = gm,
                        .operator = op,
                        .source_peak_nits = @as(f32, @floatFromInt(@as(u32, slice[3]) * 40 + 100)),
                        .target_peak_nits = @as(f32, @floatFromInt(@as(u32, slice[4]) * 4 + 10)),
                    });
                    const px: usize = @min(slice.len / 4, 64);
                    if (px > 0) {
                        var dst: [256]u8 = undefined;
                        tm.toneMapRgba8(slice[0 .. px * 4], dst[0 .. px * 4], @intCast(px), 1) catch {};
                    }
                }
            },
            else => unreachable,
        }
    }
    std.debug.print("fuzz: {d} cases, seed {d}, ok\n", .{ iterations, seed });
}
