import 'dart:convert';

enum KlipyOperation { search, featured }

enum KlipyShape {
  v2RootShaped,
  unclassifiedErrorLikeShape,
  alternateWrapperShaped,
  contractUnclassified,
}

enum KlipyValueType {
  absent,
  nullValue,
  boolean,
  integer,
  number,
  string,
  list,
  object,
  unsupported,
}

enum KlipyRefusalStage {
  none,
  query,
  request,
  httpStatus,
  transportBound,
  jsonDecode,
  rootMap,
  rootUnknownField,
  rootResultsType,
  rootResultBound,
  rootCursor,
  entryType,
  entryUnknownField,
  formatType,
  formatUnknownField,
  audio,
  flags,
  source,
  text,
  sensitive,
  urlHost,
  urlQuery,
  urlEncoding,
  dimensions,
  mediaSize,
  duration,
  preview,
  unsupportedSelection,
}

enum KlipyDiagnosticPath {
  results,
  next,
  locale,
  result,
  data,
  error,
  errors,
  message,
  code,
  status,
  entryId,
  entryTitle,
  entryDescription,
  entryItemUrl,
  entryFormats,
  entryCreated,
  entryTags,
  entryBackground,
  entryAudio,
  entryCaption,
  entryFlags,
  entryUrl,
  entrySource,
  selectedUrl,
  selectedDims,
  selectedDuration,
  selectedSize,
  selectedPreview,
  previewUrl,
  previewDims,
  previewDuration,
  previewSize,
  previewPreview,
}

typedef KlipyDiagnosticObserver = void Function(KlipyDiagnosticReport report);

final class KlipyDiagnosticRow {
  final KlipyDiagnosticPath path;
  final KlipyValueType type;
  final int count;
  const KlipyDiagnosticRow(this.path, this.type, this.count);
  Map<String, Object> toJson() => {
    'path': path.name,
    'type': type.name,
    'count': count,
  };
}

/// Only fixed enums, bounded counters and HTTP status can cross this boundary.
/// No raw response, property name, credential, URI or exception is retained.
final class KlipyDiagnosticReport {
  final KlipyOperation operation;
  final int? httpStatus;
  final bool jsonDecoded,
      mapAccepted,
      parserAccepted,
      resultOverflow,
      truncated;
  final int resultCount, unknownFields;
  final KlipyShape shape;
  final KlipyRefusalStage refusal;
  final List<KlipyDiagnosticRow> rows;
  KlipyDiagnosticReport._(
    this.operation,
    this.httpStatus,
    this.jsonDecoded,
    this.mapAccepted,
    this.parserAccepted,
    this.resultOverflow,
    this.truncated,
    this.resultCount,
    this.unknownFields,
    this.shape,
    this.refusal,
    List<KlipyDiagnosticRow> rows,
  ) : rows = List.unmodifiable(rows);

  Map<String, Object?> toJson() => {
    'operation': operation.name,
    'httpStatus': httpStatus,
    'jsonDecoded': jsonDecoded,
    'mapAccepted': mapAccepted,
    'parserAccepted': parserAccepted,
    'shape': shape.name,
    'refusal': refusal.name,
    'resultCount': resultCount,
    'resultOverflow': resultOverflow,
    'unknownFields': unknownFields,
    'reportTruncated': truncated,
    'rows': rows.map((r) => r.toJson()).toList(),
  };
  @override
  String toString() => 'KlipyDiagnosticReport(sanitized)';
}

// Parser-local builder. Observers receive only its constructed immutable report.
final class KlipyDiagnosticTrace {
  final KlipyOperation operation;
  int? httpStatus;
  bool jsonDecoded = false, mapAccepted = false, parserAccepted = false;
  bool resultOverflow = false, truncated = false;
  int resultCount = 0, unknownFields = 0;
  KlipyShape shape = KlipyShape.contractUnclassified;
  KlipyRefusalStage refusal = KlipyRefusalStage.none;
  final _counts = <(KlipyDiagnosticPath, KlipyValueType), int>{};
  KlipyDiagnosticTrace(this.operation);

  void fail(KlipyRefusalStage stage) {
    if (refusal == KlipyRefusalStage.none) refusal = stage;
  }

  void _fields(Map value, Map<String, KlipyDiagnosticPath> fields) {
    var known = 0;
    for (final field in fields.entries) {
      final present = value.containsKey(field.key);
      if (present) known++;
      final v = present ? value[field.key] : null;
      final type = !present
          ? KlipyValueType.absent
          : switch (v) {
              null => KlipyValueType.nullValue,
              bool() => KlipyValueType.boolean,
              int() => KlipyValueType.integer,
              num() => KlipyValueType.number,
              String() => KlipyValueType.string,
              List() => KlipyValueType.list,
              Map() => KlipyValueType.object,
              _ => KlipyValueType.unsupported,
            };
      final key = (field.value, type);
      if (!_counts.containsKey(key) && _counts.length >= 64) {
        truncated = true;
        continue;
      }
      _counts[key] = ((_counts[key] ?? 0) + 1).clamp(0, 1024);
    }
    unknownFields = (unknownFields + value.length - known).clamp(0, 1024);
  }

  void root(Map<String, dynamic> value) {
    _fields(value, const {
      'results': KlipyDiagnosticPath.results,
      'next': KlipyDiagnosticPath.next,
      'locale': KlipyDiagnosticPath.locale,
      'result': KlipyDiagnosticPath.result,
      'data': KlipyDiagnosticPath.data,
      'error': KlipyDiagnosticPath.error,
      'errors': KlipyDiagnosticPath.errors,
      'message': KlipyDiagnosticPath.message,
      'code': KlipyDiagnosticPath.code,
      'status': KlipyDiagnosticPath.status,
    });
    final results = value['results'];
    if (results is List) {
      resultCount = results.length.clamp(0, 24);
      resultOverflow = results.length > 24;
      shape = KlipyShape.v2RootShaped;
    } else if ([
      'error',
      'errors',
      'message',
      'code',
      'status',
    ].any(value.containsKey)) {
      shape = KlipyShape.unclassifiedErrorLikeShape;
    } else if (value.containsKey('data') || value.containsKey('result')) {
      shape = KlipyShape.alternateWrapperShaped;
    }
  }

  void entry(Map<String, dynamic> value) => _fields(value, const {
    'id': KlipyDiagnosticPath.entryId,
    'title': KlipyDiagnosticPath.entryTitle,
    'content_description': KlipyDiagnosticPath.entryDescription,
    'itemurl': KlipyDiagnosticPath.entryItemUrl,
    'media_formats': KlipyDiagnosticPath.entryFormats,
    'created': KlipyDiagnosticPath.entryCreated,
    'tags': KlipyDiagnosticPath.entryTags,
    'bg_color': KlipyDiagnosticPath.entryBackground,
    'hasaudio': KlipyDiagnosticPath.entryAudio,
    'hascaption': KlipyDiagnosticPath.entryCaption,
    'flags': KlipyDiagnosticPath.entryFlags,
    'url': KlipyDiagnosticPath.entryUrl,
    'content_description_source': KlipyDiagnosticPath.entrySource,
  });

  void media(dynamic value, {required bool preview}) {
    if (value is! Map) return;
    _fields(
      value,
      preview
          ? const {
              'url': KlipyDiagnosticPath.previewUrl,
              'dims': KlipyDiagnosticPath.previewDims,
              'duration': KlipyDiagnosticPath.previewDuration,
              'size': KlipyDiagnosticPath.previewSize,
              'preview': KlipyDiagnosticPath.previewPreview,
            }
          : const {
              'url': KlipyDiagnosticPath.selectedUrl,
              'dims': KlipyDiagnosticPath.selectedDims,
              'duration': KlipyDiagnosticPath.selectedDuration,
              'size': KlipyDiagnosticPath.selectedSize,
              'preview': KlipyDiagnosticPath.selectedPreview,
            },
    );
  }

  KlipyDiagnosticReport report() {
    KlipyDiagnosticReport make(bool cut) => KlipyDiagnosticReport._(
      operation,
      httpStatus != null && httpStatus! >= 100 && httpStatus! <= 599
          ? httpStatus
          : null,
      jsonDecoded,
      mapAccepted,
      parserAccepted,
      resultOverflow,
      cut,
      resultCount,
      unknownFields,
      shape,
      refusal,
      cut
          ? const []
          : [
              for (final e in _counts.entries)
                KlipyDiagnosticRow(e.key.$1, e.key.$2, e.value),
            ],
    );
    final value = make(truncated);
    return utf8.encode(jsonEncode(value.toJson())).length <= 8192
        ? value
        : make(true);
  }
}
