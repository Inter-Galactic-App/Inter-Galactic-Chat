import 'dart:typed_data';
import 'dart:ui' as ui;

import 'klipy_media_loader_stub.dart'
    if (dart.library.io) 'klipy_media_loader_io.dart'
    as platform;
import 'klipy_message.dart';
import 'klipy_native_observation.dart';
import 'giphy_message.dart';
import 'giphy_v1_client.dart';

final class KlipyPlayback {
  final ui.Codec codec;
  final ui.FrameInfo firstFrame;
  KlipyPlayback(this.codec, this.firstFrame);
}

/// Immediate, caller-owned playback only. No ImageProvider/global cache or disk
/// store. Fetch and decode admission bounds are not process/native-heap proof.
class KlipyMediaLoader {
  final Future<Uint8List> Function(String)? _fetch;
  final KlipyNativeObservation? nativeObservation;
  KlipyMediaLoader({
    Future<Uint8List> Function(String)? fetch,
    this.nativeObservation,
  }) : _fetch = fetch;
  bool get supported => _fetch != null || platform.supportsKlipyPlayback;

  Future<KlipyPlayback> load(
    KlipyMessage message, {
    bool Function()? isCurrent,
  }) async {
    final observation = nativeObservation ?? currentKlipyNativeObservation;
    try {
      KlipyMessage.checkedUrl(message.mediaUrl);
      return await _loadGif(
        width: message.width,
        height: message.height,
        size: message.size,
        fetch: () => _fetch != null
            ? _fetch(message.mediaUrl)
            : platform.fetchKlipyMedia(
                message.mediaUrl,
                nativeObservation: observation,
              ),
        isCurrent: isCurrent ?? () => true,
        observation: observation,
      );
    } catch (_) {
      throw const KlipyRefusal('playback');
    }
  }

  /// Reuses bounded decoding without treating GIPHY as a Klipy URL/message.
  Future<KlipyPlayback> loadGiphy(
    GiphyRendition rendition, {
    required Future<Uint8List> Function(String) fetch,
    required bool Function() isCurrent,
  }) async {
    try {
      GiphyPolicy.mediaUrl(rendition.mediaUrl);
      return await _loadGif(
        width: rendition.width,
        height: rendition.height,
        size: rendition.size,
        fetch: () => fetch(rendition.mediaUrl),
        isCurrent: isCurrent,
      );
    } catch (_) {
      throw const GiphyRefusal('playback');
    }
  }

  Future<KlipyPlayback> _loadGif({
    required int width,
    required int height,
    required int? size,
    required Future<Uint8List> Function() fetch,
    required bool Function() isCurrent,
    KlipyNativeObservation? observation,
  }) async {
    ui.Codec? codec;
    ui.FrameInfo? first;
    final clock = Stopwatch();
    var decoding = false, success = false;
    try {
      if (!isCurrent()) throw const KlipyRefusal('stale');
      if (width < 1 || height < 1 || width * height > 1048576)
        throw const KlipyRefusal('decode-bound');
      final bytes = await fetch();
      if (!isCurrent()) throw const KlipyRefusal('stale');
      if (bytes.length < 10 ||
          bytes.length > KlipyMessage.maxMediaBytes ||
          (size != null && size != bytes.length))
        throw const KlipyRefusal('media-bound');
      final signature = String.fromCharCodes(bytes.sublist(0, 6));
      if ((signature != 'GIF87a' && signature != 'GIF89a') ||
          bytes[6] + (bytes[7] << 8) != width ||
          bytes[8] + (bytes[9] << 8) != height)
        throw const KlipyRefusal('media-format');
      observation?.beginDecode(bytes.length);
      decoding = true;
      clock.start();
      codec = await ui.instantiateImageCodec(bytes);
      if (!isCurrent()) throw const KlipyRefusal('stale');
      if (codec.frameCount < 1 || codec.frameCount > 120)
        throw const KlipyRefusal('decode-bound');
      if (observation != null)
        observation.guard(() {
          codec = _ObservedCodec(codec!, observation, width * height);
        });
      first = await codec!.getNextFrame();
      if (!isCurrent()) throw const KlipyRefusal('stale');
      if (first.image.width != width || first.image.height != height)
        throw const KlipyRefusal('decode-bound');
      success = true;
      return KlipyPlayback(codec!, first);
    } catch (_) {
      first?.image.dispose();
      codec?.dispose();
      throw const KlipyRefusal('playback');
    } finally {
      if (decoding)
        observation?.endDecode(
          success: success,
          elapsedMs: clock.elapsedMilliseconds,
        );
    }
  }
}

final class _ObservedCodec implements ui.Codec {
  final ui.Codec delegate;
  final KlipyNativeObservation observation;
  bool _disposed = false;
  _ObservedCodec(this.delegate, this.observation, int pixels) {
    observation.codecCreated(delegate.frameCount, pixels);
  }
  @override
  int get frameCount => delegate.frameCount;
  @override
  int get repetitionCount => delegate.repetitionCount;
  @override
  Future<ui.FrameInfo> getNextFrame() async {
    final clock = Stopwatch()..start();
    observation.beginDecode(0);
    var success = false;
    try {
      final frame = await delegate.getNextFrame();
      success = true;
      return frame;
    } finally {
      observation.endDecode(
        success: success,
        elapsedMs: clock.elapsedMilliseconds,
      );
    }
  }

  @override
  void dispose() {
    delegate.dispose();
    if (!_disposed) {
      _disposed = true;
      observation.codecDisposed();
    }
  }
}
