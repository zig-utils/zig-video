// Home Video Library - Chapter Support
// Parse and write chapter markers for MP4, MKV, and Ogg containers

const std = @import("std");
const Allocator = std.mem.Allocator;

// ============================================================================
// Universal Chapter Types
// ============================================================================

/// A single chapter marker
pub const Chapter = struct {
    start_ms: u64, // Start time in milliseconds
    end_ms: ?u64 = null, // End time (optional, next chapter start or duration)
    title: []const u8,
    language: []const u8 = "und", // ISO 639-2 language code
    uid: ?u64 = null, // Unique identifier

    // Nested chapters (for hierarchical chapter structures)
    children: std.ArrayListUnmanaged(Chapter) = .empty,

    pub fn deinit(self: *Chapter, allocator: Allocator) void {
        for (self.children.items) |*child| {
            child.deinit(allocator);
        }
        self.children.deinit(allocator);
    }

    /// Get duration in milliseconds
    pub fn getDuration(self: *const Chapter, total_duration_ms: ?u64) ?u64 {
        if (self.end_ms) |end| {
            return if (end >= self.start_ms) end - self.start_ms else 0;
        }
        if (total_duration_ms) |total| {
            return if (total >= self.start_ms) total - self.start_ms else 0;
        }
        return null;
    }
};

/// Chapter edition/collection
pub const ChapterEdition = struct {
    uid: ?u64 = null,
    is_hidden: bool = false,
    is_default: bool = true,
    is_ordered: bool = false, // Chapters must be played in order
    chapters: std.ArrayListUnmanaged(Chapter) = .empty,

    pub fn deinit(self: *ChapterEdition, allocator: Allocator) void {
        for (self.chapters.items) |*ch| {
            ch.deinit(allocator);
        }
        self.chapters.deinit(allocator);
    }

    /// Get chapter at time position
    pub fn getChapterAt(self: *const ChapterEdition, time_ms: u64) ?*const Chapter {
        for (self.chapters.items) |*chapter| {
            const end = chapter.end_ms orelse std.math.maxInt(u64);
            if (time_ms >= chapter.start_ms and time_ms < end) {
                return chapter;
            }
        }
        return null;
    }

    /// Get chapter by index
    pub fn getChapter(self: *const ChapterEdition, index: usize) ?*const Chapter {
        if (index >= self.chapters.items.len) return null;
        return &self.chapters.items[index];
    }

    /// Get total chapter count
    pub fn count(self: *const ChapterEdition) usize {
        return self.chapters.items.len;
    }
};

// ============================================================================
// MP4 Chapter Parser (chpl atom and text tracks)
// ============================================================================

pub const Mp4ChapterParser = struct {
    data: []const u8,
    allocator: Allocator,

    pub fn init(data: []const u8, allocator: Allocator) Mp4ChapterParser {
        return .{ .data = data, .allocator = allocator };
    }

    /// Parse chapters from MP4 file
    pub fn parse(self: *Mp4ChapterParser) !ChapterEdition {
        var edition = ChapterEdition{};
        errdefer edition.deinit(self.allocator);

        // Try to find chpl atom (Nero chapters)
        if (try self.parseNeroChapters()) |nero_chapters| {
            return nero_chapters;
        }

        // Try to find chapter text track
        if (try self.parseTextTrackChapters()) |text_chapters| {
            return text_chapters;
        }

        return edition;
    }

    fn parseNeroChapters(self: *Mp4ChapterParser) !?ChapterEdition {
        // Look for moov/udta/chpl
        const moov_offset = findAtom(self.data, 0, "moov") orelse return null;
        const moov_size = std.mem.readInt(u32, self.data[moov_offset..][0..4], .big);
        const moov_end = @min(self.data.len, std.math.add(usize, moov_offset, moov_size) catch self.data.len);
        if (moov_end < moov_offset or moov_end - moov_offset < 8) return null;

        const udta_offset = findAtomIn(self.data, moov_offset + 8, moov_end, "udta") orelse return null;
        const udta_size = std.mem.readInt(u32, self.data[udta_offset..][0..4], .big);
        const udta_end = @min(moov_end, std.math.add(usize, udta_offset, udta_size) catch moov_end);
        if (udta_end < udta_offset or udta_end - udta_offset < 8) return null;

        const chpl_offset = findAtomIn(self.data, udta_offset + 8, udta_end, "chpl") orelse return null;
        const chpl_size = std.mem.readInt(u32, self.data[chpl_offset..][0..4], .big);
        const chpl_end = @min(udta_end, std.math.add(usize, chpl_offset, chpl_size) catch udta_end);

        if (chpl_size < 17 or chpl_end < chpl_offset or chpl_end - chpl_offset < 14) return null;

        var edition = ChapterEdition{};
        errdefer edition.deinit(self.allocator);

        // Skip: size(4) + type(4) + version(1) + flags(3) + reserved(1)
        var offset = chpl_offset + 13;

        // Read chapter count
        const chapter_count = self.data[offset];
        offset += 1;

        var i: u8 = 0;
        while (i < chapter_count) : (i += 1) {
            if (chpl_end - offset < 9) break;

            // Timestamp (100ns units)
            const timestamp_100ns = std.mem.readInt(u64, self.data[offset..][0..8], .big);
            const start_ms = timestamp_100ns / 10000;
            offset += 8;

            // Title length
            const title_len: usize = self.data[offset];
            offset += 1;

            if (chpl_end - offset < title_len) break;

            const title = self.data[offset..][0..title_len];
            offset += title_len;

            try edition.chapters.append(self.allocator, .{
                .start_ms = start_ms,
                .title = title,
            });
        }

        // Set end times based on next chapter
        for (edition.chapters.items, 0..) |*chapter, idx| {
            if (idx + 1 < edition.chapters.items.len) {
                chapter.end_ms = edition.chapters.items[idx + 1].start_ms;
            }
        }

        return edition;
    }

    fn parseTextTrackChapters(self: *Mp4ChapterParser) !?ChapterEdition {
        _ = self;
        // Text track chapters require parsing trak atoms with chapter references
        // This is more complex and format-specific
        return null;
    }
};

// ============================================================================
// Matroska/WebM Chapter Parser
// ============================================================================

const MkvElementId = enum(u32) {
    chapters = 0x1043A770,
    edition_entry = 0x45B9,
    edition_uid = 0x45BC,
    edition_flag_hidden = 0x45BD,
    edition_flag_default = 0x45DB,
    edition_flag_ordered = 0x45DD,
    chapter_atom = 0xB6,
    chapter_uid = 0x73C4,
    chapter_time_start = 0x91,
    chapter_time_end = 0x92,
    chapter_flag_hidden = 0x98,
    chapter_flag_enabled = 0x4598,
    chapter_display = 0x80,
    chap_string = 0x85,
    chap_language = 0x437C,
    chap_country = 0x437E,
    _,
};

pub const MkvChapterParser = struct {
    const MAX_CHAPTER_DEPTH: usize = 16;

    data: []const u8,
    offset: usize,
    allocator: Allocator,

    pub fn init(data: []const u8, allocator: Allocator) MkvChapterParser {
        return .{
            .data = data,
            .offset = 0,
            .allocator = allocator,
        };
    }

    /// Parse chapters from Matroska file
    pub fn parse(self: *MkvChapterParser) !std.ArrayListUnmanaged(ChapterEdition) {
        var editions: std.ArrayListUnmanaged(ChapterEdition) = .empty;
        errdefer {
            for (editions.items) |*e| e.deinit(self.allocator);
            editions.deinit(self.allocator);
        }

        // Find Chapters element
        while (self.offset < self.data.len) {
            const element = self.readElement(self.data.len) orelse break;
            const elem_end = element.data_offset + element.size;

            if (element.id == @backingInt(MkvElementId.chapters)) {
                try self.parseChaptersElement(&editions, element.data_offset, elem_end);
            }

            self.offset = elem_end;
        }

        return editions;
    }

    fn parseChaptersElement(
        self: *MkvChapterParser,
        editions: *std.ArrayListUnmanaged(ChapterEdition),
        start: usize,
        end: usize,
    ) !void {
        self.offset = start;

        while (self.offset < end) {
            const element = self.readElement(end) orelse break;
            const elem_end = element.data_offset + element.size;

            if (element.id == @backingInt(MkvElementId.edition_entry)) {
                var edition = try self.parseEdition(element.data_offset, elem_end);
                errdefer edition.deinit(self.allocator);
                try editions.append(self.allocator, edition);
            }

            self.offset = elem_end;
        }
    }

    fn parseEdition(self: *MkvChapterParser, start: usize, end: usize) !ChapterEdition {
        var edition = ChapterEdition{};
        errdefer edition.deinit(self.allocator);

        self.offset = start;

        while (self.offset < end) {
            const element = self.readElement(end) orelse break;
            const elem_end = element.data_offset + element.size;

            switch (@as(MkvElementId, @fromBackingInt(element.id))) {
                .edition_uid => edition.uid = self.readUint(element.data_offset, element.size),
                .edition_flag_hidden => edition.is_hidden = self.readUint(element.data_offset, element.size) != 0,
                .edition_flag_default => edition.is_default = self.readUint(element.data_offset, element.size) != 0,
                .edition_flag_ordered => edition.is_ordered = self.readUint(element.data_offset, element.size) != 0,
                .chapter_atom => {
                    var chapter = try self.parseChapterAtom(element.data_offset, elem_end, 0);
                    errdefer chapter.deinit(self.allocator);
                    try edition.chapters.append(self.allocator, chapter);
                },
                else => {},
            }

            self.offset = elem_end;
        }

        return edition;
    }

    fn parseChapterAtom(self: *MkvChapterParser, start: usize, end: usize, depth: usize) !Chapter {
        var chapter = Chapter{
            .start_ms = 0,
            .title = "",
        };
        errdefer chapter.deinit(self.allocator);

        self.offset = start;

        while (self.offset < end) {
            const element = self.readElement(end) orelse break;
            const elem_end = element.data_offset + element.size;

            switch (@as(MkvElementId, @fromBackingInt(element.id))) {
                .chapter_uid => chapter.uid = self.readUint(element.data_offset, element.size),
                .chapter_time_start => {
                    // Nanoseconds to milliseconds
                    chapter.start_ms = self.readUint(element.data_offset, element.size) / 1_000_000;
                },
                .chapter_time_end => {
                    chapter.end_ms = self.readUint(element.data_offset, element.size) / 1_000_000;
                },
                .chapter_display => {
                    try self.parseChapterDisplay(&chapter, element.data_offset, elem_end);
                },
                .chapter_atom => {
                    // Nested chapter (bounded recursion depth)
                    if (depth + 1 < MAX_CHAPTER_DEPTH) {
                        var child = try self.parseChapterAtom(element.data_offset, elem_end, depth + 1);
                        errdefer child.deinit(self.allocator);
                        try chapter.children.append(self.allocator, child);
                    }
                },
                else => {},
            }

            self.offset = elem_end;
        }

        return chapter;
    }

    fn parseChapterDisplay(self: *MkvChapterParser, chapter: *Chapter, start: usize, end: usize) !void {
        self.offset = start;

        while (self.offset < end) {
            const element = self.readElement(end) orelse break;
            const elem_end = element.data_offset + element.size;

            switch (@as(MkvElementId, @fromBackingInt(element.id))) {
                .chap_string => chapter.title = self.data[element.data_offset..elem_end],
                .chap_language => chapter.language = self.data[element.data_offset..elem_end],
                else => {},
            }

            self.offset = elem_end;
        }
    }

    const Element = struct { id: u32, size: usize, data_offset: usize };

    fn readElement(self: *MkvChapterParser, limit: usize) ?Element {
        const bound = @min(limit, self.data.len);
        if (self.offset >= bound) return null;

        const id_result = readVintId(self.data[self.offset..bound]) orelse return null;
        self.offset += id_result.length;

        if (self.offset >= bound) return null;
        const size_result = readVint(self.data[self.offset..bound]) orelse return null;
        self.offset += size_result.length;

        const remaining = bound - self.offset;
        if (size_result.value > remaining) return null;

        return Element{
            .id = id_result.value,
            .size = @intCast(size_result.value),
            .data_offset = self.offset,
        };
    }

    fn readUint(self: *MkvChapterParser, offset: usize, size: usize) u64 {
        if (size == 0 or size > 8 or offset > self.data.len or size > self.data.len - offset) return 0;
        var value: u64 = 0;
        for (0..size) |i| {
            value = (value << 8) | self.data[offset + i];
        }
        return value;
    }
};

// ============================================================================
// Ogg Chapter Parser (VorbisComment CHAPTER tags)
// ============================================================================

pub const OggChapterParser = struct {
    allocator: Allocator,

    pub fn init(allocator: Allocator) OggChapterParser {
        return .{ .allocator = allocator };
    }

    /// Parse chapters from Vorbis comments
    pub fn parseFromComments(self: *OggChapterParser, comments: []const []const u8) !ChapterEdition {
        var edition = ChapterEdition{};
        errdefer edition.deinit(self.allocator);

        var chapter_times = std.StringHashMap(u64).init(self.allocator);
        defer chapter_times.deinit();

        var chapter_names = std.StringHashMap([]const u8).init(self.allocator);
        defer chapter_names.deinit();

        for (comments) |comment| {
            // Parse CHAPTERxxx=HH:MM:SS.mmm
            if (std.mem.startsWith(u8, comment, "CHAPTER") and !std.mem.startsWith(u8, comment, "CHAPTERNAME")) {
                if (std.mem.indexOf(u8, comment, "=")) |eq_pos| {
                    const num_str = comment[7..eq_pos];
                    const time_str = comment[eq_pos + 1 ..];
                    const time_ms = parseTimeString(time_str) orelse continue;
                    try chapter_times.put(num_str, time_ms);
                }
            }
            // Parse CHAPTERNAMExxx=Title
            else if (std.mem.startsWith(u8, comment, "CHAPTERNAME")) {
                if (std.mem.indexOf(u8, comment, "=")) |eq_pos| {
                    const num_str = comment[11..eq_pos];
                    const title = comment[eq_pos + 1 ..];
                    try chapter_names.put(num_str, title);
                }
            }
        }

        // Combine times and names
        var it = chapter_times.iterator();
        while (it.next()) |entry| {
            const title = chapter_names.get(entry.key_ptr.*) orelse "Chapter";
            try edition.chapters.append(self.allocator, .{
                .start_ms = entry.value_ptr.*,
                .title = title,
            });
        }

        // Sort by start time
        std.mem.sort(Chapter, edition.chapters.items, {}, struct {
            fn lessThan(_: void, a: Chapter, b: Chapter) bool {
                return a.start_ms < b.start_ms;
            }
        }.lessThan);

        return edition;
    }
};

// ============================================================================
// Helper Functions
// ============================================================================

fn findAtom(data: []const u8, start: usize, atom_type: *const [4]u8) ?usize {
    return findAtomIn(data, start, data.len, atom_type);
}

fn findAtomIn(data: []const u8, start: usize, end: usize, atom_type: *const [4]u8) ?usize {
    const end_clamped = @min(end, data.len);
    var offset = start;
    while (offset <= end_clamped and end_clamped - offset >= 8) {
        const size = std.mem.readInt(u32, data[offset..][0..4], .big);
        if (size < 8) break;
        if (std.mem.eql(u8, data[offset + 4 ..][0..4], atom_type)) {
            return offset;
        }
        offset = std.math.add(usize, offset, size) catch break;
    }
    return null;
}

fn readVintId(data: []const u8) ?struct { value: u32, length: usize } {
    if (data.len == 0) return null;
    const first = data[0];
    if (first == 0) return null;

    var length: usize = 1;
    var mask: u8 = 0x80;
    while (mask > 0 and (first & mask) == 0) {
        length += 1;
        mask >>= 1;
    }

    if (length > 4 or length > data.len) return null;

    var value: u32 = first;
    for (1..length) |i| {
        value = (value << 8) | data[i];
    }

    return .{ .value = value, .length = length };
}

fn readVint(data: []const u8) ?struct { value: u64, length: usize } {
    if (data.len == 0) return null;
    const first = data[0];
    if (first == 0) return null;

    var length: usize = 1;
    var mask: u8 = 0x80;
    while (mask > 0 and (first & mask) == 0) {
        length += 1;
        mask >>= 1;
    }

    if (length > 8 or length > data.len) return null;

    var value: u64 = first & (mask - 1);
    for (1..length) |i| {
        value = (value << 8) | data[i];
    }

    return .{ .value = value, .length = length };
}

fn parseTimeString(time_str: []const u8) ?u64 {
    // Parse HH:MM:SS.mmm or HH:MM:SS
    var parts = std.mem.splitScalar(u8, time_str, ':');

    const hours_str = parts.next() orelse return null;
    const mins_str = parts.next() orelse return null;
    const secs_str = parts.next() orelse return null;

    const hours = std.fmt.parseInt(u64, hours_str, 10) catch return null;
    const mins = std.fmt.parseInt(u64, mins_str, 10) catch return null;

    // Seconds may have decimal
    var secs_parts = std.mem.splitScalar(u8, secs_str, '.');
    const secs_whole = secs_parts.next() orelse return null;
    const secs = std.fmt.parseInt(u64, secs_whole, 10) catch return null;

    var ms: u64 = 0;
    if (secs_parts.next()) |ms_str| {
        const clamped_ms = ms_str[0..@min(ms_str.len, 3)];
        ms = std.fmt.parseInt(u64, clamped_ms, 10) catch 0;
        // Normalize to milliseconds
        if (clamped_ms.len == 1) ms *= 100;
        if (clamped_ms.len == 2) ms *= 10;
    }

    const h_ms = std.math.mul(u64, hours, 3_600_000) catch return null;
    const m_ms = std.math.mul(u64, mins, 60_000) catch return null;
    const s_ms = std.math.mul(u64, secs, 1_000) catch return null;
    const t1 = std.math.add(u64, h_ms, m_ms) catch return null;
    const t2 = std.math.add(u64, t1, s_ms) catch return null;
    return std.math.add(u64, t2, ms) catch return null;
}

// ============================================================================
// Tests
// ============================================================================

test "Chapter basic operations" {
    const testing = std.testing;

    const chapter = Chapter{
        .start_ms = 60000,
        .end_ms = 120000,
        .title = "Chapter 1",
    };

    try testing.expectEqual(@as(u64, 60000), chapter.getDuration(null).?);
}

test "ChapterEdition getChapterAt" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var edition = ChapterEdition{};
    defer edition.deinit(allocator);

    try edition.chapters.append(allocator, .{ .start_ms = 0, .end_ms = 60000, .title = "Intro" });
    try edition.chapters.append(allocator, .{ .start_ms = 60000, .end_ms = 180000, .title = "Main" });

    const ch1 = edition.getChapterAt(30000);
    try testing.expect(ch1 != null);
    try testing.expectEqualStrings("Intro", ch1.?.title);

    const ch2 = edition.getChapterAt(90000);
    try testing.expect(ch2 != null);
    try testing.expectEqualStrings("Main", ch2.?.title);
}

test "Parse time string" {
    const testing = std.testing;

    try testing.expectEqual(@as(u64, 3661500), parseTimeString("01:01:01.500").?);
    try testing.expectEqual(@as(u64, 0), parseTimeString("00:00:00.000").?);
    try testing.expectEqual(@as(u64, 3600000), parseTimeString("01:00:00").?);
    try testing.expect(parseTimeString("9999999999999999999:00:00.000") == null);
}

test "MkvChapterParser parses valid edition and ignores unknown EBML IDs" {
    const testing = std.testing;

    // Chapters (0x1043A770) -> EditionEntry (0x45B9) -> ChapterAtom (0xB6) ->
    //   ChapterTimeStart (0x91 = 1_000_000_000 ns = 1000 ms),
    //   ChapterDisplay (0x80) -> ChapString (0x85 = "Intro"),
    //   Unknown element (0xEC, size 1, byte 0x00)
    const chap_display = [_]u8{ 0x85, 0x85, 'I', 'n', 't', 'r', 'o' };
    const chapter_atom = [_]u8{
        0x91, 0x84,                             0x3B, 0x9A, 0xCA, 0x00, // 1_000_000_000 ns
        0x80, 0x80 | @as(u8, chap_display.len),
    } ++ chap_display ++ [_]u8{ 0xEC, 0x81, 0x00 };
    const edition = [_]u8{
        0xB6, 0x80 | @as(u8, chapter_atom.len),
    } ++ chapter_atom;
    const chapters_box = [_]u8{
        0x10,                                0x43, 0xA7, 0x70,
        0x80 | @as(u8, 2 + 1 + edition.len), 0x45, 0xB9, 0x80 | @as(u8, edition.len),
    } ++ edition;

    var parser = MkvChapterParser.init(&chapters_box, testing.allocator);
    var editions = try parser.parse();
    defer {
        for (editions.items) |*e| e.deinit(testing.allocator);
        editions.deinit(testing.allocator);
    }

    try testing.expectEqual(@as(usize, 1), editions.items.len);
    try testing.expectEqual(@as(usize, 1), editions.items[0].chapters.items.len);
    try testing.expectEqual(@as(u64, 1000), editions.items[0].chapters.items[0].start_ms);
    try testing.expectEqualStrings("Intro", editions.items[0].chapters.items[0].title);
}

test "Chapter duration and MP4 chapter parser handle malformed bounds safely" {
    const testing = std.testing;

    const inverted = Chapter{ .start_ms = 5000, .end_ms = 1000, .title = "Bad" };
    try testing.expectEqual(@as(u64, 0), inverted.getDuration(null).?);

    // Truncated moov/udta/chpl with inflated box sizes must not panic or OOB.
    const bad_mp4 = [_]u8{
        0xFF, 0xFF, 0xFF, 0xFF, 'm',  'o',  'o', 'v',
        0xFF, 0xFF, 0xFF, 0xFF, 'u',  'd',  't', 'a',
        0x00, 0x00, 0x00, 0x40, 'c',  'h',  'p', 'l',
        0x00, 0x00, 0x00, 0x00, 0x00, 0x05,
    };
    var parser = Mp4ChapterParser.init(&bad_mp4, testing.allocator);
    var edition = try parser.parse();
    defer edition.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), edition.count());
}
