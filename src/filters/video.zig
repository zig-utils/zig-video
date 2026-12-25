// Home Video Library - Video Filters
// Re-exports all video filter modules

pub const scale = @import("video/scale.zig");
pub const crop = @import("video/crop.zig");
pub const color = @import("video/color.zig");
pub const colorspace = @import("video/colorspace.zig");
pub const transform = @import("video/transform.zig");
pub const convolution = @import("video/convolution.zig");
pub const deinterlace = @import("video/deinterlace.zig");
pub const denoise = @import("video/denoise.zig");

// Scale filter
pub const ScaleFilter = scale.ScaleFilter;
pub const ScaleAlgorithm = scale.ScaleAlgorithm;

// Crop filter
pub const CropFilter = crop.CropFilter;

// Color filters
pub const ColorFilter = color.ColorFilter;
pub const ColorAdjustment = color.ColorAdjustment;
pub const InvertFilter = color.InvertFilter;
pub const GrayscaleFilter = color.GrayscaleFilter;

// Color space conversion
pub const ColorSpaceConverter = colorspace.ColorSpaceConverter;
pub const ColorStandard = colorspace.ColorStandard;
pub const yuv420pToRgb24 = colorspace.yuv420pToRgb24;
pub const rgb24ToYuv420p = colorspace.rgb24ToYuv420p;
pub const yuv420pToRgba32 = colorspace.yuv420pToRgba32;

// Transform filters
pub const RotateFilter = transform.RotateFilter;
pub const RotationAngle = transform.RotationAngle;
pub const FlipFilter = transform.FlipFilter;
pub const FlipDirection = transform.FlipDirection;
pub const TransposeFilter = transform.TransposeFilter;

// Convolution filters (blur, sharpen, edge detection)
pub const ConvolutionFilter = convolution.ConvolutionFilter;
pub const Kernel = convolution.Kernel;
pub const Kernels = convolution.Kernels;
pub const BlurFilter = convolution.BlurFilter;
pub const SharpenFilter = convolution.SharpenFilter;
pub const EdgeDetectionFilter = convolution.EdgeDetectionFilter;
pub const EdgeDetectionMode = convolution.EdgeDetectionMode;

// Deinterlace filters
pub const DeinterlaceFilter = deinterlace.DeinterlaceFilter;
pub const DeinterlaceMethod = deinterlace.DeinterlaceMethod;
pub const FieldOrder = deinterlace.FieldOrder;
pub const FieldSeparator = deinterlace.FieldSeparator;

// Denoise filters
pub const DenoiseFilter = denoise.DenoiseFilter;
pub const DenoiseMethod = denoise.DenoiseMethod;

// ============================================================================
// Tests
// ============================================================================

test "Video filters execute on real VideoFrame buffers" {
    const std = @import("std");
    const VideoFrame = @import("../core/frame.zig").VideoFrame;
    const allocator = std.testing.allocator;

    var rgb = try VideoFrame.init(allocator, 8, 8, .rgb24);
    defer rgb.deinit();
    for (0..8) |y| {
        for (0..8) |x| {
            rgb.setPixelRGBA(@intCast(x), @intCast(y), .{
                @intCast(x * 30),
                @intCast(y * 30),
                128,
                255,
            });
        }
    }

    // Scale (nearest & bilinear)
    const scaler = ScaleFilter.init(allocator, 4, 4, .bilinear);
    var scaled = try scaler.apply(&rgb);
    defer scaled.deinit();
    try std.testing.expectEqual(@as(u32, 4), scaled.width);
    try std.testing.expectEqual(@as(u32, 4), scaled.height);

    // Crop
    const cropper = CropFilter.init(allocator, 2, 2, 4, 4);
    var cropped = try cropper.apply(&rgb);
    defer cropped.deinit();
    try std.testing.expectEqual(@as(u32, 4), cropped.width);
    const p = cropped.getPixelRGBA(0, 0).?;
    try std.testing.expectEqual(@as(u8, 60), p[0]);
    try std.testing.expectEqual(@as(u8, 60), p[1]);

    // Invert
    const inverter = InvertFilter.init(allocator);
    var inverted = try inverter.apply(&rgb);
    defer inverted.deinit();
    try std.testing.expectEqual(@as(u8, 255), inverted.getPixelRGBA(0, 0).?[0]);
    try std.testing.expectEqual(@as(u8, 127), inverted.getPixelRGBA(0, 0).?[2]);

    // Color adjustment
    const color_filter = ColorFilter.init(allocator, .{ .brightness = 0.1, .contrast = 1.0, .saturation = 1.0 });
    var brightened = try color_filter.apply(&rgb);
    defer brightened.deinit();
    try std.testing.expect(brightened.getPixelRGBA(0, 0).?[0] > 0);

    // Rotate & Flip
    const rotator = RotateFilter.init(allocator, .rotate_90);
    var rotated = try rotator.apply(&rgb);
    defer rotated.deinit();
    try std.testing.expectEqual(@as(u32, 8), rotated.width);

    const flipper = FlipFilter.init(allocator, .horizontal);
    var flipped = try flipper.apply(&rgb);
    defer flipped.deinit();
    try std.testing.expectEqual(@as(u8, 210), flipped.getPixelRGBA(0, 0).?[0]);

    // Convolution blur
    const blur = BlurFilter.init(allocator, 1);
    var blurred = try blur.apply(&rgb);
    defer blurred.deinit();
    try std.testing.expectEqual(@as(u32, 8), blurred.width);

    // Deinterlace
    const deint = DeinterlaceFilter.initWithFieldOrder(allocator, .bob, .top_first);
    var deinterlaced = try deint.apply(&rgb);
    defer deinterlaced.deinit();
    try std.testing.expectEqual(@as(u32, 8), deinterlaced.height);

    // Denoise
    var denoiser = DenoiseFilter.init(allocator, .median, 0.5);
    defer denoiser.deinit();
    var denoised = try denoiser.apply(&rgb);
    defer denoised.deinit();
    try std.testing.expectEqual(@as(u32, 8), denoised.width);

    // Colorspace RGB -> YUV420p -> RGB
    var yuv = try rgb24ToYuv420p(allocator, &rgb);
    defer yuv.deinit();
    try std.testing.expectEqual(@as(u32, 8), yuv.width);
    var back_rgb = try yuv420pToRgb24(allocator, &yuv);
    defer back_rgb.deinit();
    try std.testing.expectEqual(@as(u32, 8), back_rgb.width);
}
