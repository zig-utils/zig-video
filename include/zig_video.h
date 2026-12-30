#ifndef ZIG_VIDEO_H
#define ZIG_VIDEO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum zig_video_status {
    ZIG_VIDEO_OK = 0,
    ZIG_VIDEO_INVALID_ARGUMENT = 1,
    ZIG_VIDEO_IO_ERROR = 2,
    ZIG_VIDEO_INVALID_FORMAT = 3,
    ZIG_VIDEO_UNSUPPORTED_FORMAT = 4,
    ZIG_VIDEO_OUT_OF_MEMORY = 5,
    ZIG_VIDEO_BUFFER_TOO_SMALL = 6,
} zig_video_status;

typedef enum zig_video_format {
    ZIG_VIDEO_FORMAT_UNKNOWN = 0,
    ZIG_VIDEO_FORMAT_MP4 = 1,
    ZIG_VIDEO_FORMAT_MOV = 2,
    ZIG_VIDEO_FORMAT_WEBM = 3,
    ZIG_VIDEO_FORMAT_MATROSKA = 4,
    ZIG_VIDEO_FORMAT_FLV = 5,
    ZIG_VIDEO_FORMAT_MPEGTS = 6,
    ZIG_VIDEO_FORMAT_OGG = 7,
    ZIG_VIDEO_FORMAT_WAV = 8,
    ZIG_VIDEO_FORMAT_AVI = 9,
    ZIG_VIDEO_FORMAT_GIF = 10,
    ZIG_VIDEO_FORMAT_MXF = 11,
    ZIG_VIDEO_FORMAT_MJPEG = 12,
} zig_video_format;

typedef enum zig_video_scale_algo {
    ZIG_VIDEO_SCALE_NEAREST = 0,
    ZIG_VIDEO_SCALE_BILINEAR = 1,
    ZIG_VIDEO_SCALE_BICUBIC = 2,
    ZIG_VIDEO_SCALE_LANCZOS = 3,
    ZIG_VIDEO_SCALE_AREA = 4,
} zig_video_scale_algo;

typedef enum zig_video_subtitle_format {
    ZIG_VIDEO_SUBTITLE_UNKNOWN = 0,
    ZIG_VIDEO_SUBTITLE_SRT = 1,
    ZIG_VIDEO_SUBTITLE_VTT = 2,
    ZIG_VIDEO_SUBTITLE_ASS = 3,
    ZIG_VIDEO_SUBTITLE_TTML = 4,
} zig_video_subtitle_format;

typedef enum zig_video_hdr_transfer {
    ZIG_VIDEO_HDR_TRANSFER_PQ = 0,
    ZIG_VIDEO_HDR_TRANSFER_HLG = 1,
    ZIG_VIDEO_HDR_TRANSFER_LINEAR = 2,
} zig_video_hdr_transfer;

typedef enum zig_video_color_gamut {
    ZIG_VIDEO_GAMUT_BT2020 = 0,
    ZIG_VIDEO_GAMUT_DCI_P3 = 1,
    ZIG_VIDEO_GAMUT_BT709 = 2,
} zig_video_color_gamut;

typedef enum zig_video_tonemap_op {
    ZIG_VIDEO_TONEMAP_BT2390 = 0,
    ZIG_VIDEO_TONEMAP_ACES = 1,
    ZIG_VIDEO_TONEMAP_HABLE = 2,
    ZIG_VIDEO_TONEMAP_REINHARD = 3,
    ZIG_VIDEO_TONEMAP_MOBIUS = 4,
} zig_video_tonemap_op;

typedef struct zig_video_probe_info {
    uint32_t format;
    uint32_t width;
    uint32_t height;
    uint32_t fps_num;
    uint32_t fps_den;
    uint32_t sample_rate;
    uint64_t duration_us;
    uint16_t audio_channels;
    uint16_t video_tracks;
    uint16_t audio_tracks;
    uint16_t subtitle_tracks;
} zig_video_probe_info;

uint32_t zig_video_version_v1(void);
const char *zig_video_last_error_v1(void);

uint32_t zig_video_detect_format_v1(const uint8_t *bytes, size_t len);

zig_video_status zig_video_probe_bytes_v1(
    const uint8_t *bytes,
    size_t len,
    zig_video_probe_info *out_info
);

zig_video_status zig_video_yuv420p_to_rgba_v1(
    const uint8_t *y_plane,
    const uint8_t *u_plane,
    const uint8_t *v_plane,
    uint32_t width,
    uint32_t height,
    uint8_t *out_rgba,
    size_t out_len
);

typedef struct zig_video_image_rgb24 {
    uint8_t *pixels;
    size_t byte_len;
    uint32_t width;
    uint32_t height;
} zig_video_image_rgb24;

typedef struct zig_video_bytes {
    uint8_t *data;
    size_t len;
} zig_video_bytes;

typedef struct zig_video_audio_i16 {
    int16_t *samples;
    size_t sample_count;
    uint32_t sample_rate;
    uint16_t channels;
    uint16_t bits_per_sample;
} zig_video_audio_i16;

typedef struct zig_video_cmaf_summary {
    uint64_t total_bytes;
    uint64_t duration_ms;
    uint32_t video_segments;
    uint32_t audio_segments;
} zig_video_cmaf_summary;

typedef struct zig_video_loudness {
    double integrated_lufs;
    double momentary_lufs;
    double short_term_lufs;
    double loudness_range;
    double true_peak_db;
    double sample_peak_db;
} zig_video_loudness;

typedef struct zig_video_psnr {
    double y;
    double u;
    double v;
    double average;
    double mse_y;
    double mse_u;
    double mse_v;
} zig_video_psnr;

typedef struct zig_video_ssim {
    double y;
    double u;
    double v;
    double average;
} zig_video_ssim;

typedef struct zig_video_black_frame {
    float average_brightness;
    float black_pixel_ratio;
    uint8_t is_black;
    uint8_t min_brightness;
    uint8_t max_brightness;
    uint8_t _reserved;
} zig_video_black_frame;

zig_video_status zig_video_rgba_to_yuv420p_v1(
    const uint8_t *rgba,
    uint32_t width,
    uint32_t height,
    uint8_t *out_y,
    uint8_t *out_u,
    uint8_t *out_v
);

zig_video_status zig_video_encode_mjpeg_v1(
    const uint8_t *rgb24,
    uint32_t width,
    uint32_t height,
    uint8_t quality,
    zig_video_bytes *out_jpeg
);

zig_video_status zig_video_decode_mjpeg_v1(
    const uint8_t *jpeg_bytes,
    size_t len,
    zig_video_image_rgb24 *out_image
);

zig_video_status zig_video_scale_rgba_v1(
    const uint8_t *src_rgba,
    uint32_t src_width,
    uint32_t src_height,
    uint32_t dst_width,
    uint32_t dst_height,
    uint32_t algorithm,
    uint8_t *out_rgba,
    size_t out_len
);

zig_video_status zig_video_convert_subtitles_v1(
    const uint8_t *input,
    size_t input_len,
    uint32_t target_format,
    zig_video_bytes *out_bytes
);

zig_video_status zig_video_remux_v1(
    const uint8_t *input,
    size_t input_len,
    uint32_t target_format,
    zig_video_bytes *out_bytes
);

zig_video_status zig_video_encode_gif_v1(
    const uint8_t *rgb24_frames,
    uint32_t frame_count,
    uint32_t width,
    uint32_t height,
    uint16_t delay_cs,
    zig_video_bytes *out_bytes
);

zig_video_status zig_video_decode_gif_frame_v1(
    const uint8_t *gif_bytes,
    size_t len,
    uint32_t frame_index,
    zig_video_image_rgb24 *out_image
);

zig_video_status zig_video_encode_flac_i16_v1(
    const int16_t *samples,
    size_t sample_count,
    uint32_t sample_rate,
    uint16_t channels,
    zig_video_bytes *out_bytes
);

zig_video_status zig_video_decode_flac_i16_v1(
    const uint8_t *flac_bytes,
    size_t len,
    zig_video_audio_i16 *out_audio
);

zig_video_status zig_video_segment_cmaf_dir_v1(
    const uint8_t *input,
    size_t input_len,
    const char *out_dir,
    uint32_t target_duration_ms,
    zig_video_cmaf_summary *out_summary
);

zig_video_status zig_video_measure_loudness_i16_v1(
    const int16_t *samples,
    size_t sample_count,
    uint32_t sample_rate,
    uint16_t channels,
    zig_video_loudness *out_loudness
);

zig_video_status zig_video_encode_png_v1(
    const uint8_t *pixels,
    uint32_t width,
    uint32_t height,
    uint8_t channels,
    zig_video_bytes *out_bytes
);

zig_video_status zig_video_decode_png_v1(
    const uint8_t *png_bytes,
    size_t len,
    zig_video_image_rgb24 *out_image
);

zig_video_status zig_video_apply_cube_lut_rgba_v1(
    const uint8_t *cube_text,
    size_t cube_len,
    uint8_t *rgba_inplace,
    uint32_t width,
    uint32_t height,
    uint8_t use_tetrahedral
);

zig_video_status zig_video_extract_thumbnail_png_v1(
    const uint8_t *input,
    size_t input_len,
    uint32_t max_width,
    uint32_t max_height,
    uint32_t grid_cols,
    uint32_t count,
    zig_video_bytes *out_png
);

zig_video_status zig_video_psnr_yuv420p_v1(
    const uint8_t *reference,
    const uint8_t *distorted,
    size_t byte_len,
    uint32_t width,
    uint32_t height,
    uint8_t bit_depth,
    zig_video_psnr *out_psnr
);

zig_video_status zig_video_ssim_yuv420p_v1(
    const uint8_t *reference,
    const uint8_t *distorted,
    size_t byte_len,
    uint32_t width,
    uint32_t height,
    zig_video_ssim *out_ssim
);

zig_video_status zig_video_detect_black_frame_v1(
    const uint8_t *luma,
    size_t byte_len,
    uint32_t width,
    uint32_t height,
    float threshold,
    float black_ratio_threshold,
    zig_video_black_frame *out_result
);

zig_video_status zig_video_tonemap_rgba8_v1(
    const uint8_t *src_rgba,
    uint8_t *dst_rgba,
    uint32_t width,
    uint32_t height,
    uint8_t transfer,
    uint8_t gamut,
    uint8_t op,
    float source_peak_nits,
    float target_peak_nits
);

zig_video_status zig_video_tonemap_rgba16_v1(
    const uint16_t *src_rgba16,
    uint8_t *dst_rgba8,
    uint32_t width,
    uint32_t height,
    uint8_t transfer,
    uint8_t gamut,
    uint8_t op,
    float source_peak_nits,
    float target_peak_nits
);

void zig_video_bytes_free_v1(zig_video_bytes *buf);
void zig_video_image_free_v1(zig_video_image_rgb24 *image);
void zig_video_audio_i16_free_v1(zig_video_audio_i16 *audio);

#ifdef __cplusplus
}
#endif

#endif /* ZIG_VIDEO_H */
