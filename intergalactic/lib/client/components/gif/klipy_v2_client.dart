import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intergalactic/config/klipy_qa_environment.dart';

import 'gif_search_result.dart';
import 'klipy_message.dart';
import 'klipy_diagnostics.dart';
import 'klipy_native_observation.dart';

typedef KlipyApiRequest = Future<Map<String, dynamic>> Function(Uri uri);

/// Fixed, redacted status evidence from the caller's bounded transport.
final class KlipyRequestFailure implements Exception {
  const KlipyRequestFailure(this.statusCode, {this.retryAfter});
  final int statusCode;
  final Duration? retryAfter;
  @override
  String toString() => 'KlipyRequestFailure(statusCode: $statusCode)';
}

final class KlipyFeed {
  final List<GifSearchResult> items;
  final String? next;
  KlipyFeed(List<GifSearchResult> items, this.next)
    : items = List.unmodifiable(items);
}

/// Requires an explicitly supplied, separately approved client credential.
/// No legacy key lookup, relay, persistent feed cache or retry is provided.
final class KlipyV2Client {
  final String _credential;
  final KlipyApiRequest? _request;
  final KlipyDiagnosticObserver? _observer;
  final KlipyNativeObservation? _native;
  KlipyV2Client({
    required String credential,
    KlipyApiRequest? request,
    KlipyDiagnosticObserver? diagnosticObserver,
    KlipyNativeObservation? nativeObservation,
  }) : _credential = credential,
       _request = request,
       _observer = isKlipyQaWindows ? diagnosticObserver : null,
       _native = nativeObservation ?? currentKlipyNativeObservation {
    if (credential.isEmpty || credential.length > 512)
      throw const KlipyRefusal('configuration');
  }

  Future<KlipyFeed> search(String query, {String? cursor}) =>
      _feed('/v2/search', query: query, cursor: cursor);
  Future<KlipyFeed> featured({String? cursor}) =>
      _feed('/v2/featured', cursor: cursor);

  /// A binding clone keeps the provisioned credential encapsulated. It never
  /// falls back to this instance's original network callback after failure.
  KlipyV2Client boundRequest(
    KlipyApiRequest request, {
    required bool Function() isCurrent,
  }) => KlipyV2Client(
    credential: _credential,
    request: (uri) async {
      if (!isCurrent()) throw const KlipyRefusal('stale');
      final value = await request(uri);
      if (!isCurrent()) throw const KlipyRefusal('stale');
      return value;
    },
    diagnosticObserver: _observer,
    nativeObservation: _native,
  );

  Uri _uri(String path, Map<String, String> parameters) =>
      Uri.https('api.klipy.com', path, {'key': _credential, ...parameters});

  void _record(
    KlipyDiagnosticTrace? trace,
    void Function(KlipyDiagnosticTrace) action,
  ) {
    if (trace == null) return;
    try {
      action(trace);
    } catch (_) {
      /* Diagnostics cannot change acceptance. */
    }
  }

  Future<Map<String, dynamic>> _get(
    Uri uri, [
    KlipyDiagnosticTrace? trace,
  ]) async {
    try {
      return await (_request != null
              ? _request(uri)
              : _nativeRequest(uri, trace))
          .timeout(const Duration(seconds: 20));
    } on KlipyRequestFailure {
      rethrow;
    } catch (_) {
      _record(trace, (t) => t.fail(KlipyRefusalStage.request));
      throw const KlipyRefusal('request');
    }
  }

  Future<Map<String, dynamic>> _nativeRequest(
    Uri uri,
    KlipyDiagnosticTrace? trace,
  ) async {
    if (kIsWeb) throw const KlipyRefusal('platform');
    final client = http.Client();
    final operation = switch (uri.path) {
      '/v2/search' => KlipyNativeOperation.search,
      '/v2/featured' => KlipyNativeOperation.featured,
      _ => KlipyNativeOperation.registerShare,
    };
    final observation = _native?.begin(
      operation,
      KlipyNativeLayer.applicationRequest,
    );
    final deadline = Timer(const Duration(seconds: 20), client.close);
    try {
      final request = http.Request('GET', uri)..followRedirects = false;
      _native?.guard(
        () => observation?.request(
          expectedDestination:
              uri.scheme == 'https' && uri.host == 'api.klipy.com',
          redirectsDisabled: !request.followRedirects,
          cookiePresent: request.headers.containsKey('cookie'),
          refererPresent: request.headers.containsKey('referer'),
          authorizationPresent: request.headers.containsKey('authorization'),
          userAgentPresent: request.headers.containsKey('user-agent'),
          apiKeyQueryPresent: uri.queryParameters.containsKey('key'),
          mediaQueryAbsent: false,
        ),
      );
      final response = await client.send(request);
      observation?.response(
        response.statusCode,
        setCookiePresent: response.headers.containsKey('set-cookie'),
      );
      _record(trace, (t) => t.httpStatus = response.statusCode);
      if (response.statusCode != 200 ||
          (response.contentLength != null &&
              response.contentLength! > 524288)) {
        _record(
          trace,
          (t) => t.fail(
            response.statusCode != 200
                ? KlipyRefusalStage.httpStatus
                : KlipyRefusalStage.transportBound,
          ),
        );
        throw const KlipyRefusal('response');
      }
      final output = BytesBuilder(copy: false);
      await for (final bytes in response.stream.timeout(
        const Duration(seconds: 10),
      )) {
        if (bytes.length > 262144 || bytes.length > 524288 - output.length) {
          _record(trace, (t) => t.fail(KlipyRefusalStage.transportBound));
          throw const KlipyRefusal('response');
        }
        output.add(Uint8List.fromList(bytes));
        observation?.bytes(bytes.length);
      }
      dynamic json;
      try {
        json = jsonDecode(utf8.decode(output.takeBytes()));
      } catch (_) {
        _record(trace, (t) => t.fail(KlipyRefusalStage.jsonDecode));
        rethrow;
      }
      _record(trace, (t) => t.jsonDecoded = true);
      if (json is! Map<String, dynamic>) {
        _record(trace, (t) => t.fail(KlipyRefusalStage.rootMap));
        throw const KlipyRefusal('response');
      }
      _record(trace, (t) => t.mapAccepted = true);
      observation?.outcome(true);
      return json;
    } catch (_) {
      observation?.outcome(false);
      throw const KlipyRefusal('request');
    } finally {
      deadline.cancel();
      client.close();
      observation?.close();
    }
  }

  KlipyMessage _selectFormat(
    Map<String, dynamic> raw,
    Map formats,
    List<String> preference,
    KlipyDiagnosticTrace? trace, {
    required bool preview,
  }) {
    var oversized = false;
    for (final format in preference) {
      if (!formats.containsKey(format)) continue;
      final media = formats[format];
      _record(trace, (t) => t.media(media, preview: preview));
      try {
        final message = KlipyMessage.fromResult(
          raw,
          format: format,
          sensitiveValues: [_credential],
        );
        // Preserve ordinary unknown-size admission, but missing metadata cannot
        // establish that an alternative to a known-oversized format is smaller.
        if (oversized && message.size == null) continue;
        return message;
      } on KlipyRefusal catch (error) {
        // fromResult checks ALL non-size policy before its size refusal. Only
        // a fully otherwise-valid, genuinely oversized integer is eligible.
        if (error.stage != KlipyRefusalStage.mediaSize ||
            media is! Map ||
            media['size'] is! int ||
            media['size'] <= KlipyMessage.maxMediaBytes)
          rethrow;
        oversized = true;
      }
    }
    throw KlipyRefusal(
      'feed',
      stage: oversized
          ? KlipyRefusalStage.mediaSize
          : KlipyRefusalStage.formatType,
    );
  }

  Future<KlipyFeed> _feed(String path, {String? query, String? cursor}) async {
    final trace = _observer == null
        ? null
        : KlipyDiagnosticTrace(
            path == '/v2/search'
                ? KlipyOperation.search
                : KlipyOperation.featured,
          );
    try {
      if ((query != null &&
              (query.trim().isEmpty || utf8.encode(query).length > 2048)) ||
          (cursor != null &&
              (cursor.isEmpty || utf8.encode(cursor).length > 2048))) {
        _record(trace, (t) => t.fail(KlipyRefusalStage.query));
        throw const KlipyRefusal('query');
      }
      final data = await _get(
        _uri(path, {
          if (query != null) 'q': query,
          if (cursor != null) 'pos': cursor,
          'limit': '24',
          'media_filter': 'gif,mediumgif,tinygif,nanogif',
        }),
        trace,
      );
      _record(trace, (t) => t.root(data));
      try {
        if (data.keys.any((k) => !{'results', 'next', 'locale'}.contains(k)))
          throw const KlipyRefusal(
            'feed',
            stage: KlipyRefusalStage.rootUnknownField,
          );
        if (data['results'] is! List)
          throw const KlipyRefusal(
            'feed',
            stage: KlipyRefusalStage.rootResultsType,
          );
        if ((data['results'] as List).length > 24)
          throw const KlipyRefusal(
            'feed',
            stage: KlipyRefusalStage.rootResultBound,
          );
        final next = data['next'];
        if (next != null &&
            (next is! String || utf8.encode(next).length > 2048))
          throw const KlipyRefusal('feed', stage: KlipyRefusalStage.rootCursor);
        final items = <GifSearchResult>[];
        for (final raw in data['results'] as List) {
          if (raw is! Map<String, dynamic>)
            throw const KlipyRefusal(
              'feed',
              stage: KlipyRefusalStage.entryType,
            );
          _record(trace, (t) => t.entry(raw));
          final formats = raw['media_formats'];
          if (formats is! Map)
            throw const KlipyRefusal(
              'feed',
              stage: KlipyRefusalStage.formatType,
            );
          final selected = _selectFormat(
            raw,
            formats,
            const ['gif', 'mediumgif', 'tinygif', 'nanogif'],
            trace,
            preview: false,
          );
          final preview = _selectFormat(
            raw,
            formats,
            const ['tinygif', 'nanogif', 'mediumgif', 'gif'],
            trace,
            preview: true,
          );
          final selection = _native?.selection(selected.id, query);
          final result = GifSearchResult(
            Uri.parse(preview.mediaUrl),
            Uri.parse(selected.mediaUrl),
            selected.width.toDouble(),
            selected.height.toDouble(),
            'image/gif',
            providerMessage: selected,
            previewMessage: preview,
            reportShare: () => _report(selected.id, query, selection),
          );
          if (selection != null) _native?.bind(result, selection);
          items.add(result);
        }
        _record(trace, (t) => t.parserAccepted = true);
        return KlipyFeed(items, next == '' ? null : next);
      } catch (error) {
        _record(
          trace,
          (t) => t.fail(
            error is KlipyRefusal
                ? error.stage
                : KlipyRefusalStage.unsupportedSelection,
          ),
        );
        throw const KlipyRefusal('unsupported-feed');
      }
    } finally {
      if (trace != null) {
        try {
          _observer?.call(trace.report());
        } catch (_) {
          /* Never emit observer exceptions. */
        }
      }
    }
  }

  Future<void> _report(
    String id,
    String? query,
    KlipyNativeSelection? selection,
  ) async {
    _native?.startReport(selection, id, query);
    var observed = false;
    try {
      final result = await _get(
        _uri('/v2/registershare', {'id': id, if (query != null) 'q': query}),
      );
      final resultTrue = result['result'] is bool && result['result'] == true;
      final list = result['data'] is List;
      _native?.finishReport(result: resultTrue, list: list, transport: true);
      observed = true;
      if (!resultTrue || !list) throw const KlipyRefusal('share-report');
    } catch (_) {
      if (!observed)
        _native?.finishReport(result: false, list: false, transport: false);
      rethrow;
    }
  }

  @override
  String toString() => 'KlipyV2Client(redacted)';
}
