import { existsSync } from 'node:fs'
import { arch, platform } from 'node:os'
import { join } from 'node:path'
import { CString, dlopen, FFIType, ptr, read, suffix } from 'bun:ffi'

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
  zig_video_bytes_free_v1: { args: [FFIType.ptr], returns: FFIType.void },
  zig_video_image_free_v1: { args: [FFIType.ptr], returns: FFIType.void },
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

export function version(): number {
  return lib.symbols.zig_video_version_v1()
}

export function detectFormat(bytes: Uint8Array): FormatCode {
  if (bytes.length === 0) return Format.Unknown
  return lib.symbols.zig_video_detect_format_v1(ptr(bytes), bytes.length) as FormatCode
}

export function probe(bytes: Uint8Array): ProbeInfo {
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
  const out = new Uint8Array(width * height * 4)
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
    const out = new Uint8Array(len)
    for (let i = 0; i < len; i++) out[i] = read.u8(dataPtr as any, i)
    return out
  }
  finally {
    lib.symbols.zig_video_bytes_free_v1(ptr(outBuf))
  }
}

export function decodeMjpeg(jpegBytes: Uint8Array): { width: number; height: number; pixels: Uint8Array } {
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
    const pixels = new Uint8Array(byteLen)
    for (let i = 0; i < byteLen; i++) pixels[i] = read.u8(pixelsPtr as any, i)
    return { width, height, pixels }
  }
  finally {
    lib.symbols.zig_video_image_free_v1(ptr(outBuf))
  }
}
