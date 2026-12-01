import 'dart:async';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_service_operation.dart';

void main() {
  test(
    'deferred media starts in order only after real account settlement',
    () async {
      final admission = OptionalServiceAdmission();
      final firstHeld = Completer<int>();
      final secondHeld = Completer<int>();
      final started = <int>[];
      final first = admission.runGifMedia<int>(
        'cards',
        isCurrent: () => true,
        work: (_) {
          started.add(1);
          return firstHeld.future;
        },
      );
      final second = admission.runGifMediaDeferred<int>(
        'cards',
        isCurrent: () => true,
        work: (op) {
          expect(op.remaining, lessThan(const Duration(seconds: 20)));
          started.add(2);
          return secondHeld.future;
        },
      );
      final third = admission.runGifMediaDeferred<int>(
        'cards',
        isCurrent: () => true,
        work: (_) async {
          started.add(3);
          return 3;
        },
      );
      expect(started, [1]);
      expect(admission.pendingGifMediaCount, 2);
      var drained = false;
      unawaited(admission.whenDrained.then((_) => drained = true));
      firstHeld.complete(1);
      expect(await first.result, 1);
      await Future<void>.delayed(Duration.zero);
      expect(started, [1, 2]);
      expect(drained, isFalse);
      secondHeld.complete(2);
      expect(await second, 2);
      expect(await third, 3);
      await admission.whenDrained;
      expect(started, [1, 2, 3]);
      expect(admission.pendingGifMediaCount, 0);
    },
  );

  test(
    'revoke drops old queued cards while raw work retains custody',
    () async {
      final admission = OptionalServiceAdmission();
      final held = Completer<int>();
      final first = admission.runGifMedia<int>(
        'account',
        isCurrent: () => true,
        work: (_) => held.future,
      );
      var oldStarted = false, newStarted = false;
      final old = admission.runGifMediaDeferred<int>(
        'account',
        isCurrent: () => true,
        work: (_) async {
          oldStarted = true;
          return 2;
        },
      );
      admission.cancelAccount('account');
      expect(await first.result, isNull);
      expect(await old, isNull);
      final replacement = admission.runGifMediaDeferred<int>(
        'account',
        isCurrent: () => true,
        work: (_) async {
          newStarted = true;
          return 3;
        },
      );
      expect(admission.activeCount, 1);
      expect(newStarted, isFalse);
      held.complete(1);
      expect(await replacement, 3);
      await admission.whenDrained;
      expect(oldStarted, isFalse);
      expect(newStarted, isTrue);
    },
  );

  test('stale tile never dispatches and media wait expires without I/O', () {
    fakeAsync((clock) {
      final admission = OptionalServiceAdmission();
      final held = Completer<int>();
      admission.runGifMedia<int>(
        'a',
        isCurrent: () => true,
        work: (_) => held.future,
      );
      var current = true, called = false, finished = false;
      admission
          .runGifMediaDeferred<int>(
            'a',
            isCurrent: () => current,
            work: (_) async {
              called = true;
              return 2;
            },
          )
          .then((value) {
            expect(value, isNull);
            finished = true;
          });
      current = false;
      clock.elapse(const Duration(seconds: 20));
      clock.flushMicrotasks();
      expect(finished, isTrue);
      expect(called, isFalse);
      expect(admission.activeCount, 1);
      expect(admission.pendingGifMediaCount, 0);
      held.complete(1);
      clock.flushMicrotasks();
      expect(admission.activeCount, 0);
    });
  });

  test(
    'global and account waiting caps reject overflow; shutdown drains safely',
    () async {
      final admission = OptionalServiceAdmission();
      final held = Completer<int>();
      final active = [
        for (var i = 0; i < 4; i++)
          admission
              .runGifMedia<int>(
                '$i',
                isCurrent: () => true,
                work: (_) => held.future,
              )
              .result,
      ];
      var started = 0;
      Future<int?> queue(String account) => admission.runGifMediaDeferred<int>(
        account,
        isCurrent: () => true,
        work: (_) async => ++started,
      );
      final pending = [for (var i = 0; i < 24; i++) queue('a')];
      expect(await queue('a'), isNull);
      pending.addAll([
        for (var i = 0; i < 24; i++) queue('b'),
        for (var i = 0; i < 16; i++) queue('c'),
      ]);
      expect(await queue('d'), isNull);
      expect(admission.pendingGifMediaCount, 64);
      admission.shutdown();
      expect(await Future.wait(pending), everyElement(isNull));
      expect(await Future.wait(active), everyElement(isNull));
      expect(started, 0);
      expect(admission.activeCount, 4);
      held.complete(1);
      await admission.whenDrained;
      expect(admission.pendingGifMediaCount, 0);
    },
  );
  test(
    'eight-second chain caps child at four and child cancel fences parent',
    () async {
      final admission = OptionalServiceAdmission();
      final held = Completer<int>();
      var nextStarted = false;
      final pending = admission.runDiscovery<int>(
        'default-chain',
        isCurrent: () => true,
        work: (chain) async {
          expect(chain.budget, const Duration(seconds: 8));
          final value = await chain.metadataRequest<int>((request) {
            expect(request.budget, const Duration(seconds: 4));
            request.cancel();
            expect(chain.check, throwsA(isA<OptionalServiceUnavailable>()));
            return held.future;
          });
          nextStarted = true;
          return value;
        },
      );
      expect(await pending, isNull);
      expect(admission.activeCount, 1);
      held.complete(1);
      await admission.whenDrained;
      expect(nextStarted, isFalse);
      expect(admission.activeCount, 0);
    },
  );
  test(
    'discovery child shares the original deadline and cancellation',
    () async {
      final admission = OptionalServiceAdmission();
      final held = Completer<int>();
      final pending = admission.runDiscovery<int>(
        'chain',
        budget: const Duration(milliseconds: 40),
        isCurrent: () => true,
        work: (chain) => chain.metadataRequest((request) async {
          expect(
            request.budget,
            lessThanOrEqualTo(const Duration(milliseconds: 40)),
          );
          return held.future;
        }),
      );
      expect(await pending, isNull);
      expect(admission.activeCount, 1);
      held.complete(1);
      await admission.whenDrained;
    },
  );

  test('completed request cannot reset the discovery deadline', () async {
    final admission = OptionalServiceAdmission();
    var secondStarted = false;
    expect(
      await admission.runDiscovery<int>(
        'chain',
        budget: const Duration(milliseconds: 30),
        isCurrent: () => true,
        work: (chain) async {
          await chain.metadataRequest((_) async => 1);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          return chain.metadataRequest((_) async {
            secondStarted = true;
            return 2;
          });
        },
      ),
      isNull,
    );
    await admission.whenDrained;
    expect(secondStarted, isFalse);
  });
  test(
    'timeout fences result but holds account until work actually settles',
    () async {
      final admission = OptionalServiceAdmission();
      final held = Completer<int>();
      final result = admission.run<int>(
        'a',
        budget: const Duration(milliseconds: 20),
        isCurrent: () => true,
        work: (op) => held.future,
      );
      expect(await result, isNull);
      expect(admission.activeCount, 1);
      var called = false;
      expect(
        await admission.run<int>(
          'a',
          budget: const Duration(seconds: 1),
          isCurrent: () => true,
          work: (_) async {
            called = true;
            return 2;
          },
        ),
        isNull,
      );
      expect(called, isFalse);
      held.complete(1);
      await admission.whenDrained;
      expect(admission.activeCount, 0);
    },
  );

  test(
    'global admission has no waiting queue and shutdown fences held work',
    () async {
      final admission = OptionalServiceAdmission();
      final held = Completer<int>();
      final results = [
        for (var i = 0; i < 4; i++)
          admission.run<int>(
            '$i',
            budget: const Duration(seconds: 1),
            isCurrent: () => true,
            work: (_) => held.future,
          ),
      ];
      expect(admission.activeCount, 4);
      expect(
        await admission.run<int>(
          '5',
          budget: const Duration(seconds: 1),
          isCurrent: () => true,
          work: (_) async => 5,
        ),
        isNull,
      );
      admission.shutdown();
      expect(await Future.wait(results), everyElement(isNull));
      expect(admission.activeCount, 4);
      var drained = false;
      unawaited(
        admission.whenDrained.then((_) {
          drained = true;
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(drained, isFalse);
      held.complete(1);
      await admission.whenDrained;
      expect(drained, isTrue);
    },
  );

  test(
    'generation checked at stage and delivery; errors settle safely',
    () async {
      final admission = OptionalServiceAdmission();
      var current = true;
      final held = Completer<int>();
      final result = admission.run<int>(
        'a',
        budget: const Duration(seconds: 1),
        isCurrent: () => current,
        work: (op) async {
          await held.future;
          op.check();
          return 1;
        },
      );
      current = false;
      held.complete(1);
      expect(await result, isNull);
      await admission.whenDrained;
      expect(admission.activeCount, 0);
      expect(
        await admission.run<int>(
          'a',
          budget: const Duration(seconds: 1),
          isCurrent: () => true,
          work: (_) async => throw StateError('synthetic'),
        ),
        isNull,
      );
      await admission.whenDrained;
    },
  );
}
