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
    if (!ok) {
        return 10;
    }

    uint8_t scaled_rgba[4 * 4 * 4] = {0};
    if (zig_video_scale_rgba_v1(rgba_in, 2, 2, 4, 4, ZIG_VIDEO_SCALE_BILINEAR, scaled_rgba, sizeof scaled_rgba) != ZIG_VIDEO_OK) {
        return 11;
    }
    if (scaled_rgba[0] != 180 || scaled_rgba[3] != 255) {
        return 12;
    }

    const char *srt = "1\n00:00:01,000 --> 00:00:02,000\nSmoke\n";
    zig_video_bytes vtt = {0};
    if (zig_video_convert_subtitles_v1((const uint8_t *)srt, 38, ZIG_VIDEO_SUBTITLE_VTT, &vtt) != ZIG_VIDEO_OK || vtt.len < 6) {
        zig_video_bytes_free_v1(&vtt);
        return 13;
    }
    int vtt_ok = (vtt.data[0] == 'W' && vtt.data[1] == 'E' && vtt.data[2] == 'B' && vtt.data[3] == 'V');
    zig_video_bytes_free_v1(&vtt);
    if (!vtt_ok) {
        return 14;
    }

    const uint8_t gif_rgb[2 * 2 * 3] = {
        220, 40, 40, 220, 40, 40,
        40, 220, 40, 40, 220, 40,
    };
    zig_video_bytes gif = {0};
    if (zig_video_encode_gif_v1(gif_rgb, 1, 2, 2, 10, &gif) != ZIG_VIDEO_OK || gif.len < 13) {
        zig_video_bytes_free_v1(&gif);
        return 15;
    }
    zig_video_image_rgb24 gif_dec = {0};
    if (zig_video_decode_gif_frame_v1(gif.data, gif.len, 0, &gif_dec) != ZIG_VIDEO_OK) {
        zig_video_bytes_free_v1(&gif);
        return 16;
    }
    int gif_ok = (gif_dec.width == 2 && gif_dec.height == 2 && gif_dec.byte_len == 12);
    zig_video_image_free_v1(&gif_dec);
    zig_video_bytes_free_v1(&gif);
    if (!gif_ok) {
        return 17;
    }

    zig_video_bytes bad_remux = {0};
    if (zig_video_remux_v1(junk, sizeof junk, ZIG_VIDEO_FORMAT_MP4, &bad_remux) == ZIG_VIDEO_OK) {
        zig_video_bytes_free_v1(&bad_remux);
        return 18;
    }

    int16_t pcm_in[64];
    for (int i = 0; i < 32; i++) {
        pcm_in[i * 2] = (int16_t)(i * 250 - 4000);
        pcm_in[i * 2 + 1] = (int16_t)(4000 - i * 250);
    }
    zig_video_bytes flac = {0};
    if (zig_video_encode_flac_i16_v1(pcm_in, 64, 48000, 2, &flac) != ZIG_VIDEO_OK || flac.len < 42) {
        zig_video_bytes_free_v1(&flac);
        return 19;
    }
    zig_video_audio_i16 audio_dec = {0};
    if (zig_video_decode_flac_i16_v1(flac.data, flac.len, &audio_dec) != ZIG_VIDEO_OK) {
        zig_video_bytes_free_v1(&flac);
        return 20;
    }
    int flac_ok = (audio_dec.sample_rate == 48000 && audio_dec.channels == 2 &&
        audio_dec.sample_count == 64 && audio_dec.samples[0] == pcm_in[0] &&
        audio_dec.samples[63] == pcm_in[63]);
    zig_video_audio_i16_free_v1(&audio_dec);
    zig_video_bytes_free_v1(&flac);
    if (!flac_ok) {
        return 21;
    }

    zig_video_loudness loudness = {0};
    if (zig_video_measure_loudness_i16_v1(pcm_in, 64, 48000, 2, &loudness) != ZIG_VIDEO_OK) {
        return 22;
    }
    if (!(loudness.sample_peak_db < 0.0 && loudness.sample_peak_db > -30.0)) {
        return 23;
    }

    zig_video_bytes png = {0};
    if (zig_video_encode_png_v1(gif_rgb, 2, 2, 3, &png) != ZIG_VIDEO_OK || png.len < 20) {
        zig_video_bytes_free_v1(&png);
        return 24;
    }
    zig_video_image_rgb24 png_dec = {0};
    if (zig_video_decode_png_v1(png.data, png.len, &png_dec) != ZIG_VIDEO_OK) {
        zig_video_bytes_free_v1(&png);
        return 25;
    }
    int png_ok = (png_dec.width == 2 && png_dec.height == 2 && png_dec.byte_len == 12 &&
        png_dec.pixels[0] == 220 && png_dec.pixels[10] == 220);
    zig_video_image_free_v1(&png_dec);
    zig_video_bytes_free_v1(&png);
    if (!png_ok) {
        return 26;
    }

    uint8_t yuv_a[16 * 16 * 3 / 2];
    uint8_t yuv_b[16 * 16 * 3 / 2];
    for (size_t i = 0; i < sizeof yuv_a; i++) {
        yuv_a[i] = 100;
        yuv_b[i] = 110;
    }
    zig_video_psnr psnr = {0};
    if (zig_video_psnr_yuv420p_v1(yuv_a, yuv_b, sizeof yuv_a, 16, 16, 8, &psnr) != ZIG_VIDEO_OK) {
        return 27;
    }
    if (!(psnr.mse_y > 99.0 && psnr.mse_y < 101.0)) {
        return 28;
    }

    zig_video_ssim ssim = {0};
    if (zig_video_ssim_yuv420p_v1(yuv_a, yuv_a, sizeof yuv_a, 16, 16, &ssim) != ZIG_VIDEO_OK) {
        return 29;
    }
    if (!(ssim.average > 0.999 && ssim.average <= 1.001)) {
        return 30;
    }

    uint8_t dark_luma[16 * 16];
    for (size_t i = 0; i < sizeof dark_luma; i++) {
        dark_luma[i] = 10;
    }
    zig_video_black_frame bf = {0};
    if (zig_video_detect_black_frame_v1(dark_luma, sizeof dark_luma, 16, 16, 32.0f, 0.98f, &bf) != ZIG_VIDEO_OK) {
        return 31;
    }
    if (!bf.is_black || bf.max_brightness != 10) {
        return 32;
    }

    const uint8_t hdr8[8] = { 192, 192, 192, 220, 128, 128, 128, 160 };
    uint8_t sdr8[8] = {0};
    if (zig_video_tonemap_rgba8_v1(
            hdr8, sdr8, 2, 1,
            ZIG_VIDEO_HDR_TRANSFER_PQ, ZIG_VIDEO_GAMUT_BT2020, ZIG_VIDEO_TONEMAP_BT2390,
            1000.0f, 100.0f) != ZIG_VIDEO_OK) {
        return 33;
    }
    if (!(sdr8[0] > sdr8[4] && sdr8[3] == 220 && sdr8[7] == 160)) {
        return 34;
    }

    const uint16_t hdr16[8] = { 49270, 49270, 49270, 65535, 32000, 18000, 9000, 32768 };
    uint8_t sdr16[8] = {0};
    if (zig_video_tonemap_rgba16_v1(
            hdr16, sdr16, 2, 1,
            ZIG_VIDEO_HDR_TRANSFER_PQ, ZIG_VIDEO_GAMUT_BT2020, ZIG_VIDEO_TONEMAP_ACES,
            1000.0f, 100.0f) != ZIG_VIDEO_OK) {
        return 35;
    }
    if (!(sdr16[0] >= 240 && sdr16[3] == 255 && sdr16[7] == 128)) {
        return 36;
    }
    return 0;
}
