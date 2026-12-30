// Pure-Zig SIMD HDR-to-SDR Tone Mapping Engine
//
// Supports SMPTE ST 2084 (PQ) and ARIB STD-B67 / ITU-R BT.2100 (HLG) input
// transfers, BT.2020 and DCI-P3 D65 wide color gamut conversion to BT.709/sRGB,
// five tone-mapping operators (ITU-R BT.2390 EETF, ACES Filmic, Hable
// Uncharted 2, Extended Reinhard, and Mobius), 4-wide SIMD processing, and
// RGBA8, RGB24, RGBA16, RGB16, and 10-bit YUV (yuv420p10le/422p10le/444p10le)
// VideoFrame pipelines.

const std = @import("std");
const Allocator = std.mem.Allocator;
const types = @import("../core/types.zig");
const frame_mod = @import("../core/frame.zig");
const err = @import("../core/error.zig");

const VideoError = err.VideoError;
const VideoFrame = frame_mod.VideoFrame;
const PixelFormat = types.PixelFormat;

const Vec4f = @Vector(4, f32);

// ============================================================================
// Configuration Enums and Structs
// ============================================================================

/// HDR electro-optical input transfer function.
pub const HdrTransfer = enum(u8) {
    /// SMPTE ST 2084 Perceptual Quantizer (HDR10 / HDR10+ / Dolby Vision).
    pq = 0,
    /// ARIB STD-B67 / ITU-R BT.2100 Hybrid Log-Gamma.
    hlg = 1,
    /// Scene/display linear normalized to [0, source_peak_nits].
    linear = 2,
};

/// SDR output opto-electronic transfer function.
pub const SdrTransfer = enum(u8) {
    /// IEC 61966-2-1 sRGB.
    srgb = 0,
    /// ITU-R BT.709 camera OETF.
    bt709 = 1,
    /// Pure power-law gamma 2.2.
    gamma22 = 2,
};

/// Source color primaries gamut.
pub const ColorGamut = enum(u8) {
    /// ITU-R BT.2020 / BT.2100 wide gamut.
    bt2020 = 0,
    /// Display P3 / DCI-P3 with D65 white point.
    dci_p3 = 1,
    /// ITU-R BT.709 / sRGB standard gamut.
    bt709 = 2,
};

/// Tone-mapping operator (TMO).
pub const ToneMapOperator = enum(u8) {
    /// ITU-R BT.2390-11 Hermite spline EETF in PQ perceptual space.
    bt2390 = 0,
    /// Narkowicz ACES Filmic curve normalized to source peak.
    aces = 1,
    /// John Hable (Uncharted 2) filmic curve normalized to source peak.
    hable = 2,
    /// Extended Reinhard with configurable white point.
    reinhard = 3,
    /// Linear below transition knee, smooth rational Mobius rolloff above.
    mobius = 4,
};

pub const ToneMapConfig = struct {
    transfer: HdrTransfer = .pq,
    sdr_transfer: SdrTransfer = .srgb,
    source_gamut: ColorGamut = .bt2020,
    operator: ToneMapOperator = .bt2390,
    /// Mastering display peak luminance in cd/m^2 (nits). Clamped to [100, 10000].
    source_peak_nits: f32 = 1000.0,
    /// Target SDR display peak luminance in cd/m^2 (nits). Clamped to [10, 1000].
    target_peak_nits: f32 = 100.0,
    /// Strength of luminance-preserving out-of-gamut desaturation [0, 1].
    desaturate: f32 = 0.75,
    /// Mobius linear knee threshold in [0.05, 0.95].
    mobius_transition: f32 = 0.3,

    pub fn sanitized(self: ToneMapConfig) ToneMapConfig {
        var cfg = self;
        cfg.source_peak_nits = if (std.math.isFinite(cfg.source_peak_nits))
            std.math.clamp(cfg.source_peak_nits, 100.0, 10000.0)
        else
            1000.0;
        cfg.target_peak_nits = if (std.math.isFinite(cfg.target_peak_nits))
            std.math.clamp(cfg.target_peak_nits, 10.0, 1000.0)
        else
            100.0;
        cfg.desaturate = if (std.math.isFinite(cfg.desaturate))
            std.math.clamp(cfg.desaturate, 0.0, 1.0)
        else
            0.75;
        cfg.mobius_transition = if (std.math.isFinite(cfg.mobius_transition))
            std.math.clamp(cfg.mobius_transition, 0.05, 0.95)
        else
            0.3;
        return cfg;
    }
};

// ============================================================================
// Exact Transfer Functions (PQ, HLG, sRGB, BT.709, Gamma 2.2)
// ============================================================================

const PQ_M1: f64 = 2610.0 / 16384.0; // 0.1593017578125
const PQ_M2: f64 = (2523.0 / 4096.0) * 128.0; // 78.84375
const PQ_C1: f64 = 3424.0 / 4096.0; // 0.8359375
const PQ_C2: f64 = (2413.0 / 4096.0) * 32.0; // 18.8515625
const PQ_C3: f64 = (2392.0 / 4096.0) * 32.0; // 18.6875

const HLG_A: f64 = 0.17883277;
const HLG_B: f64 = 1.0 - 4.0 * HLG_A; // 0.28466892
const HLG_C: f64 = 0.55991073; // 0.5 - a * ln(4a)

/// SMPTE ST 2084 (PQ) EOTF: non-linear signal [0, 1] -> absolute luminance [0, 10000] cd/m^2.
pub fn pqToLinearNits(v: f32) f32 {
    if (!std.math.isFinite(v) or v <= 0.0) return 0.0;
    const x: f64 = std.math.clamp(@as(f64, v), 0.0, 1.0);
    const p = std.math.pow(f64, x, 1.0 / PQ_M2);
    const num = @max(p - PQ_C1, 0.0);
    const den = @max(PQ_C2 - PQ_C3 * p, 1e-12);
    return @floatCast(std.math.pow(f64, num / den, 1.0 / PQ_M1) * 10000.0);
}

/// SMPTE ST 2084 (PQ) inverse EOTF: absolute luminance [0, 10000] cd/m^2 -> non-linear [0, 1].
pub fn linearNitsToPq(nits: f32) f32 {
    if (!std.math.isFinite(nits) or nits <= 0.0) return 0.0;
    const y: f64 = std.math.clamp(@as(f64, nits) / 10000.0, 0.0, 1.0);
    const ym = std.math.pow(f64, y, PQ_M1);
    return @floatCast(std.math.pow(f64, (PQ_C1 + PQ_C2 * ym) / (1.0 + PQ_C3 * ym), PQ_M2));
}

/// ARIB STD-B67 / BT.2100 HLG inverse OETF: non-linear [0, 1] -> scene linear [0, 1].
pub fn hlgOetfInv(v: f32) f32 {
    if (!std.math.isFinite(v) or v <= 0.0) return 0.0;
    const x: f64 = std.math.clamp(@as(f64, v), 0.0, 1.0);
    if (x <= 0.5) {
        return @floatCast((x * x) / 3.0);
    }
    return @floatCast((@exp((x - HLG_C) / HLG_A) + HLG_B) / 12.0);
}

/// ARIB STD-B67 / BT.2100 HLG forward OETF: scene linear [0, 1] -> non-linear [0, 1].
pub fn linearToHlgOetf(v: f32) f32 {
    if (!std.math.isFinite(v) or v <= 0.0) return 0.0;
    const x: f64 = std.math.clamp(@as(f64, v), 0.0, 1.0);
    if (x <= 1.0 / 12.0) {
        return @floatCast(@sqrt(3.0 * x));
    }
    return @floatCast(HLG_A * @log(12.0 * x - HLG_B) + HLG_C);
}

/// ITU-R BT.2100 HLG nominal system gamma for a display peak luminance L_W (cd/m^2).
pub fn hlgSystemGamma(peak_nits: f32) f32 {
    const lw: f64 = std.math.clamp(@as(f64, if (std.math.isFinite(peak_nits)) peak_nits else 1000.0), 100.0, 10000.0);
    const gamma = 1.2 + 0.42 * std.math.log10(lw / 1000.0);
    return @floatCast(std.math.clamp(gamma, 1.0, 2.0));
}

/// IEC 61966-2-1 sRGB OETF: linear [0, 1] -> sRGB [0, 1].
pub fn linearToSrgb(v: f32) f32 {
    if (!std.math.isFinite(v) or v <= 0.0) return 0.0;
    if (v >= 1.0) return 1.0;
    if (v <= 0.0031308) return v * 12.92;
    return 1.055 * std.math.pow(f32, v, 1.0 / 2.4) - 0.055;
}

/// IEC 61966-2-1 sRGB EOTF: sRGB [0, 1] -> linear [0, 1].
pub fn srgbToLinear(v: f32) f32 {
    if (!std.math.isFinite(v) or v <= 0.0) return 0.0;
    if (v >= 1.0) return 1.0;
    if (v <= 0.04045) return v / 12.92;
    return std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

/// ITU-R BT.709 OETF: linear [0, 1] -> BT.709 [0, 1].
pub fn linearToBt709(v: f32) f32 {
    if (!std.math.isFinite(v) or v <= 0.0) return 0.0;
    if (v >= 1.0) return 1.0;
    if (v < 0.018) return 4.5 * v;
    return 1.099 * std.math.pow(f32, v, 0.45) - 0.099;
}

/// Pure power-law gamma 2.2 OETF.
pub fn linearToGamma22(v: f32) f32 {
    if (!std.math.isFinite(v) or v <= 0.0) return 0.0;
    if (v >= 1.0) return 1.0;
    return std.math.pow(f32, v, 1.0 / 2.2);
}

// ============================================================================
// CIE 1931 D65 Wide Color Gamut 3x3 Matrices
// ============================================================================

pub const Matrix3x3 = [3][3]f32;

/// Linear ITU-R BT.2020 (D65) -> Linear ITU-R BT.709 / sRGB (D65).
pub const BT2020_TO_BT709: Matrix3x3 = .{
    .{ 1.6604910, -0.5876411, -0.0728499 },
    .{ -0.1245505, 1.1328999, -0.0083494 },
    .{ -0.0181508, -0.1005789, 1.1187297 },
};

/// Linear Display P3 / DCI-P3 (D65) -> Linear ITU-R BT.709 / sRGB (D65).
pub const DCI_P3_TO_BT709: Matrix3x3 = .{
    .{ 1.2249402, -0.2249402, 0.0000000 },
    .{ -0.0420570, 1.0420570, 0.0000000 },
    .{ -0.0196376, -0.0786361, 1.0982737 },
};

/// Linear ITU-R BT.709 / sRGB (D65) -> Linear ITU-R BT.2020 (D65).
pub const BT709_TO_BT2020: Matrix3x3 = .{
    .{ 0.6274039, 0.3292830, 0.0433131 },
    .{ 0.0690973, 0.9195404, 0.0113623 },
    .{ 0.0163914, 0.0880133, 0.8955953 },
};

pub const IDENTITY_3X3: Matrix3x3 = .{
    .{ 1.0, 0.0, 0.0 },
    .{ 0.0, 1.0, 0.0 },
    .{ 0.0, 0.0, 1.0 },
};

pub fn gamutToBt709Matrix(gamut: ColorGamut) Matrix3x3 {
    return switch (gamut) {
        .bt2020 => BT2020_TO_BT709,
        .dci_p3 => DCI_P3_TO_BT709,
        .bt709 => IDENTITY_3X3,
    };
}

// ============================================================================
// Exact Scalar Tone-Mapping Curves
// ============================================================================

inline fn hableRaw(x: f32) f32 {
    const a: f32 = 0.15;
    const b: f32 = 0.50;
    const c: f32 = 0.10;
    const d: f32 = 0.20;
    const e: f32 = 0.02;
    const f: f32 = 0.30;
    return ((x * (a * x + c * b) + d * e) / (x * (a * x + b) + d * f)) - (e / f);
}

inline fn acesRaw(x: f32) f32 {
    return (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14);
}

/// Evaluate the exact scalar tone-mapping curve for target-normalized linear signal `l`
/// (where `l = 1.0` equals `target_peak_nits` and `l = source_peak_nits / target_peak_nits`
/// maps to `1.0`).
pub fn toneMapCurveScalar(l: f32, raw_cfg: ToneMapConfig) f32 {
    if (!std.math.isFinite(l) or l <= 0.0) return 0.0;
    const cfg = raw_cfg.sanitized();
    const peak = cfg.source_peak_nits / cfg.target_peak_nits;
    if (peak <= 1.0) return std.math.clamp(l, 0.0, 1.0);

    return switch (cfg.operator) {
        .reinhard => blk: {
            const inv_p2 = 1.0 / (peak * peak);
            break :blk std.math.clamp((l * (1.0 + l * inv_p2)) / (1.0 + l), 0.0, 1.0);
        },
        .hable => blk: {
            const white = @max(hableRaw(peak), 1e-6);
            break :blk std.math.clamp(hableRaw(l) / white, 0.0, 1.0);
        },
        .aces => blk: {
            const white = @max(acesRaw(peak), 1e-6);
            break :blk std.math.clamp(acesRaw(l) / white, 0.0, 1.0);
        },
        .mobius => blk: {
            const j = cfg.mobius_transition;
            if (l <= j) break :blk l;
            const denom_a = j * j - 2.0 * j + peak;
            const a = -(j * j * (peak - 1.0)) / @max(denom_a, 1e-6);
            const b = (j * j - 2.0 * j * peak + peak) / @max(peak - 1.0, 1e-6);
            const gain = (b * b + 2.0 * b * j + j * j) / @max(b - a, 1e-6);
            break :blk std.math.clamp(gain * (l + a) / @max(l + b, 1e-6), 0.0, 1.0);
        },
        .bt2390 => blk: {
            const e_max = @max(linearNitsToPq(cfg.source_peak_nits), 1e-6);
            const max_lum = std.math.clamp(linearNitsToPq(cfg.target_peak_nits) / e_max, 0.0, 1.0);
            if (max_lum >= 1.0) break :blk std.math.clamp(l, 0.0, 1.0);
            const ks = std.math.clamp(1.5 * max_lum - 0.5, 0.0, max_lum);
            const e1 = std.math.clamp(linearNitsToPq(l * cfg.target_peak_nits) / e_max, 0.0, 1.0);
            const e2 = if (e1 < ks)
                e1
            else inner: {
                const span = @max(1.0 - ks, 1e-6);
                const t = std.math.clamp((e1 - ks) / span, 0.0, 1.0);
                const t2 = t * t;
                const t3 = t2 * t;
                break :inner (2.0 * t3 - 3.0 * t2 + 1.0) * ks +
                    (t3 - 2.0 * t2 + t) * span +
                    (-2.0 * t3 + 3.0 * t2) * max_lum;
            };
            break :blk std.math.clamp(pqToLinearNits(e2 * e_max) / cfg.target_peak_nits, 0.0, 1.0);
        },
    };
}

// ============================================================================
// High-Performance SIMD + LUT ToneMapper
// ============================================================================

const EOTF_LUT_SIZE: usize = 1024;
const TMO_LUT_SIZE: usize = 1024;
const OETF_LUT_SIZE: usize = 4096;

pub const ToneMapper = struct {
    config: ToneMapConfig,
    matrix: Matrix3x3,
    peak_ratio: f32,
    hlg_gamma_minus_1: f32,
    hlg_peak_ratio: f32,
    hable_inv_white: f32,
    aces_inv_white: f32,
    reinhard_inv_p2: f32,
    mobius_j: f32,
    mobius_a: f32,
    mobius_b: f32,
    mobius_gain: f32,

    // Fast L1-resident LUTs (~13.5 KiB total, zero heap allocations).
    eotf_u8: [256]f32,
    eotf_lut: [EOTF_LUT_SIZE + 1]f32,
    bt2390_lut: [TMO_LUT_SIZE + 1]f32,
    oetf_u8: [OETF_LUT_SIZE + 1]u8,

    const Self = @This();

    pub fn init(raw_config: ToneMapConfig) Self {
        const cfg = raw_config.sanitized();
        const peak = cfg.source_peak_nits / cfg.target_peak_nits;
        const j = cfg.mobius_transition;
        const denom_a = @max(j * j - 2.0 * j + peak, 1e-6);
        const mob_a = if (peak > 1.0) -(j * j * (peak - 1.0)) / denom_a else 0.0;
        const mob_b = if (peak > 1.0) (j * j - 2.0 * j * peak + peak) / @max(peak - 1.0, 1e-6) else 1.0;
        const mob_gain = if (peak > 1.0) (mob_b * mob_b + 2.0 * mob_b * j + j * j) / @max(mob_b - mob_a, 1e-6) else 1.0;

        var self = Self{
            .config = cfg,
            .matrix = gamutToBt709Matrix(cfg.source_gamut),
            .peak_ratio = peak,
            .hlg_gamma_minus_1 = hlgSystemGamma(cfg.source_peak_nits) - 1.0,
            .hlg_peak_ratio = cfg.source_peak_nits / cfg.target_peak_nits,
            .hable_inv_white = 1.0 / @max(hableRaw(peak), 1e-6),
            .aces_inv_white = 1.0 / @max(acesRaw(peak), 1e-6),
            .reinhard_inv_p2 = 1.0 / @max(peak * peak, 1e-6),
            .mobius_j = j,
            .mobius_a = mob_a,
            .mobius_b = mob_b,
            .mobius_gain = mob_gain,
            .eotf_u8 = undefined,
            .eotf_lut = undefined,
            .bt2390_lut = undefined,
            .oetf_u8 = undefined,
        };

        // Precompute u8 and 1024-entry piecewise-linear EOTF LUTs.
        for (0..256) |i| {
            const x = @as(f32, @floatFromInt(i)) / 255.0;
            self.eotf_u8[i] = self.evalInputTransfer(x);
        }
        for (0..EOTF_LUT_SIZE + 1) |i| {
            const x = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(EOTF_LUT_SIZE));
            self.eotf_lut[i] = self.evalInputTransfer(x);
        }

        // Precompute BT.2390 LUT indexed by warped coordinate u = L / (L + 1),
        // concentrating half the table resolution in SDR shadows/midtones [0, 1]
        // and half across HDR highlights [1, inf).
        var bt_cfg = cfg;
        bt_cfg.operator = .bt2390;
        for (0..TMO_LUT_SIZE) |i| {
            const u = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(TMO_LUT_SIZE));
            const l = u / @max(1.0 - u, 1e-6);
            self.bt2390_lut[i] = toneMapCurveScalar(l, bt_cfg);
        }
        self.bt2390_lut[TMO_LUT_SIZE] = 1.0;

        // Precompute 4096-entry linear [0, 1] -> SDR u8 OETF LUT.
        for (0..OETF_LUT_SIZE + 1) |i| {
            const x = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(OETF_LUT_SIZE));
            const encoded = switch (cfg.sdr_transfer) {
                .srgb => linearToSrgb(x),
                .bt709 => linearToBt709(x),
                .gamma22 => linearToGamma22(x),
            };
            self.oetf_u8[i] = @intFromFloat(@round(std.math.clamp(encoded * 255.0, 0.0, 255.0)));
        }

        return self;
    }

    fn evalInputTransfer(self: *const Self, x: f32) f32 {
        return switch (self.config.transfer) {
            .pq => pqToLinearNits(x) / self.config.target_peak_nits,
            .hlg => hlgOetfInv(x),
            .linear => std.math.clamp(x, 0.0, 1.0) * (self.config.source_peak_nits / self.config.target_peak_nits),
        };
    }

    inline fn lookupEotfUnit(self: *const Self, x_in: f32) f32 {
        const x = std.math.clamp(x_in, 0.0, 1.0);
        const scaled = x * @as(f32, @floatFromInt(EOTF_LUT_SIZE));
        const idx: usize = @min(@as(usize, @intFromFloat(scaled)), EOTF_LUT_SIZE - 1);
        const frac = scaled - @as(f32, @floatFromInt(idx));
        return self.eotf_lut[idx] + frac * (self.eotf_lut[idx + 1] - self.eotf_lut[idx]);
    }

    inline fn lookupEotfU16(self: *const Self, sample: u16) f32 {
        const x = @as(f32, @floatFromInt(sample)) * (1.0 / 65535.0);
        return self.lookupEotfUnit(x);
    }

    inline fn lookupBt2390(self: *const Self, l: f32) f32 {
        if (!std.math.isFinite(l)) return if (l > 0.0) 1.0 else 0.0;
        if (l <= 0.0) return 0.0;
        const u = l / (l + 1.0);
        const scaled = u * @as(f32, @floatFromInt(TMO_LUT_SIZE));
        const idx: usize = @min(@as(usize, @intFromFloat(scaled)), TMO_LUT_SIZE - 1);
        const frac = scaled - @as(f32, @floatFromInt(idx));
        return self.bt2390_lut[idx] + frac * (self.bt2390_lut[idx + 1] - self.bt2390_lut[idx]);
    }

    inline fn encodeOetfU8(self: *const Self, linear: f32) u8 {
        if (!(linear > 0.0)) return 0;
        if (linear >= 1.0) return 255;
        const idx: usize = @intFromFloat(linear * @as(f32, @floatFromInt(OETF_LUT_SIZE)) + 0.5);
        return self.oetf_u8[@min(idx, OETF_LUT_SIZE)];
    }

    /// Apply HLG OOTF (scene-referred linear -> target-normalized display linear).
    inline fn applyHlgOotfScalar(self: *const Self, r: *f32, g: *f32, b: *f32) void {
        const ys = 0.2627 * r.* + 0.6780 * g.* + 0.0593 * b.*;
        if (ys <= 0.0) {
            r.* = 0.0;
            g.* = 0.0;
            b.* = 0.0;
            return;
        }
        const gain = self.hlg_peak_ratio * std.math.pow(f32, ys, self.hlg_gamma_minus_1);
        r.* *= gain;
        g.* *= gain;
        b.* *= gain;
    }

    inline fn evalTmoFastScalar(self: *const Self, l: f32) f32 {
        if (l <= 0.0) return 0.0;
        if (self.peak_ratio <= 1.0) return @min(l, 1.0);
        return switch (self.config.operator) {
            .reinhard => @min((l * (1.0 + l * self.reinhard_inv_p2)) / (1.0 + l), 1.0),
            .hable => @min(@max(hableRaw(l) * self.hable_inv_white, 0.0), 1.0),
            .aces => @min(@max(acesRaw(l) * self.aces_inv_white, 0.0), 1.0),
            .mobius => if (l <= self.mobius_j)
                l
            else
                @min(self.mobius_gain * (l + self.mobius_a) / @max(l + self.mobius_b, 1e-6), 1.0),
            .bt2390 => self.lookupBt2390(l),
        };
    }

    inline fn evalTmoVec4(self: *const Self, l: Vec4f) Vec4f {
        const zero: Vec4f = @splat(0.0);
        const one: Vec4f = @splat(1.0);
        const lc = @max(l, zero);
        if (self.peak_ratio <= 1.0) return @min(lc, one);

        return switch (self.config.operator) {
            .reinhard => blk: {
                const inv_p2: Vec4f = @splat(self.reinhard_inv_p2);
                const num = lc * (one + lc * inv_p2);
                break :blk @min(num / (one + lc), one);
            },
            .hable => blk: {
                const va: Vec4f = @splat(0.15);
                const vb: Vec4f = @splat(0.50);
                const vcb: Vec4f = @splat(0.05);
                const vde: Vec4f = @splat(0.004);
                const vdf: Vec4f = @splat(0.06);
                const vef: Vec4f = @splat(0.02 / 0.30);
                const inv_w: Vec4f = @splat(self.hable_inv_white);
                const h = ((lc * (va * lc + vcb) + vde) / (lc * (va * lc + vb) + vdf)) - vef;
                break :blk @min(@max(h * inv_w, zero), one);
            },
            .aces => blk: {
                const c1: Vec4f = @splat(2.51);
                const c2: Vec4f = @splat(0.03);
                const c3: Vec4f = @splat(2.43);
                const c4: Vec4f = @splat(0.59);
                const c5: Vec4f = @splat(0.14);
                const inv_w: Vec4f = @splat(self.aces_inv_white);
                const a = (lc * (c1 * lc + c2)) / (lc * (c3 * lc + c4) + c5);
                break :blk @min(@max(a * inv_w, zero), one);
            },
            .mobius => blk: {
                var out: [4]f32 = undefined;
                const arr: [4]f32 = lc;
                inline for (0..4) |k| {
                    out[k] = self.evalTmoFastScalar(arr[k]);
                }
                break :blk out;
            },
            .bt2390 => blk: {
                var out: [4]f32 = undefined;
                const arr: [4]f32 = lc;
                inline for (0..4) |k| {
                    out[k] = self.lookupBt2390(arr[k]);
                }
                break :blk out;
            },
        };
    }

    /// Tone-map one RGB pixel from target-normalized linear source gamut -> SDR linear BT.709 [0, 1].
    pub inline fn toneMapLinearRgbScalar(self: *const Self, r_in: f32, g_in: f32, b_in: f32) [3]f32 {
        var r = r_in;
        var g = g_in;
        var b = b_in;

        if (self.config.transfer == .hlg) {
            self.applyHlgOotfScalar(&r, &g, &b);
        }

        // Convert wide color gamut -> linear BT.709.
        const m = self.matrix;
        var r7 = m[0][0] * r + m[0][1] * g + m[0][2] * b;
        var g7 = m[1][0] * r + m[1][1] * g + m[1][2] * b;
        var b7 = m[2][0] * r + m[2][1] * g + m[2][2] * b;

        // Luminance-preserving soft gamut clamping for out-of-gamut negative channels.
        const y7 = @max(0.2126 * r7 + 0.7152 * g7 + 0.0722 * b7, 0.0);
        const min_c = @min(r7, @min(g7, b7));
        if (min_c < 0.0 and y7 > 1e-6) {
            const k = y7 / (y7 - min_c);
            const blend = 1.0 - (1.0 - k) * self.config.desaturate;
            r7 = y7 + (r7 - y7) * blend;
            g7 = y7 + (g7 - y7) * blend;
            b7 = y7 + (b7 - y7) * blend;
        }
        r7 = @max(r7, 0.0);
        g7 = @max(g7, 0.0);
        b7 = @max(b7, 0.0);

        // Hue-preserving maxRGB tone mapping with gentle highlight desaturation.
        const max_c = @max(r7, @max(g7, b7));
        if (max_c <= 1e-7) return .{ 0.0, 0.0, 0.0 };

        const mapped_max = self.evalTmoFastScalar(max_c);
        const scale = mapped_max / max_c;
        var ro = r7 * scale;
        var go = g7 * scale;
        var bo = b7 * scale;

        // Subtle highlight desaturation toward achromatic white for super-bright highlights.
        if (self.config.desaturate > 0.0 and max_c > 1.0) {
            const excess = (max_c - 1.0) / (max_c + 1.0);
            const desat = excess * self.config.desaturate * 0.5;
            ro = ro + (mapped_max - ro) * desat;
            go = go + (mapped_max - go) * desat;
            bo = bo + (mapped_max - bo) * desat;
        }

        return .{
            std.math.clamp(ro, 0.0, 1.0),
            std.math.clamp(go, 0.0, 1.0),
            std.math.clamp(bo, 0.0, 1.0),
        };
    }

    /// Tone-map 4 RGB pixels in parallel with `@Vector(4, f32)` SIMD.
    inline fn toneMapLinearRgbVec4(self: *const Self, r_in: Vec4f, g_in: Vec4f, b_in: Vec4f) [3]Vec4f {
        var r = r_in;
        var g = g_in;
        var b = b_in;

        if (self.config.transfer == .hlg) {
            var ra: [4]f32 = r;
            var ga: [4]f32 = g;
            var ba: [4]f32 = b;
            inline for (0..4) |k| {
                self.applyHlgOotfScalar(&ra[k], &ga[k], &ba[k]);
            }
            r = ra;
            g = ga;
            b = ba;
        }

        const m = self.matrix;
        const m00: Vec4f = @splat(m[0][0]);
        const m01: Vec4f = @splat(m[0][1]);
        const m02: Vec4f = @splat(m[0][2]);
        const m10: Vec4f = @splat(m[1][0]);
        const m11: Vec4f = @splat(m[1][1]);
        const m12: Vec4f = @splat(m[1][2]);
        const m20: Vec4f = @splat(m[2][0]);
        const m21: Vec4f = @splat(m[2][1]);
        const m22: Vec4f = @splat(m[2][2]);

        var r7 = m00 * r + m01 * g + m02 * b;
        var g7 = m10 * r + m11 * g + m12 * b;
        var b7 = m20 * r + m21 * g + m22 * b;

        const zero: Vec4f = @splat(0.0);
        const one: Vec4f = @splat(1.0);
        const eps: Vec4f = @splat(1e-7);

        // Branchless luminance-preserving gamut compression when any channel < 0.
        const luma_r: Vec4f = @splat(0.2126);
        const luma_g: Vec4f = @splat(0.7152);
        const luma_b: Vec4f = @splat(0.0722);
        const y7 = @max(luma_r * r7 + luma_g * g7 + luma_b * b7, zero);
        const min_c = @min(r7, @min(g7, b7));
        const neg_c = @min(min_c, zero); // <= 0, 0 if all channels are in-gamut
        const denom = @max(y7 - neg_c, eps);
        const k = y7 / denom; // 1.0 when neg_c == 0 (in-gamut)
        const desat_v: Vec4f = @splat(self.config.desaturate);
        const blend = one - (one - k) * desat_v;
        r7 = @max(y7 + (r7 - y7) * blend, zero);
        g7 = @max(g7 * blend + y7 * (one - blend), zero);
        b7 = @max(b7 * blend + y7 * (one - blend), zero);

        // Hue-preserving maxRGB tone mapping.
        const max_c = @max(r7, @max(g7, b7));
        const mapped_max = self.evalTmoVec4(max_c);
        const scale = mapped_max / @max(max_c, eps);
        var ro = r7 * scale;
        var go = g7 * scale;
        var bo = b7 * scale;

        // Subtle highlight desaturation when max_c > 1.0 (branchless).
        const half_desat: Vec4f = @splat(self.config.desaturate * 0.5);
        const excess = @max(max_c - one, zero) / (max_c + one);
        const desat = excess * half_desat;
        ro = ro + (mapped_max - ro) * desat;
        go = go + (mapped_max - go) * desat;
        bo = bo + (mapped_max - bo) * desat;

        return .{
            @min(@max(ro, zero), one),
            @min(@max(go, zero), one),
            @min(@max(bo, zero), one),
        };
    }

    /// Tone-map RGBA8 buffer (supports in-place `src.ptr == dst.ptr`). Alpha is preserved.
    pub fn toneMapRgba8(self: *const Self, src: []const u8, dst: []u8, width: u32, height: u32) !void {
        if (width == 0 or height == 0) return VideoError.InvalidDimensions;
        const pixels = std.math.mul(usize, width, height) catch return VideoError.InvalidDimensions;
        const needed = std.math.mul(usize, pixels, 4) catch return VideoError.InvalidDimensions;
        if (src.len < needed or dst.len < needed) return VideoError.BufferTooSmall;

        var i: usize = 0;
        while (i + 4 <= pixels) : (i += 4) {
            const base = i * 4;
            const r_in: Vec4f = .{
                self.eotf_u8[src[base + 0]],
                self.eotf_u8[src[base + 4]],
                self.eotf_u8[src[base + 8]],
                self.eotf_u8[src[base + 12]],
            };
            const g_in: Vec4f = .{
                self.eotf_u8[src[base + 1]],
                self.eotf_u8[src[base + 5]],
                self.eotf_u8[src[base + 9]],
                self.eotf_u8[src[base + 13]],
            };
            const b_in: Vec4f = .{
                self.eotf_u8[src[base + 2]],
                self.eotf_u8[src[base + 6]],
                self.eotf_u8[src[base + 10]],
                self.eotf_u8[src[base + 14]],
            };

            const res = self.toneMapLinearRgbVec4(r_in, g_in, b_in);
            const ra: [4]f32 = res[0];
            const ga: [4]f32 = res[1];
            const ba: [4]f32 = res[2];

            inline for (0..4) |k| {
                const off = base + k * 4;
                dst[off + 0] = self.encodeOetfU8(ra[k]);
                dst[off + 1] = self.encodeOetfU8(ga[k]);
                dst[off + 2] = self.encodeOetfU8(ba[k]);
                dst[off + 3] = src[off + 3];
            }
        }

        while (i < pixels) : (i += 1) {
            const off = i * 4;
            const res = self.toneMapLinearRgbScalar(
                self.eotf_u8[src[off + 0]],
                self.eotf_u8[src[off + 1]],
                self.eotf_u8[src[off + 2]],
            );
            dst[off + 0] = self.encodeOetfU8(res[0]);
            dst[off + 1] = self.encodeOetfU8(res[1]);
            dst[off + 2] = self.encodeOetfU8(res[2]);
            dst[off + 3] = src[off + 3];
        }
    }

    /// Tone-map RGB24 buffer (supports in-place `src.ptr == dst.ptr`).
    pub fn toneMapRgb24(self: *const Self, src: []const u8, dst: []u8, width: u32, height: u32) !void {
        if (width == 0 or height == 0) return VideoError.InvalidDimensions;
        const pixels = std.math.mul(usize, width, height) catch return VideoError.InvalidDimensions;
        const needed = std.math.mul(usize, pixels, 3) catch return VideoError.InvalidDimensions;
        if (src.len < needed or dst.len < needed) return VideoError.BufferTooSmall;

        var i: usize = 0;
        while (i + 4 <= pixels) : (i += 4) {
            const base = i * 3;
            const r_in: Vec4f = .{
                self.eotf_u8[src[base + 0]],
                self.eotf_u8[src[base + 3]],
                self.eotf_u8[src[base + 6]],
                self.eotf_u8[src[base + 9]],
            };
            const g_in: Vec4f = .{
                self.eotf_u8[src[base + 1]],
                self.eotf_u8[src[base + 4]],
                self.eotf_u8[src[base + 7]],
                self.eotf_u8[src[base + 10]],
            };
            const b_in: Vec4f = .{
                self.eotf_u8[src[base + 2]],
                self.eotf_u8[src[base + 5]],
                self.eotf_u8[src[base + 8]],
                self.eotf_u8[src[base + 11]],
            };

            const res = self.toneMapLinearRgbVec4(r_in, g_in, b_in);
            const ra: [4]f32 = res[0];
            const ga: [4]f32 = res[1];
            const ba: [4]f32 = res[2];

            inline for (0..4) |k| {
                const off = base + k * 3;
                dst[off + 0] = self.encodeOetfU8(ra[k]);
                dst[off + 1] = self.encodeOetfU8(ga[k]);
                dst[off + 2] = self.encodeOetfU8(ba[k]);
            }
        }

        while (i < pixels) : (i += 1) {
            const off = i * 3;
            const res = self.toneMapLinearRgbScalar(
                self.eotf_u8[src[off + 0]],
                self.eotf_u8[src[off + 1]],
                self.eotf_u8[src[off + 2]],
            );
            dst[off + 0] = self.encodeOetfU8(res[0]);
            dst[off + 1] = self.encodeOetfU8(res[1]);
            dst[off + 2] = self.encodeOetfU8(res[2]);
        }
    }

    /// Tone-map 16-bit HDR RGBA samples (`width * height * 4` u16) to SDR RGBA8 (`width * height * 4` u8).
    pub fn toneMapRgba16(self: *const Self, src: []const u16, dst_rgba8: []u8, width: u32, height: u32) !void {
        if (width == 0 or height == 0) return VideoError.InvalidDimensions;
        const pixels = std.math.mul(usize, width, height) catch return VideoError.InvalidDimensions;
        const needed = std.math.mul(usize, pixels, 4) catch return VideoError.InvalidDimensions;
        if (src.len < needed or dst_rgba8.len < needed) return VideoError.BufferTooSmall;

        var i: usize = 0;
        while (i + 4 <= pixels) : (i += 4) {
            const base = i * 4;
            const r_in: Vec4f = .{
                self.lookupEotfU16(src[base + 0]),
                self.lookupEotfU16(src[base + 4]),
                self.lookupEotfU16(src[base + 8]),
                self.lookupEotfU16(src[base + 12]),
            };
            const g_in: Vec4f = .{
                self.lookupEotfU16(src[base + 1]),
                self.lookupEotfU16(src[base + 5]),
                self.lookupEotfU16(src[base + 9]),
                self.lookupEotfU16(src[base + 13]),
            };
            const b_in: Vec4f = .{
                self.lookupEotfU16(src[base + 2]),
                self.lookupEotfU16(src[base + 6]),
                self.lookupEotfU16(src[base + 10]),
                self.lookupEotfU16(src[base + 14]),
            };

            const res = self.toneMapLinearRgbVec4(r_in, g_in, b_in);
            const ra: [4]f32 = res[0];
            const ga: [4]f32 = res[1];
            const ba: [4]f32 = res[2];

            inline for (0..4) |k| {
                const off = base + k * 4;
                dst_rgba8[off + 0] = self.encodeOetfU8(ra[k]);
                dst_rgba8[off + 1] = self.encodeOetfU8(ga[k]);
                dst_rgba8[off + 2] = self.encodeOetfU8(ba[k]);
                dst_rgba8[off + 3] = @intCast(src[off + 3] >> 8);
            }
        }

        while (i < pixels) : (i += 1) {
            const off = i * 4;
            const res = self.toneMapLinearRgbScalar(
                self.lookupEotfU16(src[off + 0]),
                self.lookupEotfU16(src[off + 1]),
                self.lookupEotfU16(src[off + 2]),
            );
            dst_rgba8[off + 0] = self.encodeOetfU8(res[0]);
            dst_rgba8[off + 1] = self.encodeOetfU8(res[1]);
            dst_rgba8[off + 2] = self.encodeOetfU8(res[2]);
            dst_rgba8[off + 3] = @intCast(src[off + 3] >> 8);
        }
    }

    /// Tone-map 16-bit HDR RGB samples (`width * height * 3` u16) to SDR RGB24 (`width * height * 3` u8).
    pub fn toneMapRgb16(self: *const Self, src: []const u16, dst_rgb24: []u8, width: u32, height: u32) !void {
        if (width == 0 or height == 0) return VideoError.InvalidDimensions;
        const pixels = std.math.mul(usize, width, height) catch return VideoError.InvalidDimensions;
        const needed = std.math.mul(usize, pixels, 3) catch return VideoError.InvalidDimensions;
        if (src.len < needed or dst_rgb24.len < needed) return VideoError.BufferTooSmall;

        var i: usize = 0;
        while (i + 4 <= pixels) : (i += 4) {
            const base = i * 3;
            const r_in: Vec4f = .{
                self.lookupEotfU16(src[base + 0]),
                self.lookupEotfU16(src[base + 3]),
                self.lookupEotfU16(src[base + 6]),
                self.lookupEotfU16(src[base + 9]),
            };
            const g_in: Vec4f = .{
                self.lookupEotfU16(src[base + 1]),
                self.lookupEotfU16(src[base + 4]),
                self.lookupEotfU16(src[base + 7]),
                self.lookupEotfU16(src[base + 10]),
            };
            const b_in: Vec4f = .{
                self.lookupEotfU16(src[base + 2]),
                self.lookupEotfU16(src[base + 5]),
                self.lookupEotfU16(src[base + 8]),
                self.lookupEotfU16(src[base + 11]),
            };

            const res = self.toneMapLinearRgbVec4(r_in, g_in, b_in);
            const ra: [4]f32 = res[0];
            const ga: [4]f32 = res[1];
            const ba: [4]f32 = res[2];

            inline for (0..4) |k| {
                const off = base + k * 3;
                dst_rgb24[off + 0] = self.encodeOetfU8(ra[k]);
                dst_rgb24[off + 1] = self.encodeOetfU8(ga[k]);
                dst_rgb24[off + 2] = self.encodeOetfU8(ba[k]);
            }
        }

        while (i < pixels) : (i += 1) {
            const off = i * 3;
            const res = self.toneMapLinearRgbScalar(
                self.lookupEotfU16(src[off + 0]),
                self.lookupEotfU16(src[off + 1]),
                self.lookupEotfU16(src[off + 2]),
            );
            dst_rgb24[off + 0] = self.encodeOetfU8(res[0]);
            dst_rgb24[off + 1] = self.encodeOetfU8(res[1]);
            dst_rgb24[off + 2] = self.encodeOetfU8(res[2]);
        }
    }

    /// Tone-map an HDR VideoFrame to an SDR VideoFrame (RGB24 for opaque 8/16-bit RGB,
    /// RGBA32 for alpha RGB and 10-bit YUV formats).
    pub fn toneMapFrame(self: *const Self, allocator: Allocator, input: *const VideoFrame) !VideoFrame {
        if (input.width == 0 or input.height == 0) return VideoError.InvalidDimensions;

        const out_fmt: PixelFormat = switch (input.format) {
            .rgb24, .bgr24, .rgb48le => .rgb24,
            .rgba32, .bgra32, .rgba64le, .yuv420p10le, .yuv422p10le, .yuv444p10le => .rgba32,
            else => return VideoError.UnsupportedPixelFormat,
        };

        var output = try VideoFrame.init(allocator, input.width, input.height, out_fmt);
        errdefer output.deinit();

        const w: usize = input.width;
        const h: usize = input.height;

        switch (input.format) {
            .rgb24 => {
                const src = input.getPlane(0) orelse return VideoError.CorruptFrame;
                const dst = output.getPlane(0) orelse return VideoError.CorruptFrame;
                for (0..h) |row| {
                    const srow = src[row * input.strides[0] ..][0 .. w * 3];
                    const drow = dst[row * output.strides[0] ..][0 .. w * 3];
                    try self.toneMapRgb24(srow, drow, input.width, 1);
                }
            },
            .rgba32 => {
                const src = input.getPlane(0) orelse return VideoError.CorruptFrame;
                const dst = output.getPlane(0) orelse return VideoError.CorruptFrame;
                for (0..h) |row| {
                    const srow = src[row * input.strides[0] ..][0 .. w * 4];
                    const drow = dst[row * output.strides[0] ..][0 .. w * 4];
                    try self.toneMapRgba8(srow, drow, input.width, 1);
                }
            },
            .bgr24 => {
                const src = input.getPlane(0) orelse return VideoError.CorruptFrame;
                const dst = output.getPlane(0) orelse return VideoError.CorruptFrame;
                for (0..h) |row| {
                    const srow = src[row * input.strides[0] ..];
                    const drow = dst[row * output.strides[0] ..];
                    for (0..w) |col| {
                        const off = col * 3;
                        const res = self.toneMapLinearRgbScalar(
                            self.eotf_u8[srow[off + 2]],
                            self.eotf_u8[srow[off + 1]],
                            self.eotf_u8[srow[off + 0]],
                        );
                        drow[off + 0] = self.encodeOetfU8(res[0]);
                        drow[off + 1] = self.encodeOetfU8(res[1]);
                        drow[off + 2] = self.encodeOetfU8(res[2]);
                    }
                }
            },
            .bgra32 => {
                const src = input.getPlane(0) orelse return VideoError.CorruptFrame;
                const dst = output.getPlane(0) orelse return VideoError.CorruptFrame;
                for (0..h) |row| {
                    const srow = src[row * input.strides[0] ..];
                    const drow = dst[row * output.strides[0] ..];
                    for (0..w) |col| {
                        const off = col * 4;
                        const res = self.toneMapLinearRgbScalar(
                            self.eotf_u8[srow[off + 2]],
                            self.eotf_u8[srow[off + 1]],
                            self.eotf_u8[srow[off + 0]],
                        );
                        drow[off + 0] = self.encodeOetfU8(res[0]);
                        drow[off + 1] = self.encodeOetfU8(res[1]);
                        drow[off + 2] = self.encodeOetfU8(res[2]);
                        drow[off + 3] = srow[off + 3];
                    }
                }
            },
            .rgb48le => {
                const src = input.getPlane(0) orelse return VideoError.CorruptFrame;
                const dst = output.getPlane(0) orelse return VideoError.CorruptFrame;
                for (0..h) |row| {
                    const srow = src[row * input.strides[0] ..];
                    const drow = dst[row * output.strides[0] ..];
                    for (0..w) |col| {
                        const soff = col * 6;
                        const doff = col * 3;
                        const r16 = std.mem.readInt(u16, srow[soff + 0 ..][0..2], .little);
                        const g16 = std.mem.readInt(u16, srow[soff + 2 ..][0..2], .little);
                        const b16 = std.mem.readInt(u16, srow[soff + 4 ..][0..2], .little);
                        const res = self.toneMapLinearRgbScalar(
                            self.lookupEotfU16(r16),
                            self.lookupEotfU16(g16),
                            self.lookupEotfU16(b16),
                        );
                        drow[doff + 0] = self.encodeOetfU8(res[0]);
                        drow[doff + 1] = self.encodeOetfU8(res[1]);
                        drow[doff + 2] = self.encodeOetfU8(res[2]);
                    }
                }
            },
            .rgba64le => {
                const src = input.getPlane(0) orelse return VideoError.CorruptFrame;
                const dst = output.getPlane(0) orelse return VideoError.CorruptFrame;
                for (0..h) |row| {
                    const srow = src[row * input.strides[0] ..];
                    const drow = dst[row * output.strides[0] ..];
                    for (0..w) |col| {
                        const soff = col * 8;
                        const doff = col * 4;
                        const r16 = std.mem.readInt(u16, srow[soff + 0 ..][0..2], .little);
                        const g16 = std.mem.readInt(u16, srow[soff + 2 ..][0..2], .little);
                        const b16 = std.mem.readInt(u16, srow[soff + 4 ..][0..2], .little);
                        const a16 = std.mem.readInt(u16, srow[soff + 6 ..][0..2], .little);
                        const res = self.toneMapLinearRgbScalar(
                            self.lookupEotfU16(r16),
                            self.lookupEotfU16(g16),
                            self.lookupEotfU16(b16),
                        );
                        drow[doff + 0] = self.encodeOetfU8(res[0]);
                        drow[doff + 1] = self.encodeOetfU8(res[1]);
                        drow[doff + 2] = self.encodeOetfU8(res[2]);
                        drow[doff + 3] = @intCast(a16 >> 8);
                    }
                }
            },
            .yuv420p10le, .yuv422p10le, .yuv444p10le => {
                const y_plane = input.getPlane(0) orelse return VideoError.CorruptFrame;
                const u_plane = input.getPlane(1) orelse return VideoError.CorruptFrame;
                const v_plane = input.getPlane(2) orelse return VideoError.CorruptFrame;
                const dst = output.getPlane(0) orelse return VideoError.CorruptFrame;
                const sub_x: usize = if (input.format == .yuv444p10le) 1 else 2;
                const sub_y: usize = if (input.format == .yuv420p10le) 2 else 1;
                const full_range = input.color_range == .full;
                // ITU-R BT.2020 NCL coefficients: Kr = 0.2627, Kb = 0.0593.
                const kr_r: f32 = 1.4746;
                const kb_g: f32 = -0.1645531;
                const kr_g: f32 = -0.5713531;
                const kb_b: f32 = 1.8814;

                for (0..h) |row| {
                    const cy = row / sub_y;
                    const y_row = y_plane[row * input.strides[0] ..];
                    const u_row = u_plane[cy * input.strides[1] ..];
                    const v_row = v_plane[cy * input.strides[2] ..];
                    const d_row = dst[row * output.strides[0] ..];

                    for (0..w) |col| {
                        const cx = col / sub_x;
                        const y_s = @as(f32, @floatFromInt(std.mem.readInt(u16, y_row[col * 2 ..][0..2], .little) & 0x03FF));
                        const u_s = @as(f32, @floatFromInt(std.mem.readInt(u16, u_row[cx * 2 ..][0..2], .little) & 0x03FF));
                        const v_s = @as(f32, @floatFromInt(std.mem.readInt(u16, v_row[cx * 2 ..][0..2], .little) & 0x03FF));

                        const yn = if (full_range) y_s / 1023.0 else std.math.clamp((y_s - 64.0) / 876.0, 0.0, 1.0);
                        const cb = if (full_range) (u_s - 512.0) / 1023.0 else (u_s - 512.0) / 896.0;
                        const cr = if (full_range) (v_s - 512.0) / 1023.0 else (v_s - 512.0) / 896.0;

                        const rn = std.math.clamp(yn + kr_r * cr, 0.0, 1.0);
                        const gn = std.math.clamp(yn + kb_g * cb + kr_g * cr, 0.0, 1.0);
                        const bn = std.math.clamp(yn + kb_b * cb, 0.0, 1.0);

                        const res = self.toneMapLinearRgbScalar(
                            self.lookupEotfUnit(rn),
                            self.lookupEotfUnit(gn),
                            self.lookupEotfUnit(bn),
                        );
                        const doff = col * 4;
                        d_row[doff + 0] = self.encodeOetfU8(res[0]);
                        d_row[doff + 1] = self.encodeOetfU8(res[1]);
                        d_row[doff + 2] = self.encodeOetfU8(res[2]);
                        d_row[doff + 3] = 255;
                    }
                }
            },
            else => unreachable,
        }

        output.pts = input.pts;
        output.duration = input.duration;
        output.is_key_frame = input.is_key_frame;
        output.rotation = input.rotation;
        output.color_primaries = .bt709;
        output.color_range = .full;
        output.color_space = if (self.config.sdr_transfer == .srgb) .srgb else .bt709;
        output.color_transfer = switch (self.config.sdr_transfer) {
            .srgb => .iec61966_2_1,
            .bt709 => .bt709,
            .gamma22 => .gamma22,
        };
        return output;
    }
};

// ============================================================================
// Tests
// ============================================================================

test "PQ EOTF and inverse OETF roundtrip across 0 to 10000 nits" {
    const testing = std.testing;
    const samples = [_]f32{ 0.0, 0.1, 1.0, 18.0, 100.0, 400.0, 1000.0, 4000.0, 10000.0 };
    for (samples) |nits| {
        const pq = linearNitsToPq(nits);
        const back = pqToLinearNits(pq);
        try testing.expectApproxEqAbs(nits, back, @max(0.05, nits * 1e-4));
    }
    // 100 nits PQ is ~0.508078 per SMPTE ST 2084.
    try testing.expectApproxEqAbs(@as(f32, 0.508078), linearNitsToPq(100.0), 1e-3);
    // 1000 nits PQ is ~0.751827 per SMPTE ST 2084.
    try testing.expectApproxEqAbs(@as(f32, 0.751827), linearNitsToPq(1000.0), 1e-3);
}

test "HLG inverse and forward OETF roundtrip and system gamma" {
    const testing = std.testing;
    const samples = [_]f32{ 0.0, 0.01, 0.05, 0.083333, 0.25, 0.5, 0.75, 1.0 };
    for (samples) |lin| {
        const enc = linearToHlgOetf(lin);
        const dec = hlgOetfInv(enc);
        try testing.expectApproxEqAbs(lin, dec, 1e-4);
    }
    try testing.expectApproxEqAbs(@as(f32, 1.2), hlgSystemGamma(1000.0), 1e-4);
    try testing.expect(hlgSystemGamma(4000.0) > 1.2);
}

test "BT.2020 <-> BT.709 matrices preserve D65 white and roundtrip" {
    const testing = std.testing;
    // White point invariance: row sums equal 1.0.
    for (0..3) |row| {
        const sum2020 = BT2020_TO_BT709[row][0] + BT2020_TO_BT709[row][1] + BT2020_TO_BT709[row][2];
        const sumP3 = DCI_P3_TO_BT709[row][0] + DCI_P3_TO_BT709[row][1] + DCI_P3_TO_BT709[row][2];
        const sum709 = BT709_TO_BT2020[row][0] + BT709_TO_BT2020[row][1] + BT709_TO_BT2020[row][2];
        try testing.expectApproxEqAbs(@as(f32, 1.0), sum2020, 1e-5);
        try testing.expectApproxEqAbs(@as(f32, 1.0), sumP3, 1e-5);
        try testing.expectApproxEqAbs(@as(f32, 1.0), sum709, 1e-5);
    }

    // Roundtrip BT.709 -> BT.2020 -> BT.709.
    const rgb = [3]f32{ 0.7, 0.35, 0.15 };
    var c2020: [3]f32 = undefined;
    for (0..3) |r| {
        c2020[r] = BT709_TO_BT2020[r][0] * rgb[0] + BT709_TO_BT2020[r][1] * rgb[1] + BT709_TO_BT2020[r][2] * rgb[2];
    }
    for (0..3) |r| {
        const back = BT2020_TO_BT709[r][0] * c2020[0] + BT2020_TO_BT709[r][1] * c2020[1] + BT2020_TO_BT709[r][2] * c2020[2];
        try testing.expectApproxEqAbs(rgb[r], back, 1e-4);
    }
}

test "all 5 tone-mapping operators are monotonic and compress peak to 1.0" {
    const testing = std.testing;
    const ops = [_]ToneMapOperator{ .bt2390, .aces, .hable, .reinhard, .mobius };
    for (ops) |op| {
        const cfg = ToneMapConfig{
            .operator = op,
            .source_peak_nits = 1000.0,
            .target_peak_nits = 100.0,
        };
        try testing.expectApproxEqAbs(@as(f32, 0.0), toneMapCurveScalar(0.0, cfg), 1e-5);
        try testing.expectApproxEqAbs(@as(f32, 1.0), toneMapCurveScalar(10.0, cfg), 1e-3);

        var prev: f32 = 0.0;
        var step: usize = 1;
        while (step <= 100) : (step += 1) {
            const l = @as(f32, @floatFromInt(step)) * 0.1;
            const cur = toneMapCurveScalar(l, cfg);
            try testing.expect(cur >= prev - 1e-6);
            try testing.expect(cur <= 1.0 + 1e-6);
            prev = cur;
        }
    }
}

test "BT.2390 warped LUT matches exact scalar curve across full HDR range" {
    const testing = std.testing;
    const cfg = ToneMapConfig{
        .operator = .bt2390,
        .source_peak_nits = 4000.0,
        .target_peak_nits = 100.0,
    };
    const tm = ToneMapper.init(cfg);
    const levels = [_]f32{ 0.0, 0.05, 0.2, 0.5, 1.0, 2.0, 5.0, 10.0, 25.0, 40.0 };
    for (levels) |l| {
        const exact = toneMapCurveScalar(l, cfg);
        const fast = tm.lookupBt2390(l);
        try testing.expectApproxEqAbs(exact, fast, 2e-3);
    }
}

test "SIMD RGBA8 and RGBA16 tone mapping match scalar reference on odd dimensions" {
    const testing = std.testing;
    const w: u32 = 19; // 4x4 SIMD + 3 scalar tail
    const h: u32 = 5;
    const pixels: usize = w * h;

    const ops = [_]ToneMapOperator{ .bt2390, .aces, .hable, .reinhard, .mobius };
    for (ops) |op| {
        const tm = ToneMapper.init(.{
            .transfer = .pq,
            .source_gamut = .bt2020,
            .operator = op,
            .source_peak_nits = 1000.0,
            .target_peak_nits = 100.0,
        });

        var src8: [pixels * 4]u8 = undefined;
        var dst8: [pixels * 4]u8 = undefined;
        var src16: [pixels * 4]u16 = undefined;
        var dst16: [pixels * 4]u8 = undefined;
        for (0..pixels) |i| {
            const r: u8 = @truncate(i * 19 + 7);
            const g: u8 = @truncate(i * 37 + 23);
            const b: u8 = @truncate(241 -% @as(u8, @truncate(i * 29)));
            const a: u8 = @truncate(128 + (i % 127));
            src8[i * 4 + 0] = r;
            src8[i * 4 + 1] = g;
            src8[i * 4 + 2] = b;
            src8[i * 4 + 3] = a;
            src16[i * 4 + 0] = @as(u16, r) * 257;
            src16[i * 4 + 1] = @as(u16, g) * 257;
            src16[i * 4 + 2] = @as(u16, b) * 257;
            src16[i * 4 + 3] = @as(u16, a) * 257;
        }

        try tm.toneMapRgba8(&src8, &dst8, w, h);
        try tm.toneMapRgba16(&src16, &dst16, w, h);

        for (0..pixels) |i| {
            const off = i * 4;
            const exp = tm.toneMapLinearRgbScalar(
                tm.eotf_u8[src8[off + 0]],
                tm.eotf_u8[src8[off + 1]],
                tm.eotf_u8[src8[off + 2]],
            );
            const er = tm.encodeOetfU8(exp[0]);
            const eg = tm.encodeOetfU8(exp[1]);
            const eb = tm.encodeOetfU8(exp[2]);

            // SIMD vs scalar within <= 1 LSB (FMA rounding tolerance).
            try testing.expect(@abs(@as(i32, dst8[off + 0]) - @as(i32, er)) <= 1);
            try testing.expect(@abs(@as(i32, dst8[off + 1]) - @as(i32, eg)) <= 1);
            try testing.expect(@abs(@as(i32, dst8[off + 2]) - @as(i32, eb)) <= 1);
            try testing.expectEqual(src8[off + 3], dst8[off + 3]);

            // 16-bit path matches 8-bit expanded input within <= 2 LSB.
            try testing.expect(@abs(@as(i32, dst16[off + 0]) - @as(i32, er)) <= 2);
            try testing.expect(@abs(@as(i32, dst16[off + 1]) - @as(i32, eg)) <= 2);
            try testing.expect(@abs(@as(i32, dst16[off + 2]) - @as(i32, eb)) <= 2);
            try testing.expectEqual(src8[off + 3], dst16[off + 3]);
        }
    }
}

test "toneMapFrame converts 10-bit HDR yuv420p10le and rgb48le to SDR VideoFrame" {
    const testing = std.testing;
    const allocator = testing.allocator;

    // 10-bit limited-range BT.2020 PQ frame: bright achromatic highlight (~1000 nits -> PQ ~0.752 -> Y10 ~723).
    var yuv10 = try VideoFrame.init(allocator, 8, 6, .yuv420p10le);
    defer yuv10.deinit();
    yuv10.color_range = .limited;
    yuv10.color_primaries = .bt2020;
    yuv10.color_transfer = .smpte2084;

    const y_plane = yuv10.getPlane(0).?;
    const u_plane = yuv10.getPlane(1).?;
    const v_plane = yuv10.getPlane(2).?;
    for (0..6) |r| {
        for (0..8) |c| {
            std.mem.writeInt(u16, y_plane[r * yuv10.strides[0] + c * 2 ..][0..2], 723, .little);
        }
    }
    for (0..3) |r| {
        for (0..4) |c| {
            std.mem.writeInt(u16, u_plane[r * yuv10.strides[1] + c * 2 ..][0..2], 512, .little);
            std.mem.writeInt(u16, v_plane[r * yuv10.strides[2] + c * 2 ..][0..2], 512, .little);
        }
    }

    const tm = ToneMapper.init(.{
        .transfer = .pq,
        .source_gamut = .bt2020,
        .operator = .bt2390,
        .source_peak_nits = 1000.0,
        .target_peak_nits = 100.0,
    });
    var sdr = try tm.toneMapFrame(allocator, &yuv10);
    defer sdr.deinit();
    try testing.expectEqual(PixelFormat.rgba32, sdr.format);
    try testing.expectEqual(types.ColorPrimaries.bt709, sdr.color_primaries);
    try testing.expectEqual(types.ColorTransfer.iec61966_2_1, sdr.color_transfer);

    const px = sdr.getPixelRGBA(0, 0).?;
    // 1000 nits peak white maps near 255 in SDR.
    try testing.expect(px[0] >= 245);
    try testing.expectEqual(px[0], px[1]);
    try testing.expectEqual(px[1], px[2]);
    try testing.expectEqual(@as(u8, 255), px[3]);

    // Also test HLG rgb48le -> rgb24 SDR frame.
    var rgb48 = try VideoFrame.init(allocator, 4, 4, .rgb48le);
    defer rgb48.deinit();
    const p0 = rgb48.getPlane(0).?;
    for (0..4) |r| {
        for (0..4) |c| {
            const off = r * rgb48.strides[0] + c * 6;
            std.mem.writeInt(u16, p0[off + 0 ..][0..2], 45000, .little);
            std.mem.writeInt(u16, p0[off + 2 ..][0..2], 32000, .little);
            std.mem.writeInt(u16, p0[off + 4 ..][0..2], 18000, .little);
        }
    }
    const hlg_tm = ToneMapper.init(.{
        .transfer = .hlg,
        .source_gamut = .bt2020,
        .operator = .aces,
        .source_peak_nits = 1000.0,
        .target_peak_nits = 100.0,
    });
    var hlg_sdr = try hlg_tm.toneMapFrame(allocator, &rgb48);
    defer hlg_sdr.deinit();
    try testing.expectEqual(PixelFormat.rgb24, hlg_sdr.format);
    const hpx = hlg_sdr.getPixelRGBA(0, 0).?;
    try testing.expect(hpx[0] > hpx[1] and hpx[1] > hpx[2]);
}

test "ToneMapConfig sanitizes NaN and out-of-range parameters safely" {
    const testing = std.testing;
    const nan = std.math.nan(f32);
    const tm = ToneMapper.init(.{
        .source_peak_nits = nan,
        .target_peak_nits = -50.0,
        .desaturate = 99.0,
        .mobius_transition = 0.0,
    });
    try testing.expectEqual(@as(f32, 1000.0), tm.config.source_peak_nits);
    try testing.expectEqual(@as(f32, 10.0), tm.config.target_peak_nits);
    try testing.expectEqual(@as(f32, 1.0), tm.config.desaturate);
    try testing.expectEqual(@as(f32, 0.05), tm.config.mobius_transition);

    var px = [_]u8{ 200, 150, 100, 255 };
    try tm.toneMapRgba8(&px, &px, 1, 1);
    try testing.expectEqual(@as(u8, 255), px[3]);
}
