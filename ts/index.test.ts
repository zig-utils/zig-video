import { describe, expect, it } from 'bun:test'
import { decodeMjpeg, detectFormat, encodeMjpeg, Format, probe, rgbaToYuv420p, version, yuv420pToRgba } from './index.ts'

describe('zig-video FFI', () => {
  it('returns version >= 100', () => {
    expect(version()).toBeGreaterThanOrEqual(100)
  })

  it('detects known container magic bytes and rejects corrupt inputs', () => {
    const ftyp = new Uint8Array([0, 0, 0, 20, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d, 0, 0, 0, 0])
    expect(detectFormat(ftyp)).toBe(Format.Mp4)

    const flvHeader = new Uint8Array([0x46, 0x4c, 0x56, 0x01, 0x05, 0x00, 0x00, 0x00, 0x09, 0, 0, 0, 0])
    expect(detectFormat(flvHeader)).toBe(Format.Flv)
    const flvInfo = probe(flvHeader)
    expect(flvInfo.format).toBe(Format.Flv)
    expect(flvInfo.videoTracks).toBe(1)
    expect(flvInfo.audioTracks).toBe(1)

    expect(() => probe(new Uint8Array([1, 2, 3, 4]))).toThrow()
  })

  it('round-trips RGBA <-> YUV420p pixel buffers', () => {
    const rgba = new Uint8Array([
      190, 110, 60, 255, 190, 110, 60, 255,
      190, 110, 60, 255, 190, 110, 60, 255,
    ])
    const yuv = rgbaToYuv420p(rgba, 2, 2)
    expect(yuv.y.length).toBe(4)
    expect(yuv.u.length).toBe(1)
    expect(yuv.v.length).toBe(1)

    const back = yuv420pToRgba(yuv.y, yuv.u, yuv.v, 2, 2)
    expect(back.length).toBe(16)
    expect(Math.abs(back[0]! - 190)).toBeLessThanOrEqual(4)
    expect(Math.abs(back[1]! - 110)).toBeLessThanOrEqual(4)
    expect(Math.abs(back[2]! - 60)).toBeLessThanOrEqual(4)
    expect(back[3]).toBe(255)
  })

  it('encodes and decodes Baseline MJPEG frames via C ABI', () => {
    const w = 16
    const h = 16
    const rgb = new Uint8Array(w * h * 3)
    for (let i = 0; i < w * h; i++) {
      rgb[i * 3] = 210
      rgb[i * 3 + 1] = 120
      rgb[i * 3 + 2] = 70
    }
    const jpeg = encodeMjpeg(rgb, w, h, 95)
    expect(jpeg[0]).toBe(0xff)
    expect(jpeg[1]).toBe(0xd8)
    expect(detectFormat(jpeg)).toBe(Format.Mjpeg)

    const probed = probe(jpeg)
    expect(probed.width).toBe(w)
    expect(probed.height).toBe(h)

    const decoded = decodeMjpeg(jpeg)
    expect(decoded.width).toBe(w)
    expect(decoded.height).toBe(h)
    expect(decoded.pixels.length).toBe(w * h * 3)
    expect(Math.abs(decoded.pixels[0]! - 210)).toBeLessThanOrEqual(5)
    expect(Math.abs(decoded.pixels[1]! - 120)).toBeLessThanOrEqual(5)
    expect(Math.abs(decoded.pixels[2]! - 70)).toBeLessThanOrEqual(5)
  })
})
