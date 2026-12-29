import { existsSync } from 'node:fs'
import { arch, platform } from 'node:os'
import { join } from 'node:path'
import { CString, dlopen, FFIType, ptr, suffix, toArrayBuffer } from 'bun:ffi'

const NAME = 'zig-video'
const LIB_FILE = suffix === 'dll' ? `${NAME}.dll` : `lib${NAME}.${suffix}`

export const Format = {
  Unknown: 0,
  Mp4: 1,
  Mov: 2,
  Webm: 3,
  Matroska: 4,
  Flv: 5,
  MpegTs: 6,
  Ogg: 7,
  Wav: 8,
  Avi: 9,
  Gif: 10,
  Mxf: 11,
  Mjpeg: 12,
} as const

export type FormatCode = (typeof Format)[keyof typeof Format]

export const ScaleAlgo = {
  Nearest: 0,
  Bilinear: 1,
  Bicubic: 2,
  Lanczos: 3,
  Area: 4,
} as const

export type ScaleAlgoCode = (typeof ScaleAlgo)[keyof typeof ScaleAlgo]

export const SubtitleFormat = {
  Unknown: 0,
  Srt: 1,
  Vtt: 2,
  Ass: 3,
  Ttml: 4,
} as const

export type SubtitleFormatCode = (typeof SubtitleFormat)[keyof typeof SubtitleFormat]

export interface ProbeInfo {
  format: FormatCode
  width: number
  height: number
  fpsNum: number
  fpsDen: number
  sampleRate: number
  durationUs: number
  audioChannels: number
  videoTracks: number
  audioTracks: number
  subtitleTracks: number
}

export function platformSlug(): string | null {
  const key = `${platform()}-${arch()}`
  const slugs: Record<string, string> = {
    'darwin-arm64': 'darwin-arm64',
    'darwin-x64': 'darwin-x64',
    'linux-arm64': 'linux-arm64',
    'linux-x64': 'linux-x64',
    'win32-x64': 'windows-x64',
    'win32-arm64': 'windows-arm64',
    'freebsd-x64': 'freebsd-x64',
  }
  return slugs[key] ?? null
}

export function candidatePaths(root = join(import.meta.dir, '..')): string[] {
  const slug = platformSlug()
  const paths = [join(root, 'zig-out', 'lib', LIB_FILE), join(root, 'zig-out', 'bin', LIB_FILE)]
  if (slug) paths.push(join(root, 'prebuilt', slug, LIB_FILE))
  return paths
}

const symbols = {
  zig_video_version_v1: { args: [], returns: FFIType.u32 },
  zig_video_last_error_v1: { args: [], returns: FFIType.ptr },
  zig_video_detect_format_v1: { args: [FFIType.ptr, FFIType.u64], returns: FFIType.u32 },
  zig_video_probe_bytes_v1: { args: [FFIType.ptr, FFIType.u64, FFIType.ptr], returns: FFIType.i32 },
  zig_video_yuv420p_to_rgba_v1: {
    args: [FFIType.ptr, FFIType.ptr, FFIType.ptr, FFIType.u32, FFIType.u32, FFIType.ptr, FFIType.u64],
    returns: FFIType.i32,
  },
  zig_video_rgba_to_yuv420p_v1: {
    args: [FFIType.ptr, FFIType.u32, FFIType.u32, FFIType.ptr, FFIType.ptr, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_encode_mjpeg_v1: {
    args: [FFIType.ptr, FFIType.u32, FFIType.u32, FFIType.u8, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_decode_mjpeg_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_scale_rgba_v1: {
    args: [FFIType.ptr, FFIType.u32, FFIType.u32, FFIType.u32, FFIType.u32, FFIType.u32, FFIType.ptr, FFIType.u64],
    returns: FFIType.i32,
  },
  zig_video_convert_subtitles_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.u32, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_remux_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.u32, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_encode_gif_v1: {
    args: [FFIType.ptr, FFIType.u32, FFIType.u32, FFIType.u32, FFIType.u16, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_decode_gif_frame_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.u32, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_encode_flac_i16_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.u32, FFIType.u16, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_decode_flac_i16_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_segment_cmaf_dir_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.ptr, FFIType.u32, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_measure_loudness_i16_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.u32, FFIType.u16, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_encode_png_v1: {
    args: [FFIType.ptr, FFIType.u32, FFIType.u32, FFIType.u8, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_decode_png_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_apply_cube_lut_rgba_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.ptr, FFIType.u32, FFIType.u32, FFIType.u8],
    returns: FFIType.i32,
  },
  zig_video_extract_thumbnail_png_v1: {
    args: [FFIType.ptr, FFIType.u64, FFIType.u32, FFIType.u32, FFIType.u32, FFIType.u32, FFIType.ptr],
    returns: FFIType.i32,
  },
  zig_video_bytes_free_v1: { args: [FFIType.ptr], returns: FFIType.void },
  zig_video_image_free_v1: { args: [FFIType.ptr], returns: FFIType.void },
  zig_video_audio_i16_free_v1: { args: [FFIType.ptr], returns: FFIType.void },
} as const

function load() {
  const paths = candidatePaths()
  const found = paths.find(p => existsSync(p))
  if (!found) {
    throw new Error(`zig-video: no native library for ${platform()}-${arch()}. Looked in:\n${paths.map(p => `  ${p}`).join('\n')}`)
  }
  return dlopen(found, symbols)
}

const lib = load()

function lastErrorDetail(): string {
  const errPtr = lib.symbols.zig_video_last_error_v1()
  return errPtr ? new CString(errPtr).toString() : ''
}

function copyNativeBytes(dataPtr: number, len: number): Uint8Array {
  if (len === 0 || dataPtr === 0) return new Uint8Array(0)
  return new Uint8Array(toArrayBuffer(dataPtr as any, 0, len)).slice()
}

function assertPositiveDims(width: number, height: number, fnName: string): void {
  if (!Number.isInteger(width) || !Number.isInteger(height) || width <= 0 || height <= 0) {
    throw new RangeError(`zig-video ${fnName}: width and height must be positive integers`)
  }
}

export function version(): number {
  return lib.symbols.zig_video_version_v1()
}

export function detectFormat(bytes: Uint8Array): FormatCode {
  if (bytes.length === 0) return Format.Unknown
  return lib.symbols.zig_video_detect_format_v1(ptr(bytes), bytes.length) as FormatCode
}

export function probe(bytes: Uint8Array): ProbeInfo {
  if (bytes.length === 0) {
    throw new RangeError('zig-video probe: input buffer must not be empty')
  }
  // struct zig_video_probe_info (40 bytes):
  //   0..24: 6x u32 (format, width, height, fps_num, fps_den, sample_rate)
  //   24..32: u64 (duration_us)
  //   32..40: 4x u16 (audio_channels, video_tracks, audio_tracks, subtitle_tracks)
  const outBuf = new ArrayBuffer(40)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_probe_bytes_v1(ptr(bytes), bytes.length, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video probe failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  return {
    format: view.getUint32(0, true) as FormatCode,
    width: view.getUint32(4, true),
    height: view.getUint32(8, true),
    fpsNum: view.getUint32(12, true),
    fpsDen: view.getUint32(16, true),
    sampleRate: view.getUint32(20, true),
    durationUs: Number(view.getBigUint64(24, true)),
    audioChannels: view.getUint16(32, true),
    videoTracks: view.getUint16(34, true),
    audioTracks: view.getUint16(36, true),
    subtitleTracks: view.getUint16(38, true),
  }
}

export function yuv420pToRgba(
  y: Uint8Array,
  u: Uint8Array,
  v: Uint8Array,
  width: number,
  height: number,
): Uint8Array {
  assertPositiveDims(width, height, 'yuv420pToRgba')
  const yNeeded = width * height
  const uvNeeded = Math.ceil(width / 2) * Math.ceil(height / 2)
  if (y.length < yNeeded || u.length < uvNeeded || v.length < uvNeeded) {
    throw new RangeError('zig-video yuv420pToRgba: input plane buffer too small for dimensions')
  }
  const out = new Uint8Array(yNeeded * 4)
  const status = lib.symbols.zig_video_yuv420p_to_rgba_v1(
    ptr(y),
    ptr(u),
    ptr(v),
    width,
    height,
    ptr(out),
    out.length,
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video yuv420pToRgba failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  return out
}

export function rgbaToYuv420p(
  rgba: Uint8Array,
  width: number,
  height: number,
): { y: Uint8Array; u: Uint8Array; v: Uint8Array } {
  assertPositiveDims(width, height, 'rgbaToYuv420p')
  if (rgba.length < width * height * 4) {
    throw new RangeError('zig-video rgbaToYuv420p: RGBA input buffer too small for dimensions')
  }
  const uvSize = Math.ceil(width / 2) * Math.ceil(height / 2)
  const y = new Uint8Array(width * height)
  const u = new Uint8Array(uvSize)
  const v = new Uint8Array(uvSize)
  const status = lib.symbols.zig_video_rgba_to_yuv420p_v1(
    ptr(rgba),
    width,
    height,
    ptr(y),
    ptr(u),
    ptr(v),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video rgbaToYuv420p failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  return { y, u, v }
}

export function encodeMjpeg(rgb24: Uint8Array, width: number, height: number, quality = 85): Uint8Array {
  assertPositiveDims(width, height, 'encodeMjpeg')
  if (rgb24.length < width * height * 3) {
    throw new RangeError('zig-video encodeMjpeg: RGB24 input buffer too small for dimensions')
  }
  const outBuf = new ArrayBuffer(16)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_encode_mjpeg_v1(ptr(rgb24), width, height, quality, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video encodeMjpeg failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const dataPtr = Number(view.getBigUint64(0, true))
  const len = Number(view.getBigUint64(8, true))
  try {
    return copyNativeBytes(dataPtr, len)
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}

export function decodeMjpeg(jpegBytes: Uint8Array): { width: number; height: number; pixels: Uint8Array } {
  if (jpegBytes.length === 0) {
    throw new RangeError('zig-video decodeMjpeg: input buffer must not be empty')
  }
  const outBuf = new ArrayBuffer(24)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_decode_mjpeg_v1(ptr(jpegBytes), jpegBytes.length, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video decodeMjpeg failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const pixelsPtr = Number(view.getBigUint64(0, true))
  const byteLen = Number(view.getBigUint64(8, true))
  const width = view.getUint32(16, true)
  const height = view.getUint32(20, true)
  try {
    return { width, height, pixels: copyNativeBytes(pixelsPtr, byteLen) }
  }
  finally {
    lib.symbols.zig_video_image_free_v1(ptr(outBuf))
  }
}

export interface DecodedAudioI16 {
  sampleRate: number
  channels: number
  bitsPerSample: number
  samples: Int16Array
}

export interface CmafSummary {
  totalBytes: number
  durationMs: number
  videoSegments: number
  audioSegments: number
}

export function encodeFlacI16(samples: Int16Array, sampleRate: number, channels: number): Uint8Array {
  if (samples.length === 0) {
    throw new RangeError('zig-video encodeFlacI16: sample buffer must not be empty')
  }
  if (!Number.isInteger(sampleRate) || sampleRate <= 0) {
    throw new RangeError('zig-video encodeFlacI16: sampleRate must be a positive integer')
  }
  if (!Number.isInteger(channels) || channels < 1 || channels > 8 || (samples.length % channels) !== 0) {
    throw new RangeError('zig-video encodeFlacI16: invalid channel count for sample buffer')
  }
  const outBuf = new ArrayBuffer(16)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_encode_flac_i16_v1(
    ptr(samples),
    samples.length,
    sampleRate,
    channels,
    ptr(outBuf),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video encodeFlacI16 failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const dataPtr = Number(view.getBigUint64(0, true))
  const len = Number(view.getBigUint64(8, true))
  try {
    return copyNativeBytes(dataPtr, len)
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}

export function decodeFlacI16(flacBytes: Uint8Array): DecodedAudioI16 {
  if (flacBytes.length === 0) {
    throw new RangeError('zig-video decodeFlacI16: input buffer must not be empty')
  }
  const outBuf = new ArrayBuffer(24)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_decode_flac_i16_v1(ptr(flacBytes), flacBytes.length, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video decodeFlacI16 failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const samplesPtr = Number(view.getBigUint64(0, true))
  const sampleCount = Number(view.getBigUint64(8, true))
  const sampleRate = view.getUint32(16, true)
  const channels = view.getUint16(20, true)
  const bitsPerSample = view.getUint16(22, true)
  try {
    const bytes = copyNativeBytes(samplesPtr, sampleCount * 2)
    return {
      sampleRate,
      channels,
      bitsPerSample,
      samples: new Int16Array(bytes.buffer, bytes.byteOffset, sampleCount),
    }
  }
  finally {
    lib.symbols.zig_video_audio_i16_free_v1(ptr(outBuf))
  }
}

export function segmentCmafToDir(input: Uint8Array, outDir: string, targetDurationMs = 4000): CmafSummary {
  if (input.length === 0) {
    throw new RangeError('zig-video segmentCmafToDir: input buffer must not be empty')
  }
  if (outDir.length === 0) {
    throw new RangeError('zig-video segmentCmafToDir: outDir must not be empty')
  }
  const dirZ = textEncoder.encode(`${outDir}\0`)
  const outBuf = new ArrayBuffer(24)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_segment_cmaf_dir_v1(
    ptr(input),
    input.length,
    ptr(dirZ),
    targetDurationMs,
    ptr(outBuf),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video segmentCmafToDir failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  return {
    totalBytes: Number(view.getBigUint64(0, true)),
    durationMs: Number(view.getBigUint64(8, true)),
    videoSegments: view.getUint32(16, true),
    audioSegments: view.getUint32(20, true),
  }
}

export interface LoudnessMetrics {
  integratedLufs: number
  momentaryLufs: number
  shortTermLufs: number
  loudnessRange: number
  truePeakDb: number
  samplePeakDb: number
}

export function measureLoudnessI16(samples: Int16Array, sampleRate: number, channels: number): LoudnessMetrics {
  if (samples.length === 0) {
    throw new RangeError('zig-video measureLoudnessI16: sample buffer must not be empty')
  }
  if (!Number.isInteger(sampleRate) || sampleRate <= 0) {
    throw new RangeError('zig-video measureLoudnessI16: sampleRate must be a positive integer')
  }
  if (!Number.isInteger(channels) || channels < 1 || channels > 8 || (samples.length % channels) !== 0) {
    throw new RangeError('zig-video measureLoudnessI16: invalid channel count for sample buffer')
  }
  const outBuf = new ArrayBuffer(48)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_measure_loudness_i16_v1(
    ptr(samples),
    samples.length,
    sampleRate,
    channels,
    ptr(outBuf),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video measureLoudnessI16 failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  return {
    integratedLufs: view.getFloat64(0, true),
    momentaryLufs: view.getFloat64(8, true),
    shortTermLufs: view.getFloat64(16, true),
    loudnessRange: view.getFloat64(24, true),
    truePeakDb: view.getFloat64(32, true),
    samplePeakDb: view.getFloat64(40, true),
  }
}

export function encodePng(
  pixels: Uint8Array,
  width: number,
  height: number,
  channels: 1 | 3 | 4 = 3,
): Uint8Array {
  assertPositiveDims(width, height, 'encodePng')
  if (channels !== 1 && channels !== 3 && channels !== 4) {
    throw new RangeError('zig-video encodePng: channels must be 1, 3, or 4')
  }
  if (pixels.length < width * height * channels) {
    throw new RangeError('zig-video encodePng: pixel buffer too small for dimensions')
  }
  const outBuf = new ArrayBuffer(16)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_encode_png_v1(ptr(pixels), width, height, channels, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video encodePng failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const dataPtr = Number(view.getBigUint64(0, true))
  const len = Number(view.getBigUint64(8, true))
  try {
    return copyNativeBytes(dataPtr, len)
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}

export function decodePng(pngBytes: Uint8Array): { width: number; height: number; pixels: Uint8Array } {
  if (pngBytes.length === 0) {
    throw new RangeError('zig-video decodePng: input buffer must not be empty')
  }
  const outBuf = new ArrayBuffer(24)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_decode_png_v1(ptr(pngBytes), pngBytes.length, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video decodePng failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const pixelsPtr = Number(view.getBigUint64(0, true))
  const byteLen = Number(view.getBigUint64(8, true))
  const width = view.getUint32(16, true)
  const height = view.getUint32(20, true)
  try {
    return { width, height, pixels: copyNativeBytes(pixelsPtr, byteLen) }
  }
  finally {
    lib.symbols.zig_video_image_free_v1(ptr(outBuf))
  }
}

export function applyCubeLutRgba(
  cubeText: string | Uint8Array,
  rgba: Uint8Array,
  width: number,
  height: number,
  tetrahedral = true,
): void {
  assertPositiveDims(width, height, 'applyCubeLutRgba')
  const cubeBytes = typeof cubeText === 'string' ? textEncoder.encode(cubeText) : cubeText
  if (cubeBytes.length === 0) {
    throw new RangeError('zig-video applyCubeLutRgba: LUT input must not be empty')
  }
  if (rgba.length < width * height * 4) {
    throw new RangeError('zig-video applyCubeLutRgba: RGBA buffer too small for dimensions')
  }
  const status = lib.symbols.zig_video_apply_cube_lut_rgba_v1(
    ptr(cubeBytes),
    cubeBytes.length,
    ptr(rgba),
    width,
    height,
    tetrahedral ? 1 : 0,
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video applyCubeLutRgba failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
}

export function extractThumbnailPng(
  input: Uint8Array,
  opts: { maxWidth?: number; maxHeight?: number; gridCols?: number; count?: number } = {},
): Uint8Array {
  if (input.length === 0) {
    throw new RangeError('zig-video extractThumbnailPng: input buffer must not be empty')
  }
  const outBuf = new ArrayBuffer(16)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_extract_thumbnail_png_v1(
    ptr(input),
    input.length,
    opts.maxWidth ?? 0,
    opts.maxHeight ?? 0,
    opts.gridCols ?? 0,
    opts.count ?? 0,
    ptr(outBuf),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video extractThumbnailPng failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const dataPtr = Number(view.getBigUint64(0, true))
  const len = Number(view.getBigUint64(8, true))
  try {
    return copyNativeBytes(dataPtr, len)
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}

export function scaleRgba(
  srcRgba: Uint8Array,
  srcWidth: number,
  srcHeight: number,
  dstWidth: number,
  dstHeight: number,
  algorithm: ScaleAlgoCode = ScaleAlgo.Bilinear,
): Uint8Array {
  assertPositiveDims(srcWidth, srcHeight, 'scaleRgba')
  assertPositiveDims(dstWidth, dstHeight, 'scaleRgba')
  if (srcRgba.length < srcWidth * srcHeight * 4) {
    throw new RangeError('zig-video scaleRgba: source RGBA buffer too small for dimensions')
  }
  const out = new Uint8Array(dstWidth * dstHeight * 4)
  const status = lib.symbols.zig_video_scale_rgba_v1(
    ptr(srcRgba),
    srcWidth,
    srcHeight,
    dstWidth,
    dstHeight,
    algorithm,
    ptr(out),
    out.length,
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video scaleRgba failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  return out
}

const textEncoder = new TextEncoder()
const textDecoder = new TextDecoder()

export function convertSubtitles(input: string | Uint8Array, target: SubtitleFormatCode): string {
  const bytes = typeof input === 'string' ? textEncoder.encode(input) : input
  if (bytes.length === 0) {
    throw new RangeError('zig-video convertSubtitles: input must not be empty')
  }
  const outBuf = new ArrayBuffer(16)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_convert_subtitles_v1(ptr(bytes), bytes.length, target, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video convertSubtitles failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const dataPtr = Number(view.getBigUint64(0, true))
  const len = Number(view.getBigUint64(8, true))
  try {
    return textDecoder.decode(copyNativeBytes(dataPtr, len))
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}

export function remux(input: Uint8Array, target: FormatCode): Uint8Array {
  if (input.length === 0) {
    throw new RangeError('zig-video remux: input buffer must not be empty')
  }
  const outBuf = new ArrayBuffer(16)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_remux_v1(ptr(input), input.length, target, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video remux failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const dataPtr = Number(view.getBigUint64(0, true))
  const len = Number(view.getBigUint64(8, true))
  try {
    return copyNativeBytes(dataPtr, len)
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}

export function encodeGif(
  framesRgb24: Uint8Array[],
  width: number,
  height: number,
  delayCs = 10,
): Uint8Array {
  assertPositiveDims(width, height, 'encodeGif')
  if (framesRgb24.length === 0) {
    throw new RangeError('zig-video encodeGif: at least one frame is required')
  }
  const frameBytes = width * height * 3
  const packed = new Uint8Array(frameBytes * framesRgb24.length)
  for (let i = 0; i < framesRgb24.length; i++) {
    const f = framesRgb24[i]!
    if (f.length < frameBytes) {
      throw new RangeError('zig-video encodeGif: frame RGB24 buffer too small for dimensions')
    }
    packed.set(f.subarray(0, frameBytes), i * frameBytes)
  }
  const outBuf = new ArrayBuffer(16)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_encode_gif_v1(
    ptr(packed),
    framesRgb24.length,
    width,
    height,
    delayCs,
    ptr(outBuf),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video encodeGif failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const dataPtr = Number(view.getBigUint64(0, true))
  const len = Number(view.getBigUint64(8, true))
  try {
    return copyNativeBytes(dataPtr, len)
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}

export function decodeGifFrame(
  gifBytes: Uint8Array,
  frameIndex = 0,
): { width: number; height: number; pixels: Uint8Array } {
  if (gifBytes.length === 0) {
    throw new RangeError('zig-video decodeGifFrame: input buffer must not be empty')
  }
  if (!Number.isInteger(frameIndex) || frameIndex < 0) {
    throw new RangeError('zig-video decodeGifFrame: frameIndex must be a non-negative integer')
  }
  const outBuf = new ArrayBuffer(24)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_decode_gif_frame_v1(
    ptr(gifBytes),
    gifBytes.length,
    frameIndex,
    ptr(outBuf),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video decodeGifFrame failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const pixelsPtr = Number(view.getBigUint64(0, true))
  const byteLen = Number(view.getBigUint64(8, true))
  const width = view.getUint32(16, true)
  const height = view.getUint32(20, true)
  try {
    return { width, height, pixels: copyNativeBytes(pixelsPtr, byteLen) }
  }
  finally {
    lib.symbols.zig_video_image_free_v1(ptr(outBuf))
  }
}

export interface DecodedAudioI16 {
  sampleRate: number
  channels: number
  bitsPerSample: number
  samples: Int16Array
}

export interface CmafSummary {
  totalBytes: number
  durationMs: number
  videoSegments: number
  audioSegments: number
}

export function encodeFlacI16(samples: Int16Array, sampleRate: number, channels: number): Uint8Array {
  if (samples.length === 0) {
    throw new RangeError('zig-video encodeFlacI16: sample buffer must not be empty')
  }
  if (!Number.isInteger(sampleRate) || sampleRate <= 0) {
    throw new RangeError('zig-video encodeFlacI16: sampleRate must be a positive integer')
  }
  if (!Number.isInteger(channels) || channels < 1 || channels > 8 || (samples.length % channels) !== 0) {
    throw new RangeError('zig-video encodeFlacI16: invalid channel count for sample buffer')
  }
  const outBuf = new ArrayBuffer(16)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_encode_flac_i16_v1(
    ptr(samples),
    samples.length,
    sampleRate,
    channels,
    ptr(outBuf),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video encodeFlacI16 failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const dataPtr = Number(view.getBigUint64(0, true))
  const len = Number(view.getBigUint64(8, true))
  try {
    return copyNativeBytes(dataPtr, len)
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}

export function decodeFlacI16(flacBytes: Uint8Array): DecodedAudioI16 {
  if (flacBytes.length === 0) {
    throw new RangeError('zig-video decodeFlacI16: input buffer must not be empty')
  }
  const outBuf = new ArrayBuffer(24)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_decode_flac_i16_v1(ptr(flacBytes), flacBytes.length, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video decodeFlacI16 failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const samplesPtr = Number(view.getBigUint64(0, true))
  const sampleCount = Number(view.getBigUint64(8, true))
  const sampleRate = view.getUint32(16, true)
  const channels = view.getUint16(20, true)
  const bitsPerSample = view.getUint16(22, true)
  try {
    const bytes = copyNativeBytes(samplesPtr, sampleCount * 2)
    return {
      sampleRate,
      channels,
      bitsPerSample,
      samples: new Int16Array(bytes.buffer, bytes.byteOffset, sampleCount),
    }
  }
  finally {
    lib.symbols.zig_video_audio_i16_free_v1(ptr(outBuf))
  }
}

export function segmentCmafToDir(input: Uint8Array, outDir: string, targetDurationMs = 4000): CmafSummary {
  if (input.length === 0) {
    throw new RangeError('zig-video segmentCmafToDir: input buffer must not be empty')
  }
  if (outDir.length === 0) {
    throw new RangeError('zig-video segmentCmafToDir: outDir must not be empty')
  }
  const dirZ = textEncoder.encode(`${outDir}\0`)
  const outBuf = new ArrayBuffer(24)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_segment_cmaf_dir_v1(
    ptr(input),
    input.length,
    ptr(dirZ),
    targetDurationMs,
    ptr(outBuf),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video segmentCmafToDir failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  return {
    totalBytes: Number(view.getBigUint64(0, true)),
    durationMs: Number(view.getBigUint64(8, true)),
    videoSegments: view.getUint32(16, true),
    audioSegments: view.getUint32(20, true),
  }
}

export interface LoudnessMetrics {
  integratedLufs: number
  momentaryLufs: number
  shortTermLufs: number
  loudnessRange: number
  truePeakDb: number
  samplePeakDb: number
}

export function measureLoudnessI16(samples: Int16Array, sampleRate: number, channels: number): LoudnessMetrics {
  if (samples.length === 0) {
    throw new RangeError('zig-video measureLoudnessI16: sample buffer must not be empty')
  }
  if (!Number.isInteger(sampleRate) || sampleRate <= 0) {
    throw new RangeError('zig-video measureLoudnessI16: sampleRate must be a positive integer')
  }
  if (!Number.isInteger(channels) || channels < 1 || channels > 8 || (samples.length % channels) !== 0) {
    throw new RangeError('zig-video measureLoudnessI16: invalid channel count for sample buffer')
  }
  const outBuf = new ArrayBuffer(48)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_measure_loudness_i16_v1(
    ptr(samples),
    samples.length,
    sampleRate,
    channels,
    ptr(outBuf),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video measureLoudnessI16 failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  return {
    integratedLufs: view.getFloat64(0, true),
    momentaryLufs: view.getFloat64(8, true),
    shortTermLufs: view.getFloat64(16, true),
    loudnessRange: view.getFloat64(24, true),
    truePeakDb: view.getFloat64(32, true),
    samplePeakDb: view.getFloat64(40, true),
  }
}

export function encodePng(
  pixels: Uint8Array,
  width: number,
  height: number,
  channels: 1 | 3 | 4 = 3,
): Uint8Array {
  assertPositiveDims(width, height, 'encodePng')
  if (channels !== 1 && channels !== 3 && channels !== 4) {
    throw new RangeError('zig-video encodePng: channels must be 1, 3, or 4')
  }
  if (pixels.length < width * height * channels) {
    throw new RangeError('zig-video encodePng: pixel buffer too small for dimensions')
  }
  const outBuf = new ArrayBuffer(16)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_encode_png_v1(ptr(pixels), width, height, channels, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video encodePng failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const dataPtr = Number(view.getBigUint64(0, true))
  const len = Number(view.getBigUint64(8, true))
  try {
    return copyNativeBytes(dataPtr, len)
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}

export function decodePng(pngBytes: Uint8Array): { width: number; height: number; pixels: Uint8Array } {
  if (pngBytes.length === 0) {
    throw new RangeError('zig-video decodePng: input buffer must not be empty')
  }
  const outBuf = new ArrayBuffer(24)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_decode_png_v1(ptr(pngBytes), pngBytes.length, ptr(outBuf))
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video decodePng failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const pixelsPtr = Number(view.getBigUint64(0, true))
  const byteLen = Number(view.getBigUint64(8, true))
  const width = view.getUint32(16, true)
  const height = view.getUint32(20, true)
  try {
    return { width, height, pixels: copyNativeBytes(pixelsPtr, byteLen) }
  }
  finally {
    lib.symbols.zig_video_image_free_v1(ptr(outBuf))
  }
}

export function applyCubeLutRgba(
  cubeText: string | Uint8Array,
  rgba: Uint8Array,
  width: number,
  height: number,
  tetrahedral = true,
): void {
  assertPositiveDims(width, height, 'applyCubeLutRgba')
  const cubeBytes = typeof cubeText === 'string' ? textEncoder.encode(cubeText) : cubeText
  if (cubeBytes.length === 0) {
    throw new RangeError('zig-video applyCubeLutRgba: LUT input must not be empty')
  }
  if (rgba.length < width * height * 4) {
    throw new RangeError('zig-video applyCubeLutRgba: RGBA buffer too small for dimensions')
  }
  const status = lib.symbols.zig_video_apply_cube_lut_rgba_v1(
    ptr(cubeBytes),
    cubeBytes.length,
    ptr(rgba),
    width,
    height,
    tetrahedral ? 1 : 0,
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video applyCubeLutRgba failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
}

export function extractThumbnailPng(
  input: Uint8Array,
  opts: { maxWidth?: number; maxHeight?: number; gridCols?: number; count?: number } = {},
): Uint8Array {
  if (input.length === 0) {
    throw new RangeError('zig-video extractThumbnailPng: input buffer must not be empty')
  }
  const outBuf = new ArrayBuffer(16)
  const view = new DataView(outBuf)
  const status = lib.symbols.zig_video_extract_thumbnail_png_v1(
    ptr(input),
    input.length,
    opts.maxWidth ?? 0,
    opts.maxHeight ?? 0,
    opts.gridCols ?? 0,
    opts.count ?? 0,
    ptr(outBuf),
  )
  if (status !== 0) {
    const detail = lastErrorDetail()
    throw new Error(`zig-video extractThumbnailPng failed (status ${status})${detail ? `: ${detail}` : ''}`)
  }
  const dataPtr = Number(view.getBigUint64(0, true))
  const len = Number(view.getBigUint64(8, true))
  try {
    return copyNativeBytes(dataPtr, len)
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}
