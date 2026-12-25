const std = @import("std");

/// PGS (Presentation Graphics Stream) - Blu-ray subtitle format
/// HDMV/Blu-ray bitmap subtitles
pub const Pgs = struct {
    /// Segment types
    pub const SegmentType = enum(u8) {
        palette_definition = 0x14,
        object_definition = 0x15,
        presentation_composition = 0x16,
        window_definition = 0x17,
        display_definition = 0x80,
        end_of_display = 0xFF, // Non-standard but used for tracking
        _,
    };

    /// Composition state
    pub const CompositionState = enum(u8) {
        normal = 0x00,
        acquisition_point = 0x40,
        epoch_start = 0x80,
        epoch_continue = 0xC0,
        _,
    };

    /// Segment header (common to all segments)
    pub const SegmentHeader = struct {
        magic: [2]u8, // "PG"
        pts: u64, // Presentation timestamp (90kHz)
        dts: u64, // Decode timestamp (90kHz)
        segment_type: SegmentType,
        segment_size: u16,
    };

    /// Palette definition segment
    pub const PaletteDefinition = struct {
        palette_id: u8,
        palette_version: u8,
        entries: []PaletteEntry,
    };

    pub const PaletteEntry = struct {
        id: u8,
        y: u8, // Luminance
        cr: u8, // Chroma Red
        cb: u8, // Chroma Blue
        alpha: u8, // Transparency
    };

    /// Object definition segment
    pub const ObjectDefinition = struct {
        object_id: u16,
        object_version: u8,
        sequence_flag: u8, // 0x40 = last, 0x80 = first, 0xC0 = first and last
        width: u16,
        height: u16,
        rle_data: []const u8, // Run-length encoded pixel data
    };

    /// Presentation composition segment
    pub const PresentationComposition = struct {
        composition_number: u16,
        composition_state: CompositionState,
        palette_update_flag: bool,
        palette_id: u8,
        composition_objects: []CompositionObject,
    };

    pub const CompositionObject = struct {
        object_id: u16,
        window_id: u8,
        cropped: bool,
        x: u16,
        y: u16,
        crop_x: u16,
        crop_y: u16,
        crop_width: u16,
        crop_height: u16,
    };

    /// Window definition segment
    pub const WindowDefinition = struct {
        window_id: u8,
        x: u16,
        y: u16,
        width: u16,
        height: u16,
    };

    /// Display definition segment
    pub const DisplayDefinition = struct {
        width: u16,
        height: u16,
        frame_rate: u8,
    };

    /// Complete PGS subtitle event
    pub const SubtitleEvent = struct {
        pts: u64,
        dts: u64,
        display: ?DisplayDefinition,
        palettes: std.ArrayList(PaletteDefinition),
        objects: std.ArrayList(ObjectDefinition),
        windows: std.ArrayList(WindowDefinition),
        composition: ?PresentationComposition,

        pub fn deinit(self: *SubtitleEvent, allocator: std.mem.Allocator) void {
            for (self.palettes.items) |pal| {
                allocator.free(pal.entries);
            }
            self.palettes.deinit(allocator);
            self.objects.deinit(allocator);
            self.windows.deinit(allocator);
            if (self.composition) |comp| {
                allocator.free(comp.composition_objects);
            }
        }
    };
};

/// PGS subtitle parser
pub const PgsParser = struct {
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) PgsParser {
        return .{ .allocator = allocator };
    }

    pub fn parseSegmentHeader(data: []const u8) !Pgs.SegmentHeader {
        if (data.len < 13) return error.InsufficientData;

        // Check magic bytes
        if (!std.mem.eql(u8, data[0..2], "PG")) {
            return error.InvalidMagic;
        }

        var header: Pgs.SegmentHeader = undefined;
        header.magic = data[0..2].*;

        // PTS (33 bits, extended to 64)
        header.pts = (@as(u64, data[2]) << 24) | (@as(u64, data[3]) << 16) | (@as(u64, data[4]) << 8) | data[5];

        // DTS (33 bits, extended to 64)
        header.dts = (@as(u64, data[6]) << 24) | (@as(u64, data[7]) << 16) | (@as(u64, data[8]) << 8) | data[9];

        header.segment_type = @fromBackingInt(@intCast(data[10]));
        header.segment_size = (@as(u16, data[11]) << 8) | data[12];

        return header;
    }

    pub fn parsePaletteDefinition(self: *PgsParser, data: []const u8) !Pgs.PaletteDefinition {
        if (data.len < 2) return error.InsufficientData;

        var palette: Pgs.PaletteDefinition = undefined;
        palette.palette_id = data[0];
        palette.palette_version = data[1];

        const entry_count = (data.len - 2) / 5;
        var entries = try self.allocator.alloc(Pgs.PaletteEntry, entry_count);

        for (0..entry_count) |i| {
            const offset = 2 + i * 5;
            entries[i] = .{
                .id = data[offset],
                .y = data[offset + 1],
                .cr = data[offset + 2],
                .cb = data[offset + 3],
                .alpha = data[offset + 4],
            };
        }

        palette.entries = entries;
        return palette;
    }

    pub fn parseObjectDefinition(data: []const u8) !Pgs.ObjectDefinition {
        if (data.len < 7) return error.InsufficientData;

        var object: Pgs.ObjectDefinition = undefined;

        object.object_id = (@as(u16, data[0]) << 8) | data[1];
        object.object_version = data[2];
        object.sequence_flag = data[3];

        const data_length = (@as(u32, data[4]) << 16) | (@as(u32, data[5]) << 8) | data[6];
        _ = data_length;

        if (object.sequence_flag & 0x80 != 0) {
            // First in sequence or only fragment - has dimensions
            if (data.len < 11) return error.InsufficientData;
            object.width = (@as(u16, data[7]) << 8) | data[8];
            object.height = (@as(u16, data[9]) << 8) | data[10];
            object.rle_data = data[11..];
        } else {
            // Continuation fragment
            object.width = 0;
            object.height = 0;
            object.rle_data = data[7..];
        }

        return object;
    }

    pub fn parsePresentationComposition(self: *PgsParser, data: []const u8) !Pgs.PresentationComposition {
        if (data.len < 11) return error.InsufficientData;

        var comp: Pgs.PresentationComposition = undefined;

        comp.composition_number = (@as(u16, data[0]) << 8) | data[1];
        comp.composition_state = @fromBackingInt(@intCast(data[2]));
        comp.palette_update_flag = (data[3] & 0x80) != 0;
        comp.palette_id = data[4];

        const object_count = data[5];
        var objects = try self.allocator.alloc(Pgs.CompositionObject, object_count);
        errdefer self.allocator.free(objects);

        var offset: usize = 6;
        for (0..object_count) |i| {
            if (offset + 8 > data.len) return error.InsufficientData;

            objects[i].object_id = (@as(u16, data[offset]) << 8) | data[offset + 1];
            objects[i].window_id = data[offset + 2];
            objects[i].cropped = (data[offset + 3] & 0x80) != 0;
            objects[i].x = (@as(u16, data[offset + 4]) << 8) | data[offset + 5];
            objects[i].y = (@as(u16, data[offset + 6]) << 8) | data[offset + 7];

            offset += 8;

            if (objects[i].cropped) {
                if (offset + 8 > data.len) return error.InsufficientData;
                objects[i].crop_x = (@as(u16, data[offset]) << 8) | data[offset + 1];
                objects[i].crop_y = (@as(u16, data[offset + 2]) << 8) | data[offset + 3];
                objects[i].crop_width = (@as(u16, data[offset + 4]) << 8) | data[offset + 5];
                objects[i].crop_height = (@as(u16, data[offset + 6]) << 8) | data[offset + 7];
                offset += 8;
            } else {
                objects[i].crop_x = 0;
                objects[i].crop_y = 0;
                objects[i].crop_width = 0;
                objects[i].crop_height = 0;
            }
        }

        comp.composition_objects = objects;
        return comp;
    }

    pub fn parseWindowDefinition(self: *PgsParser, data: []const u8) ![]Pgs.WindowDefinition {
        if (data.len < 1) return error.InsufficientData;

        const window_count = data[0];
        var windows = try self.allocator.alloc(Pgs.WindowDefinition, window_count);
        errdefer self.allocator.free(windows);

        for (0..window_count) |i| {
            const offset = 1 + i * 9;
            if (offset + 9 > data.len) return error.InsufficientData;

            windows[i] = .{
                .window_id = data[offset],
                .x = (@as(u16, data[offset + 1]) << 8) | data[offset + 2],
                .y = (@as(u16, data[offset + 3]) << 8) | data[offset + 4],
                .width = (@as(u16, data[offset + 5]) << 8) | data[offset + 6],
                .height = (@as(u16, data[offset + 7]) << 8) | data[offset + 8],
            };
        }

        return windows;
    }

    pub fn parseDisplayDefinition(data: []const u8) !Pgs.DisplayDefinition {
        if (data.len < 5) return error.InsufficientData;

        return Pgs.DisplayDefinition{
            .width = (@as(u16, data[0]) << 8) | data[1],
            .height = (@as(u16, data[2]) << 8) | data[3],
            .frame_rate = data[4],
        };
    }

    /// Decode Blu-ray HDMV PGS RLE (Run-Length Encoded) pixel data
    pub fn decodeRle(self: *PgsParser, rle_data: []const u8, width: u16, height: u16) ![]u8 {
        const pixel_count = @as(usize, width) * height;
        var pixels = try self.allocator.alloc(u8, pixel_count);
        @memset(pixels, 0);

        var pixel_idx: usize = 0;
        var offset: usize = 0;

        while (offset < rle_data.len and pixel_idx < pixel_count) {
            const byte = rle_data[offset];
            offset += 1;

            if (byte == 0) {
                // Escape code per Blu-ray HDMV PGS RLE spec
                if (offset >= rle_data.len) break;
                const flag = rle_data[offset];
                offset += 1;

                if (flag == 0) {
                    // End of line: advance to next line start if mid-row
                    if (width > 0) {
                        const rem = pixel_idx % width;
                        if (rem != 0) pixel_idx += (width - rem);
                    }
                } else if (flag < 0x40) {
                    // Short run of color 0 (1..63 pixels)
                    pixel_idx += @as(usize, flag);
                } else if (flag < 0x80) {
                    // Long run of color 0 (14-bit length)
                    if (offset >= rle_data.len) break;
                    const len_lo = rle_data[offset];
                    offset += 1;
                    const count = (@as(usize, flag & 0x3F) << 8) | len_lo;
                    pixel_idx += count;
                } else if (flag < 0xC0) {
                    // Short run of specific color (1..63 pixels)
                    if (offset >= rle_data.len) break;
                    const color = rle_data[offset];
                    offset += 1;
                    const count = @as(usize, flag & 0x3F);
                    for (0..count) |_| {
                        if (pixel_idx >= pixel_count) break;
                        pixels[pixel_idx] = color;
                        pixel_idx += 1;
                    }
                } else {
                    // Long run of specific color (14-bit length)
                    if (offset + 1 >= rle_data.len) break;
                    const len_lo = rle_data[offset];
                    const color = rle_data[offset + 1];
                    offset += 2;
                    const count = (@as(usize, flag & 0x3F) << 8) | len_lo;
                    for (0..count) |_| {
                        if (pixel_idx >= pixel_count) break;
                        pixels[pixel_idx] = color;
                        pixel_idx += 1;
                    }
                }
            } else {
                // Single pixel
                pixels[pixel_idx] = byte;
                pixel_idx += 1;
            }
        }

        return pixels;
    }
};

/// PGS subtitle decoder
pub const PgsDecoder = struct {
    allocator: std.mem.Allocator,
    parser: PgsParser,

    pub fn init(allocator: std.mem.Allocator) PgsDecoder {
        return .{
            .allocator = allocator,
            .parser = PgsParser.init(allocator),
        };
    }

    pub fn deinit(self: *PgsDecoder) void {
        _ = self;
    }

    /// Decode subtitle event from stream data
    pub fn decodeEvent(self: *PgsDecoder, data: []const u8) !Pgs.SubtitleEvent {
        var event = Pgs.SubtitleEvent{
            .pts = 0,
            .dts = 0,
            .display = null,
            .palettes = .empty,
            .objects = .empty,
            .windows = .empty,
            .composition = null,
        };

        errdefer event.deinit(self.allocator);

        var offset: usize = 0;

        while (offset + 13 <= data.len) {
            const header = try PgsParser.parseSegmentHeader(data[offset..]);
            offset += 13;

            if (offset + header.segment_size > data.len) break;

            const segment_data = data[offset .. offset + header.segment_size];

            switch (header.segment_type) {
                .palette_definition => {
                    const palette = try self.parser.parsePaletteDefinition(segment_data);
                    errdefer self.allocator.free(palette.entries);
                    try event.palettes.append(self.allocator, palette);
                },
                .object_definition => {
                    const object = try PgsParser.parseObjectDefinition(segment_data);
                    try event.objects.append(self.allocator, object);
                },
                .presentation_composition => {
                    const new_comp = try self.parser.parsePresentationComposition(segment_data);
                    if (event.composition) |old| self.allocator.free(old.composition_objects);
                    event.composition = new_comp;
                    event.pts = header.pts;
                    event.dts = header.dts;
                },
                .window_definition => {
                    const windows = try self.parser.parseWindowDefinition(segment_data);
                    defer self.allocator.free(windows);
                    for (windows) |window| {
                        try event.windows.append(self.allocator, window);
                    }
                },
                .display_definition => {
                    event.display = try PgsParser.parseDisplayDefinition(segment_data);
                },
                else => {},
            }

            offset += header.segment_size;
        }

        return event;
    }

    /// Render subtitle to RGBA bitmap
    pub fn renderToRgba(self: *PgsDecoder, event: Pgs.SubtitleEvent) ![]u8 {
        if (event.display == null) return error.NoDisplayDefinition;
        const display = event.display.?;

        const width = display.width;
        const height = display.height;
        if (@as(u64, width) * @as(u64, height) > 8192 * 8192) return error.DimensionsTooLarge;
        const pixel_count = @as(usize, width) * height * 4; // RGBA

        var rgba = try self.allocator.alloc(u8, pixel_count);
        errdefer self.allocator.free(rgba);
        @memset(rgba, 0); // Transparent background

        // Get palette
        if (event.palettes.items.len == 0) return rgba;
        const palette = event.palettes.items[0];

        // Render each object
        for (event.objects.items) |object| {
            if (object.width == 0 or object.height == 0) continue;

            // Decode RLE
            const pixels = try self.parser.decodeRle(object.rle_data, object.width, object.height);
            defer self.allocator.free(pixels);

            // Find composition info
            if (event.composition) |comp| {
                for (comp.composition_objects) |comp_obj| {
                    if (comp_obj.object_id == object.object_id) {
                        // Blit pixels to RGBA buffer
                        for (0..object.height) |y| {
                            for (0..object.width) |x| {
                                const src_idx = y * object.width + x;
                                const palette_idx = pixels[src_idx];

                                // Find palette entry
                                var entry: ?Pgs.PaletteEntry = null;
                                for (palette.entries) |pe| {
                                    if (pe.id == palette_idx) {
                                        entry = pe;
                                        break;
                                    }
                                }

                                if (entry) |e| {
                                    const dst_x = @as(usize, comp_obj.x) + x;
                                    const dst_y = @as(usize, comp_obj.y) + y;

                                    if (dst_x < width and dst_y < height) {
                                        const dst_idx = (dst_y * @as(usize, width) + dst_x) * 4;

                                        // YCrCb to RGB conversion (BT.601 integer approximation)
                                        const cr_off: i32 = @as(i32, e.cr) - 128;
                                        const cb_off: i32 = @as(i32, e.cb) - 128;
                                        const r = std.math.clamp(@as(i32, e.y) + @divTrunc(cr_off * 1436, 1024), 0, 255);
                                        const g = std.math.clamp(@as(i32, e.y) - @divTrunc(cb_off * 352, 1024) - @divTrunc(cr_off * 731, 1024), 0, 255);
                                        const b = std.math.clamp(@as(i32, e.y) + @divTrunc(cb_off * 1814, 1024), 0, 255);

                                        rgba[dst_idx] = @intCast(r);
                                        rgba[dst_idx + 1] = @intCast(g);
                                        rgba[dst_idx + 2] = @intCast(b);
                                        rgba[dst_idx + 3] = e.alpha;
                                    }
                                }
                            }
                        }
                        break;
                    }
                }
            }
        }

        return rgba;
    }
};

/// Check if data is PGS subtitle stream
pub fn isPgs(data: []const u8) bool {
    if (data.len < 2) return false;
    return std.mem.eql(u8, data[0..2], "PG");
}

test "PGS stream decode, HDMV RLE, and RGBA rendering" {
    const allocator = std.testing.allocator;
    var stream: std.ArrayList(u8) = .empty;
    defer stream.deinit(allocator);

    const Helper = struct {
        fn appendSeg(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, seg_type: u8, pts: u32, payload: []const u8) !void {
            try buf.appendSlice(alloc, "PG");
            var b4: [4]u8 = undefined;
            std.mem.writeInt(u32, &b4, pts, .big);
            try buf.appendSlice(alloc, &b4);
            try buf.appendSlice(alloc, &[_]u8{ 0, 0, 0, 0 }); // DTS
            try buf.append(alloc, seg_type);
            var b2: [2]u8 = undefined;
            std.mem.writeInt(u16, &b2, @intCast(payload.len), .big);
            try buf.appendSlice(alloc, &b2);
            try buf.appendSlice(alloc, payload);
        }
    };

    // Display definition: 8x4 @ 24fps
    try Helper.appendSeg(&stream, allocator, 0x80, 90000, &.{ 0x00, 0x08, 0x00, 0x04, 0x10 });
    // Palette: id=0, ver=0, entry 1 = white (Y=235, Cr=100 < 128 to test signed chroma, Cb=128, A=255)
    try Helper.appendSeg(&stream, allocator, 0x14, 90000, &.{ 0x00, 0x00, 0x01, 235, 100, 128, 255 });
    // Object: id=1, ver=0, seq=0xC0 (first+last), len=7, 4x2 pixels: RLE 0x00 0x84 0x01 (4x color 1), 0x00 0x00 (EOL), 0x01 0x01 (2x color 1)
    try Helper.appendSeg(&stream, allocator, 0x15, 90000, &.{
        0x00, 0x01, 0x00, 0xC0, 0x00, 0x00, 0x07,
        0x00, 0x04, 0x00, 0x02, // 4x2
        0x00, 0x84, 0x01, // 4 pixels of color 1
        0x00, 0x00, // EOL
        0x01, 0x01, // 2 pixels of color 1
    });
    // Presentation composition: num=1, state=0x80, pal_upd=0, pal_id=0, obj_count=1 (obj=1, win=0, uncropped, x=2, y=1)
    try Helper.appendSeg(&stream, allocator, 0x16, 90000, &.{
        0x00, 0x01, 0x80, 0x00, 0x00, 0x01,
        0x00, 0x01, 0x00, 0x00, 0x00, 0x02,
        0x00, 0x01,
    });

    try std.testing.expect(isPgs(stream.items));
    var decoder = PgsDecoder.init(allocator);
    defer decoder.deinit();

    var event = try decoder.decodeEvent(stream.items);
    defer event.deinit(allocator);
    try std.testing.expectEqual(@as(u64, 90000), event.pts);
    try std.testing.expectEqual(@as(usize, 1), event.objects.items.len);

    const rgba = try decoder.renderToRgba(event);
    defer allocator.free(rgba);
    // Pixel (2, 1) must be opaque (alpha = 255); pixel (0, 0) transparent (alpha = 0)
    try std.testing.expectEqual(@as(u8, 0), rgba[3]);
    const idx = (1 * 8 + 2) * 4;
    try std.testing.expectEqual(@as(u8, 255), rgba[idx + 3]);
    try std.testing.expect(rgba[idx + 1] > 200);
}
