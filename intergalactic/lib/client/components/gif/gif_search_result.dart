import 'package:flutter/foundation.dart';

import 'giphy_v1_client.dart';
import 'klipy_message.dart';

class GifSearchResult {
  final Uri previewUrl;
  final Uri fullResUrl;
  final double x;
  final double y;
  final String mimeType;
  final KlipyMessage? providerMessage;
  final KlipyMessage? previewMessage;
  final Future<void> Function()? reportShare;
  final Future<void> Function(String confirmedMatrixEventId)?
  reportConfirmedShare;
  final GiphyResult? giphyResult;
  final Future<Uint8List> Function(String)? mediaFetch;
  // Adds the card incarnation to account/source consent before deferred I/O.
  final Future<Uint8List> Function(String, bool Function())? scopedMediaFetch;
  final bool Function()? isCurrent;
  final bool allowSend;
  final Listenable? changes;
  final String? attributionLabel;

  GifSearchResult(
    this.previewUrl,
    this.fullResUrl,
    this.x,
    this.y,
    this.mimeType, {
    this.providerMessage,
    this.previewMessage,
    this.reportShare,
    this.reportConfirmedShare,
    this.giphyResult,
    this.mediaFetch,
    this.scopedMediaFetch,
    this.isCurrent,
    this.allowSend = true,
    this.changes,
    this.attributionLabel,
  });
}
