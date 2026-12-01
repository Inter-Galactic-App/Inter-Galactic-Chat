import 'dart:io';

bool get isKlipyQaWindows => Platform.isWindows;
String? readKlipyQaRuntimeKey() =>
    Platform.environment['INTERGALACTIC_KLIPY_QA_KEY'];
String? readKlipyQaReportDirectory() =>
    Platform.environment['INTERGALACTIC_KLIPY_QA_REPORT_DIR'];
