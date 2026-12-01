import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intergalactic/client/components/gif/klipy_diagnostics.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/client/components/gif/klipy_v2_client.dart';
import 'package:intergalactic/config/klipy_qa_environment.dart';

const canary = 'synthetic-private-canary-462815';
final escapedCanary = canary.codeUnits
    .map((unit) => '%${unit.toRadixString(16).padLeft(2, '0')}')
    .join();
Map<String, dynamic> item({String id = 'public'}) => {
  'id': id,
  'hasaudio': false,
  'flags': '',
  'media_formats': {
    'gif': {
      'url': 'https://static.klipy.com/public.gif',
      'dims': [1, 1],
    },
  },
};

Future<({Object outcome, KlipyDiagnosticReport? report})> observe(
  Map<String, dynamic> body, {
  bool throwing = false,
  bool enabled = true,
  int status = 200,
  List<int>? bytes,
}) async {
  KlipyDiagnosticReport? report;
  final transport = _Client(bytes ?? utf8.encode(jsonEncode(body)), status);
  Object outcome;
  try {
    final feed = await http.runWithClient(
      () => KlipyV2Client(
        credential: canary,
        diagnosticObserver: !enabled
            ? null
            : (value) {
                report = value;
                if (throwing) throw StateError(canary);
              },
      ).search('original synthetic query'),
      () => transport,
    );
    outcome = [for (final e in feed.items) e.providerMessage!.toContent()];
  } on KlipyRefusal catch (e) {
    outcome = e.toString();
  }
  expect(transport.closed, isTrue);
  expect(transport.calls, 1);
  return (outcome: outcome, report: report);
}

void main() {
  test(
    'platform observer boundary preserves accepted and refused native outcomes',
    () async {
      for (final body in [
        {
          'results': [item()],
        },
        {'results': [], escapedCanary: canary},
      ]) {
        final off = await observe(body, enabled: false);
        final on = await observe(body, throwing: true);
        expect(on.outcome, off.outcome);
        expect(off.report, isNull);
        if (isKlipyQaWindows) {
          expect(on.report, isNotNull);
        } else {
          // Outside Windows even an explicitly supplied observer must not run.
          expect(on.report, isNull);
        }
      }
    },
  );
  test(
    'native decode and transport-bound refusals are typed without leaking payload',
    () async {
      for (final pair in <(List<int>, KlipyRefusalStage)>[
        (utf8.encode(canary), KlipyRefusalStage.jsonDecode),
        (utf8.encode(jsonEncode([canary])), KlipyRefusalStage.rootMap),
        (List.filled(262145, 65), KlipyRefusalStage.transportBound),
      ]) {
        final off = await observe({}, bytes: pair.$1, enabled: false);
        final on = await observe({}, bytes: pair.$1, throwing: true);
        expect(on.outcome, off.outcome);
        expect(on.report!.refusal, pair.$2);
        expect(on.report!.parserAccepted, isFalse);
        expect(on.report!.mapAccepted, isFalse);
        expect(jsonEncode(on.report!.toJson()), isNot(contains(canary)));
      }
    },
    skip: !isKlipyQaWindows,
  );
  test(
    'actual native decoder reports typed shape separately from acceptance without changing order',
    () async {
      final body = {
        'results': [item(id: 'b'), item(id: 'a'), item(id: 'b')],
        'next': 'private cursor',
      };
      final off = await observe(body, enabled: false);
      final on = await observe(body);
      expect(on.outcome, off.outcome);
      expect(off.report, isNull);
      expect(on.report!.httpStatus, 200);
      expect(on.report!.jsonDecoded, isTrue);
      expect(on.report!.mapAccepted, isTrue);
      expect(on.report!.shape, KlipyShape.v2RootShaped);
      expect(on.report!.parserAccepted, isTrue);
      expect(on.report!.resultCount, 3);
      expect(
        jsonEncode(on.report!.toJson()),
        isNot(contains('private cursor')),
      );
      expect(
        jsonEncode(on.report!.toJson()),
        isNot(contains('original synthetic query')),
      );
    },
    skip: !isKlipyQaWindows,
  );

  test(
    'error-like and alternate wrappers stay refused and unclassified, never invalid-key diagnoses',
    () async {
      for (final body in [
        {
          'result': false,
          'data': [],
          'errors': {
            'key': [canary],
          },
          'message': canary,
        },
        {
          'result': true,
          'data': {
            'data': [item()],
          },
        },
        {'results': <dynamic>[], 'error': canary},
      ]) {
        final off = await observe(body, enabled: false);
        final on = await observe(body);
        expect(on.outcome, off.outcome);
        expect(on.outcome, contains('unsupported-feed'));
        expect(on.report!.parserAccepted, isFalse);
        expect(on.report!.refusal, KlipyRefusalStage.rootUnknownField);
        expect(jsonEncode(on.report!.toJson()), isNot(contains(canary)));
      }
    },
    skip: !isKlipyQaWindows,
  );

  test(
    'remote values AND unknown names never escape and observer throws preserve exact outcome',
    () async {
      final logs = <String>[];
      await runZoned(
        () async {
          for (final body in [
            {'results': [], canary: canary},
            {'results': [], escapedCanary: escapedCanary},
            {'results': [], base64Encode(utf8.encode(canary)): canary},
            {
              'results': [
                {...item(), 'title': canary},
              ],
            },
            {
              'results': [
                {
                  ...item(),
                  canary: {'private': canary},
                },
              ],
            },
            {
              'results': [
                {...item(), 'content_description_source': canary},
              ],
            },
          ]) {
            final off = await observe(body, enabled: false);
            final observed = await observe(body, throwing: true);
            expect(observed.outcome, off.outcome);
            final text = jsonEncode(observed.report!.toJson());
            expect(text, isNot(contains(canary)));
            expect(text, isNot(contains(escapedCanary)));
            expect(text, isNot(contains(base64Encode(utf8.encode(canary)))));
            expect(text, isNot(contains('https:')));
            expect(observed.report!.parserAccepted, isFalse);
          }
        },
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => logs.add(line),
        ),
      );
      expect(logs, isEmpty);
      final valid = {
        'results': [item()],
      };
      expect(
        (await observe(valid, throwing: true)).outcome,
        (await observe(valid, enabled: false)).outcome,
      );
    },
    skip: !isKlipyQaWindows,
  );

  test(
    'fixed refusal stages distinguish policy bounds from root shape and never include values',
    () async {
      for (final pair in <(Map<String, dynamic>, KlipyRefusalStage)>[
        ({...item(), 'hasaudio': true}, KlipyRefusalStage.audio),
        (
          {
            ...item(),
            'flags': ['unsupported'],
          },
          KlipyRefusalStage.flags,
        ),
        (
          {...item(), 'content_description_source': 'required'},
          KlipyRefusalStage.source,
        ),
        (
          {
            ...item(),
            'media_formats': {
              'gif': {
                'url': 'https://static.klipy.com/public.gif?capability=$canary',
                'dims': [1, 1],
              },
            },
          },
          KlipyRefusalStage.sensitive,
        ),
        (
          {
            ...item(),
            'media_formats': {
              'gif': {
                'url': 'https://static.klipy.com/public.gif',
                'dims': [0, 1],
              },
            },
          },
          KlipyRefusalStage.dimensions,
        ),
        (
          {
            ...item(),
            'media_formats': {
              'gif': {
                'url': 'https://static.klipy.com/public.gif',
                'dims': [1, 1],
                'size': 3000001,
              },
            },
          },
          KlipyRefusalStage.mediaSize,
        ),
      ]) {
        final result = await observe({
          'results': [pair.$1],
        });
        expect(result.report!.shape, KlipyShape.v2RootShaped);
        expect(result.report!.parserAccepted, isFalse);
        expect(result.report!.refusal, pair.$2);
        expect(jsonEncode(result.report!.toJson()), isNot(contains(canary)));
      }
    },
    skip: !isKlipyQaWindows,
  );

  test(
    'bounded rows, counts and serialized bytes do not retain dynamic names or payloads',
    () {
      final trace = KlipyDiagnosticTrace(KlipyOperation.featured);
      trace.root({'results': List.filled(999, null), canary: canary});
      final types = <dynamic>[null, true, 1, 1.2, canary, [], {}];
      for (final type in types) {
        trace.entry({
          for (final name in [
            'id',
            'title',
            'content_description',
            'itemurl',
            'media_formats',
            'created',
            'tags',
            'bg_color',
            'hasaudio',
            'hascaption',
            'flags',
            'url',
            'content_description_source',
          ])
            name: type,
        });
      }
      final report = trace.report();
      expect(report.truncated, isTrue);
      expect(report.rows.length, lessThanOrEqualTo(64));
      expect(report.resultCount, 24);
      expect(report.resultOverflow, isTrue);
      expect(report.unknownFields, 1);
      final text = jsonEncode(report.toJson());
      expect(utf8.encode(text).length, lessThanOrEqualTo(8192));
      expect(text, isNot(contains(canary)));
      expect(() => report.rows.clear(), throwsUnsupportedError);
    },
  );

  test(
    'report overflow preserves an accepted native feed exactly',
    () async {
      final types = <dynamic>[null, true, 1, 1.2, canary, [], {}];
      final body = {
        'results': [
          item(),
          for (final type in types)
            {
              ...item(),
              'created': type,
              'tags': type,
              'bg_color': type,
              'hascaption': type,
              'url': type,
            },
        ],
      };
      final off = await observe(body, enabled: false);
      final on = await observe(body);
      expect(on.outcome, off.outcome);
      expect(on.report!.parserAccepted, isTrue);
      expect(on.report!.truncated, isTrue);
      expect(
        utf8.encode(jsonEncode(on.report!.toJson())).length,
        lessThanOrEqualTo(8192),
      );
    },
    skip: !isKlipyQaWindows,
  );

  test(
    'native HTTP refusal is sanitized and preserves transport outcome',
    () async {
      final body = {'error': canary};
      final result = await observe(body, status: 403, throwing: true);
      expect(
        result.outcome,
        (await observe(body, status: 403, enabled: false)).outcome,
      );
      expect(result.report!.httpStatus, 403);
      expect(result.report!.jsonDecoded, isFalse);
      expect(result.report!.mapAccepted, isFalse);
      expect(result.report!.refusal, KlipyRefusalStage.httpStatus);
    },
    skip: !isKlipyQaWindows,
  );
}

class _Client extends http.BaseClient {
  final List<int> bytes;
  final int status;
  int calls = 0;
  bool closed = false;
  _Client(this.bytes, this.status);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    calls++;
    expect(request.url.host, 'api.klipy.com');
    expect(request.followRedirects, isFalse);
    return http.StreamedResponse(Stream.value(bytes), status);
  }

  @override
  void close() {
    closed = true;
  }
}
