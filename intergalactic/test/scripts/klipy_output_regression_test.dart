import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../scripts/klipy_client_build.dart';
import 'klipy_client_build_test.dart' show disposeFixture;

Object _symlinkSkipReason() {
  if (!Platform.isWindows) return false;
  final root = Directory.systemTemp.createTempSync('ig-link-capability-');
  try {
    final target = File('${root.path}/target')..writeAsStringSync('synthetic');
    Link('${root.path}/alias').createSync(target.path);
    return false;
  } on FileSystemException catch (error) {
    if (error.osError?.errorCode == 1314) {
      return 'Windows account lacks symbolic-link creation privilege';
    }
    rethrow;
  } finally {
    disposeFixture(root);
  }
}

void main() {
  test(
    'macOS product inventory permits internal framework aliases but rejects escaping links and payloads',
    skip: _symlinkSkipReason(),
    () async {
      final root = Directory.systemTemp.createTempSync(
        'ig-klipy-macos-output-',
      );
      final product = Directory(
        '${root.path}/build/macos/Build/Products/Release',
      );
      final framework = Directory(
        '${product.path}/InterGalactic.app/Contents/Frameworks/Foo.framework',
      );
      final binary = File('${framework.path}/Versions/A/Foo');
      binary.parent.createSync(recursive: true);
      binary.writeAsStringSync('synthetic framework, not executable');
      final alias = Link('${framework.path}/Foo')
        ..createSync(['Versions', 'A', 'Foo'].join(Platform.pathSeparator));
      final files = LocalKlipyBuildFiles(root);
      try {
        await files.verifyOutput('macos', 'release', false, DateTime.utc(2000));
        alias.deleteSync();
        final outside = File('${root.path}/outside')
          ..writeAsStringSync('outside');
        alias.createSync(outside.path);
        await expectLater(
          files.verifyOutput('macos', 'release', false, DateTime.utc(2000)),
          throwsA(isA<KlipyBuildRefusal>()),
        );
        alias.deleteSync();
        final payload = File(
          '${root.path}/build/macos/Build/Intermediates.noindex/assets/config/klipy_client.build.json',
        );
        payload.parent.createSync(recursive: true);
        payload.writeAsStringSync('synthetic intermediate, not shipped');
        await files.verifyOutput('macos', 'release', false, DateTime.utc(2000));
        alias.createSync('${root.path}/missing');
        await expectLater(
          files.verifyOutput('macos', 'release', false, DateTime.utc(2000)),
          throwsA(isA<KlipyBuildRefusal>()),
        );
        alias.deleteSync();
        final archiveAlias = Link('${framework.path}/retained.zip')
          ..createSync(binary.path);
        await expectLater(
          files.verifyOutput('macos', 'release', false, DateTime.utc(2000)),
          throwsA(isA<KlipyBuildRefusal>()),
        );
        archiveAlias.deleteSync();
        final forbidden = File(
          '${product.path}/InterGalactic.app/Contents/Frameworks/App.framework/Resources/flutter_assets/assets/config/klipy_client.build.json',
        );
        forbidden.parent.createSync(recursive: true);
        forbidden.writeAsStringSync('synthetic forbidden payload');
        await expectLater(
          files.verifyOutput('macos', 'release', false, DateTime.utc(2000)),
          throwsA(isA<KlipyBuildRefusal>()),
        );
      } finally {
        disposeFixture(root);
      }
    },
  );

  for (final platform in ['windows', 'android']) {
    test(
      '$platform incremental output with retained timestamp is accepted only after current build',
      () async {
        final root = Directory.systemTemp.createTempSync('ig-klipy-old-stamp-');
        final path = platform == 'windows'
            ? 'build/windows/x64/runner/Debug/InterGalactic.exe'
            : 'build/app/outputs/flutter-apk/app-debug.apk';
        final output = File('${root.path}/$path');
        void writeOutput() {
          output.parent.createSync(recursive: true);
          if (platform == 'windows') {
            output.writeAsStringSync('synthetic native fixture');
          } else {
            output.writeAsBytesSync(
              ZipEncoder().encode(
                Archive()..addFile(ArchiveFile('ordinary.txt', 1, [1])),
              )!,
            );
          }
          output.setLastModifiedSync(DateTime.utc(2000));
        }

        writeOutput();
        var children = 0;
        try {
          final code = await runKlipyBuild(
            request: KlipyBuildRequest(
              platform: platform,
              channel: 'debug',
              options: {'--enable_klipy_client': 'false'},
              environment: {},
            ),
            arguments: ['build', platform == 'windows' ? 'windows' : 'apk'],
            files: LocalKlipyBuildFiles(root),
            child: (a, e, d) async {
              children++;
              writeOutput();
              return 0;
            },
          );
          expect(code, 0);
          expect(children, 1);
          expect(output.existsSync(), true);
        } finally {
          disposeFixture(root);
        }
      },
    );
  }
}
