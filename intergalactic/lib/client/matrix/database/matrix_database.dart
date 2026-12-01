import 'matrix_database_stub.dart'
    if (dart.library.html) "matrix_database_html.dart"
    if (dart.library.io) "matrix_database_io.dart";

import 'package:matrix/matrix.dart';

Future<DatabaseApi> getMatrixDatabase(String clientName) {
  return getMatrixDatabaseImplementation(clientName);
}

Future<DatabaseApi?> getLegacyMatrixDatabase(String clientName) {
  return getLegacyMatrixDatabaseImplementation(clientName);
}

/// Synchronously fences the optional native managed writer at lifecycle entry.
/// The platform implementation is inert for an unmanaged database.
void revokeManagedDatabaseCommitAuthority(DatabaseApi database) {
  revokeManagedDatabaseCommitAuthorityImplementation(database);
}
