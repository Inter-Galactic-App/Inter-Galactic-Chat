import 'dart:typed_data';
import 'klipy_message.dart';
import 'klipy_native_observation.dart';

bool get supportsKlipyPlayback => false;
Future<Uint8List> fetchKlipyMedia(
  String original, {
  KlipyNativeObservation? nativeObservation,
}) async => throw const KlipyRefusal('platform');
