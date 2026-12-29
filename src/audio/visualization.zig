const std = @import("std");
const png = @import("../containers/png.zig");

fn sumSquaresSimd(samples: []const f32) f32 {
    const Vec8f = @Vector(8, f32);
    var v_sum: Vec8f = @splat(0.0);
    var i: usize = 0;
    while (i + 8 <= samples.len) : (i += 8) {
        const v: Vec8f = samples[i..][0..8].*;
        v_sum += v * v;
    }
    var sum: f32 = @reduce(.Add, v_sum);
    while (i < samples.len) : (i += 1) {
        sum += samples[i] * samples[i];
    }
    return sum;
}

fn peakAbsSimd(samples: []const f32) f32 {
    const Vec8f = @Vector(8, f32);
    var v_max: Vec8f = @splat(0.0);
    var i: usize = 0;
    while (i + 8 <= samples.len) : (i += 8) {
        const v: Vec8f = samples[i..][0..8].*;
        v_max = @max(v_max, @abs(v));
    }
    var peak: f32 = @reduce(.Max, v_max);
    while (i < samples.len) : (i += 1) {
        peak = @max(peak, @abs(samples[i]));
    }
    return peak;
}

/// Waveform generator
pub const WaveformGenerator = struct {
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    style: WaveformStyle,
    colors: WaveformColors,

    pub const WaveformStyle = enum {
        bars,
        line,
        filled,
        mirrored,
    };

    pub const WaveformColors = struct {
        foreground: u32, // RGBA
        background: u32,
        center_line: ?u32,
    };

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32) WaveformGenerator {
        return .{
            .allocator = allocator,
            .width = width,
            .height = height,
            .style = .filled,
            .colors = .{
                .foreground = 0x00FF00FF, // Green
                .background = 0x000000FF, // Black
                .center_line = 0x808080FF, // Gray
            },
        };
    }

    pub fn generateFromSamples(self: *WaveformGenerator, samples: []const f32, channel_count: u8) ![]u8 {
        if (self.width == 0 or self.height == 0) return error.InvalidDimensions;
        const px_total = std.math.mul(usize, self.width, self.height) catch return error.InvalidDimensions;
        const pixel_count = std.math.mul(usize, px_total, 4) catch return error.InvalidDimensions;
        var pixels = try self.allocator.alloc(u8, pixel_count);

        // Clear to background
        var i: usize = 0;
        while (i < pixel_count) : (i += 4) {
            pixels[i] = @truncate(self.colors.background >> 24);
            pixels[i + 1] = @truncate(self.colors.background >> 16);
            pixels[i + 2] = @truncate(self.colors.background >> 8);
            pixels[i + 3] = @truncate(self.colors.background);
        }

        // Draw center line
        if (self.colors.center_line) |center| {
            const center_y = self.height / 2;
            i = @as(usize, center_y) * @as(usize, self.width) * 4;
            var x: u32 = 0;
            while (x < self.width) : (x += 1) {
                pixels[i] = @truncate(center >> 24);
                pixels[i + 1] = @truncate(center >> 16);
                pixels[i + 2] = @truncate(center >> 8);
                pixels[i + 3] = @truncate(center);
                i += 4;
            }
        }

        // Downsample audio to fit width
        if (channel_count == 0 or self.width == 0) return pixels;
        const samples_per_pixel = @divFloor(samples.len, @as(usize, channel_count) * self.width);
        if (samples_per_pixel == 0) return pixels;

        var x: u32 = 0;
        while (x < self.width) : (x += 1) {
            const sample_start = x * samples_per_pixel * channel_count;
            const sample_end = @min(sample_start + samples_per_pixel * channel_count, samples.len);

            // Calculate RMS for this pixel (SIMD fast path for contiguous mono)
            var sum: f32 = 0;
            var count: usize = 0;
            if (channel_count == 1) {
                const seg = samples[sample_start..sample_end];
                sum = sumSquaresSimd(seg);
                count = seg.len;
            } else {
                var s = sample_start;
                while (s < sample_end) : (s += channel_count) {
                    const sample = samples[s];
                    sum += sample * sample;
                    count += 1;
                }
            }

            const rms = if (count > 0) @sqrt(sum / @as(f32, @floatFromInt(count))) else 0.0;
            const amplitude = @min(rms, 1.0);

            try self.drawColumn(pixels, x, amplitude);
        }

        return pixels;
    }

    /// Render the waveform directly into a lossless RGBA32 PNG buffer.
    pub fn renderPng(self: *WaveformGenerator, samples: []const f32, channel_count: u8) ![]u8 {
        const rgba = try self.generateFromSamples(samples, channel_count);
        defer self.allocator.free(rgba);
        return png.encodeRgba32(self.allocator, rgba, self.width, self.height);
    }

    fn drawColumn(self: *WaveformGenerator, pixels: []u8, x: u32, amplitude: f32) !void {
        const center_y = self.height / 2;
        const bar_height = @as(u32, @intFromFloat(amplitude * @as(f32, @floatFromInt(center_y))));

        switch (self.style) {
            .bars, .line, .filled => {
                const y_start = center_y - bar_height;
                const y_end = center_y + bar_height;

                var y = y_start;
                while (y <= y_end and y < self.height) : (y += 1) {
                    const idx = (y * self.width + x) * 4;
                    pixels[idx] = @truncate(self.colors.foreground >> 24);
                    pixels[idx + 1] = @truncate(self.colors.foreground >> 16);
                    pixels[idx + 2] = @truncate(self.colors.foreground >> 8);
                    pixels[idx + 3] = @truncate(self.colors.foreground);
                }
            },
            .mirrored => {
                var y: u32 = 0;
                while (y < bar_height and y < center_y) : (y += 1) {
                    const idx1 = ((center_y - y) * self.width + x) * 4;
                    const idx2 = ((center_y + y) * self.width + x) * 4;

                    pixels[idx1] = @truncate(self.colors.foreground >> 24);
                    pixels[idx1 + 1] = @truncate(self.colors.foreground >> 16);
                    pixels[idx1 + 2] = @truncate(self.colors.foreground >> 8);
                    pixels[idx1 + 3] = @truncate(self.colors.foreground);

                    pixels[idx2] = @truncate(self.colors.foreground >> 24);
                    pixels[idx2 + 1] = @truncate(self.colors.foreground >> 16);
                    pixels[idx2 + 2] = @truncate(self.colors.foreground >> 8);
                    pixels[idx2 + 3] = @truncate(self.colors.foreground);
                }
            },
        }
    }

    pub fn generateStereo(self: *WaveformGenerator, left: []const f32, right: []const f32) ![]u8 {
        if (self.width == 0 or self.height == 0) return error.InvalidDimensions;
        const px_total = std.math.mul(usize, self.width, self.height) catch return error.InvalidDimensions;
        const pixel_count = std.math.mul(usize, px_total, 4) catch return error.InvalidDimensions;
        var pixels = try self.allocator.alloc(u8, pixel_count);

        // Clear to background
        var i: usize = 0;
        while (i < pixel_count) : (i += 4) {
            pixels[i] = @truncate(self.colors.background >> 24);
            pixels[i + 1] = @truncate(self.colors.background >> 16);
            pixels[i + 2] = @truncate(self.colors.background >> 8);
            pixels[i + 3] = @truncate(self.colors.background);
        }

        // Draw left waveform in top half (quarter_y) and right in bottom half (three_quarter_y)
        const quarter_y = self.height / 4;
        const three_quarter_y = (self.height * 3) / 4;
        const half_amp = self.height / 4;
        if (self.width > 0 and half_amp > 0) {
            const drawChannel = struct {
                fn run(gen: *const WaveformGenerator, buf: []u8, ch: []const f32, cy: u32, max_h: u32) void {
                    const spp = @divFloor(ch.len, gen.width);
                    if (spp == 0) return;
                    for (0..gen.width) |x| {
                        const start = x * spp;
                        const end = @min(start + spp, ch.len);
                        const sum = sumSquaresSimd(ch[start..end]);
                        const rms = @min(@sqrt(sum / @as(f32, @floatFromInt(end - start))), 1.0);
                        const bh: u32 = @intFromFloat(rms * @as(f32, @floatFromInt(max_h)));
                        const y0 = cy -| bh;
                        const y1 = @min(cy + bh, gen.height - 1);
                        var y = y0;
                        while (y <= y1) : (y += 1) {
                            const idx = (y * gen.width + @as(u32, @intCast(x))) * 4;
                            buf[idx] = @truncate(gen.colors.foreground >> 24);
                            buf[idx + 1] = @truncate(gen.colors.foreground >> 16);
                            buf[idx + 2] = @truncate(gen.colors.foreground >> 8);
                            buf[idx + 3] = @truncate(gen.colors.foreground);
                        }
                    }
                }
            };
            drawChannel.run(self, pixels, left, quarter_y, half_amp);
            drawChannel.run(self, pixels, right, three_quarter_y, half_amp);
        }

        return pixels;
    }
};

/// Spectrogram generator using FFT
pub const SpectrogramGenerator = struct {
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    fft_size: usize,
    color_map: ColorMap,

    pub const ColorMap = enum {
        viridis,
        magma,
        plasma,
        inferno,
        grayscale,
    };

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32, fft_size: usize) SpectrogramGenerator {
        return .{
            .allocator = allocator,
            .width = width,
            .height = height,
            .fft_size = fft_size,
            .color_map = .viridis,
        };
    }

    pub fn generateFromSamples(self: *SpectrogramGenerator, samples: []const f32, sample_rate: u32) ![]u8 {
        _ = sample_rate;

        if (self.width == 0 or self.height == 0) return error.InvalidDimensions;
        const px_total = std.math.mul(usize, self.width, self.height) catch return error.InvalidDimensions;
        const pixel_count = std.math.mul(usize, px_total, 4) catch return error.InvalidDimensions;
        var pixels = try self.allocator.alloc(u8, pixel_count);

        // Initialize to black
        @memset(pixels, 0);

        const fft_mod = @import("fft.zig");

        // Perform STFT using configured fft_size
        const hop = @max(1, self.fft_size / 4);
        var stft = fft_mod.STFT.init(self.allocator, self.fft_size, hop, .hann);
        const frames = try stft.compute(samples);
        defer stft.deinit(frames);
        if (frames.len == 0) return pixels;

        // Render spectrogram RGBA pixels
        const freq_bins = frames[0].len / 2; // Use only positive frequencies

        for (frames, 0..) |frame, time_idx| {
            if (time_idx >= self.width) break;

            for (0..freq_bins) |freq_idx| {
                const y = freq_bins - 1 - freq_idx; // Flip vertically
                if (y >= self.height) continue;

                const magnitude = frame[freq_idx].magnitude();
                const normalized_mag = @min(magnitude / 1000.0, 1.0); // Normalize

                const color = self.magnitudeToColor(normalized_mag);
                const px_idx = (y * self.width + time_idx) * 4;
                pixels[px_idx] = @truncate(color >> 24);
                pixels[px_idx + 1] = @truncate(color >> 16);
                pixels[px_idx + 2] = @truncate(color >> 8);
                pixels[px_idx + 3] = @truncate(color);
            }
        }

        return pixels;
    }

    /// Render the spectrogram directly into a lossless RGBA32 PNG buffer.
    pub fn renderPng(self: *SpectrogramGenerator, samples: []const f32, sample_rate: u32) ![]u8 {
        const rgba = try self.generateFromSamples(samples, sample_rate);
        defer self.allocator.free(rgba);
        return png.encodeRgba32(self.allocator, rgba, self.width, self.height);
    }

    fn magnitudeToColor(self: *SpectrogramGenerator, magnitude: f32) u32 {
        const normalized = @min(magnitude, 1.0);

        return switch (self.color_map) {
            .grayscale => {
                const gray: u8 = @intFromFloat(normalized * 255.0);
                return (@as(u32, gray) << 24) | (@as(u32, gray) << 16) | (@as(u32, gray) << 8) | 0xFF;
            },
            .viridis => self.viridisColor(normalized),
            .magma => self.magmaColor(normalized),
            .plasma => self.plasmaColor(normalized),
            .inferno => self.infernoColor(normalized),
        };
    }

    fn viridisColor(self: *SpectrogramGenerator, t: f32) u32 {
        _ = self;
        // Simplified viridis colormap
        const r: u8 = @intFromFloat(@min(255.0, @max(0.0, 68.0 + 158.0 * t)));
        const g: u8 = @intFromFloat(@min(255.0, @max(0.0, 1.0 + 232.0 * t)));
        const b: u8 = @intFromFloat(@min(255.0, @max(0.0, 84.0 + 110.0 * t)));
        return (@as(u32, r) << 24) | (@as(u32, g) << 16) | (@as(u32, b) << 8) | 0xFF;
    }

    fn magmaColor(self: *SpectrogramGenerator, t: f32) u32 {
        _ = self;
        const r: u8 = @intFromFloat(@min(255.0, @max(0.0, 10.0 + 245.0 * t)));
        const g: u8 = @intFromFloat(@min(255.0, @max(0.0, 5.0 + 180.0 * t * t)));
        const b: u8 = @intFromFloat(@min(255.0, @max(0.0, 135.0 - 80.0 * t)));
        return (@as(u32, r) << 24) | (@as(u32, g) << 16) | (@as(u32, b) << 8) | 0xFF;
    }

    fn plasmaColor(self: *SpectrogramGenerator, t: f32) u32 {
        _ = self;
        const r: u8 = @intFromFloat(@min(255.0, @max(0.0, 13.0 + 240.0 * t)));
        const g: u8 = @intFromFloat(@min(255.0, @max(0.0, 8.0 + 200.0 * @sin(t * std.math.pi))));
        const b: u8 = @intFromFloat(@min(255.0, @max(0.0, 190.0 - 110.0 * t)));
        return (@as(u32, r) << 24) | (@as(u32, g) << 16) | (@as(u32, b) << 8) | 0xFF;
    }

    fn infernoColor(self: *SpectrogramGenerator, t: f32) u32 {
        _ = self;
        const r: u8 = @intFromFloat(@min(255.0, @max(0.0, 10.0 + 245.0 * t)));
        const g: u8 = @intFromFloat(@min(255.0, @max(0.0, 5.0 + 200.0 * t * t)));
        const b: u8 = @intFromFloat(@min(255.0, @max(0.0, 20.0 + 100.0 * t * t * t)));
        return (@as(u32, r) << 24) | (@as(u32, g) << 16) | (@as(u32, b) << 8) | 0xFF;
    }
};

/// Real-time spectrum analyzer
pub const SpectrumAnalyzer = struct {
    allocator: std.mem.Allocator,
    fft_size: usize,
    window: []f32,
    fft_buffer: []std.math.Complex(f32),

    pub fn init(allocator: std.mem.Allocator, fft_size: usize) !SpectrumAnalyzer {
        const analyzer = SpectrumAnalyzer{
            .allocator = allocator,
            .fft_size = fft_size,
            .window = try allocator.alloc(f32, fft_size),
            .fft_buffer = try allocator.alloc(std.math.Complex(f32), fft_size),
        };

        // Generate Hann window
        for (analyzer.window, 0..) |*w, i| {
            const phase = 2.0 * std.math.pi * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(fft_size));
            w.* = 0.5 * (1.0 - @cos(phase));
        }

        return analyzer;
    }

    pub fn deinit(self: *SpectrumAnalyzer) void {
        self.allocator.free(self.window);
        self.allocator.free(self.fft_buffer);
    }

    pub fn analyze(self: *SpectrumAnalyzer, samples: []const f32) ![]f32 {
        if (samples.len != self.fft_size) return error.InvalidSampleCount;

        const fft_mod = @import("fft.zig");
        const windowed = try self.allocator.alloc(f32, self.fft_size);
        defer self.allocator.free(windowed);

        for (samples, 0..) |sample, i| {
            windowed[i] = sample * self.window[i];
        }

        const spectrum = try fft_mod.fft(self.allocator, windowed);
        defer self.allocator.free(spectrum);

        for (spectrum, 0..) |c, i| {
            self.fft_buffer[i] = std.math.Complex(f32){ .re = c.real, .im = c.imag };
        }

        // Calculate magnitude spectrum
        const magnitudes = try self.allocator.alloc(f32, self.fft_size / 2);
        for (magnitudes, 0..) |*mag, i| {
            mag.* = spectrum[i].magnitude();
        }

        return magnitudes;
    }

    pub fn getBinFrequency(self: *SpectrumAnalyzer, bin: usize, sample_rate: u32) f32 {
        return @as(f32, @floatFromInt(bin)) * @as(f32, @floatFromInt(sample_rate)) / @as(f32, @floatFromInt(self.fft_size));
    }
};

/// Audio meters
pub const AudioMeter = struct {
    peak_level_db: f32,
    rms_level_db: f32,
    lufs: f32,
    phase_correlation: f32,

    pub fn init() AudioMeter {
        return .{
            .peak_level_db = -std.math.inf(f32),
            .rms_level_db = -std.math.inf(f32),
            .lufs = -std.math.inf(f32),
            .phase_correlation = 0.0,
        };
    }

    pub fn update(self: *AudioMeter, samples: []const f32, channels: u8) void {
        if (samples.len == 0) return;

        // Calculate peak and RMS with SIMD
        const peak = peakAbsSimd(samples);
        self.peak_level_db = if (peak > 0.0) 20.0 * @log10(peak) else -std.math.inf(f32);

        const sum = sumSquaresSimd(samples);
        const rms = @sqrt(sum / @as(f32, @floatFromInt(samples.len)));
        self.rms_level_db = if (rms > 0.0) 20.0 * @log10(rms) else -std.math.inf(f32);

        // Calculate phase correlation (stereo only)
        if (channels == 2) {
            var sum_left: f32 = 0.0;
            var sum_right: f32 = 0.0;
            var sum_product: f32 = 0.0;

            var i: usize = 0;
            while (i + 1 < samples.len) : (i += 2) {
                const left = samples[i];
                const right = samples[i + 1];
                sum_left += left * left;
                sum_right += right * right;
                sum_product += left * right;
            }

            const denom = @sqrt(sum_left * sum_right);
            self.phase_correlation = if (denom > 0.0) sum_product / denom else 0.0;
        }
    }

    pub fn getPeakLevelDb(self: *const AudioMeter) f32 {
        return self.peak_level_db;
    }

    pub fn getRmsLevelDb(self: *const AudioMeter) f32 {
        return self.rms_level_db;
    }

    pub fn getLufs(self: *const AudioMeter) f32 {
        return self.lufs;
    }

    pub fn getPhaseCorrelation(self: *const AudioMeter) f32 {
        return self.phase_correlation;
    }
};

test "WaveformGenerator, SpectrogramGenerator, SpectrumAnalyzer, and AudioMeter" {
    const allocator = std.testing.allocator;
    var samples: [128]f32 = undefined;
    for (0..128) |i| {
        samples[i] = 0.5 * @sin(2.0 * std.math.pi * 8.0 * @as(f32, @floatFromInt(i)) / 64.0);
    }

    var wf = WaveformGenerator.init(allocator, 16, 16);
    const wf_px = try wf.generateFromSamples(&samples, 1);
    defer allocator.free(wf_px);
    try std.testing.expectEqual(@as(usize, 16 * 16 * 4), wf_px.len);

    const st_px = try wf.generateStereo(samples[0..64], samples[64..128]);
    defer allocator.free(st_px);
    try std.testing.expectEqual(@as(usize, 16 * 16 * 4), st_px.len);

    var sg = SpectrogramGenerator.init(allocator, 8, 32, 64);
    const sg_px = try sg.generateFromSamples(&samples, 48000);
    defer allocator.free(sg_px);
    try std.testing.expectEqual(@as(usize, 8 * 32 * 4), sg_px.len);

    var sa = try SpectrumAnalyzer.init(allocator, 64);
    defer sa.deinit();
    const mags = try sa.analyze(samples[0..64]);
    defer allocator.free(mags);
    // Peak should be at bin 8
    try std.testing.expect(mags[8] > mags[0] * 5.0);

    var meter = AudioMeter.init();
    const stereo = [_]f32{ 0.5, 0.5, -0.5, -0.5 };
    meter.update(&stereo, 2);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), meter.getPhaseCorrelation(), 0.001);
    try std.testing.expect(meter.getPeakLevelDb() < 0.0);

    // Direct PNG rendering for waveform and spectrogram
    const wf_png = try wf.renderPng(&samples, 1);
    defer allocator.free(wf_png);
    try std.testing.expect(png.isPng(wf_png));
    var wf_dec = try png.decode(allocator, wf_png);
    defer wf_dec.deinit();
    try std.testing.expectEqual(@as(u32, 16), wf_dec.width);
    try std.testing.expectEqual(@as(u32, 16), wf_dec.height);

    const sg_png = try sg.renderPng(&samples, 48000);
    defer allocator.free(sg_png);
    try std.testing.expect(png.isPng(sg_png));
    var sg_dec = try png.decode(allocator, sg_png);
    defer sg_dec.deinit();
    try std.testing.expectEqual(@as(u32, 8), sg_dec.width);
    try std.testing.expectEqual(@as(u32, 32), sg_dec.height);
}
