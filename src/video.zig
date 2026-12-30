//! zig-video: zero-dependency pure-Zig video codec, container, filter, color,
//! subtitle, and streaming library.

const std = @import("std");
const build_options = @import("build_options");

pub const version = std.SemanticVersion.parse(build_options.version) catch unreachable;
pub const cpu = @import("cpu.zig");

// ============================================================================
// Core Types
// ============================================================================

pub const types = @import("core/types.zig");
pub const VideoFormat = types.VideoFormat;
pub const AudioFormat = types.AudioFormat;
pub const PixelFormat = types.PixelFormat;
pub const SampleFormat = types.SampleFormat;
pub const Timestamp = types.Timestamp;
pub const Duration = types.Duration;
pub const Rational = types.Rational;
pub const ColorSpace = types.ColorSpace;
pub const ColorRange = types.ColorRange;
pub const ColorPrimaries = types.ColorPrimaries;
pub const ColorTransfer = types.ColorTransfer;
pub const ChromaLocation = types.ChromaLocation;
pub const ChannelLayout = types.ChannelLayout;
pub const VideoCodec = types.VideoCodec;
pub const AudioCodec = types.AudioCodec;
pub const QualityPreset = types.QualityPreset;

pub const frame = @import("core/frame.zig");
pub const VideoFrame = frame.VideoFrame;
pub const AudioFrame = frame.AudioFrame;

pub const packet = @import("core/packet.zig");
pub const Packet = packet.Packet;
pub const PacketType = packet.PacketType;
pub const PacketFlags = packet.PacketFlags;
pub const Stream = packet.Stream;
pub const StreamType = packet.StreamType;
pub const StreamDisposition = packet.StreamDisposition;
pub const StreamInfo = packet.StreamInfo;
pub const VideoStreamInfo = packet.VideoStreamInfo;
pub const AudioStreamInfo = packet.AudioStreamInfo;
pub const SubtitleStreamInfo = packet.SubtitleStreamInfo;
pub const MediaFile = packet.MediaFile;

pub const err = @import("core/error.zig");
pub const VideoError = err.VideoError;
pub const ErrorContext = err.ErrorContext;
pub const Result = err.Result;
pub const makeError = err.makeError;
pub const isRecoverable = err.isRecoverable;
pub const getUserMessage = err.getUserMessage;

// ============================================================================
// I/O & Bitstream
// ============================================================================

pub const source = @import("io/source.zig");
pub const Source = source.Source;
pub const BufferSource = source.BufferSource;
pub const FileSource = source.FileSource;
pub const BufferedSource = source.BufferedSource;

pub const target = @import("io/target.zig");
pub const Target = target.Target;
pub const BufferTarget = target.BufferTarget;
pub const FileTarget = target.FileTarget;
pub const NullTarget = target.NullTarget;
pub const CallbackTarget = target.CallbackTarget;

pub const bitstream = @import("util/bitstream.zig");
pub const BitstreamReader = bitstream.BitstreamReader;
pub const BitstreamWriter = bitstream.BitstreamWriter;
pub const NALUnitIterator = bitstream.NALUnitIterator;
pub const removeEmulationPrevention = bitstream.removeEmulationPrevention;
pub const addEmulationPrevention = bitstream.addEmulationPrevention;
pub const findStartCode = bitstream.findStartCode;

// ============================================================================
// Conversion & Streaming Core Primitives
// ============================================================================

pub const sample_convert = @import("core/sample_convert.zig");
pub const SampleConvertFormat = sample_convert.SampleFormat;
pub const readSampleNormalized = sample_convert.readSampleNormalized;
pub const writeSampleNormalized = sample_convert.writeSampleNormalized;
pub const convertAudioSamples = sample_convert.convertSamples;
pub const convertAudioChannels = sample_convert.convertChannels;
pub const resampleAudio = sample_convert.resample;
pub const applyAudioGain = sample_convert.applyGain;
pub const normalizeAudio = sample_convert.normalize;
pub const AudioChannelLayout = sample_convert.ChannelLayout;

pub const plane_pack = @import("core/plane_pack.zig");
pub const packet_ring = @import("core/packet_ring.zig");
pub const packet_output = @import("core/packet_output.zig");
pub const pcm_fanout = @import("core/pcm_fanout.zig");
pub const frame_fanout = @import("core/frame_fanout.zig");
pub const pixel_convert = @import("core/pixel_convert.zig");
pub const color_description = @import("core/color_description.zig");
pub const yuv_rgb = @import("core/yuv_rgb.zig");
pub const yuv_remap = @import("core/yuv_remap.zig");
pub const PixelConvertFormat = pixel_convert.PixelFormat;
pub const ConvertColorSpace = pixel_convert.ColorSpace;
pub const ConvertColorRange = pixel_convert.ColorRange;
pub const ConvertFrame = pixel_convert.Frame;
pub const convertPixelFormat = pixel_convert.convert;
pub const convertPixelFormatInPlace = pixel_convert.convertInPlace;

pub const nal_convert = @import("core/nal_convert.zig");
pub const NalFormat = nal_convert.NalFormat;
pub const NalCodecType = nal_convert.CodecType;
pub const NalUnit = nal_convert.NalUnit;
pub const parseAnnexB = nal_convert.parseAnnexB;
pub const parseLengthPrefixed = nal_convert.parseLengthPrefixed;
pub const annexBToLengthPrefixed = nal_convert.annexBToLengthPrefixed;
pub const lengthPrefixedToAnnexB = nal_convert.lengthPrefixedToAnnexB;
pub const extractParameterSets = nal_convert.extractParameterSets;

pub const remux = @import("core/remux.zig");
pub const RemuxStreamType = remux.StreamType;
pub const RemuxVideoCodec = remux.VideoCodec;
pub const RemuxAudioCodec = remux.AudioCodec;
pub const RemuxSubtitleCodec = remux.SubtitleCodec;
pub const RemuxStream = remux.Stream;
pub const RemuxPacket = remux.Packet;
pub const ContainerFormat = remux.ContainerFormat;
pub const RemuxContext = remux.RemuxContext;
pub const RemuxOptions = remux.RemuxOptions;
pub const remuxMemory = remux.remuxMemory;
pub const remuxFileWithIo = remux.remuxFileWithIo;
pub const containerFromExtension = remux.containerFromExtension;
pub const convertTimestamp = remux.convertTimestamp;
pub const StreamSelection = remux.StreamSelection;
pub const selectStreams = remux.selectStreams;

// Bounded capture and pipeline building blocks
pub const pcm_timeline = @import("core/pcm_timeline.zig");
pub const recording_policy = @import("core/recording_policy.zig");
pub const factory_policy = @import("core/factory_policy.zig");
pub const lease_pool = @import("core/lease_pool.zig");
pub const budget_allocator = @import("core/budget_allocator.zig");
pub const owned_admission = @import("core/owned_admission.zig");
pub const capture_allocation = @import("core/capture_allocation.zig");
pub const capture_objects = @import("core/capture_objects.zig");
pub const capture_backing = @import("core/capture_backing.zig");
pub const dispatch_pool = @import("core/dispatch_pool.zig");
pub const capacity_wait = @import("core/capacity_wait.zig");
pub const recording_path = @import("core/recording_path.zig");
pub const delivery_fifo = @import("core/delivery_fifo.zig");
pub const pts_clock = @import("core/pts_clock.zig");
pub const frame_barrier = @import("core/frame_barrier.zig");
pub const frame_match = @import("core/frame_match.zig");
pub const tensor_layout = @import("core/tensor_layout.zig");
pub const cnn_outputs = @import("core/cnn_outputs.zig");
pub const cnn_kpi = @import("core/cnn_kpi.zig");
pub const inference_region = @import("core/inference_region.zig");
pub const stream_alignment = @import("core/stream_alignment.zig");
pub const frame_access = @import("core/frame_access.zig");
pub const typed_catalog = @import("core/typed_catalog.zig");
pub const catalog_projection = @import("core/catalog_projection.zig");
pub const catalog_envelope = @import("core/catalog_envelope.zig");
pub const device_identity = @import("core/device_identity.zig");
pub const catalog_state = @import("core/catalog_state.zig");
pub const manager_gate = @import("core/manager_gate.zig");
pub const sensor_node = @import("core/sensor_node.zig");
pub const boolean_control = @import("core/boolean_control.zig");
pub const observed_control = @import("core/observed_control.zig");
pub const imx500_roi = @import("core/imx500_roi.zig");
pub const socket_write = @import("core/socket_write.zig");
pub const SocketWriteCursor = socket_write.Cursor;
pub const byte_tail = @import("core/byte_tail.zig");
pub const ByteTail = byte_tail.Tail;
pub const process_output_wire = @import("core/process_output_wire.zig");

// ============================================================================
// Container Formats
// ============================================================================

pub const wav = @import("containers/wav.zig");
pub const WavReader = wav.WavReader;
pub const WavWriter = wav.WavWriter;
pub const WavHeader = wav.WavHeader;

pub const mp4 = @import("containers/mp4.zig");
pub const Mp4Reader = mp4.Mp4Reader;
pub const BoxType = mp4.BoxType;
pub const BoxHeader = mp4.BoxHeader;
pub const TrackInfo = mp4.TrackInfo;
pub const TrackType = mp4.TrackType;
pub const SampleTable = mp4.SampleTable;

pub const mp4_muxer = @import("containers/mp4_muxer.zig");
pub const Mp4Muxer = mp4_muxer.Mp4Muxer;
pub const VideoTrackConfig = mp4_muxer.VideoTrackConfig;
pub const AudioTrackConfig = mp4_muxer.AudioTrackConfig;
pub const MuxerSample = mp4_muxer.Sample;

pub const mp4_stream = @import("containers/mp4_stream.zig");
pub const av_stream = @import("containers/av_stream.zig");

pub const webm = @import("containers/webm.zig");
pub const WebmReader = webm.WebmReader;
pub const webm_muxer = @import("containers/webm_muxer.zig");
pub const WebmMuxer = webm_muxer.WebmMuxer;
pub const WebmElementId = webm.ElementId;
pub const WebmTrackType = webm.TrackType;
pub const WebmTrackInfo = webm.TrackInfo;
pub const WebmSegmentInfo = webm.SegmentInfo;
pub const WebmCuePoint = webm.CuePoint;
pub const WebmCodecId = webm.CodecId;
pub const WebmPacket = webm.WebmPacket;
pub const isWebm = webm.isWebm;
pub const isMatroska = webm.isMatroska;

pub const ogg = @import("containers/ogg.zig");
pub const OggReader = ogg.OggReader;
pub const OggWriter = ogg.OggWriter;
pub const OggPacket = ogg.OggPacket;
pub const OggPageHeader = ogg.PageHeader;
pub const OggStreamType = ogg.StreamType;
pub const OggStreamInfo = ogg.StreamInfo;
pub const OggVorbisInfo = ogg.VorbisInfo;
pub const OggOpusHeadInfo = ogg.OpusHeadInfo;
pub const buildOpusHead = ogg.buildOpusHead;
pub const buildOpusTags = ogg.buildOpusTags;
pub const buildOggFlacBos = ogg.buildOggFlacBos;
pub const verifyOggPageCrc = ogg.verifyPageCrc;
pub const isOgg = ogg.isOgg;

pub const mpegts = @import("containers/mpegts.zig");
pub const MpegTsReader = mpegts.TsReader;
pub const MpegTsMuxer = mpegts.TsMuxer;
pub const MpegTsPesPacket = mpegts.PesPacket;
pub const MpegTsPacketHeader = mpegts.TsPacketHeader;
pub const MpegTsStreamType = mpegts.StreamType;
pub const MpegTsPatEntry = mpegts.PatEntry;
pub const MpegTsPmtStream = mpegts.ElementaryStream;
pub const MpegTsAdaptationField = mpegts.AdaptationField;
pub const isMpegTs = mpegts.isMpegTs;

pub const flv = @import("containers/flv.zig");
pub const FlvDemuxer = flv.FlvDemuxer;
pub const FlvMuxer = flv.FlvMuxer;
pub const FlvHeader = flv.FlvHeader;
pub const FlvTag = flv.FlvTag;
pub const FlvTagType = flv.FlvTagType;
pub const FlvVideoData = flv.FlvVideoData;
pub const FlvAudioData = flv.FlvAudioData;
pub const FlvMetadata = flv.FlvMetadata;
pub const FlvVideoCodec = flv.FlvVideoCodec;
pub const FlvAudioCodec = flv.FlvAudioCodec;

pub const mxf = @import("containers/mxf.zig");
pub const MxfDemuxer = mxf.MxfDemuxer;
pub const MxfPartitionPack = mxf.PartitionPack;
pub const MxfKLV = mxf.KLV;
pub const MxfTrack = mxf.MxfTrack;
pub const MxfMetadata = mxf.MxfMetadata;
pub const MxfEssenceType = mxf.EssenceType;
pub const MxfOperationalPattern = mxf.OperationalPattern;
pub const isValidMxf = mxf.isValidMxf;

pub const gif = @import("containers/gif.zig");
pub const Gif = gif.Gif;
pub const GifReader = gif.GifReader;
pub const GifWriter = gif.GifWriter;
pub const isGif = gif.isGif;
pub const palette_quantizer = @import("containers/palette_quantizer.zig");

pub const png = @import("containers/png.zig");
pub const DecodedPng = png.DecodedPng;
pub const PngColorType = png.ColorType;
pub const encodePngRgb24 = png.encodeRgb24;
pub const encodePngRgba32 = png.encodeRgba32;
pub const encodePngGray8 = png.encodeGray8;
pub const decodePng = png.decode;
pub const isPng = png.isPng;

pub const avi = @import("containers/avi.zig");
pub const Avi = avi.Avi;
pub const AviReader = avi.AviReader;
pub const AviWriter = avi.AviWriter;
pub const AviPacket = avi.AviPacket;
pub const isAvi = avi.isAvi;

pub const mjpeg_stream = @import("containers/mjpeg_stream.zig");

// ============================================================================
// Video Codecs
// ============================================================================

pub const h264 = @import("codecs/video/h264.zig");
pub const H264NalIterator = h264.H264NalIterator;
pub const H264NalUnitType = h264.NalUnitType;
pub const H264NalUnitHeader = h264.NalUnitHeader;
pub const H264Sps = h264.Sps;
pub const H264Pps = h264.Pps;
pub const AvcDecoderConfigRecord = h264.AvcDecoderConfigRecord;

pub const hevc = @import("codecs/video/hevc.zig");
pub const HevcNalIterator = hevc.HevcNalIterator;
pub const HevcNalUnitType = hevc.NalUnitType;
pub const HevcNalUnitHeader = hevc.NalUnitHeader;
pub const HevcVps = hevc.Vps;
pub const HevcSps = hevc.Sps;
pub const HevcPps = hevc.Pps;
pub const HvccRecord = hevc.HvccRecord;
pub const hevc_conformance = @import("codecs/video/hevc_conformance.zig");

pub const vp8 = @import("codecs/video/vp8.zig");
pub const Vp8 = vp8.Vp8;
pub const Vp8FrameParser = vp8.Vp8FrameParser;

pub const vp9 = @import("codecs/video/vp9.zig");
pub const Vp9Profile = vp9.Profile;
pub const Vp9ColorSpace = vp9.ColorSpace;
pub const Vp9FrameType = vp9.FrameType;
pub const Vp9FrameParser = vp9.FrameParser;
pub const Vp9UncompressedHeader = vp9.UncompressedHeader;
pub const Vp9SuperframeIndex = vp9.SuperframeIndex;
pub const Vp9SuperframeIterator = vp9.SuperframeIterator;
pub const VpcCRecord = vp9.VpcCRecord;
pub const parseSuperframeIndex = vp9.parseSuperframeIndex;

pub const av1 = @import("codecs/video/av1.zig");
pub const Av1ObuType = av1.ObuType;
pub const Av1Profile = av1.Profile;
pub const Av1Level = av1.Level;
pub const Av1FrameType = av1.FrameType;
pub const Av1ObuHeader = av1.ObuHeader;
pub const Av1ObuParser = av1.ObuParser;
pub const Av1ObuIterator = av1.ObuIterator;
pub const Av1SequenceHeader = av1.SequenceHeader;
pub const Av1CRecord = av1.Av1CRecord;

pub const vvc = @import("codecs/video/vvc.zig");
pub const VvcNalIterator = vvc.VvcNalIterator;
pub const VvcNalUnitType = vvc.NalUnitType;
pub const VvcNalUnitHeader = vvc.NalUnitHeader;
pub const VvcProfile = vvc.Profile;
pub const VvcLevel = vvc.Level;
pub const VvcVps = vvc.Vps;
pub const VvcSps = vvc.Sps;
pub const VvcPps = vvc.Pps;
pub const VvcCRecord = vvc.VvcCRecord;

pub const mjpeg = @import("codecs/video/mjpeg.zig");
pub const Mjpeg = mjpeg.Mjpeg;
pub const MjpegParser = mjpeg.MjpegParser;
pub const MjpegDecoder = mjpeg.MjpegDecoder;
pub const MjpegEncoder = mjpeg.MjpegEncoder;
pub const MjpegEncoderConfig = mjpeg.MjpegEncoderConfig;

pub const mpeg2 = @import("codecs/video/mpeg2.zig");
pub const Mpeg2 = mpeg2.Mpeg2;
pub const Mpeg2Parser = mpeg2.Mpeg2Parser;

pub const rgb_i420 = @import("codecs/video/rgb_i420.zig");
pub const keyframe_requests = @import("codecs/video/keyframe_requests.zig");

// ============================================================================
// Audio Codecs
// ============================================================================

pub const pcm = @import("codecs/audio/pcm.zig");
pub const PcmDecoder = pcm.PcmDecoder;
pub const PcmEncoder = pcm.PcmEncoder;
pub const convertSamples = pcm.convertSamples;
pub const decodeAlaw = pcm.decodeAlaw;
pub const decodeUlaw = pcm.decodeUlaw;
pub const encodeAlaw = pcm.encodeAlaw;
pub const encodeUlaw = pcm.encodeUlaw;
pub const interleavedToPlanar = pcm.interleavedToPlanar;
pub const planarToInterleaved = pcm.planarToInterleaved;

pub const aac = @import("codecs/audio/aac.zig");
pub const AacDecoder = aac.AacDecoder;
pub const AacEncoder = aac.AacEncoder;
pub const AudioSpecificConfig = aac.AudioSpecificConfig;
pub const AdtsHeader = aac.AdtsHeader;
pub const AdtsParser = aac.AdtsParser;
pub const AudioObjectType = aac.AudioObjectType;

pub const opus = @import("codecs/audio/opus.zig");
pub const OpusIdHeader = opus.IdHeader;
pub const OpusCommentHeader = opus.CommentHeader;
pub const OpusPacketToc = opus.PacketToc;
pub const OpusDOpsBox = opus.DOpsBox;
pub const OpusBandwidth = opus.Bandwidth;
pub const OpusFrameDuration = opus.FrameDuration;
pub const OpusChannelMappingFamily = opus.ChannelMappingFamily;

pub const flac = @import("codecs/audio/flac.zig");
pub const FlacReader = flac.FlacReader;
pub const FlacWriter = flac.FlacWriter;
pub const FlacEncoderConfig = flac.FlacEncoderConfig;
pub const encodeFlacPcmI32 = flac.encodePcmI32;
pub const FlacDecodedFrame = flac.DecodedFrame;
pub const FlacStreamInfo = flac.StreamInfo;
pub const FlacMetadataBlockHeader = flac.MetadataBlockHeader;
pub const FlacBlockType = flac.BlockType;
pub const FlacSeekPoint = flac.SeekPoint;
pub const FlacPicture = flac.Picture;
pub const FlacPictureType = flac.PictureType;
pub const isFlac = flac.isFlac;

pub const mp3 = @import("codecs/audio/mp3.zig");
pub const Mp3 = mp3.Mp3;
pub const Mp3Parser = mp3.Mp3Parser;
pub const Mp3Reader = mp3.Mp3Reader;
pub const isMp3 = mp3.isMp3;

pub const vorbis = @import("codecs/audio/vorbis.zig");
pub const Vorbis = vorbis.Vorbis;
pub const VorbisParser = vorbis.VorbisParser;
pub const VorbisDecoder = vorbis.VorbisDecoder;
pub const VorbisEncoder = vorbis.VorbisEncoder;

pub const ac3 = @import("codecs/audio/ac3.zig");
pub const Ac3 = ac3.Ac3;
pub const Ac3Parser = ac3.Ac3Parser;
pub const Ac3Decoder = ac3.Ac3Decoder;
pub const isAc3OrEac3 = ac3.isAc3OrEac3;

pub const dts = @import("codecs/audio/dts.zig");
pub const Dts = dts.Dts;
pub const DtsParser = dts.DtsParser;
pub const DtsDecoder = dts.DtsDecoder;
pub const isDts = dts.isDts;

// ============================================================================
// Codec Analysis
// ============================================================================

pub const h264_analysis = @import("codec/h264_analysis.zig");
pub const H264Analysis = h264_analysis.H264Analysis;
pub const SpsParser = h264_analysis.SpsParser;
pub const PpsParser = h264_analysis.PpsParser;
pub const SliceHeaderParser = h264_analysis.SliceHeaderParser;
pub const ExpGolomb = h264_analysis.ExpGolomb;

pub const hevc_analysis = @import("codec/hevc_analysis.zig");
pub const HevcAnalysis = hevc_analysis.HevcAnalysis;
pub const HevcVpsParser = hevc_analysis.VpsParser;
pub const HevcSpsParser = hevc_analysis.SpsParser;
pub const HevcPpsParser = hevc_analysis.PpsParser;

pub const bitrate = @import("codec/bitrate.zig");
pub const BitrateAnalyzer = bitrate.BitrateAnalyzer;
pub const BitrateStats = bitrate.BitrateAnalyzer.BitrateStats;
pub const VbvSimulator = bitrate.VbvSimulator;
pub const GopAnalyzer = bitrate.GopAnalyzer;

// ============================================================================
// Professional Formats
// ============================================================================

pub const prores = @import("formats/prores.zig");
pub const ProRes = prores.ProRes;
pub const ProResParser = prores.ProResParser;
pub const ProResRecommendations = prores.ProResRecommendations;

pub const dnxhd = @import("formats/dnxhd.zig");
pub const DnxHd = dnxhd.DnxHd;
pub const DnxParser = dnxhd.DnxParser;
pub const DnxRecommendations = dnxhd.DnxRecommendations;

pub const imf = @import("formats/imf.zig");
pub const Imf = imf.Imf;
pub const ImfPackage = imf.ImfPackage;
pub const ImfEssence = imf.ImfEssence;
pub const ImfUtils = imf.ImfUtils;

pub const dcp = @import("formats/dcp.zig");
pub const Dcp = dcp.Dcp;
pub const DcpPackage = dcp.DcpPackage;
pub const DcpEssence = dcp.DcpEssence;
pub const DcpUtils = dcp.DcpUtils;

// ============================================================================
// Video & Audio Filters
// ============================================================================

pub const video_filters = @import("filters/video.zig");
pub const ScaleFilter = video_filters.ScaleFilter;
pub const ScaleAlgorithm = video_filters.ScaleAlgorithm;
pub const CropFilter = video_filters.CropFilter;
pub const ColorFilter = video_filters.ColorFilter;
pub const ColorAdjustment = video_filters.ColorAdjustment;
pub const InvertFilter = video_filters.InvertFilter;
pub const GrayscaleFilter = video_filters.GrayscaleFilter;
pub const ColorSpaceConverter = video_filters.ColorSpaceConverter;
pub const ColorStandard = video_filters.ColorStandard;
pub const RotateFilter = video_filters.RotateFilter;
pub const RotationAngle = video_filters.RotationAngle;
pub const FlipFilter = video_filters.FlipFilter;
pub const FlipDirection = video_filters.FlipDirection;
pub const TransposeFilter = video_filters.TransposeFilter;
pub const BlurFilter = video_filters.BlurFilter;
pub const SharpenFilter = video_filters.SharpenFilter;
pub const EdgeDetectionFilter = video_filters.EdgeDetectionFilter;
pub const ConvolutionFilter = video_filters.ConvolutionFilter;
pub const Kernel = video_filters.Kernel;
pub const Kernels = video_filters.Kernels;
pub const DeinterlaceFilter = video_filters.DeinterlaceFilter;
pub const DeinterlaceMethod = video_filters.DeinterlaceMethod;
pub const FieldOrder = video_filters.FieldOrder;
pub const FieldSeparator = video_filters.FieldSeparator;
pub const DenoiseFilter = video_filters.DenoiseFilter;
pub const DenoiseMethod = video_filters.DenoiseMethod;

pub const audio_filters = @import("filters/audio.zig");
pub const VolumeFilter = audio_filters.VolumeFilter;
pub const NormalizeFilter = audio_filters.NormalizeFilter;
pub const ResampleFilter = audio_filters.ResampleFilter;
pub const ResampleQuality = audio_filters.ResampleQuality;
pub const ChannelMixer = audio_filters.ChannelMixer;

// ============================================================================
// Color LUT, HDR, Thumbnails, Overlay, Stabilization, Analysis, Audio
// ============================================================================

pub const lut = @import("color/lut.zig");
pub const Lut1D = lut.Lut1D;
pub const Lut3D = lut.Lut3D;
pub const LutType = lut.LutType;
pub const LutColorSpace = lut.ColorSpace;
pub const LutProcessor = lut.LutProcessor;
pub const LutGenerator = lut.LutGenerator;
pub const LutWriter = lut.LutWriter;
pub const parseCube = lut.parseCube;
pub const parse3dl = lut.parse3dl;
pub const parseCsp = lut.parseCsp;

pub const hdr = @import("hdr/hdr.zig");
pub const hdr_tonemap = hdr.tonemap;
pub const HdrFormat = hdr.HdrFormat;
pub const HdrMetadata = hdr.HdrMetadata;
pub const MasteringDisplayColorVolume = hdr.MasteringDisplayColorVolume;
pub const ContentLightLevel = hdr.ContentLightLevel;
pub const Hdr10PlusMetadata = hdr.Hdr10PlusMetadata;
pub const DolbyVisionConfiguration = hdr.DolbyVisionConfiguration;
pub const DolbyVisionProfile = hdr.DolbyVisionProfile;
pub const DolbyVisionLevel = hdr.DolbyVisionLevel;
pub const HdrPresets = hdr.HdrPresets;
pub const ToneMapper = hdr.ToneMapper;
pub const ToneMapConfig = hdr.ToneMapConfig;
pub const ToneMapOperator = hdr.ToneMapOperator;
pub const HdrTransfer = hdr.HdrTransfer;
pub const SdrTransfer = hdr.SdrTransfer;
pub const ColorGamut = hdr.ColorGamut;
pub const parseHdr10Plus = hdr.parseHdr10Plus;
pub const parseDolbyVisionConfig = hdr.parseDolbyVisionConfig;
pub const parseMasteringDisplaySei = hdr.parseMasteringDisplaySei;
pub const parseContentLightLevelSei = hdr.parseContentLightLevelSei;

pub const thumbnail = @import("thumbnail/thumbnail.zig");
pub const ExtractedFrame = thumbnail.ExtractedFrame;
pub const ThumbnailOptions = thumbnail.ThumbnailOptions;
pub const ThumbnailFormat = thumbnail.ThumbnailFormat;
pub const SpriteSheet = thumbnail.SpriteSheet;
pub const createSpriteSheet = thumbnail.createSpriteSheet;
pub const encodeRgb24Image = thumbnail.encodeRgb24Image;
pub const extractThumbnailsFromMemory = thumbnail.extractThumbnailsFromMemory;

pub const overlay = @import("overlay/overlay.zig");
pub const TextOverlay = overlay.TextOverlay;
pub const TextStyle = overlay.TextStyle;
pub const TimecodeOverlay = overlay.TimecodeOverlay;
pub const ImageOverlay = overlay.ImageOverlay;

pub const stabilization = @import("stabilization/stabilization.zig");
pub const VideoStabilizer = stabilization.VideoStabilizer;
pub const FeatureDetector = stabilization.FeatureDetector;
pub const FeatureTracker = stabilization.FeatureTracker;
pub const TransformSmoother = stabilization.TransformSmoother;

pub const quality = @import("analysis/quality.zig");
pub const QualityLevel = quality.QualityLevel;
pub const PsnrResult = quality.PsnrResult;
pub const SsimResult = quality.SsimResult;
pub const VmafResult = quality.VmafResult;
pub const calculatePsnr = quality.calculatePsnr;
pub const calculateSsim = quality.calculateSsim;
pub const calculateVmafLike = quality.calculateVmafLike;

pub const detection = @import("analysis/detection.zig");
pub const BlackFrameOptions = detection.BlackFrameOptions;
pub const BlackFrameResult = detection.BlackFrameResult;
pub const detectBlackFrame = detection.detectBlackFrame;
pub const FreezeFrameDetector = detection.FreezeFrameDetector;
pub const SilenceDetector = detection.SilenceDetector;

pub const scenecut = @import("analysis/scenecut.zig");
pub const ScenecutDetector = scenecut.ScenecutDetector;
pub const ScenecutMethod = scenecut.ScenecutMethod;
pub const ScenecutOptions = scenecut.ScenecutOptions;

pub const metering = @import("audio/metering.zig");
pub const LoudnessMeter = metering.LoudnessMeter;
pub const KWeightingFilter = metering.KWeightingFilter;
pub const LoudnessResult = metering.LoudnessResult;
pub const LoudnessTarget = metering.LoudnessTarget;
pub const lufsToGain = metering.lufsToGain;
pub const gainToLufs = metering.gainToLufs;

pub const audio_processing = @import("audio/processing.zig");
pub const Ducker = audio_processing.Ducker;
pub const ParametricEq = audio_processing.ParametricEq;
pub const GraphicEq = audio_processing.GraphicEq;
pub const normalizeAudioBuffer = audio_processing.normalizeAudio;
pub const PitchShifter = audio_processing.PitchShifter;
pub const TempoAdjuster = audio_processing.TempoAdjuster;

pub const audio_viz = @import("audio/visualization.zig");
pub const WaveformGenerator = audio_viz.WaveformGenerator;
pub const SpectrogramGenerator = audio_viz.SpectrogramGenerator;
pub const SpectrumAnalyzer = audio_viz.SpectrumAnalyzer;
pub const AudioMeter = audio_viz.AudioMeter;

// ============================================================================
// Subtitles, Captions, Chapters, Metadata, Timecode, Timeline
// ============================================================================

pub const srt = @import("subtitles/srt.zig");
pub const SrtParser = srt.SrtParser;
pub const SrtWriter = srt.SrtWriter;
pub const SrtCue = srt.Cue;

pub const vtt = @import("subtitles/vtt.zig");
pub const VttParser = vtt.VttParser;
pub const VttWriter = vtt.VttWriter;
pub const VttCue = vtt.Cue;
pub const VttCueSettings = vtt.CueSettings;
pub const isVtt = vtt.isVtt;

pub const ass = @import("subtitles/ass.zig");
pub const AssParser = ass.AssParser;
pub const AssWriter = ass.AssWriter;
pub const AssDialogue = ass.Dialogue;
pub const AssStyle = ass.Style;
pub const AssScriptInfo = ass.ScriptInfo;
pub const isAss = ass.isAss;

pub const ttml = @import("subtitles/ttml.zig");
pub const TtmlParser = ttml.TtmlParser;
pub const TtmlWriter = ttml.TtmlWriter;
pub const TtmlCue = ttml.Cue;
pub const TtmlStyle = ttml.Style;
pub const TtmlRegion = ttml.Region;
pub const isTtml = ttml.isTtml;

pub const subtitle_convert = @import("subtitles/convert.zig");
pub const SubtitleFormatType = subtitle_convert.SubtitleFormat;
pub const UniversalCue = subtitle_convert.UniversalCue;
pub const UniversalSubtitle = subtitle_convert.UniversalSubtitle;
pub const UniversalStyle = subtitle_convert.UniversalStyle;
pub const detectSubtitleFormat = subtitle_convert.detectFormat;
pub const srtToVtt = subtitle_convert.srtToVtt;
pub const vttToSrt = subtitle_convert.vttToSrt;
pub const srtToAss = subtitle_convert.srtToAss;
pub const assToSrt = subtitle_convert.assToSrt;
pub const convertSubtitle = subtitle_convert.convert;

pub const pgs = @import("subtitles/pgs.zig");
pub const Pgs = pgs.Pgs;
pub const PgsParser = pgs.PgsParser;
pub const PgsDecoder = pgs.PgsDecoder;
pub const isPgs = pgs.isPgs;

pub const vobsub = @import("subtitles/vobsub.zig");
pub const VobSub = vobsub.VobSub;
pub const VobSubIdx = vobsub.VobSubIdx;
pub const VobSubParser = vobsub.VobSubParser;
pub const VobSubDecoder = vobsub.VobSubDecoder;

pub const cea608 = @import("captions/cea608.zig");
pub const Cea608Decoder = cea608.Cea608Decoder;
pub const Cea608CaptionMode = cea608.CaptionMode;
pub const Cea608CaptionStyle = cea608.CaptionStyle;
pub const Cea608CaptionEvent = cea608.CaptionEvent;

pub const cea708 = @import("captions/cea708.zig");
pub const Cea708Decoder = cea708.Cea708Decoder;
pub const Cea708Service = cea708.Service;
pub const Cea708Window = cea708.Window;

pub const chapters = @import("chapters/chapters.zig");
pub const Chapter = chapters.Chapter;
pub const ChapterEdition = chapters.ChapterEdition;
pub const Mp4ChapterParser = chapters.Mp4ChapterParser;
pub const MkvChapterParser = chapters.MkvChapterParser;
pub const OggChapterParser = chapters.OggChapterParser;

pub const timecode = @import("timecode/timecode.zig");
pub const Timecode = timecode.Timecode;
pub const TimecodeFrameRate = timecode.FrameRate;
pub const LtcFrame = timecode.LtcFrame;

pub const timeline = @import("timeline/timeline.zig");
pub const Timeline = timeline.Timeline;
pub const Track = timeline.Track;
pub const Clip = timeline.Clip;
pub const Transition = timeline.Transition;
pub const TimelineRenderer = timeline.TimelineRenderer;
pub const EdlExporter = timeline.EdlExporter;
pub const FcpXmlExporter = timeline.FcpXmlExporter;
pub const XmlFormat = timeline.FcpXmlExporter.XmlFormat;
pub const FcpXmlOptions = timeline.FcpXmlExporter.FcpXmlOptions;
pub const PremiereXmlOptions = timeline.FcpXmlExporter.PremiereXmlOptions;
pub const DavinciXmlOptions = timeline.FcpXmlExporter.DavinciXmlOptions;
pub const TimelineProject = timeline.TimelineProject;

pub const id3 = @import("metadata/id3.zig");
pub const Id3v1Tag = id3.Id3v1Tag;
pub const Id3v2Header = id3.Id3v2Header;
pub const Id3v2Frame = id3.Id3v2Frame;
pub const Id3v2Parser = id3.Id3v2Parser;
pub const parseId3v1 = id3.parseId3v1;
pub const hasId3v2 = id3.hasId3v2;
pub const hasId3v1 = id3.hasId3v1;

pub const mp4meta = @import("metadata/mp4meta.zig");
pub const Mp4MetadataParser = mp4meta.Mp4MetadataParser;
pub const Mp4MetadataItem = mp4meta.MetadataItem;
pub const Mp4AtomType = mp4meta.AtomType;

pub const matroska_tags = @import("metadata/matroska_tags.zig");
pub const MatroskaTag = matroska_tags.Tag;
pub const MatroskaSimpleTag = matroska_tags.SimpleTag;
pub const MatroskaTagTarget = matroska_tags.TagTarget;
pub const MatroskaTagsParser = matroska_tags.MatroskaTagsParser;

// ============================================================================
// Broadcast, DRM, Seeking, Streaming
// ============================================================================

pub const scte35 = @import("broadcast/scte35.zig");
pub const Scte35 = scte35.Scte35;
pub const Scte35Parser = scte35.Scte35Parser;
pub const SpliceInfoSection = scte35.Scte35.SpliceInfoSection;
pub const SpliceInsert = scte35.Scte35.SpliceInsert;

pub const teletext = @import("broadcast/teletext.zig");
pub const Teletext = teletext.Teletext;
pub const TeletextDecoder = teletext.TeletextDecoder;
pub const TeletextPage = teletext.Teletext.Page;

pub const afd = @import("broadcast/afd.zig");
pub const Afd = afd.Afd;
pub const AfdParser = afd.AfdParser;
pub const AfdDetector = afd.AfdDetector;

pub const wss = @import("broadcast/wss.zig");
pub const Wss = wss.Wss;
pub const WssDecoder = wss.WssDecoder;
pub const WssDetector = wss.WssDetector;

pub const drm = @import("drm/drm.zig");
pub const DrmSystem = drm.DrmSystem;
pub const EncryptionScheme = drm.EncryptionScheme;
pub const PsshBox = drm.PsshBox;
pub const TrackEncryption = drm.TrackEncryption;
pub const CencParser = drm.CencParser;
pub const ContentProtection = drm.ContentProtection;

pub const seeking = @import("seeking/seeking.zig");
pub const FrameIndex = seeking.FrameIndex;
pub const FrameIndexEntry = seeking.FrameIndexEntry;
pub const FrameSeeker = seeking.FrameSeeker;
pub const SeekTarget = seeking.SeekTarget;
pub const SeekResult = seeking.SeekResult;
pub const GopInfo = seeking.GopInfo;
pub const SeekFrameType = seeking.FrameType;
pub const AvcFrameParser = seeking.AvcFrameParser;
pub const HevcFrameParser = seeking.HevcFrameParser;
pub const Mpeg2FrameParser = seeking.Mpeg2FrameParser;
pub const Vp9SeekFrameParser = seeking.Vp9FrameParser;
pub const Av1FrameParser = seeking.Av1FrameParser;

pub const hls = @import("streaming/hls.zig");
pub const HlsPlaylist = hls.Playlist;
pub const HlsPlaylistType = hls.PlaylistType;
pub const HlsVariantStream = hls.VariantStream;
pub const HlsSegment = hls.Segment;
pub const HlsRendition = hls.Rendition;
pub const isHls = hls.isHls;

pub const dash = @import("streaming/dash.zig");
pub const DashManifest = dash.Manifest;
pub const DashManifestType = dash.ManifestType;
pub const DashPeriod = dash.Period;
pub const DashAdaptationSet = dash.AdaptationSet;
pub const DashRepresentation = dash.Representation;
pub const isDash = dash.isDash;

pub const segmenter = @import("streaming/segmenter.zig");
pub const SegmenterOptions = segmenter.SegmenterOptions;
pub const CmafSegment = segmenter.CmafSegment;
pub const CmafTrackPackage = segmenter.CmafTrackPackage;
pub const CmafPackage = segmenter.CmafPackage;
pub const SegmentSummary = segmenter.SegmentSummary;
pub const segmentMemory = segmenter.segmentMemory;
pub const segmentFileToDirWithIo = segmenter.segmentFileToDirWithIo;

pub const rtmp = @import("streaming/rtmp.zig");
pub const RtmpConnection = rtmp.RtmpConnection;
pub const RtmpHandshake = rtmp.RtmpHandshake;
pub const RtmpChunkBasicHeader = rtmp.ChunkBasicHeader;
pub const RtmpMessage = rtmp.RtmpMessage;

pub const rtp = @import("streaming/rtp.zig");
pub const RtpHeader = rtp.RtpHeader;
pub const RtpPacket = rtp.RtpPacket;
pub const RtcpSenderReport = rtp.RtcpSenderReport;
pub const RtspRequest = rtp.RtspRequest;
pub const RtspResponse = rtp.RtspResponse;
pub const SdpSession = rtp.SdpSession;

pub const rtp_packetizer = @import("streaming/rtp_packetizer.zig");
pub const RtpPacketizer = rtp_packetizer.Packetizer;

// ============================================================================
// Conversion, Sources, Sinks, Accessibility, Robustness, Interop, Compliance
// ============================================================================

pub const conversion = @import("conversion/conversion.zig");
pub const pipeline = @import("conversion/pipeline.zig");
pub const ConversionPipeline = pipeline.ConversionPipeline;
pub const ConversionMode = conversion.ConversionMode;
pub const ConversionOptions = conversion.ConversionOptions;
pub const ConversionResult = conversion.ConversionResult;
pub const VideoEncodingOptions = conversion.VideoEncodingOptions;
pub const AudioEncodingOptions = conversion.AudioEncodingOptions;
pub const StreamAction = conversion.StreamAction;
pub const SubtitleAction = conversion.SubtitleAction;
pub const Converter = conversion.Converter;
pub const BatchConverter = conversion.BatchConverter;
pub const Presets = conversion.Presets;
pub const ProgressCallback = conversion.ProgressCallback;
pub const CancellationToken = conversion.CancellationToken;

pub const sources = @import("sources/sources.zig");
pub const VideoSource = sources.VideoSource;
pub const AudioSource = sources.AudioSource;
pub const ImageSequenceSource = sources.ImageSequenceSource;
pub const CanvasSource = sources.CanvasSource;
pub const ToneGeneratorSource = sources.ToneGeneratorSource;
pub const SilenceSource = sources.SilenceSource;
pub const RawVideoSource = sources.RawVideoSource;
pub const RawAudioSource = sources.RawAudioSource;

pub const sinks = @import("sinks/sinks.zig");
pub const VideoSink = sinks.VideoSink;
pub const AudioSink = sinks.AudioSink;
pub const VideoFrameSink = sinks.VideoFrameSink;
pub const ImageSequenceSink = sinks.ImageSequenceSink;
pub const EncodedPacketSink = sinks.EncodedPacketSink;
pub const AudioSampleSink = sinks.AudioSampleSink;
pub const WaveformSink = sinks.WaveformSink;
pub const NullSink = sinks.NullSink;
pub const FileSink = sinks.FileSink;
pub const BufferSink = sinks.BufferSink;

pub const accessibility = @import("accessibility/accessibility.zig");
pub const TrackDisposition = accessibility.TrackDisposition;
pub const AudioDescriptionTrack = accessibility.AudioDescriptionTrack;
pub const AudioDescriptionInfo = accessibility.AudioDescriptionInfo;
pub const CaptionHandler = accessibility.CaptionHandler;
pub const CaptionFormat = accessibility.CaptionFormat;
pub const CaptionEmbedMode = accessibility.CaptionEmbedMode;
pub const SignLanguageTrack = accessibility.SignLanguageTrack;
pub const SignLanguageInfo = accessibility.SignLanguageInfo;
pub const AccessibilityManager = accessibility.AccessibilityManager;

pub const robustness = @import("robustness/robustness.zig");
pub const RecoveryMode = robustness.RecoveryMode;
pub const CorruptionHandler = robustness.CorruptionHandler;
pub const VfrHandler = robustness.VfrHandler;
pub const LargeFileHandler = robustness.LargeFileHandler;
pub const TimecodeDiscontinuityHandler = robustness.TimecodeDiscontinuityHandler;
pub const RobustnessManager = robustness.RobustnessManager;

pub const interop = @import("interop/interop.zig");
pub const ImageBuffer = interop.ImageBuffer;
pub const RawFrameData = interop.RawFrameData;
pub const AudioBuffer = interop.AudioBuffer;
pub const videoFrameToImage = interop.videoFrameToImage;
pub const imageToVideoFrame = interop.imageToVideoFrame;
pub const videoFrameToRawData = interop.videoFrameToRawData;
pub const rawDataToVideoFrame = interop.rawDataToVideoFrame;
pub const audioFrameToBuffer = interop.audioFrameToBuffer;
pub const bufferToAudioFrame = interop.bufferToAudioFrame;

pub const compliance = @import("compliance/compliance.zig");
pub const BroadcastColorStandard = compliance.ColorStandard;
pub const BroadcastColorPrimaries = compliance.ColorPrimaries;
pub const BroadcastTransferCharacteristics = compliance.TransferCharacteristics;
pub const BroadcastMatrixCoefficients = compliance.MatrixCoefficients;
pub const BroadcastLevels = compliance.BroadcastLevels;
pub const GamutChecker = compliance.GamutChecker;
pub const SmptTimecode = compliance.SmptTimecode;
pub const ComplianceChecker = compliance.ComplianceChecker;

pub const kms_catalog = @import("display/kms_catalog.zig");
pub const kms_discovery = @import("display/kms_discovery.zig");
pub const kms_scanout = @import("display/kms_scanout.zig");

// ============================================================================
// Media Probing & High-Level Audio Helper
// ============================================================================

pub const probe = @import("util/probe.zig");
pub const ProbeInfo = probe.ProbeInfo;
pub const DetectedFormat = probe.DetectedFormat;
pub const detectFormat = probe.detectFormat;
pub const probeMemory = probe.probeMemory;
pub const probeFile = probe.probeFile;
pub const probeFileWithIo = probe.probeFileWithIo;

pub const Audio = struct {
    frames: std.ArrayList(AudioFrame),
    sample_rate: u32,
    channels: u8,
    format: SampleFormat,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn load(allocator: std.mem.Allocator, path: []const u8) !Self {
        return loadWithIo(allocator, std.Io.Threaded.global_single_threaded.io(), path);
    }

    pub fn loadWithIo(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Self {
        const ext = std.fs.path.extension(path);
        if (std.ascii.eqlIgnoreCase(ext, ".wav")) {
            return loadWavWithIo(allocator, io, path);
        }
        if (std.ascii.eqlIgnoreCase(ext, ".flac")) {
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(512 * 1024 * 1024)) catch |read_err| switch (read_err) {
                error.FileNotFound => return VideoError.FileNotFound,
                error.OutOfMemory => return error.OutOfMemory,
                else => return VideoError.ReadError,
            };
            defer allocator.free(bytes);
            return loadFromMemory(allocator, bytes);
        }
        return VideoError.UnsupportedFormat;
    }

    fn loadWavWithIo(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Self {
        var reader = try WavReader.fromFileWithIo(allocator, io, path);
        defer reader.deinit();

        if (reader.header.channels == 0 or reader.header.channels > std.math.maxInt(u8)) {
            return VideoError.InvalidChannelLayout;
        }

        var frames: std.ArrayList(AudioFrame) = .empty;
        errdefer {
            for (frames.items) |*f| f.deinit();
            frames.deinit(allocator);
        }

        while (try reader.readFrames(4096)) |audio_frame| {
            try frames.append(allocator, audio_frame);
        }

        return Self{
            .frames = frames,
            .sample_rate = reader.header.sample_rate,
            .channels = @intCast(reader.header.channels),
            .format = reader.header.getSampleFormat() orelse .s16le,
            .allocator = allocator,
        };
    }

    pub fn loadFromMemory(allocator: std.mem.Allocator, data: []const u8) !Self {
        if (wav.isWav(data)) {
            var reader = try WavReader.fromMemory(allocator, data);
            defer reader.deinit();

            if (reader.header.channels == 0 or reader.header.channels > std.math.maxInt(u8)) {
                return VideoError.InvalidChannelLayout;
            }

            var frames: std.ArrayList(AudioFrame) = .empty;
            errdefer {
                for (frames.items) |*f| f.deinit();
                frames.deinit(allocator);
            }

            while (try reader.readFrames(4096)) |audio_frame| {
                try frames.append(allocator, audio_frame);
            }

            return Self{
                .frames = frames,
                .sample_rate = reader.header.sample_rate,
                .channels = @intCast(reader.header.channels),
                .format = reader.header.getSampleFormat() orelse .s16le,
                .allocator = allocator,
            };
        }
        if (flac.isFlac(data)) {
            var reader = try FlacReader.init(allocator, data);
            defer reader.deinit();
            const si = reader.stream_info orelse return VideoError.InvalidHeader;
            if (si.channels == 0 or si.channels > 8) return VideoError.InvalidChannelLayout;

            const fmt: SampleFormat = switch (si.bits_per_sample) {
                8 => .u8,
                16 => .s16le,
                24 => .s24le,
                else => .s32le,
            };

            var frames: std.ArrayList(AudioFrame) = .empty;
            errdefer {
                for (frames.items) |*f| f.deinit();
                frames.deinit(allocator);
            }

            var sample_cursor: u64 = 0;
            while (try reader.decodeNextFrame()) |f| {
                var decoded = f;
                defer decoded.deinit();

                var af = try AudioFrame.init(allocator, decoded.header.block_size, fmt, si.channels, si.sample_rate);
                errdefer af.deinit();

                switch (fmt) {
                    .u8 => {
                        for (decoded.samples, 0..) |s, i| {
                            af.data[i] = @intCast(std.math.clamp(s + 128, 0, 255));
                        }
                    },
                    .s16le => {
                        for (decoded.samples, 0..) |s, i| {
                            std.mem.writeInt(i16, af.data[i * 2 ..][0..2], @intCast(std.math.clamp(s, std.math.minInt(i16), std.math.maxInt(i16))), .little);
                        }
                    },
                    .s24le => {
                        for (decoded.samples, 0..) |s, i| {
                            const raw: u32 = @bitCast(s);
                            af.data[i * 3] = @truncate(raw);
                            af.data[i * 3 + 1] = @truncate(raw >> 8);
                            af.data[i * 3 + 2] = @truncate(raw >> 16);
                        }
                    },
                    .s32le => {
                        for (decoded.samples, 0..) |s, i| {
                            std.mem.writeInt(i32, af.data[i * 4 ..][0..4], s, .little);
                        }
                    },
                    else => unreachable,
                }
                if (si.sample_rate > 0) {
                    af.pts = Timestamp.fromSeconds(@as(f64, @floatFromInt(sample_cursor)) / @as(f64, @floatFromInt(si.sample_rate)));
                }
                sample_cursor += decoded.header.block_size;
                try frames.append(allocator, af);
            }

            return Self{
                .frames = frames,
                .sample_rate = si.sample_rate,
                .channels = si.channels,
                .format = fmt,
                .allocator = allocator,
            };
        }
        return VideoError.UnsupportedFormat;
    }

    pub fn deinit(self: *Self) void {
        for (self.frames.items) |*f| f.deinit();
        self.frames.deinit(self.allocator);
    }

    pub fn save(self: *const Self, path: []const u8) !void {
        return self.saveWithIo(std.Io.Threaded.global_single_threaded.io(), path);
    }

    pub fn saveWithIo(self: *const Self, io: std.Io, path: []const u8) !void {
        const ext = std.fs.path.extension(path);
        if (std.ascii.eqlIgnoreCase(ext, ".wav")) {
            var writer = try WavWriter.init(self.allocator, self.channels, self.sample_rate, self.format);
            defer writer.deinit();

            for (self.frames.items) |*audio_frame| {
                try writer.writeFrame(audio_frame);
            }
            try writer.writeToFileWithIo(io, path);
            return;
        }
        if (std.ascii.eqlIgnoreCase(ext, ".flac")) {
            const bps: u8 = switch (self.format) {
                .u8, .s8 => 8,
                .s16le, .s16be, .s16p => 16,
                .s24le, .s24be => 24,
                .s32le, .s32be, .s32p => 32,
                .f32le, .f32be, .f32p, .f64le, .f64be, .f64p => 24,
            };
            var writer = try FlacWriter.init(self.allocator, .{
                .sample_rate = self.sample_rate,
                .channels = self.channels,
                .bits_per_sample = bps,
            });
            defer writer.deinit();

            for (self.frames.items) |*audio_frame| {
                try writer.writeAudioFrame(audio_frame);
            }
            const flac_bytes = try writer.finalize();
            defer self.allocator.free(flac_bytes);

            std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = flac_bytes }) catch return VideoError.WriteError;
            return;
        }
        return VideoError.UnsupportedFormat;
    }

    pub fn duration(self: *const Self) f64 {
        if (self.sample_rate == 0) return 0.0;
        var total_samples: u64 = 0;
        for (self.frames.items) |f| total_samples += f.num_samples;
        return @as(f64, @floatFromInt(total_samples)) / @as(f64, @floatFromInt(self.sample_rate));
    }

    pub fn totalSamples(self: *const Self) u64 {
        var total: u64 = 0;
        for (self.frames.items) |f| total += f.num_samples;
        return total;
    }

    /// Measure ITU-R BS.1770 loudness (LUFS), LRA, true peak, and sample peak across all frames.
    pub fn measureLoudness(self: *const Self) !LoudnessResult {
        var meter = try LoudnessMeter.init(self.allocator, self.sample_rate, self.channels);
        defer meter.deinit();

        const ch: usize = self.channels;
        var scratch: [4096]f64 = undefined;
        const max_frames_per_chunk = @max(@as(usize, 1), scratch.len / ch);

        for (self.frames.items) |*af| {
            var offset: u32 = 0;
            while (offset < af.num_samples) {
                const take: u32 = @intCast(@min(@as(usize, af.num_samples - offset), max_frames_per_chunk));
                var out_idx: usize = 0;
                for (0..take) |fi| {
                    const s_idx: u32 = offset + @as(u32, @intCast(fi));
                    for (0..ch) |c| {
                        scratch[out_idx] = @floatCast(af.getSampleF32(@intCast(c), s_idx) orelse 0.0);
                        out_idx += 1;
                    }
                }
                try meter.process(scratch[0..out_idx]);
                offset += take;
            }
        }
        return meter.getResults();
    }

    /// Apply decibel gain adjustment to all audio frames in place.
    pub fn applyGainDb(self: *Self, db: f32) !void {
        if (!std.math.isFinite(db) or db == 0.0) return;
        const vf = VolumeFilter.fromDb(self.allocator, db);
        for (self.frames.items) |*af| {
            const next = try vf.apply(af);
            af.deinit();
            af.* = next;
        }
    }

    /// Peak-normalize the entire audio program to `target_dbfs` (e.g. -1.0 dBFS).
    pub fn normalizePeakDb(self: *Self, target_dbfs: f32) !void {
        if (!std.math.isFinite(target_dbfs)) return;
        const target_lin = std.math.clamp(std.math.pow(f32, 10.0, target_dbfs / 20.0), 0.01, 1.0);
        var peak: f32 = 0.0;
        for (self.frames.items) |*af| {
            peak = @max(peak, NormalizeFilter.analyzePeak(af));
        }
        if (peak <= 1e-6) return;
        const gain = target_lin / peak;
        const vf = VolumeFilter.init(self.allocator, gain);
        for (self.frames.items) |*af| {
            const next = try vf.apply(af);
            af.deinit();
            af.* = next;
        }
    }

    /// Loudness-normalize the audio program to `target_lufs` (e.g. -14.0 LUFS).
    pub fn normalizeLufs(self: *Self, target_lufs: f64) !void {
        if (!std.math.isFinite(target_lufs)) return;
        const measured = try self.measureLoudness();
        if (!std.math.isFinite(measured.integrated_lufs) or measured.integrated_lufs <= -69.5) return;
        const delta_db: f32 = @floatCast(std.math.clamp(target_lufs - measured.integrated_lufs, -48.0, 48.0));
        try self.applyGainDb(delta_db);
    }

    /// Resample all audio frames to `target_rate` Hz.
    pub fn resample(self: *Self, target_rate: u32, resample_quality: ResampleQuality) !void {
        if (target_rate == 0) return VideoError.InvalidSampleRate;
        if (target_rate == self.sample_rate) return;
        const rf = ResampleFilter.init(self.allocator, target_rate, resample_quality);
        for (self.frames.items) |*af| {
            const next = try rf.apply(af);
            af.deinit();
            af.* = next;
        }
        self.sample_rate = target_rate;
    }

    /// Remix channel count across all audio frames (e.g. stereo -> mono or mono -> stereo).
    pub fn remixChannels(self: *Self, target_channels: u8) !void {
        if (target_channels == 0 or target_channels > 8) return VideoError.InvalidChannelLayout;
        if (target_channels == self.channels) return;
        const cm = ChannelMixer.init(self.allocator, target_channels);
        for (self.frames.items) |*af| {
            const next = try cm.apply(af);
            af.deinit();
            af.* = next;
        }
        self.channels = target_channels;
    }
};

pub const VERSION = struct {
    pub const MAJOR: u32 = @intCast(version.major);
    pub const MINOR: u32 = @intCast(version.minor);
    pub const PATCH: u32 = @intCast(version.patch);

    pub fn string() []const u8 {
        return build_options.version;
    }
};

test {
    std.testing.refAllDecls(@This());
}

test "Audio lossless WAV <-> FLAC file round-trip" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(root);
    const wav_in = try std.fs.path.join(allocator, &.{ root, "in.wav" });
    defer allocator.free(wav_in);
    const flac_mid = try std.fs.path.join(allocator, &.{ root, "mid.flac" });
    defer allocator.free(flac_mid);
    const wav_out = try std.fs.path.join(allocator, &.{ root, "out.wav" });
    defer allocator.free(wav_out);

    // Create a 16-bit stereo WAV on disk
    var w = try WavWriter.init(allocator, 2, 48000, .s16le);
    defer w.deinit();
    var af = try AudioFrame.init(allocator, 512, .s16le, 2, 48000);
    defer af.deinit();
    for (0..512) |i| {
        const l: i16 = @intCast(@as(i32, @intCast(i * 40)) - 10000);
        const r: i16 = @intCast(10000 - @as(i32, @intCast(i * 30)));
        std.mem.writeInt(i16, af.data[(i * 2) * 2 ..][0..2], l, .little);
        std.mem.writeInt(i16, af.data[(i * 2 + 1) * 2 ..][0..2], r, .little);
    }
    try w.writeFrame(&af);
    try w.writeToFileWithIo(io, wav_in);

    // Load WAV -> Save FLAC
    var loaded_wav = try Audio.loadWithIo(allocator, io, wav_in);
    defer loaded_wav.deinit();
    try loaded_wav.saveWithIo(io, flac_mid);

    // Load FLAC -> Save WAV
    var loaded_flac = try Audio.loadWithIo(allocator, io, flac_mid);
    defer loaded_flac.deinit();
    try std.testing.expectEqual(@as(u32, 48000), loaded_flac.sample_rate);
    try std.testing.expectEqual(@as(u8, 2), loaded_flac.channels);
    try std.testing.expectEqual(@as(u64, 512), loaded_flac.totalSamples());
    try loaded_flac.saveWithIo(io, wav_out);

    // Verify bit-exact PCM identity between original WAV and round-tripped WAV
    var r_out = try WavReader.fromFileWithIo(allocator, io, wav_out);
    defer r_out.deinit();
    var out_frame = (try r_out.readFrames(512)).?;
    defer out_frame.deinit();
    try std.testing.expectEqualSlices(u8, af.data, out_frame.data);
}

test "Audio DSP pipeline: LUFS metering, peak/LUFS normalization, resampling, and channel remix" {
    const allocator = std.testing.allocator;

    // Generate 0.6s stereo 48kHz 1kHz sine wave at ~-12 dBFS (enough for 6x 100ms BS.1770 blocks)
    const sample_rate: u32 = 48_000;
    const total_frames: u32 = 28_800;
    var af = try AudioFrame.init(allocator, total_frames, .s16le, 2, sample_rate);
    for (0..total_frames) |i| {
        const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(sample_rate));
        const v: i16 = @intFromFloat(@round(@sin(t * 1000.0 * 2.0 * std.math.pi) * 8000.0));
        std.mem.writeInt(i16, af.data[(i * 2) * 2 ..][0..2], v, .little);
        std.mem.writeInt(i16, af.data[(i * 2 + 1) * 2 ..][0..2], v, .little);
    }

    var frames: std.ArrayList(AudioFrame) = .empty;
    try frames.append(allocator, af);
    var audio = Audio{
        .frames = frames,
        .sample_rate = sample_rate,
        .channels = 2,
        .format = .s16le,
        .allocator = allocator,
    };
    defer audio.deinit();

    const before = try audio.measureLoudness();
    try std.testing.expect(before.integrated_lufs > -25.0 and before.integrated_lufs < -5.0);
    try std.testing.expect(before.sample_peak_db < -10.0);

    // Apply +6 dB gain and confirm integrated loudness rises by ~6 LU
    try audio.applyGainDb(6.0);
    const louder = try audio.measureLoudness();
    try std.testing.expectApproxEqAbs(before.integrated_lufs + 6.0, louder.integrated_lufs, 0.5);

    // Normalize loudness to -14.0 LUFS
    try audio.normalizeLufs(LoudnessTarget.YOUTUBE);
    const normed = try audio.measureLoudness();
    try std.testing.expectApproxEqAbs(LoudnessTarget.YOUTUBE, normed.integrated_lufs, 0.5);

    // Downmix to mono and resample to 24kHz
    try audio.remixChannels(1);
    try std.testing.expectEqual(@as(u8, 1), audio.channels);
    try audio.resample(24_000, .low);
    try std.testing.expectEqual(@as(u32, 24_000), audio.sample_rate);
    try std.testing.expectEqual(@as(u64, 14_400), audio.totalSamples());
}
