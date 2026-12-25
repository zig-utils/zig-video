//! Integration tests for public video library workflows.

const std = @import("std");
const video = @import("video");

test "clones video frames with timing and color metadata" {
    const allocator = std.testing.allocator;
    var frame = try video.VideoFrame.init(allocator, 64, 36, .yuv420p);
    defer frame.deinit();
    for (frame.data, 0..) |*byte, index| byte.* = @intCast(index % 251);
    frame.pts = video.Timestamp.fromMilliseconds(1250);
    frame.duration = video.Duration.fromMilliseconds(40);
    frame.color_space = .bt709;
    frame.color_range = .limited;
    frame.color_primaries = .bt709;
    frame.color_transfer = .bt709;

    var cloned = try frame.clone();
    defer cloned.deinit();
    try std.testing.expectEqual(frame.width, cloned.width);
    try std.testing.expectEqual(frame.height, cloned.height);
    try std.testing.expect(cloned.pts.eql(frame.pts));
    try std.testing.expectEqualSlices(u8, frame.data, cloned.data);
    try std.testing.expectEqual(video.ColorSpace.bt709, cloned.color_space);

    cloned.data[0] ^= 0xff;
    try std.testing.expect(cloned.data[0] != frame.data[0]);
}

test "round-trips planar audio samples" {
    const allocator = std.testing.allocator;
    var frame = try video.AudioFrame.init(allocator, 480, .f32p, 2, 48_000);
    defer frame.deinit();
    frame.setSampleF32(0, 0, 0.25);
    frame.setSampleF32(1, 0, -0.5);

    try std.testing.expectApproxEqAbs(@as(f32, 0.25), frame.getSampleF32(0, 0).?, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, -0.5), frame.getSampleF32(1, 0).?, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f64, 0.01), frame.durationSeconds(), 0.000001);
    try std.testing.expectEqual(video.ChannelLayout.stereo, frame.channel_layout);
}

test "clones encoded packets without aliasing storage" {
    const allocator = std.testing.allocator;
    var packet = try video.Packet.fromData(allocator, .video, &.{ 0x00, 0x00, 0x01, 0x67 });
    defer packet.deinit();
    packet.flags.is_key_frame = true;
    packet.pts = video.Timestamp.fromMilliseconds(80);

    var cloned = try packet.clone();
    defer cloned.deinit();
    try std.testing.expect(cloned.isKeyFrame());
    try std.testing.expect(cloned.getTimestamp().eql(packet.pts));
    try std.testing.expectEqualSlices(u8, packet.data, cloned.data);

    cloned.data[3] = 0x68;
    try std.testing.expect(cloned.data[3] != packet.data[3]);
}

test "falls back from invalid PTS to DTS" {
    const allocator = std.testing.allocator;
    var packet = try video.Packet.init(allocator, .audio, 0);
    defer packet.deinit();
    packet.dts = video.Timestamp.fromMilliseconds(25);
    try std.testing.expect(!packet.pts.isValid());
    try std.testing.expect(packet.getTimestamp().eql(packet.dts));
}

test "writes and reads structured binary data" {
    const allocator = std.testing.allocator;
    var buffer_target = video.BufferTarget.init(allocator);
    defer buffer_target.deinit();
    var target = buffer_target.target();
    try target.writeFourCC("ftyp".*);
    try target.writeU32Be(0x01020304);
    try target.writeU16Le(0x5060);

    var buffer_source = video.BufferSource.init(buffer_target.getData());
    var source = buffer_source.source();
    const fourcc = try source.readFourCC();
    try std.testing.expectEqualStrings("ftyp", &fourcc);
    try std.testing.expectEqual(@as(u32, 0x01020304), try source.readU32Be());
    try std.testing.expectEqual(@as(u16, 0x5060), try source.readU16Le());
    try std.testing.expectEqual(@as(u64, 10), source.tell());
}

test "supports random-access patching" {
    const allocator = std.testing.allocator;
    var buffer_target = video.BufferTarget.init(allocator);
    defer buffer_target.deinit();
    var target = buffer_target.target();
    try target.writeU32Be(0);
    try target.writeFourCC("mdat".*);
    _ = try target.seek(0, .start);
    try target.writeU32Be(8);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 8, 'm', 'd', 'a', 't' }, buffer_target.getData());
}

test "public Source.readAll respects its byte limit" {
    const data = "0123456789";
    var buffer_source = video.BufferSource.init(data);
    var source = buffer_source.source();

    const empty = try source.readAll(std.testing.allocator, 0);
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqual(@as(usize, 0), empty.len);
    try std.testing.expectEqual(@as(u64, 0), source.tell());

    const first = try source.readAll(std.testing.allocator, 4);
    defer std.testing.allocator.free(first);
    try std.testing.expectEqualStrings("0123", first);
    try std.testing.expectEqual(@as(u64, 4), source.tell());

    const rest = try source.readAll(std.testing.allocator, 16);
    defer std.testing.allocator.free(rest);
    try std.testing.expectEqualStrings("456789", rest);
}

test "public Source.readAll stops exactly after a partial second chunk" {
    var data: [8192 + 17]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @intCast(index % 251);
    var buffer_source = video.BufferSource.init(&data);
    var source = buffer_source.source();

    const first = try source.readAll(std.testing.allocator, 8192 + 3);
    defer std.testing.allocator.free(first);
    try std.testing.expectEqualSlices(u8, data[0 .. 8192 + 3], first);
    try std.testing.expectEqual(@as(u64, 8192 + 3), source.tell());

    const rest = try source.readAll(std.testing.allocator, 100);
    defer std.testing.allocator.free(rest);
    try std.testing.expectEqualSlices(u8, data[8192 + 3 ..], rest);
}

test "public file source and target preserve relative and end seeks" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const allocator_tmp = std.testing.allocator;
    const root_path = try tmp.dir.realPathFileAlloc(io, ".", allocator_tmp);
    defer allocator_tmp.free(root_path);
    const path = try std.fs.path.join(allocator_tmp, &.{ root_path, "sample.bin" });
    defer allocator_tmp.free(path);
    try std.testing.expectError(video.VideoError.FileNotFound, video.FileSource.open(io, path));

    {
        var file_target = try video.FileTarget.create(io, path);
        defer file_target.close();
        var target = file_target.target();
        try target.write("abcde");
        try std.testing.expectEqual(@as(u64, 3), try target.seek(-2, .current));
        try target.write("XY");
        try std.testing.expectEqual(@as(u64, 5), try target.seek(0, .end));
        try target.write("!");
        try std.testing.expectEqual(@as(u64, 6), target.tell());
        try std.testing.expectError(video.VideoError.SeekOutOfRange, target.seek(-1, .start));
        try target.flush();
    }

    var file_source = try video.FileSource.open(io, path);
    defer file_source.close();
    var source = file_source.source();
    try std.testing.expectEqual(@as(?u64, 6), source.size());
    var first: [3]u8 = undefined;
    try source.readExact(&first);
    try std.testing.expectEqualStrings("abc", &first);
    try std.testing.expectEqual(@as(u64, 2), try source.seek(-1, .current));
    var middle: [3]u8 = undefined;
    try source.readExact(&middle);
    try std.testing.expectEqualStrings("cXY", &middle);
    try std.testing.expectEqual(@as(u64, 4), try source.seek(-2, .end));
    var last: [2]u8 = undefined;
    try source.readExact(&last);
    try std.testing.expectEqualStrings("Y!", &last);
    var eof: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try source.read(&eof));
    try std.testing.expectError(video.VideoError.SeekOutOfRange, source.seek(-1, .start));
}

test "public WAV disk APIs round trip owned samples" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);
    const path = try std.fs.path.join(gpa, &.{ root, "samples.wav" });
    defer gpa.free(path);
    const copy_path = try std.fs.path.join(gpa, &.{ root, "copy.wav" });
    defer gpa.free(copy_path);
    const missing = try std.fs.path.join(gpa, &.{ root, "missing.wav" });
    defer gpa.free(missing);

    try std.testing.expectError(video.VideoError.FileNotFound, video.WavReader.fromFileWithIo(gpa, io, missing));

    var writer = try video.WavWriter.init(gpa, 1, 8_000, .s16le);
    defer writer.deinit();
    const samples = [_]u8{ 0x01, 0x00, 0xfe, 0xff };
    try writer.writeSamples(&samples);
    try writer.writeToFileWithIo(io, path);

    var borrowed_reader = try video.WavReader.fromMemory(gpa, try writer.getData());
    borrowed_reader.deinit();

    var reader = try video.WavReader.fromFileWithIo(gpa, io, path);
    defer reader.deinit();
    try std.testing.expectEqual(@as(u64, 2), reader.header.getTotalSamples());
    var frame = (try reader.readFrames(2)) orelse return error.MissingAudioFrame;
    defer frame.deinit();
    try std.testing.expectEqualSlices(u8, &samples, frame.data);

    var audio = try video.Audio.loadWithIo(gpa, io, path);
    defer audio.deinit();
    try std.testing.expectEqual(@as(usize, 1), audio.frames.items.len);
    try std.testing.expectEqualSlices(u8, &samples, audio.frames.items[0].data);

    var memory_audio = try video.Audio.loadFromMemory(gpa, try writer.getData());
    defer memory_audio.deinit();
    try std.testing.expectEqualSlices(u8, &samples, memory_audio.frames.items[0].data);

    try audio.saveWithIo(io, copy_path);
    var copied = try video.Audio.load(gpa, copy_path);
    defer copied.deinit();
    try std.testing.expectEqualSlices(u8, &samples, copied.frames.items[0].data);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = copy_path, .data = "invalid WAV data" });
    try std.testing.expectError(video.VideoError.TruncatedData, video.WavReader.fromFileWithIo(gpa, io, copy_path));
}

test "maps media extensions and detects EBML containers" {
    try std.testing.expectEqual(video.VideoFormat.mp4, video.VideoFormat.fromExtension(".MP4"));
    try std.testing.expectEqual(video.VideoFormat.mkv, video.VideoFormat.fromExtension(".mkv"));
    try std.testing.expectEqual(video.AudioFormat.wav, video.AudioFormat.fromExtension(".WAV"));
    try std.testing.expectEqualSlices(u8, "hvc1", &video.VideoCodec.hevc.fourCC());
    try std.testing.expect(video.AudioCodec.flac.isLossless());

    const ebml_header = [_]u8{ 0x1A, 0x45, 0xDF, 0xA3, 0x9F };
    try std.testing.expect(video.isWebm(&ebml_header));
    try std.testing.expect(video.isMatroska(&ebml_header));
    try std.testing.expect(!video.isWebm("not ebml"));
}

test "parses a complete HLS media playlist" {
    const allocator = std.testing.allocator;
    const content =
        \\#EXTM3U
        \\#EXT-X-VERSION:3
        \\#EXT-X-TARGETDURATION:10
        \\#EXTINF:10.0,
        \\segment0.ts
        \\#EXTINF:10.0,
        \\segment1.ts
        \\#EXT-X-ENDLIST
    ;
    var playlist = video.HlsPlaylist.init(allocator);
    defer playlist.deinit();
    try playlist.parse(content);

    try std.testing.expectEqual(@as(usize, 2), playlist.segments.items.len);
    try std.testing.expect(playlist.end_list);
    try std.testing.expect(video.isHls(content));
    try std.testing.expectApproxEqAbs(@as(f64, 20.0), playlist.getDuration(), 0.01);
}
