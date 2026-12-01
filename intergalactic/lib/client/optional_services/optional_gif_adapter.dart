import 'package:intergalactic/config/homeserver_service_registry.dart';

import 'optional_gif_protocol.dart';

/// Prepared intent for an injected exchange. No native transport or media
/// loader is selected here, and there is no production consumer in this slice.
class OptionalGifInvocation {
  OptionalGifInvocation._({
    required this.matrixUserId,
    required this.endpoint,
    required this.selectionGeneration,
    required OptionalGifSearchRequest request,
    required bool Function() isCurrent,
  }) : body = request.toJson(),
       _isCurrent = isCurrent;
  final String matrixUserId;
  final Uri endpoint;
  final int selectionGeneration;
  String get method => 'POST';
  final Map<String, Object?> body;
  final bool Function() _isCurrent;
  bool get isCurrent => _isCurrent();
}

/// Inactive semantic adapter, with injected data and independent permission.
/// The caller must resolve a fresh selection before every operation. Registry
/// membership alone is not permission; exchange admission/bytes/cancellation,
/// provider rights and media loading remain separately gated responsibilities.
class OptionalGifAdapter {
  OptionalGifAdapter({
    required this.registry,
    required this.isAllowed,
    required this.exchange,
  });
  final HomeserverServiceRegistry registry;
  final bool Function() isAllowed;
  final Future<OptionalGifReply> Function(OptionalGifInvocation) exchange;
  int _generation = 0;
  bool _closed = false;

  void dispose() {
    _closed = true;
    _generation++;
  }

  Future<OptionalGifOutcome?> search({
    required OptionalServiceSelection selection,
    required OptionalGifSearchRequest request,
  }) async {
    final generation = ++_generation;
    bool current() {
      if (_closed || generation != _generation || !isAllowed()) return false;
      return !_closed &&
          generation == _generation &&
          registry.isCurrent(selection);
    }

    if (!current() ||
        selection.protocol != 'ig.gif.v1' ||
        selection.endpoint == null)
      return null;
    final invocation = OptionalGifInvocation._(
      matrixUserId: registry.matrixUserId,
      endpoint: selection.endpoint!,
      selectionGeneration: selection.generation,
      request: request,
      isCurrent: current,
    );
    try {
      final reply = await exchange(invocation);
      if (!current()) return null;
      final outcome = decodeOptionalGifReply(
        reply,
        request: request,
        endpoint: invocation.endpoint,
      );
      return current() ? outcome : null;
    } on FormatException {
      return current()
          ? const OptionalGifFailure(OptionalGifFailureKind.invalidResponse)
          : null;
    } catch (_) {
      return current()
          ? const OptionalGifFailure(OptionalGifFailureKind.exchangeFailed)
          : null;
    }
  }
}
