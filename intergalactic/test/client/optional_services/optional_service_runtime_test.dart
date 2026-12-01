import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';

void main() {
  test(
    'session cache generations survive replacement and relogin without reuse',
    () {
      final runtime = OptionalServiceRuntime.instance;
      final owner = Object();
      final first = runtime.attach('cache-epoch', owner);
      expect(runtime.attach('cache-epoch', owner), same(first));
      final replacement = runtime.attach('cache-epoch', Object());
      expect(replacement.generation, greaterThan(first.generation));
      expect(first.isCurrent, isFalse);
      replacement.revoke();
      final relogin = runtime.attach('cache-epoch', owner);
      expect(relogin.generation, greaterThan(replacement.generation));
      first.revoke();
      expect(relogin.isCurrent, isTrue);
      relogin.revoke();
    },
  );
  test(
    'relogin with a new local client id cannot bypass Matrix account admission',
    () async {
      final runtime = OptionalServiceRuntime.instance;
      const identity = 'matrix:@alice:example.test';
      final first = runtime.attach(
        'random-local-one',
        Object(),
        accountIdentity: identity,
      );
      final held = Completer<int>();
      final pending = first.runMetadata<int>(work: (_) => held.future);
      first.revoke();
      expect(await pending, isNull);
      final relogin = runtime.attach(
        'random-local-two',
        Object(),
        accountIdentity: identity,
      );
      var started = false;
      expect(
        await relogin.runMetadata<int>(
          work: (_) async {
            started = true;
            return 2;
          },
        ),
        isNull,
      );
      expect(started, isFalse);
      held.complete(1);
      await runtime.whenDrained;
      expect(await relogin.runMetadata<int>(work: (_) async => 2), 2);
      relogin.revoke();
    },
  );
  test(
    'replacing an account fences old work without releasing its slot',
    () async {
      final runtime = OptionalServiceRuntime.instance;
      final old = runtime.attach('runtime-test-a', Object());
      final held = Completer<int>();
      final pending = old.runMetadata<int>(work: (_) => held.future);
      final replacement = runtime.attach('runtime-test-a', Object());
      expect(await pending, isNull);
      expect(old.isCurrent, isFalse);
      var started = false;
      expect(
        await replacement.runMetadata<int>(
          work: (_) async {
            started = true;
            return 2;
          },
        ),
        isNull,
      );
      expect(started, isFalse);
      old.revoke(); // A late old-owner cleanup must not revoke the replacement.
      expect(replacement.isCurrent, isTrue);
      held.complete(1);
      await runtime.whenDrained;
      expect(await replacement.runMetadata<int>(work: (_) async => 2), 2);
      replacement.revoke();
    },
  );

  test(
    'revoked accounts retain all four global slots until actual drain',
    () async {
      final runtime = OptionalServiceRuntime.instance;
      final held = Completer<int>();
      final sessions = [
        for (var i = 0; i < 4; i++) runtime.attach('runtime-$i', Object()),
      ];
      final pending = [
        for (final session in sessions)
          session.runMetadata<int>(work: (_) => held.future),
      ];
      for (final session in sessions) {
        session.revoke();
      }
      expect(await Future.wait(pending), everyElement(isNull));
      final other = runtime.attach('runtime-other', Object());
      var started = false;
      expect(
        await other.runMetadata<int>(
          work: (_) async {
            started = true;
            return 3;
          },
        ),
        isNull,
      );
      expect(started, isFalse);
      held.complete(1);
      await runtime.whenDrained;
      expect(await other.runMetadata<int>(work: (_) async => 3), 3);
      other.revoke();
    },
  );
}
