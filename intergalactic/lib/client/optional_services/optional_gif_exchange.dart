import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/homeserver_service_registry.dart';
import 'optional_gif_json.dart';
import 'optional_gif_protocol.dart';
import 'optional_service_bounded_socket.dart';
import 'optional_service_operation.dart';
import 'optional_service_transport.dart' show optionalServiceElapsed;

enum OptionalGifApiStatus {
  completed,
  busy,
  unavailable,
  unsupportedRetryDelay,
}

class OptionalGifApiResult {
  const OptionalGifApiResult(this.status, {this.outcome, this.retryNotBefore});
  final OptionalGifApiStatus status;
  final OptionalGifOutcome? outcome;

  /// Isolate-local monotonic hint only. No timer, lease extension or replay.
  final Duration? retryNotBefore;
}

typedef OptionalGifSocketSupplier =
    Future<SecureSocket> Function(Uri, OptionalServiceOperation);

/// Inactive API-only exchange. The supplier must already enforce the reviewed
/// numeric-public-address/original-host TLS policy. No default dialer exists.
/// Synthetic socket composition does not establish that platform contract.
class OptionalGifExchange {
  OptionalGifExchange({
    required this.registry,
    required this.isAllowed,
    required this.openSocket,
    required this.onCapabilityGone,
    DateTime Function()? utcNow,
    Duration Function()? elapsed,
  }) : _utcNow = utcNow ?? (() => DateTime.now().toUtc()),
       _elapsed = elapsed ?? optionalServiceElapsed;
  final HomeserverServiceRegistry registry;
  final bool Function() isAllowed;
  final OptionalGifSocketSupplier openSocket;

  /// Selection-scoped invalidation + one bounded metadata-refresh signal. Only
  /// called for a still-current 404/410 after raw IO releases account admission.
  final Future<void> Function(OptionalServiceSelection) onCapabilityGone;
  final DateTime Function() _utcNow;
  final Duration Function() _elapsed;
  int _generation = 0;
  bool _closed = false;
  OptionalServiceOperation? _active;
  void clear() {
    _generation++;
    _active?.cancel();
  }

  void dispose() {
    _closed = true;
    clear();
  }

  Future<OptionalGifApiResult?> search({
    required OptionalGifSearchRequest request,
    required bool Function() isCurrent,
  }) async {
    clear();
    final generation = _generation;
    bool owner() =>
        !_closed &&
        generation == _generation &&
        registry.session.isCurrent &&
        isCurrent() &&
        isAllowed();
    if (!owner()) return null;
    final selection = await registry.resolve(OptionalIntegration.gif);
    bool current() => owner() && registry.isCurrent(selection);
    if (!current()) return null;
    final endpoint = selection.endpoint;
    if (selection.protocol != 'ig.gif.v1' || endpoint == null)
      return const OptionalGifApiResult(OptionalGifApiStatus.unavailable);
    final body = utf8.encode(jsonEncode(request.toJson()));
    if (body.length > 8192)
      return const OptionalGifApiResult(OptionalGifApiStatus.unavailable);
    final attempt = registry.session.runGifApi<OptionalGifApiResult>(
      isCurrent: current,
      work: (op) async {
        _active = op;
        try {
          return await _read(endpoint, body, request, op);
        } finally {
          if (identical(_active, op)) _active = null;
        }
      },
    );
    if (attempt.busy)
      return current()
          ? const OptionalGifApiResult(OptionalGifApiStatus.busy)
          : null;
    final result = await attempt.result;
    if (!current()) return null;
    // The work's finally awaited raw cleanup; admission's finally runs before
    // delivering this completed result. A cancelled early result is null.
    if (result?.outcome case OptionalGifFailure(
      kind: OptionalGifFailureKind.capabilityGone,
    )) {
      if (!current()) return null;
      try {
        await onCapabilityGone(selection);
      } catch (_) {}
      if (!owner()) return null;
    }
    return result;
  }

  Future<OptionalGifApiResult> _read(
    Uri endpoint,
    List<int> body,
    OptionalGifSearchRequest request,
    OptionalServiceOperation op,
  ) async {
    SecureSocket? raw;
    OptionalServiceBoundedSocket? socket;
    HttpClient? client;
    void abort() {
      socket?.destroy();
      raw?.destroy();
      client?.close(force: true);
    }

    op.onAbort(abort);
    try {
      op.check();
      raw = await openSocket(endpoint, op);
      op.check();
      socket = OptionalServiceBoundedSocket.gif(
        raw,
        op,
        endpoint: endpoint,
        bodyLength: body.length,
      );
      client = HttpClient()
        ..autoUncompress = false
        ..userAgent = null;
      client.findProxy = (_) => 'DIRECT';
      var supplied = false;
      client.connectionFactory = (uri, proxyHost, proxyPort) async {
        op.check();
        if (supplied ||
            proxyHost != null ||
            proxyPort != null ||
            uri.scheme != 'https' ||
            uri.host != endpoint.host ||
            uri.port != endpoint.port)
          throw const OptionalServiceUnavailable();
        supplied = true;
        return ConnectionTask.fromSocket(
          Future<Socket>.value(socket!),
          socket.destroy,
        );
      };
      final outgoing = await client.postUrl(endpoint);
      op.check();
      outgoing.followRedirects = false;
      outgoing.persistentConnection = false;
      outgoing.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      outgoing.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      outgoing.contentLength = body.length;
      outgoing.add(body);
      final incoming = await outgoing.close();
      op.check();
      final receivedUtc = _utcNow();
      final receivedElapsed = _elapsed();
      final limit = incoming.statusCode == 200 ? 524288 : 8192;
      final bytes = <int>[];
      await for (final chunk in incoming) {
        op.check();
        if (bytes.length + chunk.length > limit)
          throw const FormatException('Invalid GIF body');
        bytes.addAll(chunk);
      }
      socket.finishGif();
      op.check();
      final status = incoming.statusCode;
      final outcome = decodeOptionalGifReply(
        OptionalGifReply(
          status: status,
          body: const [401, 403, 404, 410].contains(status)
              ? null
              : parseOptionalGifJson(bytes),
        ),
        request: request,
        endpoint: endpoint,
      );
      op.check();
      return _retry(
        outcome,
        socket.gifHeaders[HttpHeaders.retryAfterHeader],
        receivedUtc,
        receivedElapsed,
      );
    } on FormatException {
      return const OptionalGifApiResult(
        OptionalGifApiStatus.completed,
        outcome: OptionalGifFailure(OptionalGifFailureKind.invalidResponse),
      );
    } catch (_) {
      return OptionalGifApiResult(
        OptionalGifApiStatus.completed,
        outcome: OptionalGifFailure(
          socket?.policyRejected == true
              ? OptionalGifFailureKind.invalidResponse
              : OptionalGifFailureKind.exchangeFailed,
        ),
      );
    } finally {
      abort();
      // Cancellation can complete the caller early, never this raw-work slot.
      if (socket != null) {
        await socket.gifSettled;
      } else if (raw != null) {
        try {
          await raw.done;
        } catch (_) {}
      }
      op.removeAbort(abort);
    }
  }

  OptionalGifApiResult _retry(
    OptionalGifOutcome outcome,
    List<String>? headers,
    DateTime utc,
    Duration elapsed,
  ) {
    Duration? delay;
    final bodyHint = outcome is OptionalGifFailure
        ? outcome.bodyRetryAfter
        : null;
    if (outcome is OptionalGifFailure)
      outcome = OptionalGifFailure(outcome.kind);
    if (headers == null) {
      delay = bodyHint;
    } else if (headers.length == 1) {
      final text = headers.single.trim();
      if (RegExp(r'^[0-9]+$').hasMatch(text)) {
        final digits = text.replaceFirst(RegExp(r'^0+'), '');
        final seconds = digits.isEmpty
            ? 0
            : digits.length > 4
            ? 3601
            : int.parse(digits);
        if (seconds > 3600)
          return OptionalGifApiResult(
            OptionalGifApiStatus.unsupportedRetryDelay,
            outcome: outcome,
          );
        delay = Duration(seconds: seconds);
      } else {
        try {
          final difference = _httpDate(text, utc).difference(utc);
          if (difference > const Duration(hours: 1))
            return OptionalGifApiResult(
              OptionalGifApiStatus.unsupportedRetryDelay,
              outcome: outcome,
            );
          delay = difference.isNegative ? Duration.zero : difference;
        } catch (_) {}
      }
    }
    return OptionalGifApiResult(
      OptionalGifApiStatus.completed,
      outcome: outcome,
      retryNotBefore: delay == null ? null : elapsed + delay,
    );
  }
}

// RFC9110 section5.6.7: the SDK parser normalizes invalid calendar fields and
// does not apply the HTTP obsolete two-digit-year rule. Validate before use.
DateTime _httpDate(String text, DateTime receipt) {
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final imf = RegExp(
    r'^(Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) ([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT$',
  ).firstMatch(text);
  final old = RegExp(
    r'^(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday), ([0-9]{2})-([A-Z][a-z]{2})-([0-9]{2}) ([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT$',
  ).firstMatch(text);
  final asc = RegExp(
    r'^(Mon|Tue|Wed|Thu|Fri|Sat|Sun) ([A-Z][a-z]{2}) ( [0-9]|[0-9]{2}) ([0-9]{2}):([0-9]{2}):([0-9]{2}) ([0-9]{4})$',
  ).firstMatch(text);
  final match = imf ?? old ?? asc;
  if (match == null) throw const FormatException('Invalid retry date');
  final month = months.indexOf(match[asc == null ? 3 : 2]!) + 1;
  final day = int.parse(match[asc == null ? 2 : 3]!.trim());
  var year = int.parse(match[asc == null ? 4 : 7]!);
  final hour = int.parse(match[asc == null ? 5 : 4]!);
  final minute = int.parse(match[asc == null ? 6 : 5]!);
  final second = int.parse(match[asc == null ? 7 : 6]!);
  if (old != null) year += ((receipt.year + 50) ~/ 100) * 100;
  if (month == 0 ||
      day < 1 ||
      day > 31 ||
      hour > 23 ||
      minute > 59 ||
      second > 60)
    throw const FormatException('Invalid retry date');
  var date = DateTime.utc(year, month, day, hour, minute);
  if (old != null &&
      date
          .add(Duration(seconds: second))
          .isAfter(
            DateTime.utc(
              receipt.year + 50,
              receipt.month,
              receipt.day,
              receipt.hour,
              receipt.minute,
              receipt.second,
              receipt.millisecond,
              receipt.microsecond,
            ),
          )) {
    year -= 100;
    date = DateTime.utc(year, month, day, hour, minute);
  }
  if (date.year != year ||
      date.month != month ||
      date.day != day ||
      days[date.weekday - 1] != match[1]!.substring(0, 3))
    throw const FormatException('Invalid retry date');
  return date.add(Duration(seconds: second));
}
