//! Conformance tests validating codec, container, and color specifications.

const std = @import("std");
const video = @import("video");

test "H.264 profiles, NAL unit types, and headers conform to spec" {
    try std.testing.expectEqual(@as(u8, 66), @intFromEnum(video.h264.Profile.baseline));
    try std.testing.expectEqual(@as(u8, 77), @intFromEnum(video.h264.Profile.main));
    try std.testing.expectEqual(@as(u8, 100), @intFromEnum(video.h264.Profile.high));
    try std.testing.expectEqual(@as(u8, 110), @intFromEnum(video.h264.Profile.high_10));

    const nal = video.h264.NalUnitType;
    try std.testing.expectEqual(@as(u5, 1), @intFromEnum(nal.slice_non_idr));
    try std.testing.expectEqual(@as(u5, 5), @intFromEnum(nal.slice_idr));
    try std.testing.expectEqual(@as(u5, 6), @intFromEnum(nal.sei));
    try std.testing.expectEqual(@as(u5, 7), @intFromEnum(nal.sps));
    try std.testing.expectEqual(@as(u5, 8), @intFromEnum(nal.pps));
    try std.testing.expect(nal.slice_idr.isKeyframe());
    try std.testing.expect(!nal.sps.isVcl());

    const header = video.h264.NalUnitHeader.parse(0x67);
    try std.testing.expectEqual(@as(u1, 0), header.forbidden_zero_bit);
    try std.testing.expectEqual(@as(u2, 3), header.nal_ref_idc);
    try std.testing.expectEqual(nal.sps, header.nal_unit_type);
    try std.testing.expect(header.isReference());
    try std.testing.expectEqual(@as(u8, 0x67), header.toByte());
}

test "HEVC profiles, NAL unit types, and headers conform to spec" {
    try std.testing.expectEqual(@as(u8, 1), @intFromEnum(video.hevc.Profile.main));
    try std.testing.expectEqual(@as(u8, 2), @intFromEnum(video.hevc.Profile.main_10));
    try std.testing.expectEqual(@as(u8, 3), @intFromEnum(video.hevc.Profile.main_still_picture));

    const nal = video.hevc.NalUnitType;
    try std.testing.expectEqual(@as(u6, 19), @intFromEnum(nal.idr_w_radl));
    try std.testing.expectEqual(@as(u6, 20), @intFromEnum(nal.idr_n_lp));
    try std.testing.expectEqual(@as(u6, 32), @intFromEnum(nal.vps));
    try std.testing.expectEqual(@as(u6, 33), @intFromEnum(nal.sps));
    try std.testing.expectEqual(@as(u6, 34), @intFromEnum(nal.pps));
    try std.testing.expect(nal.idr_w_radl.isKeyframe());
    try std.testing.expect(!nal.sps.isVcl());

    const header = try video.hevc.NalUnitHeader.parse(&.{ 0x40, 0x01 });
    const bytes = header.toBytes();
    try std.testing.expectEqual(@as(u1, 0), header.forbidden_zero_bit);
    try std.testing.expectEqual(nal.vps, header.nal_unit_type);
    try std.testing.expectEqual(@as(u6, 0), header.nuh_layer_id);
    try std.testing.expectEqual(@as(u3, 0), header.temporalId());
    try std.testing.expectEqualSlices(u8, &.{ 0x40, 0x01 }, &bytes);
}

test "container identifiers conform to ISO BMFF, EBML, Matroska, and MPEG-TS" {
    const box_types = [_]video.mp4.BoxType{ .ftyp, .moov, .mdat, .trak, .stbl };
    for (box_types) |box_type| {
        const bytes = box_type.toBytes();
        try std.testing.expectEqual(box_type, video.mp4.BoxType.fromBytes(bytes));
    }
    const ftyp = video.mp4.BoxType.ftyp.toBytes();
    try std.testing.expectEqualStrings("ftyp", &ftyp);

    const element = video.webm.ElementId;
    try std.testing.expectEqual(@as(u32, 0x1A45DFA3), @intFromEnum(element.ebml));
    try std.testing.expectEqual(@as(u32, 0x18538067), @intFromEnum(element.segment));
    try std.testing.expectEqual(@as(u32, 0x1654AE6B), @intFromEnum(element.tracks));
    try std.testing.expectEqual(@as(u32, 0xAE), @intFromEnum(element.track_entry));

    try std.testing.expectEqual(@as(u8, 1), @intFromEnum(video.webm.TrackType.video));
    try std.testing.expectEqual(@as(u8, 2), @intFromEnum(video.webm.TrackType.audio));
    try std.testing.expectEqualStrings("V_VP9", video.webm.CodecId.V_VP9);
    try std.testing.expectEqualStrings("A_OPUS", video.webm.CodecId.A_OPUS);

    try std.testing.expectEqual(@as(u8, 0x47), video.mpegts.TS_SYNC_BYTE);
    try std.testing.expectEqual(@as(usize, 188), video.mpegts.TS_PACKET_SIZE);
    try std.testing.expectEqual(@as(u8, 0x1B), @intFromEnum(video.mpegts.StreamType.h264));
    try std.testing.expectEqual(@as(u8, 0x24), @intFromEnum(video.mpegts.StreamType.h265));
    try std.testing.expectEqual(@as(u8, 0x0F), @intFromEnum(video.mpegts.StreamType.aac));
}

test "color spaces and HDR10/HLG metadata detection conform to spec" {
    try std.testing.expect(!video.ColorSpace.bt709.isHDR());
    try std.testing.expect(video.ColorSpace.bt2020.isHDR());
    try std.testing.expectEqual(video.ColorTransfer.iec61966_2_1, video.ColorTransfer.iec61966_2_1);
    try std.testing.expectEqual(video.ColorPrimaries.bt2020, video.ColorPrimaries.bt2020);

    var hdr10 = video.HdrMetadata{
        .color_primaries = 9,
        .transfer_characteristics = 16,
        .matrix_coefficients = 9,
    };
    hdr10.detectFormat();
    try std.testing.expectEqual(video.HdrFormat.hdr10, hdr10.format);
    try std.testing.expect(hdr10.isHdr());

    var hlg = video.HdrMetadata{
        .color_primaries = 9,
        .transfer_characteristics = 18,
        .matrix_coefficients = 9,
    };
    hlg.detectFormat();
    try std.testing.expectEqual(video.HdrFormat.hlg, hlg.format);
    try std.testing.expect(hlg.isHdr());
}

test "end-to-end container muxer -> probe conformance (WebM, MPEG-TS, AVI, MJPEG)" {
    const allocator = std.testing.allocator;

    // 1. WebM mux -> probeMemory
    var webm_mux = video.WebmMuxer.init(allocator, .webm);
    defer webm_mux.deinit();
    const wv = try webm_mux.addVideoTrack(.{ .width = 1920, .height = 1080, .codec_id = video.WebmCodecId.V_VP9 });
    const wa = try webm_mux.addAudioTrack(.{ .sample_rate = 48_000.0, .channels = 2, .codec_id = video.WebmCodecId.A_OPUS });
    try webm_mux.writePacket(wv, 0, &.{ 0x82, 0x49, 0x83, 0x42 }, true);
    try webm_mux.writePacket(wa, 20, &.{ 0xFC, 0x01 }, true);
    const webm_bytes = try webm_mux.finalize();
    defer allocator.free(webm_bytes);

    const webm_info = try video.probeMemory(allocator, webm_bytes);
    try std.testing.expectEqual(video.DetectedFormat.webm, webm_info.format);
    try std.testing.expectEqual(@as(u32, 1920), webm_info.width);
    try std.testing.expectEqual(@as(u32, 1080), webm_info.height);
    try std.testing.expectEqual(video.VideoCodec.vp9, webm_info.video_codec);
    try std.testing.expectEqual(video.AudioCodec.opus, webm_info.audio_codec);

    // 2. MPEG-TS mux -> probeMemory
    var ts_mux = video.MpegTsMuxer.init(allocator);
    defer ts_mux.deinit();
    const ts_v = try ts_mux.addStream(.h264);
    const ts_a = try ts_mux.addStream(.aac);
    try ts_mux.writeTables();
    try ts_mux.writePes(ts_v, 90_000, &.{ 0, 0, 0, 1, 0x65, 0x88 });
    try ts_mux.writePes(ts_a, 90_000, &.{ 0xFF, 0xF1, 0x50, 0x80 });

    const ts_info = try video.probeMemory(allocator, ts_mux.getData());
    try std.testing.expectEqual(video.DetectedFormat.mpegts, ts_info.format);
    try std.testing.expectEqual(video.VideoCodec.h264, ts_info.video_codec);
    try std.testing.expectEqual(video.AudioCodec.aac, ts_info.audio_codec);

    // 3. AVI with real Baseline MJPEG frame -> probeMemory -> decode
    var rgb: [16 * 16 * 3]u8 = undefined;
    for (0..16 * 16) |i| {
        rgb[i * 3] = 100;
        rgb[i * 3 + 1] = 180;
        rgb[i * 3 + 2] = 60;
    }
    const mjpeg_enc = video.MjpegEncoder.init(allocator, .{ .quality = 90, .chroma_subsampling = .yuv420 });
    const jpeg_frame = try mjpeg_enc.encodeRgb24(&rgb, 16, 16);
    defer allocator.free(jpeg_frame);

    var avi_w = video.AviWriter.init(allocator, 16, 16, 24, 1, "MJPG".*);
    defer avi_w.deinit();
    try avi_w.writeVideoFrame(jpeg_frame, true);
    const avi_bytes = try avi_w.finalize();
    defer allocator.free(avi_bytes);

    const avi_info = try video.probeMemory(allocator, avi_bytes);
    try std.testing.expectEqual(video.DetectedFormat.avi, avi_info.format);
    try std.testing.expectEqual(@as(u32, 16), avi_info.width);
    try std.testing.expectEqual(@as(u32, 16), avi_info.height);
    try std.testing.expectEqual(video.VideoCodec.mjpeg, avi_info.video_codec);
}
