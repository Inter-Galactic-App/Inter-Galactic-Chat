import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import '../../scripts/klipy_client_build.dart';
import 'klipy_client_build_test.dart' show Files, request;

class Child implements KlipyRunningChild {
  Child(this.pid, {this.killResult = true, this.pendingKill});
  @override
  final int pid;
  final bool killResult;
  final Future<bool>? pendingKill;
  final exited = Completer<int>();
  final out = StreamController<List<int>>(),
      err = StreamController<List<int>>();
  int kills = 0;
  @override
  Future<int> get exitCode => exited.future;
  @override
  Stream<List<int>> get output => out.stream;
  @override
  Stream<List<int>> get errors => err.stream;
  @override
  Future<bool> terminateTree() async {
    kills++;
    return pendingKill ?? killResult;
  }

  void finish({bool closePipes = true}) {
    if (!exited.isCompleted) exited.complete(0);
    if (closePipes) {
      out.close();
      err.close();
    }
  }

  Future<void> dispose() async {
    if (!out.isClosed) await out.close();
    if (!err.isClosed) await err.close();
  }
}

KlipyChildSession session(KlipyStartChild start) => KlipyChildSession(
  start: start,
  discardOutput: true,
  outputSink: (_) {
    fail('stdout escaped');
  },
  errorSink: (_) {
    fail('stderr escaped');
  },
  stageBudget: const Duration(milliseconds: 200),
  settlementBudget: const Duration(milliseconds: 20),
);

void main() {
  test(
    'kill acknowledgement that never settles is bounded and retains residue',
    () async {
      final child = Child(1006, pendingKill: Completer<bool>().future);
      late KlipyChildSession controller;
      controller = session((args) async {
        scheduleMicrotask(() {
          controller.cancel();
          child.finish();
        });
        return child;
      });
      final files = Files();
      try {
        await expectLater(
          runKlipyBuild(
            request: request(),
            arguments: ['build', 'windows'],
            files: files,
            child: (a, e, d) => controller.run([a]),
          ).timeout(const Duration(seconds: 3)),
          throwsA(isA<KlipyChildIncomplete>()),
        );
        expect(files.outputs, 0);
        expect(files.asset.closed, false);
        expect(files.asset.retained, [1006]);
        expect(child.kills, 1);
      } finally {
        await child.dispose();
      }
    },
  );
  test(
    'production session drains raw and encoded canary without emitting it',
    () async {
      final child = Child(1000);
      final controller = session((args) async {
        scheduleMicrotask(() {
          child.out.add(utf8.encode('SYNTHETIC-NOT-A-CREDENTIAL'));
          child.err.add(
            utf8.encode(
              base64.encode(utf8.encode('SYNTHETIC-NOT-A-CREDENTIAL')),
            ),
          );
          child.finish();
        });
        return child;
      });
      try {
        expect(
          await controller.run([
            ['build'],
          ]),
          0,
        );
      } finally {
        await child.dispose();
      }
    },
  );

  test('reserved define/option names refuse in either argument form', () {
    for (final args in [
      ['--dart-define=KLIPY_API_KEY=synthetic'],
      ['--dart-define', 'ENABLE_KLIPY_PRIVATE_QA=true'],
      ['--dart-define=ENABLE_KLIPY_DISTRIBUTABLE_CLIENT=true'],
      ['--dart-define-from-file=synthetic.json'],
      ['--klipy_api_key=synthetic'],
    ]) {
      expect(
        () => validateKlipyArguments(args),
        throwsA(isA<KlipyBuildRefusal>()),
      );
    }
    final r = request(
      enabled: false,
      env: {
        'DART_DEFINES': base64.encode(
          utf8.encode('KLIPY_CLIENT_POLICY_ID=synthetic'),
        ),
      },
    );
    expect(r.validateInheritedDefines, throwsA(isA<KlipyBuildRefusal>()));
  });
  test(
    'config cancellation plus zero exit is terminal; build never starts',
    () async {
      final child = Child(1001);
      var starts = 0;
      late KlipyChildSession controller;
      controller = session((args) async {
        starts++;
        scheduleMicrotask(() {
          controller.cancel();
          child.finish();
        });
        return child;
      });
      try {
        expect(
          await controller.run([
            ['config', '--enable-windowing'],
            ['build', 'windows'],
          ]),
          130,
        );
        expect(starts, 1);
        expect(child.kills, 1);
      } finally {
        await child.dispose();
      }
    },
  );
  test('cancelled zero-exit build never verifies output', () async {
    final child = Child(1002);
    late KlipyChildSession controller;
    controller = session((args) async {
      scheduleMicrotask(() {
        controller.cancel();
        child.finish();
      });
      return child;
    });
    final files = Files();
    try {
      expect(
        await runKlipyBuild(
          request: request(),
          arguments: ['build', 'windows'],
          files: files,
          child: (a, e, d) => controller.run([a]),
        ),
        130,
      );
      expect(files.outputs, 0);
      expect(files.asset.closed, true);
      expect(files.asset.retained, isNull);
    } finally {
      await child.dispose();
    }
  });
  test(
    'kill failure retains input and claim instead of generic cleanup',
    () async {
      final child = Child(1003, killResult: false);
      late KlipyChildSession controller;
      controller = session((args) async {
        scheduleMicrotask(() {
          controller.cancel();
          child.finish();
        });
        return child;
      });
      final files = Files();
      try {
        await expectLater(
          runKlipyBuild(
            request: request(),
            arguments: ['build', 'windows'],
            files: files,
            child: (a, e, d) => controller.run([a]),
          ),
          throwsA(isA<KlipyChildIncomplete>()),
        );
        expect(files.outputs, 0);
        expect(files.asset.closed, false);
        expect(files.asset.retained, [1003]);
        expect(child.kills, 1);
      } finally {
        await child.dispose();
      }
    },
  );
  test(
    'inherited pipe that never closes settles bounded and retains residue',
    () async {
      final child = Child(1004);
      final files = Files();
      final controller = session((args) async {
        scheduleMicrotask(() {
          child.finish(closePipes: false);
        });
        return child;
      });
      try {
        await expectLater(
          runKlipyBuild(
            request: request(),
            arguments: ['build', 'windows'],
            files: files,
            child: (a, e, d) => controller.run([a]),
          ).timeout(const Duration(seconds: 3)),
          throwsA(isA<KlipyChildIncomplete>()),
        );
        expect(files.asset.retained, [1004]);
        expect(files.asset.closed, false);
        expect(files.outputs, 0);
        expect(child.kills, 1);
      } finally {
        await child.dispose();
      }
    },
  );
  test(
    'cancel during drain after zero exit is latched before next stage',
    () async {
      final child = Child(1005);
      var starts = 0;
      late KlipyChildSession controller;
      controller = session((args) async {
        starts++;
        scheduleMicrotask(() {
          child.finish(closePipes: false);
          child.exited.future.then((_) {
            controller.cancel();
            child.out.close();
            child.err.close();
          });
        });
        return child;
      });
      try {
        expect(
          await controller.run([
            ['config'],
            ['build'],
          ]),
          130,
        );
        expect(starts, 1);
        expect(child.kills, 1);
      } finally {
        await child.dispose();
      }
    },
  );
}
