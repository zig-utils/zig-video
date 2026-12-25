#include <stdio.h>
#include "zig_video.h"

int main(void) {
    if (zig_video_version_v1() < 100) {
        fprintf(stderr, "unexpected version: %u\n", zig_video_version_v1());
        return 1;
    }

    zig_video_probe_info info = {0};
    if (zig_video_probe_bytes_v1(NULL, 0, &info) != ZIG_VIDEO_INVALID_ARGUMENT) {
        return 2;
    }

    const uint8_t junk[8] = { 1, 2, 3, 4, 5, 6, 7, 8 };
    if (zig_video_detect_format_v1(junk, sizeof junk) != ZIG_VIDEO_FORMAT_UNKNOWN) {
        return 3;
    }
    if (zig_video_probe_bytes_v1(junk, sizeof junk, &info) == ZIG_VIDEO_OK) {
        return 4;
    }

    const uint8_t rgba_in[16] = {
        180, 90, 40, 255, 180, 90, 40, 255,
        180, 90, 40, 255, 180, 90, 40, 255,
    };
    uint8_t y[4] = {0};
    uint8_t u[1] = {0};
    uint8_t v[1] = {0};
    uint8_t rgba_out[16] = {0};
    if (zig_video_rgba_to_yuv420p_v1(rgba_in, 2, 2, y, u, v) != ZIG_VIDEO_OK) {
        return 5;
    }
    if (zig_video_yuv420p_to_rgba_v1(y, u, v, 2, 2, rgba_out, sizeof rgba_out) != ZIG_VIDEO_OK) {
        return 6;
    }
    if (rgba_out[3] != 255) {
        return 7;
    }

    uint8_t rgb8x8[8 * 8 * 3];
    for (int i = 0; i < 8 * 8; i++) {
        rgb8x8[i * 3 + 0] = 200;
        rgb8x8[i * 3 + 1] = 100;
        rgb8x8[i * 3 + 2] = 50;
    }
    zig_video_bytes jpeg = {0};
    if (zig_video_encode_mjpeg_v1(rgb8x8, 8, 8, 90, &jpeg) != ZIG_VIDEO_OK || jpeg.len == 0) {
        return 8;
    }
    zig_video_image_rgb24 decoded = {0};
    if (zig_video_decode_mjpeg_v1(jpeg.data, jpeg.len, &decoded) != ZIG_VIDEO_OK) {
        zig_video_bytes_free_v1(&jpeg);
        return 9;
    }
    int ok = (decoded.width == 8 && decoded.height == 8 && decoded.byte_len == 8 * 8 * 3);
    zig_video_image_free_v1(&decoded);
    zig_video_bytes_free_v1(&jpeg);
    return ok ? 0 : 10;
}
