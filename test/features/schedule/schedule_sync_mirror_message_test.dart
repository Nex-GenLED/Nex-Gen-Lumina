// The Firestore mirror of the last schedule sync must not keep the previous
// outcome's sentence once a sync reaches `synced`.
//
// The mirror writes `users/{uid}.schedule_sync` with `set(merge: true)`, and a
// merge keeps every sub-field the payload does not name. A status without a
// message used to leave `message` out of the payload, so "Still saving your
// last change…" or "Not on the controller: …" stayed in the document under a
// `synced` state for good.
//
// These run the real [FirestoreScheduleSyncMirror] against
// fake_cloud_firestore, which applies a delete sentinel inside a merged nested
// map, so the assertions are on the STORED document. The sentinel's presence
// in the payload is asserted as well.

import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/schedule/schedule_sync_status.dart';

const _uid = 'u-mirror';
final _at = DateTime(2026, 11, 12, 10, 0);

const _queuedMessage = 'Still saving your last change…';
const _driftedMessage = 'Not on the controller: "Pattern: Example"';

ScheduleSyncStatus _status(
  ScheduleSyncState state, {
  String? message,
  List<int> unconverged = const [],
  int count = 1,
  DateTime? at,
}) =>
    ScheduleSyncStatus(
      state: state,
      at: at ?? _at,
      message: message,
      unconvergedPresetIds: unconverged,
      scheduleCount: count,
    );

Future<Map<String, dynamic>> _mirrored(FakeFirebaseFirestore db) async {
  final doc = await db.collection('users').doc(_uid).get();
  return Map<String, dynamic>.from(
      doc.data()![kScheduleSyncMirrorField] as Map);
}

void main() {
  late FakeFirebaseFirestore db;
  late FirestoreScheduleSyncMirror mirror;

  setUp(() {
    db = FakeFirebaseFirestore();
    mirror = FirestoreScheduleSyncMirror(firestore: db);
  });

  group('a sync that reaches synced clears the stored message', () {
    test('queued → synced leaves no message in the mirrored document',
        () async {
      await mirror.write(
          _uid, _status(ScheduleSyncState.queued, message: _queuedMessage));
      expect((await _mirrored(db))['message'], _queuedMessage);

      await mirror.write(_uid, _status(ScheduleSyncState.synced, count: 2));

      final stored = await _mirrored(db);
      expect(stored['state'], 'synced');
      expect(stored.containsKey('message'), isFalse,
          reason: 'the queued sentence must not outlive the queued state');
      expect(stored['schedule_count'], 2);
    });

    test('drifted → synced leaves no message in the mirrored document',
        () async {
      await mirror.write(
          _uid, _status(ScheduleSyncState.drifted, message: _driftedMessage));
      expect((await _mirrored(db))['message'], _driftedMessage);

      await mirror.write(_uid, _status(ScheduleSyncState.synced));

      final stored = await _mirrored(db);
      expect(stored['state'], 'synced');
      expect(stored.containsKey('message'), isFalse);
    });

    test('a first-ever synced write stores no message key at all', () async {
      await mirror.write(_uid, _status(ScheduleSyncState.synced));
      final stored = await _mirrored(db);
      expect(stored['state'], 'synced');
      expect(stored.containsKey('message'), isFalse);
    });
  });

  group('states that carry a message still write it', () {
    test('every owed state stores its own sentence, replacing the last one',
        () async {
      final cases = <ScheduleSyncState, String>{
        ScheduleSyncState.queued: _queuedMessage,
        ScheduleSyncState.deferredOffLan: 'Saved. It sends at home.',
        ScheduleSyncState.failed: 'The controller did not answer.',
        ScheduleSyncState.writtenNotVerified: 'Failed to save preset 10',
        ScheduleSyncState.drifted: _driftedMessage,
      };
      for (final c in cases.entries) {
        await mirror.write(_uid, _status(c.key, message: c.value));
        final stored = await _mirrored(db);
        expect(stored['state'], c.key.name);
        expect(stored['message'], c.value, reason: c.key.name);
      }
    });

    test('a message-less owed state also clears the previous sentence',
        () async {
      // writtenNotVerified carries no message when the sync reported no
      // preset error text: the stale sentence must go there too.
      await mirror.write(
          _uid, _status(ScheduleSyncState.failed, message: 'old failure'));
      await mirror.write(_uid,
          _status(ScheduleSyncState.writtenNotVerified, unconverged: [10]));
      final stored = await _mirrored(db);
      expect(stored['state'], 'writtenNotVerified');
      expect(stored.containsKey('message'), isFalse);
      expect(stored['unconverged_preset_ids'], [10]);
    });
  });

  group('the other fields are replaced on every write', () {
    test('unconverged ids and the count do not linger after a synced write',
        () async {
      await mirror.write(
          _uid,
          _status(ScheduleSyncState.writtenNotVerified,
              message: 'Failed to save preset 10',
              unconverged: [10, 12],
              count: 3));
      await mirror.write(_uid, _status(ScheduleSyncState.synced, count: 1));

      final stored = await _mirrored(db);
      expect(stored['unconverged_preset_ids'], isEmpty);
      expect(stored['schedule_count'], 1);
      expect(stored['at'], isA<Timestamp>());
      expect(stored.containsKey('mirrored_at'), isTrue);
    });

    test('the merge still leaves the rest of the user document alone',
        () async {
      await db.collection('users').doc(_uid).set({
        'display_name': 'kept',
        'sports_teams': ['Example FC'],
      });
      await mirror.write(_uid, _status(ScheduleSyncState.synced));
      final doc = (await db.collection('users').doc(_uid).get()).data()!;
      expect(doc['display_name'], 'kept');
      expect(doc['sports_teams'], ['Example FC']);
      expect(doc.containsKey(kScheduleSyncMirrorField), isTrue);
    });
  });

  group('the payload', () {
    test('a null message is a delete sentinel in the mirror body', () {
      final body = _status(ScheduleSyncState.synced).toMirror();
      expect(body.containsKey('message'), isTrue);
      expect(body['message'], isA<FieldValue>());
      expect(body['message'], FieldValue.delete());
    });

    test('a present message is written as itself, not as a sentinel', () {
      final body =
          _status(ScheduleSyncState.queued, message: _queuedMessage).toMirror();
      expect(body['message'], _queuedMessage);
    });
  });

  group('the local copy is unchanged', () {
    test('toJson omits a null message and carries no sentinel', () {
      final json = _status(ScheduleSyncState.synced, count: 2).toJson();
      expect(json.containsKey('message'), isFalse);
      expect(json.values.whereType<FieldValue>(), isEmpty);
    });

    test('the encoded local record is byte-for-byte what it was', () {
      // The exact strings SharedPreferences holds for these two statuses.
      final at = DateTime.utc(2026, 11, 12, 16, 0);
      expect(
        jsonEncode(_status(ScheduleSyncState.synced, count: 2, at: at).toJson()),
        '{"state":"synced","at":"2026-11-12T16:00:00.000Z",'
        '"unconverged_preset_ids":[],"schedule_count":2}',
      );
      expect(
        jsonEncode(_status(ScheduleSyncState.queued,
                message: _queuedMessage, count: 0, at: at)
            .toJson()),
        '{"state":"queued","at":"2026-11-12T16:00:00.000Z",'
        '"message":"Still saving your last change…",'
        '"unconverged_preset_ids":[],"schedule_count":0}',
      );
    });

    test('with and without a message, the local JSON round-trips', () {
      for (final s in [
        _status(ScheduleSyncState.synced, count: 2),
        _status(ScheduleSyncState.queued, message: _queuedMessage),
        _status(ScheduleSyncState.drifted, message: _driftedMessage),
        _status(ScheduleSyncState.writtenNotVerified,
            message: 'm', unconverged: [10, 12], count: 3),
      ]) {
        final decoded = jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>;
        expect(ScheduleSyncStatus.fromJson(decoded), s, reason: s.state.name);
      }
    });
  });
}
