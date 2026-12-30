import { describe, expect, it } from 'bun:test'
import {
  applyCubeLutRgba,
  calculatePsnrYuv420p,
  calculateSsimYuv420p,
  ColorGamut,
  convertSubtitles,
  decodeFlacI16,
  decodeGifFrame,
  decodeMjpeg,
  decodePng,
  detectBlackFrame,
  detectFormat,
  encodeFlacI16,
  encodeGif,
  encodeMjpeg,
  encodePng,
  extractThumbnailPng,
  Format,
  HdrTransfer,
  measureLoudnessI16,
  probe,
  remux,
  rgbaToYuv420p,
  ScaleAlgo,
  scaleRgba,
  segmentCmafToDir,
  SubtitleFormat,
  ToneMapOperator,
  toneMapRgba8,
  toneMapRgba16,
  version,
  yuv420pToRgba,
} from './index.ts'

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

  it('scales RGBA frames and rejects undersized buffers', () => {
    const src = new Uint8Array([
      100, 150, 200, 255, 100, 150, 200, 255,
      100, 150, 200, 255, 100, 150, 200, 255,
    ])
    const scaled = scaleRgba(src, 2, 2, 4, 4, ScaleAlgo.Bilinear)
    expect(scaled.length).toBe(4 * 4 * 4)
    expect(scaled[0]).toBe(100)
    expect(scaled[1]).toBe(150)
    expect(scaled[2]).toBe(200)
    expect(scaled[3]).toBe(255)

    expect(() => scaleRgba(new Uint8Array(4), 2, 2, 4, 4)).toThrow(RangeError)
    expect(() => rgbaToYuv420p(new Uint8Array(4), 2, 2)).toThrow(RangeError)
    expect(() => encodeMjpeg(new Uint8Array(3), 4, 4)).toThrow(RangeError)
    expect(() => probe(new Uint8Array(0))).toThrow(RangeError)
  })

  it('converts subtitles across SRT, WebVTT, ASS, and TTML', () => {
    const srt = '1\n00:00:01,000 --> 00:00:03,000\nHello Bun FFI\n'
    const vtt = convertSubtitles(srt, SubtitleFormat.Vtt)
    expect(vtt.startsWith('WEBVTT')).toBe(true)
    expect(vtt.includes('Hello Bun FFI')).toBe(true)

    const ass = convertSubtitles(vtt, SubtitleFormat.Ass)
    expect(ass.includes('[Events]')).toBe(true)
    expect(ass.includes('Hello Bun FFI')).toBe(true)

    const ttml = convertSubtitles(ass, SubtitleFormat.Ttml)
    expect(ttml.includes('Hello Bun FFI')).toBe(true)

    const backToSrt = convertSubtitles(ttml, SubtitleFormat.Srt)
    expect(backToSrt.includes('Hello Bun FFI')).toBe(true)
  })

  it('encodes and decodes animated GIF frames and remuxes containers via C ABI', () => {
    const f0 = new Uint8Array([
      220, 40, 40, 220, 40, 40,
      220, 40, 40, 220, 40, 40,
    ])
    const f1 = new Uint8Array([
      40, 40, 220, 40, 40, 220,
      40, 40, 220, 40, 40, 220,
    ])
    const gifBytes = encodeGif([f0, f1], 2, 2, 10)
    expect(detectFormat(gifBytes)).toBe(Format.Gif)

    const decoded1 = decodeGifFrame(gifBytes, 1)
    expect(decoded1.width).toBe(2)
    expect(decoded1.height).toBe(2)
    expect(decoded1.pixels.length).toBe(12)
    expect(decoded1.pixels[2]!).toBeGreaterThan(150)

    expect(() => encodeGif([], 2, 2)).toThrow(RangeError)
    expect(() => remux(new Uint8Array(0), Format.Mp4)).toThrow(RangeError)
    expect(() => remux(new Uint8Array([1, 2, 3, 4]), Format.Mp4)).toThrow()
  })

  it('encodes and decodes lossless FLAC audio and validates CMAF segmenter errors via C ABI', () => {
    const frames = 256
    const pcm = new Int16Array(frames * 2)
    for (let i = 0; i < frames; i++) {
      const t = i / 48000
      pcm[i * 2] = Math.round(Math.sin(t * 880 * 2 * Math.PI) * 18000)
      pcm[i * 2 + 1] = Math.round(Math.cos(t * 440 * 2 * Math.PI) * 15000)
    }

    const flac = encodeFlacI16(pcm, 48000, 2)
    expect(flac[0]).toBe(0x66) // 'f'
    expect(flac[1]).toBe(0x4c) // 'L'
    expect(flac[2]).toBe(0x61) // 'a'
    expect(flac[3]).toBe(0x43) // 'C'
    expect(flac.length).toBeLessThan(pcm.byteLength)

    const dec = decodeFlacI16(flac)
    expect(dec.sampleRate).toBe(48000)
    expect(dec.channels).toBe(2)
    expect(dec.bitsPerSample).toBe(16)
    expect(dec.samples.length).toBe(pcm.length)
    expect(Array.from(dec.samples)).toEqual(Array.from(pcm))

    expect(() => encodeFlacI16(new Int16Array(0), 48000, 2)).toThrow(RangeError)
    expect(() => decodeFlacI16(new Uint8Array(0))).toThrow(RangeError)
    expect(() => segmentCmafToDir(new Uint8Array(0), '/tmp/unused')).toThrow(RangeError)
    expect(() => segmentCmafToDir(new Uint8Array([1, 2, 3, 4]), '/tmp/unused')).toThrow()

    // ITU-R BS.1770 loudness measurement via C ABI (0.5s stereo 1kHz sine)
    const sineFrames = 24000
    const sine = new Int16Array(sineFrames * 2)
    for (let i = 0; i < sineFrames; i++) {
      const v = Math.round(Math.sin((i / 48000) * 1000 * 2 * Math.PI) * 16000)
      sine[i * 2] = v
      sine[i * 2 + 1] = v
    }
    const loudness = measureLoudnessI16(sine, 48000, 2)
    expect(loudness.integratedLufs).toBeGreaterThan(-20)
    expect(loudness.integratedLufs).toBeLessThan(-2)
    expect(loudness.samplePeakDb).toBeGreaterThan(-7)
    expect(loudness.samplePeakDb).toBeLessThan(-5.5)
    expect(() => measureLoudnessI16(new Int16Array(0), 48000, 2)).toThrow(RangeError)
  })

  it('encodes/decodes PNG, applies 3D .cube LUTs, and extracts PNG thumbnail grids via C ABI', () => {
    const rgb = new Uint8Array([
      250, 20, 30, 40, 230, 50,
      60, 70, 210, 110, 120, 130,
    ])
    const pngBytes = encodePng(rgb, 2, 2, 3)
    expect(pngBytes[0]).toBe(0x89)
    expect(pngBytes[1]).toBe(0x50) // 'P'
    const decoded = decodePng(pngBytes)
    expect(decoded.width).toBe(2)
    expect(decoded.height).toBe(2)
    expect(Array.from(decoded.pixels)).toEqual(Array.from(rgb))

    const cube = [
      'LUT_3D_SIZE 2',
      '0.0 0.0 0.0',
      '1.0 0.0 0.0',
      '0.0 1.0 0.0',
      '1.0 1.0 0.0',
      '0.0 0.0 1.0',
      '1.0 0.0 1.0',
      '0.0 1.0 1.0',
      '1.0 1.0 1.0',
    ].join('\n')
    const rgba = new Uint8Array([90, 150, 210, 201, 200, 80, 60, 177])
    applyCubeLutRgba(cube, rgba, 2, 1, true)
    expect(Math.abs(rgba[0]! - 90)).toBeLessThanOrEqual(1)
    expect(rgba[3]).toBe(201)
    expect(rgba[7]).toBe(177)

    // Extract a 2-column PNG sprite sheet from a 2-frame animated GIF
    const gifBytes = encodeGif([rgb, rgb], 2, 2, 10)
    const sheetPng = extractThumbnailPng(gifBytes, { gridCols: 2, count: 2 })
    const sheetDec = decodePng(sheetPng)
    expect(sheetDec.width).toBe(4)
    expect(sheetDec.height).toBe(2)

    expect(() => encodePng(new Uint8Array(2), 2, 2, 3)).toThrow(RangeError)
    expect(() => decodePng(new Uint8Array(0))).toThrow(RangeError)
    expect(() => extractThumbnailPng(new Uint8Array(0))).toThrow(RangeError)
  })

  it('computes PSNR, SSIM, and black-frame detection via C ABI', () => {
    const w = 16
    const h = 16
    const size = w * h + ((w * h) / 4) * 2
    const ref = new Uint8Array(size).fill(100)
    const dist = new Uint8Array(size).fill(110)

    const psnr = calculatePsnrYuv420p(ref, dist, w, h)
    expect(psnr.mseY).toBeCloseTo(100.0, 5)
    expect(psnr.y).toBeGreaterThan(25.0)
    expect(psnr.y).toBeLessThan(30.0)

    const ssimSame = calculateSsimYuv420p(ref, ref, w, h)
    expect(ssimSame.average).toBeCloseTo(1.0, 5)

    const dark = new Uint8Array(w * h).fill(10)
    const bright = new Uint8Array(w * h).fill(180)
    const bfDark = detectBlackFrame(dark, w, h)
    const bfBright = detectBlackFrame(bright, w, h)
    expect(bfDark.isBlack).toBe(true)
    expect(bfDark.minBrightness).toBe(10)
    expect(bfDark.maxBrightness).toBe(10)
    expect(bfBright.isBlack).toBe(false)

    expect(() => calculatePsnrYuv420p(new Uint8Array(4), new Uint8Array(4), 16, 16)).toThrow(RangeError)
    expect(() => calculateSsimYuv420p(new Uint8Array(4), new Uint8Array(4), 16, 16)).toThrow(RangeError)
    expect(() => detectBlackFrame(new Uint8Array(4), 16, 16)).toThrow(RangeError)
  })

  it('tone-maps HDR RGBA8 and RGBA16 buffers to SDR via C ABI', () => {
    const hdr8 = new Uint8Array([192, 192, 192, 220, 128, 128, 128, 160])
    const sdr8 = toneMapRgba8(hdr8, 2, 1, {
      transfer: HdrTransfer.Pq,
      gamut: ColorGamut.Bt2020,
      operator: ToneMapOperator.Bt2390,
      sourcePeakNits: 1000,
      targetPeakNits: 100,
    })
    expect(sdr8.length).toBe(8)
    expect(sdr8[0]!).toBeGreaterThan(sdr8[4]!)
    expect(sdr8[3]).toBe(220)
    expect(sdr8[7]).toBe(160)

    const hdr16 = new Uint16Array([49270, 49270, 49270, 65535, 33000, 20000, 10000, 32768])
    const sdr16 = toneMapRgba16(hdr16, 2, 1, {
      transfer: HdrTransfer.Pq,
      gamut: ColorGamut.Bt2020,
      operator: ToneMapOperator.Aces,
      sourcePeakNits: 1000,
      targetPeakNits: 100,
    })
    expect(sdr16[0]!).toBeGreaterThanOrEqual(240)
    expect(sdr16[3]).toBe(255)
    expect(sdr16[4]!).toBeGreaterThan(sdr16[5]!)
    expect(sdr16[5]!).toBeGreaterThan(sdr16[6]!)
    expect(sdr16[7]).toBe(128)

    expect(() => toneMapRgba8(new Uint8Array(4), 2, 1)).toThrow(RangeError)
    expect(() => toneMapRgba16(new Uint16Array(4), 2, 1)).toThrow(RangeError)
  })
})
