import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'klipy_message.dart';
import 'klipy_native_observation.dart';

bool get supportsKlipyPlayback => true;

Future<Uint8List> fetchKlipyMedia(
  String original, {
  KlipyNativeObservation? nativeObservation,
}) async {
  KlipyMessage.checkedUrl(original);
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..autoUncompress = false
    ..userAgent = null;
  final native = nativeObservation ?? currentKlipyNativeObservation;
  final observation = native?.begin(
    KlipyNativeOperation.media,
    KlipyNativeLayer.nativeIo,
  );
  final deadline = Timer(
    const Duration(seconds: 20),
    () => client.close(force: true),
  );
  try {
    final request = await client.getUrl(Uri.parse(original));
    request.followRedirects = false;
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final response = await request.close();
    // This is the actual native request after SDK header finalization, not a
    // decrypted-wire/provider observation. No names or values leave this method.
    native?.guard(() {
      observation?.request(
        expectedDestination: request.uri == Uri.parse(original),
        redirectsDisabled: !request.followRedirects,
        cookiePresent:
            request.cookies.isNotEmpty ||
            request.headers[HttpHeaders.cookieHeader] != null,
        refererPresent: request.headers[HttpHeaders.refererHeader] != null,
        authorizationPresent:
            request.headers[HttpHeaders.authorizationHeader] != null,
        userAgentPresent: request.headers[HttpHeaders.userAgentHeader] != null,
        apiKeyQueryPresent: request.uri.queryParameters.containsKey('key'),
        mediaQueryAbsent: !request.uri.hasQuery,
      );
      observation?.response(
        response.statusCode,
        setCookiePresent: response.headers[HttpHeaders.setCookieHeader] != null,
      );
    });
    if (response.statusCode != 200 ||
        response.contentLength > KlipyMessage.maxMediaBytes ||
        response.headers
                .value(HttpHeaders.contentTypeHeader)
                ?.split(';')
                .first !=
            'image/gif' ||
        response.headers.value(HttpHeaders.contentEncodingHeader) != null) {
      throw const KlipyRefusal('media-response');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final part in response.timeout(const Duration(seconds: 10))) {
      if (part.length > 262144 ||
          part.length > KlipyMessage.maxMediaBytes - bytes.length)
        throw const KlipyRefusal('media-bound');
      bytes.add(Uint8List.fromList(part));
      observation?.bytes(part.length);
    }
    observation?.outcome(true);
    return bytes.takeBytes();
  } catch (_) {
    observation?.outcome(false);
    throw const KlipyRefusal('media-request');
  } finally {
    deadline.cancel();
    client.close(force: true);
    observation?.close();
  }
}
