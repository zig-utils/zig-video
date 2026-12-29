// Home Video Library - Color LUT Support
// 1D and 3D LUT parsing and application (.cube, .3dl, .csp formats)

const std = @import("std");
const Allocator = std.mem.Allocator;

// ============================================================================
// LUT Types
// ============================================================================

pub const LutType = enum {
    lut_1d,
    lut_3d,
};

pub const ColorSpace = enum {
    srgb,
    rec709,
    rec2020,
    dci_p3,
    aces,
    linear,
    log_c, // ARRI LogC
    s_log3, // Sony S-Log3
    v_log, // Panasonic V-Log
    unknown,
};

pub const Rgb = struct { r: f32, g: f32, b: f32 };

// ============================================================================
// 1D LUT
// ============================================================================

pub const Lut1D = struct {
    title: [256]u8 = @splat(0),
    title_len: u8 = 0,

    size: u32, // Number of entries
    domain_min: [3]f32 = .{ 0.0, 0.0, 0.0 },
    domain_max: [3]f32 = .{ 1.0, 1.0, 1.0 },

    // Separate tables for R, G, B
    red: []f32,
    green: []f32,
    blue: []f32,

    input_colorspace: ColorSpace = .unknown,
    output_colorspace: ColorSpace = .unknown,

    allocator: Allocator,

    pub fn deinit(self: *Lut1D) void {
        self.allocator.free(self.red);
        self.allocator.free(self.green);
        self.allocator.free(self.blue);
    }

    pub fn setTitle(self: *Lut1D, title: []const u8) void {
        const len = @min(title.len, 255);
        @memcpy(self.title[0..len], title[0..len]);
        self.title_len = @intCast(len);
    }

    pub fn getTitle(self: *const Lut1D) []const u8 {
        return self.title[0..self.title_len];
    }

    /// Apply 1D LUT to a single RGB value (0.0-1.0 range)
    pub fn apply(self: *const Lut1D, r: f32, g: f32, b: f32) Rgb {
        return .{
            .r = self.interpolate1D(self.red, r, 0),
            .g = self.interpolate1D(self.green, g, 1),
            .b = self.interpolate1D(self.blue, b, 2),
        };
    }

    fn interpolate1D(self: *const Lut1D, table: []f32, value: f32, channel: usize) f32 {
        if (self.size == 0 or table.len == 0) return 0.0;
        if (self.size == 1 or table.len == 1) return table[0];

        // Normalize to domain
        const span = self.domain_max[channel] - self.domain_min[channel];
        const normalized = if (!std.math.isFinite(value) or !std.math.isFinite(span) or span == 0.0)
            0.0
        else
            (value - self.domain_min[channel]) / span;

        // Clamp to valid range
        const clamped = if (std.math.isFinite(normalized))
            std.math.clamp(normalized, 0.0, 1.0)
        else
            0.0;

        // Calculate index
        const max_idx: usize = @min(@as(usize, self.size) - 1, table.len - 1);
        const index_f = clamped * @as(f32, @floatFromInt(max_idx));
        const index_low: usize = @min(@as(usize, @intFromFloat(@floor(index_f))), max_idx);
        const index_high: usize = @min(index_low + 1, max_idx);
        const fraction = index_f - @as(f32, @floatFromInt(index_low));

        // Linear interpolation
        return table[index_low] * (1.0 - fraction) + table[index_high] * fraction;
    }
};

// ============================================================================
// 3D LUT
// ============================================================================

pub const Lut3D = struct {
    title: [256]u8 = @splat(0),
    title_len: u8 = 0,

    size: u32, // Size per dimension (e.g., 33 for 33x33x33)
    domain_min: [3]f32 = .{ 0.0, 0.0, 0.0 },
    domain_max: [3]f32 = .{ 1.0, 1.0, 1.0 },

    // 3D table stored as flat array [r][g][b] = [r * size * size + g * size + b]
    // Each entry is RGB triplet
    data: []f32, // size^3 * 3 elements

    input_colorspace: ColorSpace = .unknown,
    output_colorspace: ColorSpace = .unknown,

    allocator: Allocator,

    pub fn deinit(self: *Lut3D) void {
        self.allocator.free(self.data);
    }

    pub fn setTitle(self: *Lut3D, title: []const u8) void {
        const len = @min(title.len, 255);
        @memcpy(self.title[0..len], title[0..len]);
        self.title_len = @intCast(len);
    }

    pub fn getTitle(self: *const Lut3D) []const u8 {
        return self.title[0..self.title_len];
    }

    /// Get table index for a given RGB coordinate
    fn getIndex(self: *const Lut3D, r: usize, g: usize, b: usize) usize {
        const s: usize = self.size;
        return (b * s * s + g * s + r) * 3;
    }

    /// Get RGB value at table position
    fn getValueAt(self: *const Lut3D, r: usize, g: usize, b: usize) [3]f32 {
        const idx = self.getIndex(r, g, b);
        if (idx + 2 >= self.data.len) return .{ 0, 0, 0 };
        return .{ self.data[idx], self.data[idx + 1], self.data[idx + 2] };
    }

    fn normalizeCoord(value: f32, min_val: f32, max_val: f32, size_f: f32) f32 {
        const span = max_val - min_val;
        if (!std.math.isFinite(value) or !std.math.isFinite(span) or span == 0.0) return 0.0;
        const normalized = (value - min_val) / span;
        if (!std.math.isFinite(normalized)) return 0.0;
        return std.math.clamp(normalized * size_f, 0.0, size_f);
    }

    /// Apply 3D LUT with trilinear interpolation
    pub fn apply(self: *const Lut3D, r: f32, g: f32, b: f32) Rgb {
        if (self.size == 0 or self.data.len < 3) return .{ .r = 0, .g = 0, .b = 0 };
        if (self.size == 1) {
            const c = self.getValueAt(0, 0, 0);
            return .{ .r = c[0], .g = c[1], .b = c[2] };
        }

        // Normalize to domain, clamp, and scale to table indices
        const max_idx: usize = @as(usize, self.size) - 1;
        const size_f = @as(f32, @floatFromInt(max_idx));
        const ri = normalizeCoord(r, self.domain_min[0], self.domain_max[0], size_f);
        const gi = normalizeCoord(g, self.domain_min[1], self.domain_max[1], size_f);
        const bi = normalizeCoord(b, self.domain_min[2], self.domain_max[2], size_f);

        // Get integer and fractional parts
        const r0: usize = @min(@as(usize, @intFromFloat(@floor(ri))), max_idx);
        const g0: usize = @min(@as(usize, @intFromFloat(@floor(gi))), max_idx);
        const b0: usize = @min(@as(usize, @intFromFloat(@floor(bi))), max_idx);
        const r1: usize = @min(r0 + 1, max_idx);
        const g1: usize = @min(g0 + 1, max_idx);
        const b1: usize = @min(b0 + 1, max_idx);

        const rf = ri - @as(f32, @floatFromInt(r0));
        const gf = gi - @as(f32, @floatFromInt(g0));
        const bf = bi - @as(f32, @floatFromInt(b0));

        // Trilinear interpolation - 8 corner samples
        const c000 = self.getValueAt(r0, g0, b0);
        const c100 = self.getValueAt(r1, g0, b0);
        const c010 = self.getValueAt(r0, g1, b0);
        const c110 = self.getValueAt(r1, g1, b0);
        const c001 = self.getValueAt(r0, g0, b1);
        const c101 = self.getValueAt(r1, g0, b1);
        const c011 = self.getValueAt(r0, g1, b1);
        const c111 = self.getValueAt(r1, g1, b1);

        // Interpolate along R axis
        const c00 = lerp3(c000, c100, rf);
        const c10 = lerp3(c010, c110, rf);
        const c01 = lerp3(c001, c101, rf);
        const c11 = lerp3(c011, c111, rf);

        // Interpolate along G axis
        const c0 = lerp3(c00, c10, gf);
        const c1 = lerp3(c01, c11, gf);

        // Interpolate along B axis
        const result = lerp3(c0, c1, bf);

        return .{ .r = result[0], .g = result[1], .b = result[2] };
    }

    /// Apply with tetrahedral interpolation (higher quality)
    pub fn applyTetrahedral(self: *const Lut3D, r: f32, g: f32, b: f32) Rgb {
        if (self.size == 0 or self.data.len < 3) return .{ .r = 0, .g = 0, .b = 0 };
        if (self.size == 1) {
            const c = self.getValueAt(0, 0, 0);
            return .{ .r = c[0], .g = c[1], .b = c[2] };
        }

        // Normalize to domain, clamp, and scale
        const max_idx: usize = @as(usize, self.size) - 1;
        const size_f = @as(f32, @floatFromInt(max_idx));
        const ri = normalizeCoord(r, self.domain_min[0], self.domain_max[0], size_f);
        const gi = normalizeCoord(g, self.domain_min[1], self.domain_max[1], size_f);
        const bi = normalizeCoord(b, self.domain_min[2], self.domain_max[2], size_f);

        // Get base indices
        const r0: usize = @min(@as(usize, @intFromFloat(@floor(ri))), max_idx);
        const g0: usize = @min(@as(usize, @intFromFloat(@floor(gi))), max_idx);
        const b0: usize = @min(@as(usize, @intFromFloat(@floor(bi))), max_idx);
        const r1: usize = @min(r0 + 1, max_idx);
        const g1: usize = @min(g0 + 1, max_idx);
        const b1: usize = @min(b0 + 1, max_idx);

        // Fractional parts
        const rf = ri - @as(f32, @floatFromInt(r0));
        const gf = gi - @as(f32, @floatFromInt(g0));
        const bf = bi - @as(f32, @floatFromInt(b0));

        // Get corner values
        const c000 = self.getValueAt(r0, g0, b0);
        const c111 = self.getValueAt(r1, g1, b1);

        // Determine which tetrahedron we're in
        var result: [3]f32 = undefined;

        if (rf > gf) {
            if (gf > bf) {
                // Tetrahedron 1: r > g > b
                const c100 = self.getValueAt(r1, g0, b0);
                const c110 = self.getValueAt(r1, g1, b0);
                result = tetraInterp(c000, c100, c110, c111, rf, gf, bf);
            } else if (rf > bf) {
                // Tetrahedron 2: r > b > g
                const c100 = self.getValueAt(r1, g0, b0);
                const c101 = self.getValueAt(r1, g0, b1);
                result = tetraInterp(c000, c100, c101, c111, rf, bf, gf);
            } else {
                // Tetrahedron 3: b > r > g
                const c001 = self.getValueAt(r0, g0, b1);
                const c101 = self.getValueAt(r1, g0, b1);
                result = tetraInterp(c000, c001, c101, c111, bf, rf, gf);
            }
        } else {
            if (bf > gf) {
                // Tetrahedron 4: b > g > r
                const c001 = self.getValueAt(r0, g0, b1);
                const c011 = self.getValueAt(r0, g1, b1);
                result = tetraInterp(c000, c001, c011, c111, bf, gf, rf);
            } else if (bf > rf) {
                // Tetrahedron 5: g > b > r
                const c010 = self.getValueAt(r0, g1, b0);
                const c011 = self.getValueAt(r0, g1, b1);
                result = tetraInterp(c000, c010, c011, c111, gf, bf, rf);
            } else {
                // Tetrahedron 6: g > r > b
                const c010 = self.getValueAt(r0, g1, b0);
                const c110 = self.getValueAt(r1, g1, b0);
                result = tetraInterp(c000, c010, c110, c111, gf, rf, bf);
            }
        }

        return .{ .r = result[0], .g = result[1], .b = result[2] };
    }
};

fn lerp3(a: [3]f32, b: [3]f32, t: f32) [3]f32 {
    const Vec4f = @Vector(4, f32);
    const va = Vec4f{ a[0], a[1], a[2], 0.0 };
    const vb = Vec4f{ b[0], b[1], b[2], 0.0 };
    const vt: Vec4f = @splat(t);
    const res: [4]f32 = va + (vb - va) * vt;
    return .{ res[0], res[1], res[2] };
}

fn tetraInterp(v0: [3]f32, v1: [3]f32, v2: [3]f32, v3: [3]f32, w1: f32, w2: f32, w3: f32) [3]f32 {
    const Vec4f = @Vector(4, f32);
    const a0 = Vec4f{ v0[0], v0[1], v0[2], 0.0 };
    const a1 = Vec4f{ v1[0], v1[1], v1[2], 0.0 };
    const a2 = Vec4f{ v2[0], v2[1], v2[2], 0.0 };
    const a3 = Vec4f{ v3[0], v3[1], v3[2], 0.0 };
    const res: [4]f32 = a0 +
        (a1 - a0) * @as(Vec4f, @splat(w1)) +
        (a2 - a1) * @as(Vec4f, @splat(w2)) +
        (a3 - a2) * @as(Vec4f, @splat(w3));
    return .{ res[0], res[1], res[2] };
}

// ============================================================================
// .cube Format Parser (Adobe/Resolve)
// ============================================================================

pub fn parseCube(data: []const u8, allocator: Allocator) !union(enum) {
    lut_1d: Lut1D,
    lut_3d: Lut3D,
} {
    var lines = std.mem.splitScalar(u8, data, '\n');

    var title: [256]u8 = @splat(0);
    var title_len: u8 = 0;
    var lut_size: u32 = 0;
    var lut_1d_size: u32 = 0;
    var domain_min: [3]f32 = .{ 0.0, 0.0, 0.0 };
    var domain_max: [3]f32 = .{ 1.0, 1.0, 1.0 };
    var is_3d = false;

    var data_values: std.ArrayList(f32) = .empty;
    defer data_values.deinit(allocator);

    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;

        if (std.mem.startsWith(u8, trimmed, "TITLE")) {
            // Parse title (may be quoted)
            var rest = trimmed[5..];
            rest = std.mem.trim(u8, rest, " \t\"");
            const len = @min(rest.len, 255);
            @memcpy(title[0..len], rest[0..len]);
            title_len = @intCast(len);
        } else if (std.mem.startsWith(u8, trimmed, "LUT_3D_SIZE")) {
            is_3d = true;
            const size_str = std.mem.trim(u8, trimmed[11..], " \t");
            lut_size = std.fmt.parseInt(u32, size_str, 10) catch 0;
        } else if (std.mem.startsWith(u8, trimmed, "LUT_1D_SIZE")) {
            is_3d = false;
            const size_str = std.mem.trim(u8, trimmed[11..], " \t");
            lut_1d_size = std.fmt.parseInt(u32, size_str, 10) catch 0;
        } else if (std.mem.startsWith(u8, trimmed, "DOMAIN_MIN")) {
            var parts = std.mem.tokenizeScalar(u8, trimmed[10..], ' ');
            for (0..3) |i| {
                if (parts.next()) |part| {
                    const v = std.fmt.parseFloat(f32, std.mem.trim(u8, part, " \t")) catch 0.0;
                    if (std.math.isFinite(v)) domain_min[i] = v;
                }
            }
        } else if (std.mem.startsWith(u8, trimmed, "DOMAIN_MAX")) {
            var parts = std.mem.tokenizeScalar(u8, trimmed[10..], ' ');
            for (0..3) |i| {
                if (parts.next()) |part| {
                    const v = std.fmt.parseFloat(f32, std.mem.trim(u8, part, " \t")) catch 1.0;
                    if (std.math.isFinite(v)) domain_max[i] = v;
                }
            }
        } else {
            // Try to parse as RGB values
            var parts = std.mem.tokenizeScalar(u8, trimmed, ' ');
            var count: u8 = 0;
            while (parts.next()) |part| : (count += 1) {
                if (count >= 3) break;
                const val = std.fmt.parseFloat(f32, std.mem.trim(u8, part, " \t")) catch continue;
                try data_values.append(allocator, val);
            }
        }
    }

    const MAX_3D_LUT_SIZE: u32 = 256;
    const MAX_1D_LUT_SIZE: u32 = 65536;

    if (is_3d and lut_size > 0) {
        if (lut_size > MAX_3D_LUT_SIZE) return error.InvalidLutSize;
        const size_usize: usize = lut_size;
        const expected = size_usize * size_usize * size_usize * 3;
        if (data_values.items.len < expected) {
            return error.IncompleteLut;
        }

        var lut = Lut3D{
            .size = lut_size,
            .domain_min = domain_min,
            .domain_max = domain_max,
            .data = try allocator.dupe(f32, data_values.items[0..expected]),
            .allocator = allocator,
        };
        lut.title = title;
        lut.title_len = title_len;
        return .{ .lut_3d = lut };
    } else if (lut_1d_size > 0) {
        if (lut_1d_size > MAX_1D_LUT_SIZE) return error.InvalidLutSize;
        const size_usize: usize = lut_1d_size;
        const expected = size_usize * 3;
        if (data_values.items.len < expected) {
            return error.IncompleteLut;
        }

        // Split into R, G, B channels
        const red = try allocator.alloc(f32, size_usize);
        errdefer allocator.free(red);
        const green = try allocator.alloc(f32, size_usize);
        errdefer allocator.free(green);
        const blue = try allocator.alloc(f32, size_usize);
        errdefer allocator.free(blue);

        for (0..size_usize) |i| {
            red[i] = data_values.items[i * 3];
            green[i] = data_values.items[i * 3 + 1];
            blue[i] = data_values.items[i * 3 + 2];
        }

        var lut = Lut1D{
            .size = lut_1d_size,
            .domain_min = domain_min,
            .domain_max = domain_max,
            .red = red,
            .green = green,
            .blue = blue,
            .allocator = allocator,
        };
        lut.title = title;
        lut.title_len = title_len;
        return .{ .lut_1d = lut };
    }

    return error.InvalidLutFormat;
}

// ============================================================================
// .3dl Format Parser (Lustre/Flame)
// ============================================================================

pub fn parse3dl(data: []const u8, allocator: Allocator) !Lut3D {
    var lines = std.mem.splitScalar(u8, data, '\n');

    // First line contains input bit depth info
    const first_line = lines.next() orelse return error.InvalidFormat;
    _ = first_line; // Skip header line

    // Second line contains shaper LUT info (we skip it)
    _ = lines.next();

    var data_values: std.ArrayList(f32) = .empty;
    defer data_values.deinit(allocator);

    const max_value: f32 = 4095.0; // 12-bit default

    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;

        var parts = std.mem.tokenizeScalar(u8, trimmed, ' ');
        while (parts.next()) |part| {
            const val = std.fmt.parseInt(u32, std.mem.trim(u8, part, " \t"), 10) catch continue;
            try data_values.append(allocator, @as(f32, @floatFromInt(val)) / max_value);
        }
    }

    // Determine cube size from data count
    const total_values = data_values.items.len;
    if (total_values == 0 or total_values % 3 != 0) return error.InvalidLutSize;
    const cube_entries = total_values / 3;
    if (cube_entries < 8 or cube_entries > 256 * 256 * 256) return error.InvalidLutSize;

    // Find cube root
    var size: usize = 2;
    while (size * size * size < cube_entries and size < 256) {
        size += 1;
    }

    if (size * size * size != cube_entries) {
        return error.InvalidLutSize;
    }

    return Lut3D{
        .size = @intCast(size),
        .data = try allocator.dupe(f32, data_values.items),
        .allocator = allocator,
    };
}

// ============================================================================
// .csp Format Parser (Rising Sun Research)
// ============================================================================

pub fn parseCsp(data: []const u8, allocator: Allocator) !Lut3D {
    var lines = std.mem.splitScalar(u8, data, '\n');

    var size: u32 = 0;
    var in_3d_section = false;

    var data_values: std.ArrayList(f32) = .empty;
    defer data_values.deinit(allocator);

    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;

        if (std.mem.eql(u8, trimmed, "CSPLUTV100")) continue;
        if (std.mem.eql(u8, trimmed, "3D")) {
            in_3d_section = true;
            continue;
        }

        if (in_3d_section and size == 0) {
            // First line after "3D" is the size
            size = std.fmt.parseInt(u32, trimmed, 10) catch continue;
            continue;
        }

        if (in_3d_section and size > 0) {
            // Parse RGB values
            var parts = std.mem.tokenizeScalar(u8, trimmed, ' ');
            while (parts.next()) |part| {
                const val = std.fmt.parseFloat(f32, std.mem.trim(u8, part, " \t")) catch continue;
                try data_values.append(allocator, val);
            }
        }
    }

    if (size == 0) return error.InvalidFormat;
    if (size > 256) return error.InvalidLutSize;
    const size_usize: usize = size;
    const expected = size_usize * size_usize * size_usize * 3;
    if (data_values.items.len < expected) return error.IncompleteLut;

    return Lut3D{
        .size = size,
        .data = try allocator.dupe(f32, data_values.items[0..expected]),
        .allocator = allocator,
    };
}

// ============================================================================
// LUT Application to Image Buffer
// ============================================================================

fn floatToU8(v: f32) u8 {
    if (!std.math.isFinite(v)) return 0;
    return @intFromFloat(std.math.clamp(v * 255.0, 0.0, 255.0));
}

pub const LutProcessor = struct {
    /// Apply 3D LUT to RGB float buffer (values 0.0-1.0)
    pub fn apply3D(lut: *const Lut3D, buffer: []f32, width: u32, height: u32, use_tetrahedral: bool) void {
        const pixels = @as(usize, width) * @as(usize, height);
        var i: usize = 0;
        while (i < pixels and i * 3 + 2 < buffer.len) : (i += 1) {
            const r = buffer[i * 3];
            const g = buffer[i * 3 + 1];
            const b = buffer[i * 3 + 2];

            const result = if (use_tetrahedral)
                lut.applyTetrahedral(r, g, b)
            else
                lut.apply(r, g, b);

            buffer[i * 3] = result.r;
            buffer[i * 3 + 1] = result.g;
            buffer[i * 3 + 2] = result.b;
        }
    }

    /// Apply 1D LUT to RGB float buffer
    pub fn apply1D(lut: *const Lut1D, buffer: []f32, width: u32, height: u32) void {
        const pixels = @as(usize, width) * @as(usize, height);
        var i: usize = 0;
        while (i < pixels and i * 3 + 2 < buffer.len) : (i += 1) {
            const r = buffer[i * 3];
            const g = buffer[i * 3 + 1];
            const b = buffer[i * 3 + 2];

            const result = lut.apply(r, g, b);

            buffer[i * 3] = result.r;
            buffer[i * 3 + 1] = result.g;
            buffer[i * 3 + 2] = result.b;
        }
    }

    const CoordEntry = struct {
        lo: usize,
        hi: usize,
        frac: f32,
    };

    fn buildCoordTable(min_val: f32, max_val: f32, max_idx: usize) [256]CoordEntry {
        const size_f: f32 = @floatFromInt(max_idx);
        var table: [256]CoordEntry = undefined;
        for (0..256) |v| {
            const c = Lut3D.normalizeCoord(@as(f32, @floatFromInt(v)) / 255.0, min_val, max_val, size_f);
            const lo: usize = @min(@as(usize, @intFromFloat(@floor(c))), max_idx);
            table[v] = .{
                .lo = lo,
                .hi = @min(lo + 1, max_idx),
                .frac = c - @as(f32, @floatFromInt(lo)),
            };
        }
        return table;
    }

    inline fn loadLutVec4(data: []const f32, idx: usize) @Vector(4, f32) {
        if (idx + 2 >= data.len) return @splat(0.0);
        return .{ data[idx], data[idx + 1], data[idx + 2], 0.0 };
    }

    fn apply3DPackedU8(lut: *const Lut3D, buffer: []u8, width: u32, height: u32, bpp: usize, use_tetrahedral: bool) void {
        if (lut.size == 0 or lut.data.len < 3) return;
        const pixels = @as(usize, width) * @as(usize, height);
        const max_idx: usize = @as(usize, lut.size) - 1;
        const s: usize = lut.size;
        const ss: usize = s * s;

        // Precompute u8 -> (lo, hi, frac) tables once per frame
        const r_tab = buildCoordTable(lut.domain_min[0], lut.domain_max[0], max_idx);
        const g_tab = buildCoordTable(lut.domain_min[1], lut.domain_max[1], max_idx);
        const b_tab = buildCoordTable(lut.domain_min[2], lut.domain_max[2], max_idx);

        const Vec4f = @Vector(4, f32);
        const zero4: Vec4f = @splat(0.0);
        const max4: Vec4f = @splat(255.0);
        const scale255: Vec4f = @splat(255.0);

        var i: usize = 0;
        while (i < pixels and i * bpp + 2 < buffer.len) : (i += 1) {
            const off = i * bpp;
            const rc = r_tab[buffer[off]];
            const gc = g_tab[buffer[off + 1]];
            const bc = b_tab[buffer[off + 2]];

            const b0s = bc.lo * ss;
            const b1s = bc.hi * ss;
            const g0s = gc.lo * s;
            const g1s = gc.hi * s;

            const c000 = loadLutVec4(lut.data, (b0s + g0s + rc.lo) * 3);
            const c111 = loadLutVec4(lut.data, (b1s + g1s + rc.hi) * 3);

            const graded: Vec4f = if (use_tetrahedral) blk: {
                const rf = rc.frac;
                const gf = gc.frac;
                const bf = bc.frac;
                if (rf > gf) {
                    if (gf > bf) {
                        const c100 = loadLutVec4(lut.data, (b0s + g0s + rc.hi) * 3);
                        const c110 = loadLutVec4(lut.data, (b0s + g1s + rc.hi) * 3);
                        break :blk c000 + (c100 - c000) * @as(Vec4f, @splat(rf)) + (c110 - c100) * @as(Vec4f, @splat(gf)) + (c111 - c110) * @as(Vec4f, @splat(bf));
                    } else if (rf > bf) {
                        const c100 = loadLutVec4(lut.data, (b0s + g0s + rc.hi) * 3);
                        const c101 = loadLutVec4(lut.data, (b1s + g0s + rc.hi) * 3);
                        break :blk c000 + (c100 - c000) * @as(Vec4f, @splat(rf)) + (c101 - c100) * @as(Vec4f, @splat(bf)) + (c111 - c101) * @as(Vec4f, @splat(gf));
                    } else {
                        const c001 = loadLutVec4(lut.data, (b1s + g0s + rc.lo) * 3);
                        const c101 = loadLutVec4(lut.data, (b1s + g0s + rc.hi) * 3);
                        break :blk c000 + (c001 - c000) * @as(Vec4f, @splat(bf)) + (c101 - c001) * @as(Vec4f, @splat(rf)) + (c111 - c101) * @as(Vec4f, @splat(gf));
                    }
                } else {
                    if (bf > gf) {
                        const c001 = loadLutVec4(lut.data, (b1s + g0s + rc.lo) * 3);
                        const c011 = loadLutVec4(lut.data, (b1s + g1s + rc.lo) * 3);
                        break :blk c000 + (c001 - c000) * @as(Vec4f, @splat(bf)) + (c011 - c001) * @as(Vec4f, @splat(gf)) + (c111 - c011) * @as(Vec4f, @splat(rf));
                    } else if (bf > rf) {
                        const c010 = loadLutVec4(lut.data, (b0s + g1s + rc.lo) * 3);
                        const c011 = loadLutVec4(lut.data, (b1s + g1s + rc.lo) * 3);
                        break :blk c000 + (c010 - c000) * @as(Vec4f, @splat(gf)) + (c011 - c010) * @as(Vec4f, @splat(bf)) + (c111 - c011) * @as(Vec4f, @splat(rf));
                    } else {
                        const c010 = loadLutVec4(lut.data, (b0s + g1s + rc.lo) * 3);
                        const c110 = loadLutVec4(lut.data, (b0s + g1s + rc.hi) * 3);
                        break :blk c000 + (c010 - c000) * @as(Vec4f, @splat(gf)) + (c110 - c010) * @as(Vec4f, @splat(rf)) + (c111 - c110) * @as(Vec4f, @splat(bf));
                    }
                }
            } else blk: {
                const c100 = loadLutVec4(lut.data, (b0s + g0s + rc.hi) * 3);
                const c010 = loadLutVec4(lut.data, (b0s + g1s + rc.lo) * 3);
                const c110 = loadLutVec4(lut.data, (b0s + g1s + rc.hi) * 3);
                const c001 = loadLutVec4(lut.data, (b1s + g0s + rc.lo) * 3);
                const c101 = loadLutVec4(lut.data, (b1s + g0s + rc.hi) * 3);
                const c011 = loadLutVec4(lut.data, (b1s + g1s + rc.lo) * 3);
                const vr: Vec4f = @splat(rc.frac);
                const vg: Vec4f = @splat(gc.frac);
                const vb: Vec4f = @splat(bc.frac);
                const c00 = c000 + (c100 - c000) * vr;
                const c10 = c010 + (c110 - c010) * vr;
                const c01 = c001 + (c101 - c001) * vr;
                const c11 = c011 + (c111 - c011) * vr;
                const c0 = c00 + (c10 - c00) * vg;
                const c1 = c01 + (c11 - c01) * vg;
                break :blk c0 + (c1 - c0) * vb;
            };

            const out_u8: [4]u8 = @as(@Vector(4, u8), @intFromFloat(@max(zero4, @min(max4, graded * scale255))));
            buffer[off] = out_u8[0];
            buffer[off + 1] = out_u8[1];
            buffer[off + 2] = out_u8[2];
        }
    }

    /// Apply 3D LUT to 8-bit RGB buffer (precomputed coordinate LUT + SIMD vector interpolation)
    pub fn apply3D_u8(lut: *const Lut3D, buffer: []u8, width: u32, height: u32) void {
        apply3DPackedU8(lut, buffer, width, height, 3, false);
    }

    /// Apply 3D LUT to 8-bit RGBA buffer in place, preserving alpha channel
    pub fn apply3D_rgba_u8(lut: *const Lut3D, buffer: []u8, width: u32, height: u32, use_tetrahedral: bool) void {
        apply3DPackedU8(lut, buffer, width, height, 4, use_tetrahedral);
    }

    /// Apply 1D LUT to 8-bit RGB buffer
    pub fn apply1D_u8(lut: *const Lut1D, buffer: []u8, width: u32, height: u32) void {
        const pixels = @as(usize, width) * @as(usize, height);
        var i: usize = 0;
        while (i < pixels and i * 3 + 2 < buffer.len) : (i += 1) {
            const r = @as(f32, @floatFromInt(buffer[i * 3])) / 255.0;
            const g = @as(f32, @floatFromInt(buffer[i * 3 + 1])) / 255.0;
            const b = @as(f32, @floatFromInt(buffer[i * 3 + 2])) / 255.0;

            const result = lut.apply(r, g, b);

            buffer[i * 3] = floatToU8(result.r);
            buffer[i * 3 + 1] = floatToU8(result.g);
            buffer[i * 3 + 2] = floatToU8(result.b);
        }
    }
};

// ============================================================================
// LUT Generation Utilities
// ============================================================================

pub const LutGenerator = struct {
    /// Create identity 3D LUT
    pub fn createIdentity3D(size: u32, allocator: Allocator) !Lut3D {
        if (size < 2 or size > 256) return error.InvalidLutSize;
        const size_usize: usize = size;
        const total = size_usize * size_usize * size_usize * 3;
        const data = try allocator.alloc(f32, total);

        const size_f = @as(f32, @floatFromInt(size - 1));
        var idx: usize = 0;

        for (0..size_usize) |bi| {
            for (0..size_usize) |gi| {
                for (0..size_usize) |ri| {
                    data[idx] = @as(f32, @floatFromInt(ri)) / size_f;
                    data[idx + 1] = @as(f32, @floatFromInt(gi)) / size_f;
                    data[idx + 2] = @as(f32, @floatFromInt(bi)) / size_f;
                    idx += 3;
                }
            }
        }

        return Lut3D{
            .size = size,
            .data = data,
            .allocator = allocator,
        };
    }

    /// Create identity 1D LUT
    pub fn createIdentity1D(size: u32, allocator: Allocator) !Lut1D {
        if (size < 2 or size > 65536) return error.InvalidLutSize;
        const red = try allocator.alloc(f32, size);
        errdefer allocator.free(red);
        const green = try allocator.alloc(f32, size);
        errdefer allocator.free(green);
        const blue = try allocator.alloc(f32, size);
        errdefer allocator.free(blue);

        const size_f = @as(f32, @floatFromInt(size - 1));
        for (0..size) |i| {
            const val = @as(f32, @floatFromInt(i)) / size_f;
            red[i] = val;
            green[i] = val;
            blue[i] = val;
        }

        return Lut1D{
            .size = size,
            .red = red,
            .green = green,
            .blue = blue,
            .allocator = allocator,
        };
    }

    /// Create gamma correction 1D LUT
    pub fn createGamma1D(size: u32, gamma: f32, allocator: Allocator) !Lut1D {
        if (size < 2 or size > 65536) return error.InvalidLutSize;
        const red = try allocator.alloc(f32, size);
        errdefer allocator.free(red);
        const green = try allocator.alloc(f32, size);
        errdefer allocator.free(green);
        const blue = try allocator.alloc(f32, size);
        errdefer allocator.free(blue);

        const size_f = @as(f32, @floatFromInt(size - 1));
        const inv_gamma = 1.0 / gamma;

        for (0..size) |i| {
            const normalized = @as(f32, @floatFromInt(i)) / size_f;
            const corrected = std.math.pow(f32, normalized, inv_gamma);
            red[i] = corrected;
            green[i] = corrected;
            blue[i] = corrected;
        }

        return Lut1D{
            .size = size,
            .red = red,
            .green = green,
            .blue = blue,
            .allocator = allocator,
        };
    }

    /// Create contrast adjustment 1D LUT
    pub fn createContrast1D(size: u32, contrast: f32, allocator: Allocator) !Lut1D {
        if (size < 2 or size > 65536) return error.InvalidLutSize;
        const red = try allocator.alloc(f32, size);
        errdefer allocator.free(red);
        const green = try allocator.alloc(f32, size);
        errdefer allocator.free(green);
        const blue = try allocator.alloc(f32, size);
        errdefer allocator.free(blue);

        const size_f = @as(f32, @floatFromInt(size - 1));
        const factor = (259.0 * (contrast + 255.0)) / (255.0 * (259.0 - contrast));

        for (0..size) |i| {
            const normalized = @as(f32, @floatFromInt(i)) / size_f;
            const adjusted = std.math.clamp(factor * (normalized - 0.5) + 0.5, 0.0, 1.0);
            red[i] = adjusted;
            green[i] = adjusted;
            blue[i] = adjusted;
        }

        return Lut1D{
            .size = size,
            .red = red,
            .green = green,
            .blue = blue,
            .allocator = allocator,
        };
    }
};

// ============================================================================
// LUT Serialization
// ============================================================================

pub const LutWriter = struct {
    /// Write 3D LUT to .cube format
    pub fn writeCube3D(lut: *const Lut3D, allocator: Allocator) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(allocator);
        errdefer aw.deinit();
        const writer = &aw.writer;

        // Header
        if (lut.title_len > 0) {
            try writer.print("TITLE \"{s}\"\n", .{lut.getTitle()});
        }
        try writer.print("LUT_3D_SIZE {d}\n", .{lut.size});
        try writer.print("DOMAIN_MIN {d:.6} {d:.6} {d:.6}\n", .{
            lut.domain_min[0],
            lut.domain_min[1],
            lut.domain_min[2],
        });
        try writer.print("DOMAIN_MAX {d:.6} {d:.6} {d:.6}\n\n", .{
            lut.domain_max[0],
            lut.domain_max[1],
            lut.domain_max[2],
        });

        // Data
        const size_usize: usize = lut.size;
        const entries = size_usize * size_usize * size_usize;
        for (0..entries) |i| {
            const idx = i * 3;
            if (idx + 2 >= lut.data.len) break;
            try writer.print("{d:.6} {d:.6} {d:.6}\n", .{
                lut.data[idx],
                lut.data[idx + 1],
                lut.data[idx + 2],
            });
        }

        return aw.toOwnedSlice();
    }

    /// Write 1D LUT to .cube format
    pub fn writeCube1D(lut: *const Lut1D, allocator: Allocator) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(allocator);
        errdefer aw.deinit();
        const writer = &aw.writer;

        // Header
        if (lut.title_len > 0) {
            try writer.print("TITLE \"{s}\"\n", .{lut.getTitle()});
        }
        try writer.print("LUT_1D_SIZE {d}\n", .{lut.size});
        try writer.print("DOMAIN_MIN {d:.6} {d:.6} {d:.6}\n", .{
            lut.domain_min[0],
            lut.domain_min[1],
            lut.domain_min[2],
        });
        try writer.print("DOMAIN_MAX {d:.6} {d:.6} {d:.6}\n\n", .{
            lut.domain_max[0],
            lut.domain_max[1],
            lut.domain_max[2],
        });

        // Data
        for (0..lut.size) |i| {
            try writer.print("{d:.6} {d:.6} {d:.6}\n", .{
                lut.red[i],
                lut.green[i],
                lut.blue[i],
            });
        }

        return aw.toOwnedSlice();
    }
};

// ============================================================================
// Tests
// ============================================================================

test "Parse .cube 3D LUT" {
    const testing = std.testing;

    const cube_data =
        \\TITLE "Test LUT"
        \\LUT_3D_SIZE 2
        \\DOMAIN_MIN 0.0 0.0 0.0
        \\DOMAIN_MAX 1.0 1.0 1.0
        \\
        \\0.0 0.0 0.0
        \\1.0 0.0 0.0
        \\0.0 1.0 0.0
        \\1.0 1.0 0.0
        \\0.0 0.0 1.0
        \\1.0 0.0 1.0
        \\0.0 1.0 1.0
        \\1.0 1.0 1.0
    ;

    const result = try parseCube(cube_data, testing.allocator);
    defer switch (result) {
        .lut_3d => |*l| @constCast(l).deinit(),
        .lut_1d => |*l| @constCast(l).deinit(),
    };

    try testing.expect(result == .lut_3d);
    const lut = result.lut_3d;
    try testing.expectEqual(@as(u32, 2), lut.size);
    try testing.expect(std.mem.eql(u8, lut.getTitle(), "Test LUT"));
}

test "3D LUT trilinear interpolation" {
    const testing = std.testing;

    // Create identity LUT
    var lut = try LutGenerator.createIdentity3D(17, testing.allocator);
    defer lut.deinit();

    // Identity should return same values
    const result = lut.apply(0.5, 0.25, 0.75);
    try testing.expectApproxEqAbs(@as(f32, 0.5), result.r, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.25), result.g, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.75), result.b, 0.01);
}

test "1D LUT interpolation" {
    const testing = std.testing;

    var lut = try LutGenerator.createIdentity1D(256, testing.allocator);
    defer lut.deinit();

    const result = lut.apply(0.5, 0.25, 0.75);
    try testing.expectApproxEqAbs(@as(f32, 0.5), result.r, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.25), result.g, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.75), result.b, 0.01);
}

test "Gamma LUT" {
    const testing = std.testing;

    var lut = try LutGenerator.createGamma1D(256, 2.2, testing.allocator);
    defer lut.deinit();

    // Mid-gray (0.5) with gamma 2.2 inverse should give ~0.73
    const result = lut.apply(0.5, 0.5, 0.5);
    try testing.expectApproxEqAbs(@as(f32, 0.73), result.r, 0.01);
}

test "LUT to buffer application" {
    const testing = std.testing;

    var lut = try LutGenerator.createIdentity3D(17, testing.allocator);
    defer lut.deinit();

    var buffer = [_]f32{ 0.25, 0.5, 0.75, 0.1, 0.2, 0.3 };
    LutProcessor.apply3D(&lut, &buffer, 2, 1, false);

    try testing.expectApproxEqAbs(@as(f32, 0.25), buffer[0], 0.02);
    try testing.expectApproxEqAbs(@as(f32, 0.5), buffer[1], 0.02);
    try testing.expectApproxEqAbs(@as(f32, 0.75), buffer[2], 0.02);
}

test "LutWriter writes valid 3D and 1D .cube files" {
    const testing = std.testing;

    var lut3d = try LutGenerator.createIdentity3D(2, testing.allocator);
    defer lut3d.deinit();
    const title3d = "Identity3D";
    @memcpy(lut3d.title[0..title3d.len], title3d);
    lut3d.title_len = title3d.len;

    const cube3d = try LutWriter.writeCube3D(&lut3d, testing.allocator);
    defer testing.allocator.free(cube3d);

    const parsed3d = try parseCube(cube3d, testing.allocator);
    defer switch (parsed3d) {
        .lut_3d => |*l| @constCast(l).deinit(),
        .lut_1d => |*l| @constCast(l).deinit(),
    };
    try testing.expect(parsed3d == .lut_3d);
    try testing.expectEqual(@as(u32, 2), parsed3d.lut_3d.size);
    try testing.expectEqualStrings("Identity3D", parsed3d.lut_3d.getTitle());

    var lut1d = try LutGenerator.createIdentity1D(4, testing.allocator);
    defer lut1d.deinit();
    const cube1d = try LutWriter.writeCube1D(&lut1d, testing.allocator);
    defer testing.allocator.free(cube1d);

    const parsed1d = try parseCube(cube1d, testing.allocator);
    defer switch (parsed1d) {
        .lut_3d => |*l| @constCast(l).deinit(),
        .lut_1d => |*l| @constCast(l).deinit(),
    };
    try testing.expect(parsed1d == .lut_1d);
    try testing.expectEqual(@as(u32, 4), parsed1d.lut_1d.size);
}

test "LUT parsers reject oversized dimensions and handle NaN/degenerate domains" {
    const testing = std.testing;

    try testing.expectError(error.InvalidLutSize, parseCube("LUT_3D_SIZE 4000\n", testing.allocator));
    try testing.expectError(error.InvalidLutSize, parseCube("LUT_1D_SIZE 100000\n", testing.allocator));
    try testing.expectError(error.InvalidLutSize, parseCsp("CSPLUTV100\n3D\n9999\n", testing.allocator));
    try testing.expectError(error.IncompleteLut, parseCsp("CSPLUTV100\n3D\n2\n0.0 0.0 0.0\n", testing.allocator));
    try testing.expectError(error.InvalidLutSize, parse3dl("0 1023\n0 1023\n0 0 0 0\n", testing.allocator));

    var lut3d = try LutGenerator.createIdentity3D(2, testing.allocator);
    defer lut3d.deinit();
    lut3d.domain_max = lut3d.domain_min; // Zero span
    const r = lut3d.apply(std.math.nan(f32), std.math.inf(f32), -std.math.inf(f32));
    try testing.expect(std.math.isFinite(r.r));
    const rt = lut3d.applyTetrahedral(std.math.nan(f32), 0.5, 0.5);
    try testing.expect(std.math.isFinite(rt.r));
}

test "3D LUT tetrahedral interpolation preserves constant and identity across all 6 tetrahedra" {
    const testing = std.testing;
    var lut = try LutGenerator.createIdentity3D(17, testing.allocator);
    defer lut.deinit();

    // Test interior points covering all 6 barycentric orderings of (rf, gf, bf)
    const probes = [_][3]f32{
        .{ 0.72, 0.45, 0.18 }, // r > g > b
        .{ 0.72, 0.18, 0.45 }, // r > b > g
        .{ 0.45, 0.18, 0.72 }, // b > r > g
        .{ 0.18, 0.45, 0.72 }, // b > g > r
        .{ 0.18, 0.72, 0.45 }, // g > b > r
        .{ 0.45, 0.72, 0.18 }, // g > r > b
    };
    for (probes) |p| {
        const res = lut.applyTetrahedral(p[0], p[1], p[2]);
        try testing.expectApproxEqAbs(p[0], res.r, 0.002);
        try testing.expectApproxEqAbs(p[1], res.g, 0.002);
        try testing.expectApproxEqAbs(p[2], res.b, 0.002);
    }

    // Verify RGBA u8 tetrahedral grading preserves alpha and identity colors
    var rgba = [_]u8{ 50, 120, 210, 199, 230, 80, 40, 123 };
    LutProcessor.apply3D_rgba_u8(&lut, &rgba, 2, 1, true);
    try testing.expect(@abs(@as(i32, rgba[0]) - 50) <= 1);
    try testing.expect(@abs(@as(i32, rgba[1]) - 120) <= 1);
    try testing.expect(@abs(@as(i32, rgba[2]) - 210) <= 1);
    try testing.expectEqual(@as(u8, 199), rgba[3]);
    try testing.expectEqual(@as(u8, 123), rgba[7]);
}
