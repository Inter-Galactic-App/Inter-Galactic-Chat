import 'dart:async';

import 'package:intergalactic/client/components/gif/gif_component.dart';
import 'package:intergalactic/client/components/gif/gif_search_result.dart';
import 'package:intergalactic/client/components/gif/gif_account_runtime.dart';
import 'package:intergalactic/client/components/gif/giphy_message.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/client/components/gif/klipy_v2_client.dart';
import 'package:intergalactic/client/components/gif/klipy_native_observation.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/client/matrix/matrix_room.dart';
import 'package:intergalactic/client/matrix/matrix_timeline.dart';
import 'package:intergalactic/client/timeline_events/timeline_event.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:intergalactic/main.dart';
import 'package:matrix/matrix.dart' as matrix;

class GifSendException implements Exception {
  final String message;
  const GifSendException(this.message);
  @override
  String toString() => 'GifSendException: $message';
}

class MatrixGifComponent
    implements GifComponent<MatrixClient, MatrixRoom>, GifSearchPreparation {
  @override
  MatrixClient client;
  @override
  MatrixRoom room;
  final KlipyV2Client? directClient;
  final GifAccountRuntime? _runtime;
  final GifAccountRuntime? Function()? runtimeProvider;
  GifAccountRuntime? get runtime =>
      runtimeProvider != null ? runtimeProvider!() : _runtime;
  bool get _usesRuntime => runtimeProvider != null || _runtime != null;
  final KlipyNativeObservation? nativeObservation;

  // Production routes resolve through the account runtime. The injected direct
  // client remains available for existing isolated fixtures.
  MatrixGifComponent(
    this.client,
    this.room, {
    this.directClient,
    GifAccountRuntime? runtime,
    this.runtimeProvider,
    this.nativeObservation,
  }) : _runtime = runtime;

  @override
  String get searchPlaceholder => _usesRuntime
      ? runtime?.searchPlaceholder ?? 'Search GIFs'
      : 'Search KLIPY';

  @override
  Future<String> prepareSearch() async {
    if (!preferences.gifSearchEnabled.value)
      throw const GifUnavailable('search-disabled');
    if (_usesRuntime) {
      final owner = runtime;
      if (owner == null)
        throw const GifUnavailable('account-runtime-unavailable');
      final source = await owner.prepare();
      if (!owner.isCurrent || !preferences.gifSearchEnabled.value)
        throw const GifUnavailable('stale');
      return 'Search ${owner.consentFor(source).providerLabel}';
    }
    return searchPlaceholder;
  }

  @override
  Future<List<GifSearchResult>> search(String query) async {
    if (_usesRuntime) {
      final bound = runtime;
      if (bound == null)
        throw const GifUnavailable('account-runtime-unavailable');
      return bound.search(query);
    }
    if (!preferences.gifSearchEnabled.value ||
        !GifApiKeyStore.directSearchConsent) {
      throw const KlipyRefusal('consent');
    }
    final provider = directClient;
    if (provider == null)
      throw const KlipyRefusal('approved-client-unavailable');
    final feed = query.trim().isEmpty
        ? await provider.featured()
        : await provider.search(query);
    if (!preferences.gifSearchEnabled.value ||
        !GifApiKeyStore.directSearchConsent) {
      throw const KlipyRefusal('consent');
    }
    return feed.items;
  }

  @override
  Future<TimelineEvent?> sendGif(
    GifSearchResult gif,
    TimelineEvent? inReplyTo, {
    String? threadRootEventId,
    String? threadLastEventId,
  }) async {
    room.requireEncryptedSendAvailability();
    if (!_sendAllowed(gif)) {
      throw const KlipyRefusal('consent');
    }
    final Map<String, dynamic> content;
    if (gif.giphyResult case final selected?) {
      if (!_usesRuntime || gif.providerMessage != null) {
        throw const KlipyRefusal('unsupported-selection');
      }
      content = selected.message.toContent();
      if (GiphyEnvelope.read(content).message == null) {
        throw const KlipyRefusal('unsupported-selection');
      }
    } else {
      final selected = gif.providerMessage;
      if (selected == null) throw const KlipyRefusal('unsupported-selection');
      content = selected.toContent();
      final checked = KlipyEnvelope.read(
        content,
        sensitiveValues: !_usesRuntime
            ? [if (GifApiKeyStore.apiKey case final key?) key]
            : const [],
      );
      if (checked.message == null)
        throw const KlipyRefusal('unsupported-selection');
    }
    if (threadRootEventId != null) {
      content['m.relates_to'] = {
        'rel_type': 'm.thread',
        'event_id': threadRootEventId,
        'is_falling_back': inReplyTo == null,
        if (inReplyTo != null || threadLastEventId != null)
          'm.in_reply_to': {
            'event_id': inReplyTo?.eventId ?? threadLastEventId,
          },
      };
    } else if (inReplyTo != null) {
      content['m.relates_to'] = {
        'm.in_reply_to': {'event_id': inReplyTo.eventId},
      };
    }
    // SDK reply/thread arguments rewrite the fixed body and add quoted HTML;
    // relations are supplied directly instead, without copying quoted content.
    if (!_sendAllowed(gif)) throw const GifUnavailable('stale');
    final id = await room.matrixRoom.sendEvent(
      content,
      type: matrix.EventTypes.Message,
    );
    if (id == null) throw const GifSendException('The GIF link was not sent.');
    if (gif.giphyResult == null) {
      (nativeObservation ?? currentKlipyNativeObservation)?.confirmSend(gif);
    }
    if (!_sendAllowed(gif)) return null;
    if (gif.giphyResult case final selected?) {
      unawaited(selected.actions.sent(id).catchError((Object _) {}));
    } else if (gif.reportConfirmedShare case final report?) {
      unawaited(report(id).catchError((Object _) {}));
    } else if (gif.reportShare case final report?) {
      unawaited(report().catchError((Object _) {}));
    }
    final event = await room.matrixRoom.getEventById(id);
    if (!_sendAllowed(gif)) return null;
    if (event != null && room.timeline is MatrixTimeline) {
      return room.convertEvent(
        event,
        timeline: (room.timeline as MatrixTimeline).matrixTimeline,
      );
    }
    return null;
  }

  bool _sendAllowed(GifSearchResult gif) => _usesRuntime
      ? runtime?.canSend(gif) ?? false
      : preferences.gifSearchEnabled.value &&
            GifApiKeyStore.directSearchConsent &&
            gif.allowSend &&
            (gif.isCurrent?.call() ?? true);
}
