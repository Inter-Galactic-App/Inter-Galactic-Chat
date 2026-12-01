import 'package:drift/native.dart';
import 'package:matrix_dart_sdk_drift_db/managed_inbound_writer_authority.dart';
import 'package:matrix_dart_sdk_drift_db/matrix_dart_sdk_drift_db.dart';
import 'package:matrix/encryption/utils/stored_inbound_group_session.dart';
import 'package:test/test.dart';

class _Authority implements ManagedInboundWriterAuthority {
  Object attachment = Object();
  bool revoked = false;
  bool armed = false;
  int arms = 0;
  int settlements = 0;

  @override
  Object capture() => attachment;

  @override
  bool owns(Object value) => identical(value, attachment);

  @override
  T runWithAttachment<T>(Object value, T Function() body) {
    if (!owns(value)) throw StateError('foreign attachment');
    return body();
  }

  @override
  void arm(Object value) {
    if (!owns(value) || revoked || armed) throw StateError('cannot arm');
    armed = true;
    arms++;
  }

  @override
  void settle(Object value) {
    if (!owns(value) || !armed) throw StateError('cannot settle');
    armed = false;
    settlements++;
  }

  @override
  void revoke() => revoked = true;

  @override
  void renew() {
    if (armed) throw StateError('unsettled');
    revoked = false;
  }

  @override
  Future<void> waitForSettlement() async {
    if (armed) throw StateError('unsettled');
  }
}

void main() {
  test('distinct inbound keys settle together in one sync transaction',
      () async {
    final authority = _Authority();
    final database = await MatrixSdkDriftDatabase.initManaged(
      NativeDatabase.memory(),
      'test-client',
      authority,
    );
    final owner = Object();
    expect(database.bindInboundOwner(owner), isTrue);
    StoredInboundGroupSession row(String session) => StoredInboundGroupSession(
          roomId: '!room:example.org',
          sessionId: session,
          pickle: 'pickle',
          content: '{}',
          indexes: '{}',
          allowedAtIndex: '{}',
          senderKey: 'sender',
          senderClaimedKeys: '{}',
        );
    final settled = <String>[];
    await database.transaction(() async {
      for (final session in ['first', 'second']) {
        await database.stageInboundSession(
          owner,
          row(session),
          duplicate: false,
          ownsGeneration: () => true,
          onSettled: (stored) {
            if (stored != null) settled.add(stored.sessionId);
          },
        );
      }
    });
    expect(settled, ['first', 'second']);
    expect(await database.getInboundGroupSession('!room:example.org', 'first'),
        isNotNull);
    expect(await database.getInboundGroupSession('!room:example.org', 'second'),
        isNotNull);
    await database.close();
  });

  test('same login renews only after a new physical attachment is captured',
      () async {
    final authority = _Authority();
    final database = await MatrixSdkDriftDatabase.initManaged(
      NativeDatabase.memory(),
      'test-client',
      authority,
    );
    final owner = Object();
    expect(database.bindIsolatedLoginWriter(owner), isTrue);
    final server = Uri.https('example.org');
    expect(database.acceptsIsolatedLogin('@first:example.org', 'FIRST', server),
        isTrue);
    final prior = database.inboundPhysicalGeneration;
    database.invalidateInboundGeneration();
    authority.attachment = Object();
    expect(
        database.resumeIsolatedLoginWriter(
            owner, '@other:example.org', 'FIRST', server),
        isFalse);
    expect(
        database.resumeIsolatedLoginWriter(
            owner, '@first:example.org', 'FIRST', server),
        isTrue);
    expect(database.inboundPhysicalGeneration, isNot(same(prior)));
    expect(database.inboundGenerationUsable, isTrue);
    await database.close();
  });

  test('managed auth write, clear and same-client fresh login', () async {
    final authority = _Authority();
    final database = await MatrixSdkDriftDatabase.initManaged(
      NativeDatabase.memory(),
      'test-client',
      authority,
    );
    final owner = Object();
    expect(await database.prepareIsolatedLoginWriter(owner), isTrue);
    expect(database.bindIsolatedLoginWriter(owner), isTrue);
    final originalGeneration = database.inboundPhysicalGeneration;
    await database.writeIsolatedLogin(owner, () => true, () async {
      await database.insertClient(
        'test-client',
        'https://example.org',
        'token',
        null,
        null,
        '@first:example.org',
        'FIRST',
        'First',
        null,
        null,
        null,
      );
    });
    expect((await database.getClient('test-client'))?['user_id'],
        '@first:example.org');
    expect(authority.arms, 1);
    expect(authority.settlements, 1);

    await database.clearIsolatedLogin(owner, () => true);
    expect(authority.revoked, isTrue);
    expect(database.inboundGenerationUsable, isFalse);
    expect(await database.prepareIsolatedLoginWriter(owner), isTrue);
    expect(database.bindIsolatedLoginWriter(owner), isTrue);
    expect(database.inboundPhysicalGeneration, isNot(same(originalGeneration)));
    expect(
        database.acceptsIsolatedLogin(
            '@second:example.org', 'SECOND', Uri.https('example.org')),
        isTrue);
    await database.writeIsolatedLogin(owner, () => true, () async {
      await database.insertClient(
        'test-client',
        'https://example.org',
        'token-2',
        null,
        null,
        '@second:example.org',
        'SECOND',
        'Second',
        null,
        null,
        null,
      );
    });
    expect((await database.getClient('test-client'))?['user_id'],
        '@second:example.org');
    expect(authority.arms, authority.settlements);
    await database.close();
  });

  test('failed replay write retires generation without completion', () async {
    final authority = _Authority();
    final database = await MatrixSdkDriftDatabase.initManaged(
      NativeDatabase.memory(),
      'test-client',
      authority,
    );
    final owner = Object();
    expect(database.bindInboundOwner(owner), isTrue);
    var committed = false;
    await expectLater(
      database.persistOwnedReplayIndexes(
        owner,
        '!missing:example.org',
        'missing',
        '{}',
        ownsGeneration: () => true,
        onCommitted: () => committed = true,
      ),
      throwsStateError,
    );
    expect(committed, isFalse);
    expect(database.inboundGenerationUsable, isFalse);
    expect(authority.revoked, isTrue);
    expect(authority.arms, authority.settlements);
    await database.close();
  });
}
