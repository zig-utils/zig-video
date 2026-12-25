//! zig-video: zero-dependency pure-Zig video codec, container, filter, color,
//! subtitle, and streaming library.

const std = @import("std");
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
pub const WebmElementId = webm.ElementId;
pub const WebmTrackType = webm.TrackType;
pub const WebmTrackInfo = webm.TrackInfo;
pub const WebmSegmentInfo = webm.SegmentInfo;
pub const WebmCuePoint = webm.CuePoint;
pub const WebmCodecId = webm.CodecId;
pub const isWebm = webm.isWebm;
pub const isMatroska = webm.isMatroska;

pub const ogg = @import("containers/ogg.zig");
pub const OggReader = ogg.OggReader;
pub const OggWriter = ogg.OggWriter;
pub const OggPageHeader = ogg.PageHeader;
pub const OggStreamType = ogg.StreamType;
pub const OggStreamInfo = ogg.StreamInfo;
pub const OggVorbisInfo = ogg.VorbisInfo;
pub const isOgg = ogg.isOgg;

pub const mpegts = @import("containers/mpegts.zig");
pub const MpegTsReader = mpegts.TsReader;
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

pub const avi = @import("containers/avi.zig");
pub const Avi = avi.Avi;
pub const AviReader = avi.AviReader;
pub const isAvi = avi.isAvi;

pub const mjpeg_stream = @import("containers/mjpeg_stream.zig");

test {
    std.testing.refAllDecls(@This());
}
