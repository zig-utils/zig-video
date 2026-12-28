const std = @import("std");

/// IMF (Interoperable Master Format) - SMPTE ST 2067
/// Professional mastering format for content exchange
pub const Imf = struct {
    /// IMF Application identification (SMPTE ST 2067-20/21)
    pub const ApplicationId = enum {
        app_2, // SMPTE ST 2067-20 (App #2)
        app_2e, // SMPTE ST 2067-21 (App #2 Extended)
        app_3, // SMPTE ST 2067-30 (App #3 - JPEG 2000)
        app_4, // SMPTE ST 2067-40 (App #4 - Dolby Atmos)
        app_5, // SMPTE ST 2067-50 (App #5 - ACES)
    };

    /// Composition Playlist (CPL)
    pub const Cpl = struct {
        id: []const u8,
        annotation: ?[]const u8,
        issue_date: []const u8,
        creator: []const u8,
        content_title: []const u8,
        content_kind: ContentKind,
        edit_rate: EditRate,
        segments: []Segment,

        pub const ContentKind = enum {
            feature,
            trailer,
            policy,
            advertisement,
            episode,
            other,
        };
    };

    /// Edit rate (fraction)
    pub const EditRate = struct {
        numerator: u32,
        denominator: u32,

        pub fn toFloat(self: EditRate) f32 {
            if (self.denominator == 0) return 0.0;
            return @as(f32, @floatFromInt(self.numerator)) / @as(f32, @floatFromInt(self.denominator));
        }

        pub fn fromFramerate(fps: f32) EditRate {
            if (!std.math.isFinite(fps) or fps <= 0.0) {
                return .{ .numerator = 24, .denominator = 1 };
            }
            // Common frame rates
            if (@abs(fps - 23.976) < 0.001) {
                return .{ .numerator = 24000, .denominator = 1001 };
            } else if (@abs(fps - 24.0) < 0.001) {
                return .{ .numerator = 24, .denominator = 1 };
            } else if (@abs(fps - 25.0) < 0.001) {
                return .{ .numerator = 25, .denominator = 1 };
            } else if (@abs(fps - 29.97) < 0.001) {
                return .{ .numerator = 30000, .denominator = 1001 };
            } else if (@abs(fps - 30.0) < 0.001) {
                return .{ .numerator = 30, .denominator = 1 };
            } else if (@abs(fps - 50.0) < 0.001) {
                return .{ .numerator = 50, .denominator = 1 };
            } else if (@abs(fps - 59.94) < 0.001) {
                return .{ .numerator = 60000, .denominator = 1001 };
            } else if (@abs(fps - 60.0) < 0.001) {
                return .{ .numerator = 60, .denominator = 1 };
            } else {
                // Generic conversion (clamped to u32)
                const scaled = @as(f64, fps) * 1000.0;
                const num: u32 = if (scaled >= @as(f64, @floatFromInt(std.math.maxInt(u32))))
                    std.math.maxInt(u32)
                else
                    @intFromFloat(scaled);
                return .{ .numerator = num, .denominator = 1000 };
            }
        }
    };

    /// Segment
    pub const Segment = struct {
        id: []const u8,
        annotation: ?[]const u8,
        sequences: []Sequence,
    };

    /// Sequence (track)
    pub const Sequence = struct {
        id: []const u8,
        track_id: []const u8,
        track_type: TrackType,
        resources: []Resource,

        pub const TrackType = enum {
            main_image,
            main_audio,
            main_subtitle,
            auxiliary_image,
            auxiliary_audio,
            auxiliary_data,
        };
    };

    /// Resource (essence reference)
    pub const Resource = struct {
        id: []const u8,
        annotation: ?[]const u8,
        intrinsic_duration: u64,
        entry_point: u64,
        source_duration: u64,
        repeat_count: u32,
        track_file_id: []const u8,
        hash: ?[]const u8,
        hash_algorithm: ?HashAlgorithm,

        pub const HashAlgorithm = enum {
            sha1,
            sha256,
            sha512,
        };
    };

    /// Asset Map (ASSETMAP.xml)
    pub const AssetMap = struct {
        id: []const u8,
        creator: []const u8,
        volume_count: u32,
        issue_date: []const u8,
        issuer: []const u8,
        assets: []Asset,
    };

    /// Asset
    pub const Asset = struct {
        id: []const u8,
        annotation: ?[]const u8,
        packing_list: bool,
        chunks: []Chunk,
    };

    /// Chunk (file reference)
    pub const Chunk = struct {
        path: []const u8,
        volume_index: u32,
        offset: u64,
        length: u64,
    };

    /// Packing List (PKL)
    pub const PackingList = struct {
        id: []const u8,
        annotation: ?[]const u8,
        issue_date: []const u8,
        issuer: []const u8,
        creator: []const u8,
        assets: []PackingAsset,
    };

    pub const PackingAsset = struct {
        id: []const u8,
        annotation: ?[]const u8,
        hash: []const u8,
        hash_algorithm: Resource.HashAlgorithm,
        size: u64,
        asset_type: []const u8,
        original_file_name: ?[]const u8,
    };
};

/// IMF package structure
pub const ImfPackage = struct {
    allocator: std.mem.Allocator,
    root_path: []const u8,
    asset_map: ?Imf.AssetMap,
    packing_lists: std.ArrayList(Imf.PackingList),
    compositions: std.ArrayList(Imf.Cpl),

    pub fn init(allocator: std.mem.Allocator, root_path: []const u8) ImfPackage {
        return .{
            .allocator = allocator,
            .root_path = root_path,
            .asset_map = null,
            .packing_lists = .empty,
            .compositions = .empty,
        };
    }

    pub fn deinit(self: *ImfPackage) void {
        self.packing_lists.deinit(self.allocator);
        self.compositions.deinit(self.allocator);
    }

    /// Validate IMF package structure
    pub fn validate(self: *ImfPackage) !ValidationResult {
        var result = ValidationResult{
            .allocator = self.allocator,
            .valid = true,
            .errors = .empty,
            .warnings = .empty,
        };
        errdefer result.deinit();

        // Check for required files
        if (self.asset_map == null) {
            const msg = try self.allocator.dupe(u8, "Missing ASSETMAP.xml");
            errdefer self.allocator.free(msg);
            try result.errors.append(self.allocator, msg);
            result.valid = false;
        }

        if (self.packing_lists.items.len == 0) {
            const msg = try self.allocator.dupe(u8, "No packing lists found");
            errdefer self.allocator.free(msg);
            try result.errors.append(self.allocator, msg);
            result.valid = false;
        }

        if (self.compositions.items.len == 0) {
            const msg = try self.allocator.dupe(u8, "No composition playlists found");
            errdefer self.allocator.free(msg);
            try result.errors.append(self.allocator, msg);
            result.valid = false;
        }

        // Validate asset references
        if (self.asset_map) |asset_map| {
            // Check that all assets in CPL are in AssetMap
            for (self.compositions.items) |cpl| {
                for (cpl.segments) |segment| {
                    for (segment.sequences) |sequence| {
                        for (sequence.resources) |resource| {
                            var found = false;
                            for (asset_map.assets) |asset| {
                                if (std.mem.eql(u8, asset.id, resource.track_file_id)) {
                                    found = true;
                                    break;
                                }
                            }
                            if (!found) {
                                const msg = try std.fmt.allocPrint(
                                    self.allocator,
                                    "CPL resource {s} not found in AssetMap",
                                    .{resource.track_file_id},
                                );
                                errdefer self.allocator.free(msg);
                                try result.errors.append(self.allocator, msg);
                                result.valid = false;
                            }
                        }
                    }
                }
            }

            // Check that all assets in AssetMap have corresponding files
            const io = std.Io.Threaded.global_single_threaded.io();
            for (asset_map.assets) |asset| {
                for (asset.chunks) |chunk| {
                    // Build full path and check if file exists
                    const full_path = std.fs.path.join(self.allocator, &[_][]const u8{ self.root_path, chunk.path }) catch continue;
                    defer self.allocator.free(full_path);

                    std.Io.Dir.cwd().access(io, full_path, .{}) catch {
                        const msg = try std.fmt.allocPrint(
                            self.allocator,
                            "Asset file not found: {s}",
                            .{chunk.path},
                        );
                        errdefer self.allocator.free(msg);
                        try result.warnings.append(self.allocator, msg);
                    };
                }
            }
        }

        // Verify hashes in packing list
        for (self.packing_lists.items) |pkl| {
            for (pkl.assets) |asset| {
                // Verify hash length matches algorithm
                const expected_len: usize = switch (asset.hash_algorithm) {
                    .sha1 => 40, // 160 bits = 40 hex chars
                    .sha256 => 64, // 256 bits = 64 hex chars
                    .sha512 => 128, // 512 bits = 128 hex chars
                };
                if (asset.hash.len != expected_len) {
                    const msg = try std.fmt.allocPrint(
                        self.allocator,
                        "Invalid hash length for asset {s}: expected {d}, got {d}",
                        .{ asset.id, expected_len, asset.hash.len },
                    );
                    errdefer self.allocator.free(msg);
                    try result.warnings.append(self.allocator, msg);
                }
            }
        }

        return result;
    }

    pub const ValidationResult = struct {
        allocator: std.mem.Allocator,
        valid: bool,
        errors: std.ArrayList([]const u8),
        warnings: std.ArrayList([]const u8),

        pub fn deinit(self: *ValidationResult) void {
            for (self.errors.items) |msg| self.allocator.free(msg);
            for (self.warnings.items) |msg| self.allocator.free(msg);
            self.errors.deinit(self.allocator);
            self.warnings.deinit(self.allocator);
        }
    };

    /// Get composition by ID
    pub fn getComposition(self: *ImfPackage, id: []const u8) ?*Imf.Cpl {
        for (self.compositions.items) |*cpl| {
            if (std.mem.eql(u8, cpl.id, id)) {
                return cpl;
            }
        }
        return null;
    }

    /// Get total duration of composition (sum of segment durations, where each
    /// segment's duration is the longest sequence within that segment).
    pub fn getCompositionDuration(self: *ImfPackage, cpl: *const Imf.Cpl) u64 {
        _ = self;
        var total_duration: u64 = 0;

        for (cpl.segments) |segment| {
            var segment_duration: u64 = 0;
            for (segment.sequences) |sequence| {
                var sequence_duration: u64 = 0;
                for (sequence.resources) |resource| {
                    const repeats: u64 = @max(resource.repeat_count, 1);
                    sequence_duration +|= resource.source_duration *| repeats;
                }
                if (sequence_duration > segment_duration) {
                    segment_duration = sequence_duration;
                }
            }
            total_duration +|= segment_duration;
        }

        return total_duration;
    }
};

/// IMF essence types (common codecs)
pub const ImfEssence = struct {
    /// Check if file is IMF-compliant essence
    pub fn isImfEssence(path: []const u8) bool {
        // IMF typically uses MXF containers
        return std.mem.endsWith(u8, path, ".mxf");
    }

    /// Common video codecs in IMF
    pub const VideoCodec = enum {
        jpeg2000, // SMPTE ST 2067-20/21 (most common)
        h264_high, // SMPTE ST 2067-30
        h265_main10, // SMPTE ST 2067-40
        prores, // Apple ProRes (some workflows)
    };

    /// Common audio codecs in IMF
    pub const AudioCodec = enum {
        pcm_24bit, // Most common
        pcm_16bit,
        aac, // Some apps
        dolby_atmos, // SMPTE ST 2067-40
    };

    /// IMF color spaces
    pub const ColorSpace = enum {
        rec709,
        rec2020,
        dci_p3,
        aces_cg,
        aces_cc,
    };
};

/// IMF UUID generator (RFC 4122 compliant)
pub const ImfUuid = struct {
    /// Generate UUID for IMF asset
    pub fn generate() [36]u8 {
        var uuid: [36]u8 = undefined;
        var random_bytes: [16]u8 = undefined;

        // Generate cryptographically random bytes
        std.Io.Threaded.global_single_threaded.io().random(&random_bytes);

        // Set version (4) and variant bits
        random_bytes[6] = (random_bytes[6] & 0x0F) | 0x40; // Version 4
        random_bytes[8] = (random_bytes[8] & 0x3F) | 0x80; // Variant 10

        // Format as string: xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx
        const hex = "0123456789abcdef";
        var pos: usize = 0;

        for (random_bytes, 0..) |byte, i| {
            if (i == 4 or i == 6 or i == 8 or i == 10) {
                uuid[pos] = '-';
                pos += 1;
            }
            uuid[pos] = hex[byte >> 4];
            uuid[pos + 1] = hex[byte & 0x0F];
            pos += 2;
        }

        return uuid;
    }

    /// Parse UUID string
    pub fn parse(uuid_str: []const u8) ![16]u8 {
        if (uuid_str.len != 36) return error.InvalidUuidLength;
        if (uuid_str[8] != '-' or uuid_str[13] != '-' or uuid_str[18] != '-' or uuid_str[23] != '-') {
            return error.InvalidUuidFormat;
        }

        var bytes: [16]u8 = undefined;
        var byte_idx: usize = 0;

        var i: usize = 0;
        while (i < uuid_str.len) : (i += 1) {
            if (uuid_str[i] == '-') continue;
            if (i + 1 >= uuid_str.len or byte_idx >= 16) return error.InvalidUuidFormat;

            const high = try hexCharToByte(uuid_str[i]);
            i += 1;
            const low = try hexCharToByte(uuid_str[i]);

            bytes[byte_idx] = (high << 4) | low;
            byte_idx += 1;
        }
        if (byte_idx != 16) return error.InvalidUuidFormat;

        return bytes;
    }

    fn hexCharToByte(c: u8) !u8 {
        return switch (c) {
            '0'...'9' => c - '0',
            'a'...'f' => c - 'a' + 10,
            'A'...'F' => c - 'A' + 10,
            else => error.InvalidHexChar,
        };
    }
};

/// IMF helper utilities
pub const ImfUtils = struct {
    /// Convert timecode to edit units
    pub fn timecodeToEditUnits(timecode: []const u8, edit_rate: Imf.EditRate) !u64 {
        // Parse timecode (HH:MM:SS:FF)
        var parts = std.mem.splitScalar(u8, timecode, ':');
        const hours = try std.fmt.parseInt(u64, parts.next() orelse return error.InvalidTimecode, 10);
        const minutes = try std.fmt.parseInt(u64, parts.next() orelse return error.InvalidTimecode, 10);
        const seconds = try std.fmt.parseInt(u64, parts.next() orelse return error.InvalidTimecode, 10);
        const frames = try std.fmt.parseInt(u64, parts.next() orelse return error.InvalidTimecode, 10);

        const raw_fps = if (edit_rate.denominator == 0) 24.0 else @round(edit_rate.toFloat());
        const fps_int: u64 = if (std.math.isFinite(raw_fps)) @intFromFloat(std.math.clamp(raw_fps, 1.0, 1000.0)) else 24;
        const h_s = std.math.mul(u64, hours, 3600) catch return error.Overflow;
        const m_s = std.math.mul(u64, minutes, 60) catch return error.Overflow;
        const s1 = std.math.add(u64, h_s, m_s) catch return error.Overflow;
        const total_seconds = std.math.add(u64, s1, seconds) catch return error.Overflow;
        const frame_base = std.math.mul(u64, total_seconds, fps_int) catch return error.Overflow;
        return std.math.add(u64, frame_base, frames) catch return error.Overflow;
    }

    /// Convert edit units to timecode
    pub fn editUnitsToTimecode(edit_units: u64, edit_rate: Imf.EditRate, allocator: std.mem.Allocator) ![]u8 {
        const raw_fps = if (edit_rate.denominator == 0) 24.0 else @round(edit_rate.toFloat());
        const fps_int: u64 = if (std.math.isFinite(raw_fps)) @intFromFloat(std.math.clamp(raw_fps, 1.0, 1000.0)) else 24;

        const frames = edit_units % fps_int;
        const total_seconds = edit_units / fps_int;
        const seconds = total_seconds % 60;
        const minutes = (total_seconds / 60) % 60;
        const hours = total_seconds / 3600;

        return std.fmt.allocPrint(allocator, "{d:0>2}:{d:0>2}:{d:0>2}:{d:0>2}", .{ hours, minutes, seconds, frames });
    }
};

test "IMF UUID, timecode conversion, and leak-free package validation" {
    const uuid = ImfUuid.generate();
    const parsed = try ImfUuid.parse(&uuid);
    try std.testing.expectEqual(@as(u8, 0x40), parsed[6] & 0xF0);
    try std.testing.expectEqual(@as(u8, 0x80), parsed[8] & 0xC0);
    try std.testing.expectError(error.InvalidUuidFormat, ImfUuid.parse("------------------------------------"));

    const rate = Imf.EditRate.fromFramerate(23.976);
    const units = try ImfUtils.timecodeToEditUnits("01:00:02:12", rate);
    try std.testing.expectEqual(@as(u64, 3602 * 24 + 12), units);
    const tc = try ImfUtils.editUnitsToTimecode(units, rate, std.testing.allocator);
    defer std.testing.allocator.free(tc);
    try std.testing.expectEqualStrings("01:00:02:12", tc);

    var pkg = ImfPackage.init(std.testing.allocator, "/nonexistent-imf-root");
    defer pkg.deinit();
    var res = try pkg.validate();
    defer res.deinit();
    try std.testing.expect(!res.valid);
    try std.testing.expectEqual(@as(usize, 3), res.errors.items.len);
}
