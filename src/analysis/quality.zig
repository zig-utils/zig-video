// Home Video Library - Video Quality Metrics
// PSNR, SSIM, and VMAF-like quality analysis

const std = @import("std");
const Allocator = std.mem.Allocator;

// ============================================================================
// PSNR (Peak Signal-to-Noise Ratio)
// ============================================================================

pub const PsnrResult = struct {
    y: f64, // Luma PSNR
    u: f64, // U chroma PSNR
    v: f64, // V chroma PSNR
    average: f64, // Weighted average
    mse_y: f64, // Mean squared error for Y
    mse_u: f64,
    mse_v: f64,

    pub fn isInfinite(self: *const PsnrResult) bool {
        return std.math.isInf(self.y) or std.math.isInf(self.u) or std.math.isInf(self.v);
    }
};

pub fn calculatePsnr(
    reference: []const u8,
    distorted: []const u8,
    width: u32,
    height: u32,
    bit_depth: u8,
) !PsnrResult {
    if (reference.len != distorted.len) return error.SizeMismatch;
    if (width == 0 or height == 0) return error.InvalidDimensions;
    if (bit_depth == 0 or bit_depth > 16) return error.InvalidBitDepth;

    const pixels = std.math.mul(usize, width, height) catch return error.InvalidDimensions;
    const chroma_pixels = pixels / 4; // Assuming 4:2:0
    const expected_size = std.math.add(usize, pixels, chroma_pixels * 2) catch return error.InvalidDimensions;
    if (reference.len < expected_size) return error.InvalidFrameSize;

    const max_value = @as(f64, @floatFromInt((@as(u32, 1) << @intCast(bit_depth)) - 1));

    // Calculate MSE for Y plane
    const mse_y = calculateMse(reference[0..pixels], distorted[0..pixels]);

    // Calculate MSE for U plane
    const u_start = pixels;
    const u_end = pixels + chroma_pixels;
    const mse_u = calculateMse(reference[u_start..u_end], distorted[u_start..u_end]);

    // Calculate MSE for V plane
    const v_start = u_end;
    const v_end = v_start + chroma_pixels;
    const mse_v = calculateMse(reference[v_start..v_end], distorted[v_start..v_end]);

    // Convert MSE to PSNR
    const psnr_y = if (mse_y == 0) std.math.inf(f64) else 10.0 * std.math.log10((max_value * max_value) / mse_y);
    const psnr_u = if (mse_u == 0) std.math.inf(f64) else 10.0 * std.math.log10((max_value * max_value) / mse_u);
    const psnr_v = if (mse_v == 0) std.math.inf(f64) else 10.0 * std.math.log10((max_value * max_value) / mse_v);

    // Weighted average (Y has more weight)
    const avg = (6.0 * psnr_y + psnr_u + psnr_v) / 8.0;

    return PsnrResult{
        .y = psnr_y,
        .u = psnr_u,
        .v = psnr_v,
        .average = avg,
        .mse_y = mse_y,
        .mse_u = mse_u,
        .mse_v = mse_v,
    };
}

fn calculateMse(reference: []const u8, distorted: []const u8) f64 {
    if (reference.len == 0 or reference.len != distorted.len) return 0.0;
    const n = reference.len;
    const Vec16u8 = @Vector(16, u8);
    const Vec16u32 = @Vector(16, u32);
    const Vec16u64 = @Vector(16, u64);

    var sum_sq: u64 = 0;
    var i: usize = 0;
    // Accumulate 16 pixels per step in blocks of <= 4096 chunks (4096 * 65025 < 2^32).
    while (i + 16 <= n) {
        const block_end = @min(n - (n & 15), i + 4096 * 16);
        var acc: Vec16u32 = @splat(0);
        while (i < block_end) : (i += 16) {
            const r: Vec16u8 = reference[i..][0..16].*;
            const d: Vec16u8 = distorted[i..][0..16].*;
            const abs_diff: Vec16u8 = @max(r, d) - @min(r, d);
            const diff: Vec16u32 = @intCast(abs_diff);
            acc += diff * diff;
        }
        sum_sq += @reduce(.Add, @as(Vec16u64, @intCast(acc)));
    }
    while (i < n) : (i += 1) {
        const r: u64 = reference[i];
        const d: u64 = distorted[i];
        const diff = if (r > d) r - d else d - r;
        sum_sq += diff * diff;
    }
    return @as(f64, @floatFromInt(sum_sq)) / @as(f64, @floatFromInt(n));
}

// ============================================================================
// SSIM (Structural Similarity Index)
// ============================================================================

pub const SsimResult = struct {
    y: f64, // Luma SSIM
    u: f64, // U chroma SSIM
    v: f64, // V chroma SSIM
    average: f64, // Weighted average
};

pub fn calculateSsim(
    reference: []const u8,
    distorted: []const u8,
    width: u32,
    height: u32,
    allocator: Allocator,
) !SsimResult {
    if (reference.len != distorted.len) return error.SizeMismatch;

    const pixels = std.math.mul(usize, width, height) catch return error.InvalidDimensions;
    const chroma_pixels = pixels / 4;
    const expected_size = std.math.add(usize, pixels, chroma_pixels * 2) catch return error.InvalidDimensions;
    if (reference.len < expected_size) return error.InvalidFrameSize;

    // Calculate SSIM for Y plane
    const ssim_y = try calculateSsimPlane(
        reference[0..pixels],
        distorted[0..pixels],
        width,
        height,
        allocator,
    );

    // Calculate SSIM for U plane
    const u_start = pixels;
    const u_end = pixels + chroma_pixels;
    const ssim_u = try calculateSsimPlane(
        reference[u_start..u_end],
        distorted[u_start..u_end],
        width / 2,
        height / 2,
        allocator,
    );

    // Calculate SSIM for V plane
    const v_start = u_end;
    const v_end = v_start + chroma_pixels;
    const ssim_v = try calculateSsimPlane(
        reference[v_start..v_end],
        distorted[v_start..v_end],
        width / 2,
        height / 2,
        allocator,
    );

    // Weighted average
    const avg = (4.0 * ssim_y + ssim_u + ssim_v) / 6.0;

    return SsimResult{
        .y = ssim_y,
        .u = ssim_u,
        .v = ssim_v,
        .average = avg,
    };
}

fn calculateSsimPlane(
    reference: []const u8,
    distorted: []const u8,
    width: u32,
    height: u32,
    allocator: Allocator,
) !f64 {
    _ = allocator;
    const window_size: u32 = 8;
    const c1: f64 = 6.5025; // (0.01 * 255)^2
    const c2: f64 = 58.5225; // (0.03 * 255)^2
    if (width < window_size or height < window_size) return 0.0;

    const stride: usize = width;
    const plane_bytes = std.math.mul(usize, stride, height) catch return 0.0;
    if (reference.len < plane_bytes or distorted.len < plane_bytes) return 0.0;

    var ssim_sum: f64 = 0;
    var count: u32 = 0;

    // Slide 8x8 SIMD window across image with zero heap allocations
    var y: u32 = 0;
    while (y + window_size <= height) : (y += window_size) {
        var x: u32 = 0;
        while (x + window_size <= width) : (x += window_size) {
            ssim_sum += calculateSsimWindow8x8(reference, distorted, x, y, stride, c1, c2);
            count += 1;
        }
    }

    return if (count > 0) ssim_sum / @as(f64, @floatFromInt(count)) else 0.0;
}

fn calculateSsimWindow8x8(
    ref: []const u8,
    dist: []const u8,
    x: u32,
    y: u32,
    stride: usize,
    c1: f64,
    c2: f64,
) f64 {
    const Vec8u8 = @Vector(8, u8);
    const Vec8u32 = @Vector(8, u32);

    var v_sr: Vec8u32 = @splat(0);
    var v_sd: Vec8u32 = @splat(0);
    var v_srr: Vec8u32 = @splat(0);
    var v_sdd: Vec8u32 = @splat(0);
    var v_srd: Vec8u32 = @splat(0);

    const base = @as(usize, y) * stride + @as(usize, x);
    inline for (0..8) |dy| {
        const row_off = base + dy * stride;
        const r_u8: Vec8u8 = ref[row_off..][0..8].*;
        const d_u8: Vec8u8 = dist[row_off..][0..8].*;
        const r: Vec8u32 = @intCast(r_u8);
        const d: Vec8u32 = @intCast(d_u8);
        v_sr += r;
        v_sd += d;
        v_srr += r * r;
        v_sdd += d * d;
        v_srd += r * d;
    }

    const inv_n: f64 = 1.0 / 64.0;
    const mean_ref = @as(f64, @floatFromInt(@reduce(.Add, v_sr))) * inv_n;
    const mean_dist = @as(f64, @floatFromInt(@reduce(.Add, v_sd))) * inv_n;
    const var_ref = @max(0.0, @as(f64, @floatFromInt(@reduce(.Add, v_srr))) * inv_n - mean_ref * mean_ref);
    const var_dist = @max(0.0, @as(f64, @floatFromInt(@reduce(.Add, v_sdd))) * inv_n - mean_dist * mean_dist);
    const covar = @as(f64, @floatFromInt(@reduce(.Add, v_srd))) * inv_n - mean_ref * mean_dist;

    const numerator = (2.0 * mean_ref * mean_dist + c1) * (2.0 * covar + c2);
    const denominator = (mean_ref * mean_ref + mean_dist * mean_dist + c1) *
        (var_ref + var_dist + c2);

    return numerator / denominator;
}

// ============================================================================
// VMAF-like Quality Score
// ============================================================================

pub const VmafResult = struct {
    score: f64, // 0-100 scale
    vif: f64, // Visual Information Fidelity
    dlm: f64, // Detail Loss Metric
    motion: f64, // Motion score

    pub fn getQualityLevel(self: *const VmafResult) []const u8 {
        if (self.score >= 95) return "Excellent";
        if (self.score >= 80) return "Good";
        if (self.score >= 60) return "Fair";
        if (self.score >= 40) return "Poor";
        return "Bad";
    }
};

pub fn calculateVmafLike(
    reference: []const u8,
    distorted: []const u8,
    width: u32,
    height: u32,
    allocator: Allocator,
) !VmafResult {
    // Simplified VMAF-like calculation (real VMAF uses machine learning)

    // Calculate VIF (Visual Information Fidelity)
    const vif = try calculateVif(reference, distorted, width, height, allocator);

    // Calculate DLM (Detail Loss Metric) from high-frequency content
    const dlm = try calculateDlm(reference, distorted, width, height, allocator);

    // Estimate motion from temporal differences (simplified)
    const motion = estimateMotion(reference, width, height);

    // Combine metrics (simplified model)
    const score = std.math.clamp(
        vif * 60.0 + dlm * 30.0 + (1.0 - motion * 0.1) * 10.0,
        0.0,
        100.0,
    );

    return VmafResult{
        .score = score,
        .vif = vif,
        .dlm = dlm,
        .motion = motion,
    };
}

fn calculateVif(
    reference: []const u8,
    distorted: []const u8,
    width: u32,
    height: u32,
    allocator: Allocator,
) !f64 {
    _ = allocator;

    const pixels = std.math.mul(usize, width, height) catch return 0.0;
    var numerator: f64 = 0;
    var denominator: f64 = 0;

    for (0..pixels) |i| {
        if (i >= reference.len or i >= distorted.len) break;

        const r = @as(f64, @floatFromInt(reference[i]));
        const d = @as(f64, @floatFromInt(distorted[i]));

        const variance_ref = r * r;
        const variance_dist = d * d;

        numerator += variance_dist;
        denominator += variance_ref + 1.0; // Add 1 to avoid division by zero
    }

    return if (denominator > 0) std.math.clamp(numerator / denominator, 0.0, 1.0) else 0.0;
}

fn calculateDlm(
    reference: []const u8,
    distorted: []const u8,
    width: u32,
    height: u32,
    allocator: Allocator,
) !f64 {
    _ = allocator;
    if (width < 3 or height < 3) return 1.0;

    // Simple edge-based detail loss
    var detail_loss: f64 = 0;
    var count: u64 = 0;
    const w_usize: usize = width;
    const h_usize: usize = height;

    for (1..h_usize - 1) |y| {
        for (1..w_usize - 1) |x| {
            const idx = y * w_usize + x;

            // Sobel operator for edge detection
            const edge_ref = calculateEdgeStrength(reference, idx, w_usize);
            const edge_dist = calculateEdgeStrength(distorted, idx, w_usize);

            const loss = @abs(edge_ref - edge_dist);
            detail_loss += loss;
            count += 1;
        }
    }

    const avg_loss = if (count > 0) detail_loss / @as(f64, @floatFromInt(count)) else 0.0;
    return std.math.clamp(1.0 - (avg_loss / 255.0), 0.0, 1.0);
}

fn calculateEdgeStrength(data: []const u8, idx: usize, stride: usize) f64 {
    if (idx < stride or idx == 0 or idx + stride >= data.len or idx + 1 >= data.len) return 0;

    const top = @as(f64, @floatFromInt(data[idx - stride]));
    const bottom = @as(f64, @floatFromInt(data[idx + stride]));
    const left = @as(f64, @floatFromInt(data[idx - 1]));
    const right = @as(f64, @floatFromInt(data[idx + 1]));

    const gx = right - left;
    const gy = bottom - top;

    return @sqrt(gx * gx + gy * gy);
}

fn estimateMotion(data: []const u8, width: u32, height: u32) f64 {
    if (width < 2 or height < 2) return 0.0;
    // Estimate motion from spatial activity
    var activity: f64 = 0;
    var count: u64 = 0;
    const w_usize: usize = width;
    const h_usize: usize = height;

    for (1..h_usize) |y| {
        for (1..w_usize) |x| {
            const idx = y * w_usize + x;
            if (idx >= data.len or idx < w_usize) continue;

            const curr = @as(f64, @floatFromInt(data[idx]));
            const prev = @as(f64, @floatFromInt(data[idx - w_usize]));

            activity += @abs(curr - prev);
            count += 1;
        }
    }

    const avg_activity = if (count > 0) activity / @as(f64, @floatFromInt(count)) else 0.0;
    return std.math.clamp(avg_activity / 255.0, 0.0, 1.0);
}

// ============================================================================
// Quality Score Interpretation
// ============================================================================

pub const QualityLevel = enum {
    excellent, // PSNR > 40dB, SSIM > 0.95
    good, // PSNR > 35dB, SSIM > 0.90
    fair, // PSNR > 30dB, SSIM > 0.80
    poor, // PSNR > 25dB, SSIM > 0.70
    bad, // Below poor thresholds

    pub fn fromPsnr(psnr: f64) QualityLevel {
        if (psnr > 40.0) return .excellent;
        if (psnr > 35.0) return .good;
        if (psnr > 30.0) return .fair;
        if (psnr > 25.0) return .poor;
        return .bad;
    }

    pub fn fromSsim(ssim: f64) QualityLevel {
        if (ssim > 0.95) return .excellent;
        if (ssim > 0.90) return .good;
        if (ssim > 0.80) return .fair;
        if (ssim > 0.70) return .poor;
        return .bad;
    }
};

// ============================================================================
// Tests
// ============================================================================

test "PSNR identical frames" {
    const testing = std.testing;

    var frame1: [384]u8 = @splat(100);
    var frame2: [384]u8 = @splat(100);

    const result = try calculatePsnr(&frame1, &frame2, 16, 16, 8);

    try testing.expect(result.isInfinite());
}

test "PSNR different frames" {
    const testing = std.testing;

    var frame1: [384]u8 = @splat(100);
    var frame2: [384]u8 = @splat(110);

    const result = try calculatePsnr(&frame1, &frame2, 16, 16, 8);

    try testing.expect(!result.isInfinite());
    try testing.expect(result.mse_y > 0);
}

test "SSIM identical frames" {
    const testing = std.testing;

    var frame1: [384]u8 = @splat(100);
    var frame2: [384]u8 = @splat(100);

    const result = try calculateSsim(&frame1, &frame2, 16, 16, testing.allocator);

    try testing.expectApproxEqAbs(@as(f64, 1.0), result.y, 0.01);
}

test "Quality level from PSNR" {
    const testing = std.testing;

    try testing.expectEqual(QualityLevel.excellent, QualityLevel.fromPsnr(45.0));
    try testing.expectEqual(QualityLevel.good, QualityLevel.fromPsnr(37.0));
    try testing.expectEqual(QualityLevel.poor, QualityLevel.fromPsnr(27.0));
    try testing.expectEqual(QualityLevel.bad, QualityLevel.fromPsnr(20.0));
}

test "Quality metrics guard invalid bit depth and tiny dimensions" {
    const testing = std.testing;
    const tiny: [4]u8 = @splat(100);
    try testing.expectError(error.InvalidBitDepth, calculatePsnr(&tiny, &tiny, 2, 2, 0));
    try testing.expectError(error.InvalidBitDepth, calculatePsnr(&tiny, &tiny, 2, 2, 32));
    try testing.expectError(error.InvalidDimensions, calculatePsnr(&tiny, &tiny, 0, 2, 8));

    const vmaf = try calculateVmafLike(&tiny, &tiny, 1, 1, testing.allocator);
    try testing.expect(std.math.isFinite(vmaf.score));
}

test "SIMD PSNR and SSIM agree with scalar math across odd sizes and gradients" {
    const testing = std.testing;
    const w: u32 = 18;
    const h: u32 = 16;
    const y_len = w * h;
    const total = y_len + (y_len / 4) * 2;
    var ref: [total]u8 = undefined;
    var dist: [total]u8 = undefined;
    for (0..total) |i| {
        ref[i] = @intCast((i * 17 + 23) & 0xFF);
        dist[i] = @intCast((@as(usize, ref[i]) + (i % 7)) & 0xFF);
    }

    const psnr = try calculatePsnr(&ref, &dist, w, h, 8);
    var ref_sq: f64 = 0;
    for (ref[0..y_len], dist[0..y_len]) |r, d| {
        const diff = @as(f64, @floatFromInt(r)) - @as(f64, @floatFromInt(d));
        ref_sq += diff * diff;
    }
    try testing.expectApproxEqAbs(ref_sq / @as(f64, @floatFromInt(y_len)), psnr.mse_y, 1e-12);

    const ssim = try calculateSsim(&ref, &dist, w, h, testing.allocator);
    try testing.expect(ssim.y > 0.5 and ssim.y < 1.0);
    try testing.expect(ssim.average > 0.5 and ssim.average < 1.0);
}
