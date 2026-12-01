import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_service_operation.dart';
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport_io.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart'
    show OptionalMetadataStatus;

String? _opensslExecutable() {
  if (!Platform.isWindows) return null;
  final configured = Platform.environment['INTERGALACTIC_TEST_OPENSSL'];
  if (configured != null) {
    return File(configured).existsSync() ? configured : null;
  }
  for (final entry in (Platform.environment['PATH'] ?? '').split(';')) {
    final directory = entry.trim().replaceAll('"', '');
    if (directory.isEmpty) continue;
    final candidate = File('$directory${Platform.pathSeparator}openssl.exe');
    if (candidate.existsSync()) return candidate.path;
  }
  return null;
}

void main() {
  test(
    'native OpenID proof refuses other paths, queries and fragments',
    () async {
      final session = OptionalServiceRuntime.instance.attach(
        'openid-path-refusal',
        Object(),
      );
      final transport = OptionalServiceTransport.native(session: session);
      for (final uri in [
        'https://api.example.org/ig/v1/gif-client',
        'https://api.example.org/ig/v1/gif-client/openid/extra',
        'https://api.example.org/ig/v1/gif-client/openid?next=1',
        'https://api.example.org/ig/v1/gif-client/openid#fragment',
      ]) {
        expect(
          await transport.inspectAuthenticatedGif(
            Uri.parse(uri),
            account: session.account,
            isCurrent: () => true,
            openIdToken: 'synthetic-proof',
          ),
          isNull,
        );
      }
      session.revoke();
    },
  );

  final openssl = _opensslExecutable();
  test(
    'native numeric connector retains late task and socket after revocation',
    () async {
      final runtime = OptionalServiceRuntime.instance;
      final session = runtime.attach('native-test', Object());
      final transport = OptionalServiceTransport.native(session: session);
      final entered = Completer<void>();
      final task = Completer<ConnectionTask<Socket>>();
      final socket = Completer<Socket>();
      var cancellations = 0;
      var dials = 0;
      await IOOverrides.runZoned(
        () async {
          final pending = transport.metadata(
            Uri.parse('https://8.8.8.8/'),
            account: session.account,
            isCurrent: () => true,
          );
          await entered.future;
          session.revoke();
          expect(await pending, isNull);
          final replacement = runtime.attach(session.account, Object());
          var started = false;
          expect(
            await replacement.runMetadata<int>(
              work: (_) async {
                started = true;
                return 1;
              },
            ),
            isNull,
          );
          expect(started, isFalse);
          task.complete(
            ConnectionTask.fromSocket(socket.future, () {
              cancellations++;
            }),
          );
          await Future<void>.delayed(Duration.zero);
          expect(cancellations, greaterThan(0));
          final late = _LateSocket();
          socket.complete(late);
          await runtime.whenDrained;
          expect(late.destroyed, isTrue);
          expect(dials, 1);
          replacement.revoke();
        },
        socketStartConnect:
            (address, port, {sourceAddress, int sourcePort = 0}) {
              expect(address, isA<InternetAddress>());
              expect((address as InternetAddress).address, '8.8.8.8');
              expect(port, 443);
              dials++;
              entered.complete();
              return task.future;
            },
      );
    },
  );

  test(
    'native mismatched account and private numeric answer never dial',
    () async {
      final session = OptionalServiceRuntime.instance.attach(
        'native-refusal',
        Object(),
      );
      final transport = OptionalServiceTransport.native(session: session);
      var dials = 0;
      await IOOverrides.runZoned(
        () async {
          expect(
            await transport.metadata(
              Uri.parse('https://8.8.8.8/'),
              account: 'other',
              isCurrent: () => true,
            ),
            isNull,
          );
          expect(
            await transport.metadata(
              Uri.parse('https://127.0.0.1/'),
              account: session.account,
              isCurrent: () => true,
            ),
            isNull,
          );
        },
        socketStartConnect:
            (address, port, {sourceAddress, int sourcePort = 0}) async {
              dials++;
              throw const SocketException('Unexpected dial');
            },
      );
      expect(dials, 0);
      session.revoke();
    },
  );
  group(
    'Windows synthetic TLS',
    () {
      Directory? tlsDirectory;
      late SecurityContext trust;
      const host = 'optional-service.example.test';
      Future<void> tool(List<String> args, {bool success = true}) async {
        final result = await Process.run(
          openssl!,
          args,
          workingDirectory: tlsDirectory!.path,
        );
        // Never forward generator stderr or key material into test diagnostics.
        expect(
          result.exitCode == 0,
          success,
          reason: 'Synthetic TLS ${args.first} exit status',
        );
      }

      setUpAll(() async {
        tlsDirectory = await Directory.systemTemp.createTemp('ig-tls-peer-');
        await tool([
          'req',
          '-x509',
          '-newkey',
          'rsa:2048',
          '-noenc',
          '-sha256',
          '-days',
          '2',
          '-subj',
          '/CN=IG synthetic test root',
          '-addext',
          'basicConstraints=critical,CA:TRUE',
          '-addext',
          'keyUsage=critical,keyCertSign,cRLSign',
          '-keyout',
          'root.key',
          '-out',
          'root.pem',
        ]);
        for (final name in ['leaf', 'wrong']) {
          final san = name == 'leaf' ? host : 'wrong.example.test';
          await tool([
            'req',
            '-new',
            '-newkey',
            'rsa:2048',
            '-noenc',
            '-sha256',
            '-subj',
            '/CN=$san',
            '-addext',
            name == 'leaf'
                ? 'subjectAltName=DNS:$san,DNS:api.giphy.com,DNS:media1.giphy.com'
                : 'subjectAltName=DNS:$san',
            '-addext',
            'basicConstraints=critical,CA:FALSE',
            '-addext',
            'keyUsage=critical,digitalSignature,keyEncipherment',
            '-addext',
            'extendedKeyUsage=serverAuth',
            '-keyout',
            '$name.key',
            '-out',
            '$name.csr',
          ]);
          await tool([
            'x509',
            '-req',
            '-in',
            '$name.csr',
            '-CA',
            'root.pem',
            '-CAkey',
            'root.key',
            '-set_serial',
            name == 'leaf' ? '1' : '2',
            '-copy_extensions',
            'copy',
            '-days',
            '1',
            '-sha256',
            '-out',
            '$name.pem',
          ]);
        }
        await tool([
          'x509',
          '-req',
          '-in',
          'leaf.csr',
          '-CA',
          'root.pem',
          '-CAkey',
          'root.key',
          '-set_serial',
          '3',
          '-copy_extensions',
          'copy',
          '-not_before',
          '20000101000000Z',
          '-not_after',
          '20000102000000Z',
          '-sha256',
          '-out',
          'expired.pem',
        ]);
        await tool([
          'verify',
          '-CAfile',
          'root.pem',
          '-verify_hostname',
          host,
          'leaf.pem',
        ]);
        for (final name in ['wrong', 'expired']) {
          await tool([
            'verify',
            '-CAfile',
            'root.pem',
            '-verify_hostname',
            host,
            '$name.pem',
          ], success: false);
        }
        trust = SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificates('${tlsDirectory!.path}/root.pem');
      });
      tearDownAll(() async {
        // setUpAll can fail before or partway through certificate generation.
        final generated = tlsDirectory;
        if (generated == null) return;
        final resolved = await generated.resolveSymbolicLinks();
        final parent = await Directory.systemTemp.resolveSymbolicLinks();
        expect(Directory(resolved).parent.path, parent);
        expect(
          generated.uri.pathSegments.where((s) => s.isNotEmpty).last,
          startsWith('ig-tls-peer-'),
        );
        final allowed = {
          'root.key',
          'root.pem',
          'leaf.key',
          'leaf.csr',
          'leaf.pem',
          'wrong.key',
          'wrong.csr',
          'wrong.pem',
          'expired.pem',
        };
        for (final file in await generated.list().toList()) {
          expect(
            file is File && allowed.contains(file.uri.pathSegments.last),
            isTrue,
          );
        }
        await generated.delete(recursive: true);
        expect(await generated.exists(), isFalse);
      });
      SecurityContext serverContext(String name) =>
          SecurityContext(withTrustedRoots: false)
            ..useCertificateChain('${tlsDirectory!.path}/$name.pem')
            ..usePrivateKey(
              '${tlsDirectory!.path}/${name == 'expired' ? 'leaf' : name}.key',
            );

      final vectors =
          (jsonDecode(
                    File(
                      'test/client/optional_services/fixtures/transport_vectors.json',
                    ).readAsStringSync(),
                  )
                  as Map<String, dynamic>)['cases']
              as List<dynamic>;
      test(
        'provider GET uses numeric pinning and actual anonymous SDK request',
        () async {
          final body = '{"payload":"${'x' * 140000}"}';
          final peer = await _Peer.start(
            serverContext('leaf'),
            _wire({
              'status': 200,
              'headers': 'Content-Type: application/json\r\n',
              'body': body,
            }),
          );
          final admission = OptionalServiceAdmission();
          var lookups = 0, connects = 0;
          final transport = OptionalServiceTransport.forTesting(
            admission: admission,
            context: trust,
            resolver: (name) async {
              expect(name, 'api.giphy.com');
              lookups++;
              return [InternetAddress('8.8.8.8')];
            },
            connector: (address, port) {
              expect(address.address, '8.8.8.8');
              expect(port, 443);
              connects++;
              return Socket.connect(InternetAddress.loopbackIPv4, peer.port);
            },
          );
          try {
            final uri = Uri.https('api.giphy.com', '/v1/gifs/AbC123', {
              'api_key': 'SYNTHETIC_PUBLIC_KEY',
            });
            final response = await transport.gifGet(
              uri,
              account: 'provider-get',
              isCurrent: () => true,
              policy: GifHttpPolicy.giphyApi,
            );
            expect(
              response?.statusCode,
              200,
              reason:
                  'Synthetic peer requests=${peer.requests.length}; '
                  'responsesFlushed=${peer.responsesFlushed}',
            );
            expect(utf8.decode(response!.body), body);
            final request = peer.requests.single.toLowerCase();
            expect(
              request,
              startsWith(
                'get /v1/gifs/abc123?api_key=synthetic_public_key http/1.1\r\n',
              ),
            );
            for (final name in [
              'authorization:',
              'cookie:',
              'referer:',
              'user-agent:',
            ]) {
              expect(request, isNot(contains(name)));
            }
            expect(lookups, 1);
            expect(connects, 1);
            await admission.whenDrained;
            expect(admission.activeCount, 0);
          } finally {
            admission.shutdown();
            await peer.stop();
          }
        },
      );
      test(
        'versioned relay POST freezes body and uses exact anonymous SDK target',
        () async {
          final peer = await _Peer.start(
            serverContext('leaf'),
            _wire({
              'status': 200,
              'headers': 'Content-Type: application/json\r\n',
              'body': '{"version":2,"results":[]}',
            }),
          );
          final admission = OptionalServiceAdmission();
          final lookup = Completer<List<InternetAddress>>();
          final entered = Completer<void>();
          final transport = OptionalServiceTransport.forTesting(
            admission: admission,
            context: trust,
            resolver: (_) {
              entered.complete();
              return lookup.future;
            },
            connector: (_, __) =>
                Socket.connect(InternetAddress.loopbackIPv4, peer.port),
          );
          try {
            final endpoint = Uri.https(host, '/ig/v2/gif-search');
            final original = {
              'version': 2,
              'query': 'hello',
              'limit': 24,
              'cursor': null,
            };
            final body = utf8.encode(jsonEncode(original));
            final pending = transport.gifPost(
              endpoint,
              account: 'relay-v2',
              isCurrent: () => true,
              policy: GifHttpPolicy.relayV2(endpoint),
              body: body,
            );
            await entered.future;
            body.fillRange(0, body.length, 120);
            lookup.complete([InternetAddress('8.8.8.8')]);
            final result = await pending;
            expect(result?.statusCode, 200);
            final request = peer.requests.single;
            expect(request, startsWith('POST /ig/v2/gif-search HTTP/1.1\r\n'));
            expect(
              request.toLowerCase(),
              contains('content-type: application/json\r\n'),
            );
            expect(jsonDecode(request.split('\r\n\r\n').last), original);
            for (final name in [
              'authorization:',
              'cookie:',
              'referer:',
              'user-agent:',
            ]) {
              expect(request.toLowerCase(), isNot(contains(name)));
            }
            await admission.whenDrained;
          } finally {
            admission.shutdown();
            await peer.stop();
          }
        },
      );
      test(
        'relay share sends exact anonymous POST and enforces one KiB response',
        () async {
          for (final oversized in [false, true]) {
            final peer = await _Peer.start(
              serverContext('leaf'),
              _wire({
                'status': 200,
                'headers': 'Content-Type: application/json\r\n',
                'body': oversized
                    ? 'x' * 1025
                    : '{"version":1,"accepted":true}',
              }),
            );
            final admission = OptionalServiceAdmission();
            final transport = OptionalServiceTransport.forTesting(
              admission: admission,
              context: trust,
              resolver: (_) async => [InternetAddress('8.8.8.8')],
              connector: (_, __) =>
                  Socket.connect(InternetAddress.loopbackIPv4, peer.port),
            );
            try {
              final search = Uri.https(host, '/search');
              final reporting = Uri.https(host, '/explicit/report');
              final original = {
                'version': 1,
                'report_id': 'abcdefghijklmnopqrstuv',
                'id': 'gif-id',
                'query': 'hello',
              };
              final result = await transport.gifPost(
                reporting,
                account: 'relay-share',
                isCurrent: () => true,
                policy: GifHttpPolicy.relayShare(
                  searchEndpoint: search,
                  reportingEndpoint: reporting,
                ),
                body: utf8.encode(jsonEncode(original)),
              );
              if (oversized) {
                expect(result, isNull);
              } else {
                expect(result?.statusCode, 200);
                expect(jsonDecode(utf8.decode(result!.body)), {
                  'version': 1,
                  'accepted': true,
                });
              }
              final request = peer.requests.single;
              expect(request, startsWith('POST /explicit/report HTTP/1.1\r\n'));
              expect(jsonDecode(request.split('\r\n\r\n').last), original);
              for (final name in [
                'authorization:',
                'cookie:',
                'referer:',
                'user-agent:',
              ]) {
                expect(request.toLowerCase(), isNot(contains(name)));
              }
              await admission.whenDrained;
            } finally {
              admission.shutdown();
              await peer.stop();
            }
          }
        },
      );
      test(
        'provider error status and Retry-After settle without redirect or retry',
        () async {
          for (final status in [429, 302]) {
            final peer = await _Peer.start(
              serverContext('leaf'),
              _wire({
                'status': status,
                'headers': status == 429
                    ? 'Retry-After: 12\r\n'
                    : 'Location: https://evil.example/collect\r\n',
                'body': '',
              }),
            );
            final admission = OptionalServiceAdmission();
            final transport = OptionalServiceTransport.forTesting(
              admission: admission,
              context: trust,
              resolver: (_) async => [InternetAddress('8.8.8.8')],
              connector: (_, __) =>
                  Socket.connect(InternetAddress.loopbackIPv4, peer.port),
            );
            try {
              final response = await transport.gifGet(
                Uri.https('api.giphy.com', '/v1/gifs/AbC123', {
                  'api_key': 'SYNTHETIC_PUBLIC_KEY',
                }),
                account: 'provider-error',
                isCurrent: () => true,
                policy: GifHttpPolicy.giphyApi,
              );
              expect(response?.statusCode, status);
              expect(
                response?.retryAfter,
                status == 429 ? const Duration(seconds: 12) : null,
              );
              expect(peer.requests, hasLength(1));
              await admission.whenDrained;
            } finally {
              admission.shutdown();
              await peer.stop();
            }
          }
        },
      );
      test(
        'direct configuration applies exact caller body limit before parsing',
        () async {
          for (final size in [8192, 8193]) {
            final peer = await _Peer.start(
              serverContext('leaf'),
              _wire({
                'status': 200,
                'headers': 'Content-Type: application/json\r\n',
                'body': '{"x":"${'x' * (size - 8)}"}',
              }),
            );
            final admission = OptionalServiceAdmission();
            final transport = OptionalServiceTransport.forTesting(
              admission: admission,
              context: trust,
              resolver: (_) async => [InternetAddress('8.8.8.8')],
              connector: (_, __) =>
                  Socket.connect(InternetAddress.loopbackIPv4, peer.port),
            );
            try {
              final result = await transport.inspectMetadata(
                Uri.https(host, '/gif-client'),
                account: 'config-limit',
                isCurrent: () => true,
                bodyLimit: 8192,
                requireJsonContentType: true,
              );
              expect(
                result?.status,
                size == 8192
                    ? OptionalMetadataStatus.valid
                    : OptionalMetadataStatus.invalid,
              );
              await admission.whenDrained;
            } finally {
              admission.shutdown();
              await peer.stop();
            }
          }
        },
      );
      test(
        'preview POST uses exact endpoint and bounded anonymous v1 response',
        () async {
          final peer = await _Peer.start(
            serverContext('leaf'),
            _wire({
              'status': 200,
              'headers': 'Content-Type: application/json\r\n',
              'body': '{"version":1,"preview":{"title":"Example"}}',
            }),
          );
          final admission = OptionalServiceAdmission();
          final transport = OptionalServiceTransport.forTesting(
            admission: admission,
            context: trust,
            resolver: (_) async => [InternetAddress('8.8.8.8')],
            connector: (_, __) =>
                Socket.connect(InternetAddress.loopbackIPv4, peer.port),
          );
          try {
            expect(
              await transport.preview(
                Uri.parse('https://$host:${peer.port}/exact/preview'),
                Uri.parse('https://news.example.org/page'),
                account: 'preview',
                isCurrent: () => true,
              ),
              {'og:title': 'Example'},
              reason:
                  'Synthetic peer requests=${peer.requests.length}; '
                  'responsesFlushed=${peer.responsesFlushed}',
            );
            final request = peer.requests.single;
            expect(request, startsWith('POST /exact/preview HTTP/1.1\r\n'));
            expect(request.toLowerCase(), isNot(contains('authorization:')));
            expect(request.toLowerCase(), isNot(contains('cookie:')));
            expect(request.toLowerCase(), isNot(contains('user-agent:')));
            expect(jsonDecode(request.split('\r\n\r\n').last), {
              'version': 1,
              'url': 'https://news.example.org/page',
            });
            await admission.whenDrained;
          } finally {
            admission.shutdown();
            await peer.stop();
          }
        },
      );
      test(
        'authority and manifest use one admission and two fresh authenticated connections',
        () async {
          final peer = await _Peer.start(
            serverContext('leaf'),
            _wire({'status': 200, 'body': '{"version":1}'}),
          );
          final admission = OptionalServiceAdmission();
          var lookups = 0;
          final transport = OptionalServiceTransport.forTesting(
            admission: admission,
            context: trust,
            resolver: (_) async {
              lookups++;
              return [InternetAddress('8.8.8.8')];
            },
            connector: (_, __) =>
                Socket.connect(InternetAddress.loopbackIPv4, peer.port),
          );
          try {
            final result = await transport.discovery(
              Uri.parse('https://$host:${peer.port}/authority'),
              account: 'chain',
              isCurrent: () => true,
              manifestUriFor: (authority) {
                expect(authority, {'version': 1});
                expect(admission.activeCount, 1);
                return Uri.parse('https://$host:${peer.port}/manifest');
              },
            );
            expect(result?.authority, {'version': 1});
            expect(result?.manifest, {'version': 1});
            expect(peer.requests.length, 2);
            expect(peer.requests[0], startsWith('GET /authority '));
            expect(peer.requests[1], startsWith('GET /manifest '));
            expect(lookups, 2);
            await admission.whenDrained;
          } finally {
            admission.shutdown();
            await peer.stop();
          }
        },
      );
      test(
        'revocation between authority and manifest prevents the second request',
        () async {
          final peer = await _Peer.start(
            serverContext('leaf'),
            _wire({'status': 200}),
          );
          final admission = OptionalServiceAdmission();
          var current = true;
          final transport = OptionalServiceTransport.forTesting(
            admission: admission,
            context: trust,
            resolver: (_) async => [InternetAddress('8.8.8.8')],
            connector: (_, __) =>
                Socket.connect(InternetAddress.loopbackIPv4, peer.port),
          );
          try {
            expect(
              await transport.discovery(
                Uri.parse('https://$host:${peer.port}/authority'),
                account: 'chain',
                isCurrent: () => current,
                manifestUriFor: (_) {
                  current = false;
                  return Uri.parse('https://$host:${peer.port}/manifest');
                },
              ),
              isNull,
            );
            expect(peer.requests.length, 1);
            await admission.whenDrained;
          } finally {
            admission.shutdown();
            await peer.stop();
          }
        },
      );
      test(
        'manifest child timeout returns null after authority callback and retains unsettled admission',
        () async {
          final peer = await _Peer.start(
            serverContext('leaf'),
            _wire({'status': 200, 'body': '{"version":1}'}),
          );
          final admission = OptionalServiceAdmission();
          final manifestEntered = Completer<void>();
          final lateConnect = Completer<Socket>();
          var dials = 0;
          var authorityObserved = false;
          final transport = OptionalServiceTransport.forTesting(
            admission: admission,
            context: trust,
            resolver: (_) async => [InternetAddress('8.8.8.8')],
            connector: (_, __) {
              dials++;
              if (dials == 1)
                return Socket.connect(InternetAddress.loopbackIPv4, peer.port);
              manifestEntered.complete();
              return lateConnect.future;
            },
          );
          try {
            final pending = transport.inspectDiscovery(
              Uri.parse('https://$host:${peer.port}/authority'),
              account: 'canceled-manifest',
              isCurrent: () => true,
              manifestUriFor: (body) {
                expect(body, {'version': 1});
                authorityObserved = true;
                return Uri.parse('https://$host:${peer.port}/manifest');
              },
            );
            await manifestEntered.future.timeout(const Duration(seconds: 3));
            expect(authorityObserved, isTrue);
            expect(await pending, isNull);
            expect(admission.activeCount, 1);
            expect(peer.requests.length, 1);
            expect(dials, 2);
            lateConnect.completeError(
              const SocketException('Controlled late settlement'),
            );
            await admission.whenDrained.timeout(const Duration(seconds: 2));
            expect(admission.activeCount, 0);
            expect(dials, 2);
          } finally {
            admission.shutdown();
            if (manifestEntered.isCompleted && !lateConnect.isCompleted)
              lateConnect.completeError(
                const SocketException('Controlled cleanup'),
              );
            await admission.whenDrained.timeout(const Duration(seconds: 2));
            await peer.stop();
          }
        },
      );
      for (final status in [200, 304, 302, 404, 410, 401, 403, 429, 500]) {
        test(
          'typed metadata retains cache evidence and classifies $status',
          () async {
            final peer = await _Peer.start(
              serverContext('leaf'),
              _wire({
                'status': status,
                'body': '{"version":1}',
                'headers':
                    'Cache-Control: max-age=120, no-cache\r\nAge: 7\r\nETag: "v1"\r\nRetry-After: 60\r\n',
              }),
            );
            final admission = OptionalServiceAdmission();
            final transport = OptionalServiceTransport.forTesting(
              admission: admission,
              context: trust,
              resolver: (_) async => [InternetAddress('8.8.8.8')],
              connector: (_, __) =>
                  Socket.connect(InternetAddress.loopbackIPv4, peer.port),
            );
            try {
              final response = await transport.inspectMetadata(
                Uri.parse('https://$host:${peer.port}/metadata'),
                account: 'typed',
                isCurrent: () => true,
              );
              expect(
                response?.status,
                status == 200
                    ? OptionalMetadataStatus.valid
                    : [404, 410].contains(status)
                    ? OptionalMetadataStatus.absent
                    : [429, 500].contains(status)
                    ? OptionalMetadataStatus.transient
                    : OptionalMetadataStatus.invalid,
              );
              if (status == 200) {
                expect(response!.cacheControl, 'max-age=120, no-cache');
                expect(response.age, '7');
                expect(response.body, {'version': 1});
              }
              if (status == 429) expect(response!.retryAfter, '60');
              await admission.whenDrained;
              expect(peer.requests.length, 1);
              expect(
                peer.requests.single.toLowerCase(),
                isNot(contains('authorization:')),
              );
            } finally {
              admission.shutdown();
              await peer.stop();
            }
          },
        );
      }
      for (final vector in vectors) {
        test('actual HTTPS factory: ${vector['name']}', () async {
          final peer = await _Peer.start(
            serverContext('leaf'),
            _wire(vector as Map<String, dynamic>),
          );
          final admission = OptionalServiceAdmission();
          var lookups = 0, dials = 0;
          final transport = OptionalServiceTransport.forTesting(
            admission: admission,
            context: trust,
            resolver: (hostname) async {
              expect(hostname, host);
              lookups++;
              return [InternetAddress('8.8.8.8')];
            },
            connector: (address, port) {
              expect(address.address, '8.8.8.8');
              expect(port, peer.port);
              dials++;
              return Socket.connect(InternetAddress.loopbackIPv4, peer.port);
            },
          );
          try {
            final uri = Uri(
              scheme: 'https',
              host: host,
              port: peer.port,
              path: '/metadata',
            );
            final result = await transport.metadata(
              uri,
              account: 'a',
              isCurrent: () => true,
            );
            expect(
              result != null,
              vector['accept'],
              reason: '${vector['name']}',
            );
            await admission.whenDrained.timeout(const Duration(seconds: 2));
            expect(lookups, 1);
            expect(dials, 1);
            expect(peer.requests.length, 1);
            final request = peer.requests.single.toLowerCase();
            expect(request, contains('host: $host:${peer.port}'));
            expect(request, contains('accept-encoding: identity'));
            for (final header in [
              'authorization:',
              'cookie:',
              'referer:',
              'proxy-authorization:',
            ]) {
              expect(request, isNot(contains(header)));
            }
            if (vector['name'] == 'cookie') {
              expect(
                await transport.metadata(
                  uri,
                  account: 'a',
                  isCurrent: () => true,
                ),
                isNotNull,
              );
              await admission.whenDrained;
              expect(peer.requests.length, 2);
              expect(
                peer.requests.last.toLowerCase(),
                isNot(contains('cookie:')),
              );
              expect(dials, 2); // No connection reuse across requests.
            }
          } finally {
            admission.shutdown();
            await peer.stop();
          }
        });
      }
      for (final name in ['wrong', 'expired', 'untrusted']) {
        test('actual TLS rejects $name before any HTTP', () async {
          final peer = await _Peer.start(
            serverContext(name == 'untrusted' ? 'leaf' : name),
            utf8.encode(''),
          );
          final admission = OptionalServiceAdmission();
          final transport = OptionalServiceTransport.forTesting(
            admission: admission,
            context: name == 'untrusted'
                ? SecurityContext(withTrustedRoots: false)
                : trust,
            resolver: (_) async => [InternetAddress('8.8.8.8')],
            connector: (_, __) =>
                Socket.connect(InternetAddress.loopbackIPv4, peer.port),
          );
          try {
            expect(
              await transport.metadata(
                Uri(scheme: 'https', host: host, port: peer.port),
                account: 'a',
                isCurrent: () => true,
              ),
              isNull,
            );
            await admission.whenDrained;
            expect(peer.requests, isEmpty);
          } finally {
            admission.shutdown();
            await peer.stop();
          }
        });
      }
    },
    skip: !Platform.isWindows
        ? 'Synthetic certificate harness approved for Windows only; not platform acceptance'
        : openssl == null
        ? 'OpenSSL unavailable; set INTERGALACTIC_TEST_OPENSSL or add it to PATH'
        : false,
  );
  test(
    'mixed or loopback DNS answers cannot reach numeric connector',
    () async {
      var dials = 0;
      for (final addresses in [
        ['127.0.0.1'],
        ['8.8.8.8', '127.0.0.1'],
        <String>[],
      ]) {
        final transport = OptionalServiceTransport.forTesting(
          admission: OptionalServiceAdmission(),
          resolver: (_) async => addresses.map(InternetAddress.new).toList(),
          connector: (address, port) async {
            dials++;
            throw const SocketException('synthetic');
          },
        );
        expect(
          await transport.metadata(
            Uri.parse('https://optional-service.example.test/'),
            account: 'a',
            isCurrent: () => true,
          ),
          isNull,
        );
      }
      expect(dials, 0);
    },
  );
  test(
    'held first attempt cannot authorize retry after attempt deadline',
    () async {
      final admission = OptionalServiceAdmission();
      final held = Completer<Socket>();
      var dials = 0;
      final transport = OptionalServiceTransport.forTesting(
        admission: admission,
        resolver: (_) async => [
          InternetAddress('8.8.8.8'),
          InternetAddress('1.1.1.1'),
        ],
        connector: (address, port) {
          dials++;
          return held.future;
        },
      );
      expect(
        await transport.metadata(
          Uri.parse('https://optional-service.example.test/'),
          account: 'a',
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(dials, 1);
      expect(admission.activeCount, 1);
      held.completeError(const SocketException('late synthetic failure'));
      await admission.whenDrained;
      expect(dials, 1);
      expect(admission.activeCount, 0);
    },
  );
  test(
    'terminal failure permits one next distinct numeric address only',
    () async {
      final dialed = <String>[];
      var lookups = 0;
      final admission = OptionalServiceAdmission();
      final transport = OptionalServiceTransport.forTesting(
        admission: admission,
        resolver: (_) async {
          lookups++;
          return [
            InternetAddress('8.8.8.8'),
            InternetAddress('8.8.8.8'),
            InternetAddress('1.1.1.1'),
          ];
        },
        connector: (address, port) async {
          dialed.add(address.address);
          throw const SocketException('terminal');
        },
      );
      expect(
        await transport.metadata(
          Uri.parse('https://optional-service.example.test/'),
          account: 'a',
          isCurrent: () => true,
        ),
        isNull,
      );
      await admission.whenDrained;
      expect(dialed, ['8.8.8.8', '1.1.1.1']);
      expect(lookups, 1);
    },
  );
  test(
    'cancelled DNS holds admission and never starts a later socket',
    () async {
      final admission = OptionalServiceAdmission();
      final lookup = Completer<List<InternetAddress>>();
      var dials = 0;
      final transport = OptionalServiceTransport.forTesting(
        admission: admission,
        resolver: (_) => lookup.future,
        connector: (_, __) async {
          dials++;
          throw const SocketException('must not dial');
        },
      );
      final result = transport.metadata(
        Uri.parse('https://optional-service.example.test/'),
        account: 'a',
        isCurrent: () => true,
      );
      admission.shutdown();
      expect(await result, isNull);
      expect(admission.activeCount, 1);
      lookup.complete([InternetAddress('8.8.8.8')]);
      await admission.whenDrained;
      expect(dials, 0);
    },
  );
  test('changed generation after lookup prevents next stage', () async {
    final admission = OptionalServiceAdmission();
    final lookup = Completer<List<InternetAddress>>();
    var current = true, dialed = false;
    final transport = OptionalServiceTransport.forTesting(
      admission: admission,
      resolver: (_) => lookup.future,
      connector: (_, __) async {
        dialed = true;
        throw const SocketException('must not dial');
      },
    );
    final result = transport.metadata(
      Uri.parse('https://optional-service.example.test/'),
      account: 'a',
      isCurrent: () => current,
    );
    current = false;
    lookup.complete([InternetAddress('8.8.8.8')]);
    expect(await result, isNull);
    await admission.whenDrained;
    expect(dialed, isFalse);
  });
  test(
    'late connected socket destroyed without TLS, retry or delivery',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final remote = Completer<Socket>();
      final subscription = server.listen(remote.complete);
      final held = Completer<Socket>();
      final admission = OptionalServiceAdmission();
      var dials = 0;
      final transport = OptionalServiceTransport.forTesting(
        admission: admission,
        resolver: (_) async => [
          InternetAddress('8.8.8.8'),
          InternetAddress('1.1.1.1'),
        ],
        connector: (_, __) {
          dials++;
          return held.future;
        },
      );
      try {
        final result = transport.metadata(
          Uri.parse('https://optional-service.example.test/'),
          account: 'a',
          isCurrent: () => true,
        );
        expect(await result, isNull);
        expect(admission.activeCount, 1);
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          server.port,
        );
        final other = await remote.future;
        final observed = other.fold<int>(
          0,
          (count, bytes) => count + bytes.length,
        );
        held.complete(socket);
        await admission.whenDrained;
        expect(await observed.timeout(const Duration(seconds: 2)), 0);
        expect(dials, 1);
        other.destroy();
      } finally {
        await subscription.cancel();
        await server.close();
      }
    },
  );
  test('stalled TLS never sends HTTP or starts attempt two', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <Socket>[];
    final bytes = <int>[];
    final subscription = server.listen((socket) {
      sockets.add(socket);
      socket.listen(bytes.addAll, onError: (Object _) {});
    });
    final admission = OptionalServiceAdmission();
    var dials = 0;
    final transport = OptionalServiceTransport.forTesting(
      admission: admission,
      resolver: (_) async => [
        InternetAddress('8.8.8.8'),
        InternetAddress('1.1.1.1'),
      ],
      connector: (_, __) {
        dials++;
        return Socket.connect(InternetAddress.loopbackIPv4, server.port);
      },
    );
    try {
      expect(
        await transport.metadata(
          Uri.parse('https://optional-service.example.test/'),
          account: 'a',
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(dials, 1);
      expect(bytes, isNotEmpty); // TLS ClientHello, never plaintext HTTP.
      expect(latin1.decode(bytes), isNot(contains('GET ')));
      for (final socket in sockets) {
        socket.destroy();
      }
      await admission.whenDrained.timeout(const Duration(seconds: 2));
    } finally {
      admission.shutdown();
      for (final socket in sockets) {
        socket.destroy();
      }
      await subscription.cancel();
      await server.close();
    }
  });
}

class _LateSocket implements Socket {
  bool destroyed = false;
  @override
  void destroy() {
    destroyed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<int> _wire(Map<String, dynamic> vector) {
  final prefix =
      'HTTP/1.1 100 Continue\r\nX: y\r\n\r\n' *
      ((vector['interimCount'] as int?) ?? 0);
  final extra = (vector['headers'] as String?) ?? '';
  final padding =
      'X-Padding: ${'x' * ((vector['headerPadding'] as int?) ?? 0)}\r\n';
  final chunkSize = vector['chunkedSize'] as int?;
  final body = vector['invalidUtf8'] == true
      ? <int>[123, 34, 97, 34, 58, 34, 255, 34, 125]
      : utf8.encode((vector['body'] as String?) ?? '{}');
  if (chunkSize != null) {
    return utf8.encode(
      '${prefix}HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n'
      '${chunkSize.toRadixString(16)}\r\n${'x' * chunkSize}\r\n0\r\n\r\n',
    );
  }
  return [
    ...utf8.encode(
      '${prefix}HTTP/1.1 ${vector['status']} Test\r\n$extra$padding'
      'Content-Length: ${vector['declaredLength'] ?? body.length}\r\nConnection: close\r\n\r\n',
    ),
    ...body,
  ];
}

class _Peer {
  _Peer(this.server, this.wire) {
    subscription = server.listen((socket) {
      sockets.add(socket);
      final bytes = <int>[];
      var sent = false;
      socket.listen(
        (data) {
          bytes.addAll(data);
          final text = latin1.decode(bytes);
          final headerEnd = text.indexOf('\r\n\r\n');
          final length = headerEnd < 0
              ? 0
              : int.tryParse(
                      RegExp(
                                r'^content-length: ([0-9]+)\r?$',
                                caseSensitive: false,
                                multiLine: true,
                              )
                              .firstMatch(text.substring(0, headerEnd))
                              ?.group(1) ??
                          '0',
                    ) ??
                    0;
          if (!sent &&
              headerEnd >= 0 &&
              bytes.length >= headerEnd + 4 + length) {
            sent = true;
            requests.add(latin1.decode(bytes));
            writes.add(() async {
              try {
                // Fragment the delimiter and response headers at real stream boundaries.
                for (var i = 0; i < wire.length; i += 997) {
                  socket.add(
                    wire.sublist(
                      i,
                      i + 997 > wire.length ? wire.length : i + 997,
                    ),
                  );
                  await socket.flush();
                }
                responsesFlushed++;
                await socket.close();
              } catch (_) {
                socket.destroy();
              }
            }());
          }
        },
        onError: (Object _) {},
        onDone: socket.destroy,
      );
    }, onError: (Object _) {});
  }
  static Future<_Peer> start(SecurityContext context, List<int> wire) async =>
      _Peer(
        await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, context),
        wire,
      );
  final SecureServerSocket server;
  final List<int> wire;
  final requests = <String>[];
  int responsesFlushed = 0;
  final sockets = <SecureSocket>[];
  final writes = <Future<void>>[];
  late final StreamSubscription<SecureSocket> subscription;
  int get port => server.port;
  Future<void> stop() async {
    for (final socket in sockets) {
      socket.destroy();
    }
    await subscription.cancel();
    await server.close();
    await Future.wait(writes).timeout(const Duration(seconds: 2));
  }
}
