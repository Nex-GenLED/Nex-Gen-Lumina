// The installer's "add a controller by its IP address" flow is ONE flow with
// two hosts: New Install (the setup wizard) and Existing Customer (System →
// Controllers while an installer has a customer's account open).
//
// Every case below is driven through the real sheets for BOTH hosts and the
// results are compared: what was asked of the controller, what was written,
// and what the installer was told must be the same, apart from whose account
// the record lands in and the one message that names a wizard step.
//
// New Install's host here is the same call the wizard makes, with the
// signed-in-session lookup and the Firestore handle supplied by the test (the
// wizard screen itself cannot be mounted without Firebase). The last group
// checks the wizard source still makes that call.

import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/app_providers.dart';
import 'package:nexgen_command/features/installer/installer_access_providers.dart';
import 'package:nexgen_command/features/installer/installer_providers.dart';
import 'package:nexgen_command/features/site/add_controller_by_ip.dart';
import 'package:nexgen_command/features/site/add_controller_entry.dart';
import 'package:nexgen_command/features/site/controller_record_writer.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/site/site_models.dart';
import 'package:nexgen_command/features/site/site_providers.dart';
import 'package:nexgen_command/features/wled/wled_service.dart';
import 'package:nexgen_command/models/controller_type.dart';

// Synthetic ids and documentation addresses only.
const _installer = 'installer-i';
const _customer = 'customer-c';
const _ip = '192.0.2.50';
const _mac = 'aabbccddee01';
const _macDocId = 'aa_bb_cc_dd_ee_01';

const _staticIpReminder = 'Set a static IP in WLED first '
    '(Config → WiFi Setup → Static IP). DHCP IPs will drift.';
const _added = '✓ Controller added. If the red dot persists, open '
    'WLED in a browser at this IP → Config → WiFi Setup '
    '→ set a Static IP → Save & Reboot.';
const _alreadyRegistered =
    'Controller already registered — updated IP address.';
const _noSession = 'No auth session — please re-enter your PIN';

class _User extends Fake implements User {
  _User(this.uid);
  @override
  final String uid;
  @override
  String? get email => null;
  @override
  bool get isAnonymous => false;
}

/// An installer session that is open (or not) without a PIN round trip, and
/// without the real idle timers.
class _InstallerMode extends InstallerModeNotifier {
  _InstallerMode(super.ref, {required bool active}) {
    state = active;
  }

  @override
  void recordActivity() {}
}

FirebaseException _denied() => FirebaseException(
      plugin: 'cloud_firestore',
      code: 'permission-denied',
      message: 'Missing or insufficient permissions.',
    );

/// The step of a save that is refused — a rules denial or a dead network at
/// that moment.
enum _FailAt {
  /// Creating the record of a controller that reported no MAC.
  add,

  /// Looking for a record that already has the controller's MAC.
  lookup,

  /// Creating the record of a controller that reported a MAC.
  create,

  /// Changing the address on the record that already has its MAC.
  update,
}

/// A store whose controller records refuse one step of the save. Every step
/// before it goes through; nothing is kept.
class _RefusingFirestore extends FakeFirebaseFirestore {
  _RefusingFirestore(this.at);
  final _FailAt at;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _RefusingCollection(at);
}

// ignore: subtype_of_sealed_class
class _RefusingCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _RefusingCollection(this.at);
  final _FailAt at;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) =>
      _RefusingDoc(at);

  @override
  Future<DocumentReference<Map<String, dynamic>>> add(
          Map<String, dynamic> data) async =>
      throw _denied();

  // `where(...)`, whatever its (long) parameter list is in this package
  // version.
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #where) return _RefusingQuery(at);
    return super.noSuchMethod(invocation);
  }
}

// ignore: subtype_of_sealed_class
class _RefusingQuery extends Fake implements Query<Map<String, dynamic>> {
  _RefusingQuery(this.at);
  final _FailAt at;

  @override
  Query<Map<String, dynamic>> limit(int limit) => this;

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get(
      [GetOptions? options]) async {
    if (at == _FailAt.lookup) throw _denied();
    // Found only when it is the change to the found record that is refused.
    return _Found([if (at == _FailAt.update) _FoundRecord(at)]);
  }
}

class _Found extends Fake implements QuerySnapshot<Map<String, dynamic>> {
  _Found(this.docs);

  @override
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;
}

// ignore: subtype_of_sealed_class
class _FoundRecord extends Fake
    implements QueryDocumentSnapshot<Map<String, dynamic>> {
  _FoundRecord(this.at);
  final _FailAt at;

  @override
  String get id => 'front';

  @override
  DocumentReference<Map<String, dynamic>> get reference => _RefusingDoc(at);
}

// ignore: subtype_of_sealed_class
class _RefusingDoc extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _RefusingDoc(this.at);
  final _FailAt at;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _RefusingCollection(at);

  @override
  Future<void> set(Map<String, dynamic> data, [SetOptions? options]) async =>
      throw _denied();

  @override
  Future<void> update(Map<Object, Object?> data) async => throw _denied();
}

enum _Host { newInstall, existingCustomer }

/// The account each host is expected to save under.
String _targetOf(_Host host) =>
    host == _Host.newInstall ? _installer : _customer;
String _otherOf(_Host host) =>
    host == _Host.newInstall ? _customer : _installer;

class _Scenario {
  const _Scenario({
    this.dismissPicker = false,
    this.pick,
    this.ip = _ip,
    this.answer,
    this.continueAnyway,
    this.noTarget = false,
    this.seed = const {},
    this.failAt,
  });

  /// Tap outside the hardware picker instead of choosing.
  final bool dismissPicker;

  /// Hardware to tap before "Continue"; null leaves the preselected one.
  final ControllerType? pick;

  /// What is typed. Null = "Cancel"; empty = "Connect" on an empty field.
  final String? ip;

  /// What the controller answers; null = it does not answer.
  final WledInfoResponse? answer;

  /// The answer to the hardware-mismatch question; null = it must not be
  /// asked.
  final bool? continueAnyway;

  /// The host has no account to save under by the time of the save.
  final bool noTarget;

  /// Records already in the target account, by id.
  final Map<String, Map<String, dynamic>> seed;

  /// The step of the save that is refused; null = the save goes through.
  final _FailAt? failAt;

  bool get writeFails => failAt != null;
}

class _Outcome {
  /// Addresses the probe was asked about, in order.
  final List<String> probed = [];

  /// Every SnackBar shown, in order.
  final List<String> messages = [];

  /// Records in the account the host saves under, timestamps and automatic
  /// ids replaced by markers so two hosts can be compared.
  Map<String, Map<String, Object?>> target = {};

  /// Record ids in the account the host must NOT save under.
  List<String> other = [];

  /// How the host's "a record was saved" hook was called (New Install host).
  final List<String> hook = [];
}

final _seededAt = Timestamp.fromMillisecondsSinceEpoch(1000);

Object? _plain(Object? v) {
  if (v is Timestamp) return v == _seededAt ? '<seeded>' : '<now>';
  return v;
}

Future<Map<String, Map<String, Object?>>> _dump(
  FirebaseFirestore fs,
  String uid, {
  required Set<String> knownIds,
}) async {
  final snap = await controllerRecordsRef(fs, uid).get();
  return {
    for (final d in snap.docs)
      (knownIds.contains(d.id) ? d.id : '<auto>'): {
        for (final e in d.data().entries) e.key: _plain(e.value),
      },
  };
}

void _noteSnackBar(WidgetTester tester, List<String> into) {
  final bars = find.byType(SnackBar).evaluate();
  if (bars.isEmpty) return;
  final text = ((bars.first.widget as SnackBar).content as Text).data!;
  if (into.isEmpty || into.last != text) into.add(text);
}

/// Drives one add through the real sheets on [host] and reports what happened.
Future<_Outcome> _run(WidgetTester tester, _Host host, _Scenario s) async {
  final out = _Outcome();
  final failAt = s.failAt;
  final FakeFirebaseFirestore fs =
      failAt != null ? _RefusingFirestore(failAt) : FakeFirebaseFirestore();
  final target = _targetOf(host);
  for (final e in s.seed.entries) {
    await controllerRecordsRef(fs, target).doc(e.key).set(e.value);
  }

  Future<WledInfoResponse?> probe(String ip) async {
    out.probed.add(ip);
    return s.answer;
  }

  var done = false;
  Widget button(Future<void> Function(BuildContext context) start) =>
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => start(context).whenComplete(() => done = true),
              child: const Text('open'),
            ),
          ),
        ),
      );

  switch (host) {
    case _Host.newInstall:
      // The wizard's call: its own session lookup, its own bookkeeping hook.
      await tester.pumpWidget(button((context) => runAddControllerByIp(
            context,
            firestore: fs,
            resolveTargetUid: () => s.noTarget ? null : _installer,
            probe: probe,
            savedButUnreachable: newInstallSavedButUnreachable,
            onAdded: (docId, type, {required updatedExisting}) =>
                out.hook.add('${type.toFirestore()} '
                    '${updatedExisting ? "updated" : "created"}'),
          )));
    case _Host.existingCustomer:
      // The real Existing Customer launcher, over the app's own providers.
      await tester.pumpWidget(ProviderScope(
        overrides: [
          authStateProvider
              .overrideWith((ref) => Stream<User?>.value(_User(_installer))),
          installerAccessingCustomerProvider.overrideWith((ref) => _customer),
          installerModeActiveProvider.overrideWith(
              (ref) => _InstallerMode(ref, active: !s.noTarget)),
          controllersFirestoreProvider.overrideWithValue(fs),
          wledInfoProbeProvider.overrideWithValue(probe),
        ],
        child: button(
            (context) => addControllerByIpForCustomer(context, _customer)),
      ));
  }

  Future<void> frames() async {
    await tester.pump();
    _noteSnackBar(tester, out.messages);
    await tester.pump(const Duration(milliseconds: 400));
    _noteSnackBar(tester, out.messages);
  }

  await tester.tap(find.text('open'));
  await frames();
  expect(find.text('Select controller hardware'), findsOneWidget);

  if (s.dismissPicker) {
    await tester.tapAt(const Offset(20, 20));
    await frames();
  } else {
    if (s.pick != null) {
      await tester.tap(find.text(s.pick!.fullName));
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.tap(find.text('Continue'));
    await frames();
    expect(find.text('Enter Controller IP'), findsOneWidget);

    if (s.ip == null) {
      await tester.tap(find.text('Cancel'));
    } else {
      if (s.ip!.isNotEmpty) {
        await tester.enterText(find.byType(TextField), s.ip!);
      }
      await tester.tap(find.text('Connect'));
    }
    await frames();

    if (s.continueAnyway != null) {
      expect(find.text('Hardware Mismatch'), findsOneWidget);
      await tester
          .tap(find.text(s.continueAnyway! ? 'Continue Anyway' : 'Go Back'));
      await frames();
    } else {
      expect(find.text('Hardware Mismatch'), findsNothing);
    }
  }

  for (var i = 0; i < 40 && !done; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    _noteSnackBar(tester, out.messages);
  }
  expect(done, isTrue, reason: 'the flow should have finished ($host)');

  // Let every queued SnackBar take its turn. One with a button ("Got it")
  // is always the flow's last word, and may stay up until it is tapped.
  var quiet = 0;
  for (var i = 0; i < 240 && quiet < 4; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    _noteSnackBar(tester, out.messages);
    final bars = find.byType(SnackBar).evaluate();
    if (bars.isEmpty) {
      quiet++;
      continue;
    }
    quiet = 0;
    if ((bars.first.widget as SnackBar).action != null) break;
  }

  if (!s.writeFails) {
    final known = {...s.seed.keys, _macDocId};
    out.target = await _dump(fs, target, knownIds: known);
    out.other =
        (await _dump(fs, _otherOf(host), knownIds: known)).keys.toList();
  }

  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
  return out;
}

/// Runs [s] on both hosts, checks they agree, and returns New Install's
/// outcome for the literal expectations.
///
/// [hostMessageAt] is the index of the one message allowed to differ.
Future<_Outcome> _both(
  WidgetTester tester,
  _Scenario s, {
  int? hostMessageAt,
}) async {
  final wizard = await _run(tester, _Host.newInstall, s);
  final customer = await _run(tester, _Host.existingCustomer, s);

  expect(customer.probed, wizard.probed, reason: 'same request(s)');
  expect(customer.target, wizard.target,
      reason: 'same record(s), apart from whose account');
  expect(wizard.other, isEmpty,
      reason: 'New Install saves under the installer session only');
  expect(customer.other, isEmpty,
      reason: 'Existing Customer saves under the customer only');

  expect(customer.messages.length, wizard.messages.length,
      reason: '${customer.messages} vs ${wizard.messages}');
  for (var i = 0; i < wizard.messages.length; i++) {
    if (i == hostMessageAt) continue;
    expect(customer.messages[i], wizard.messages[i]);
  }
  return wizard;
}

WledInfoResponse _answer(
  Map<String, dynamic> raw, {
  int maxseg = 16,
}) =>
    WledInfoResponse(maxseg: maxseg, arch: 'esp32', ver: '0.15.1', raw: raw);

const _baseRecord = <String, Object?>{
  'ip': _ip,
  'name': 'Controller ($_ip)',
  'wifiConfigured': true,
  'controller_type': 'dig_octa',
  'connectionType': 'wifi',
  'connectionMethod': 'unknown',
  'createdAt': '<now>',
  'updatedAt': '<now>',
};

void main() {
  group('nothing is asked and nothing is written when the installer backs out',
      () {
    testWidgets('hardware picker dismissed', (tester) async {
      final r = await _both(tester, const _Scenario(dismissPicker: true));
      expect(r.probed, isEmpty);
      expect(r.target, isEmpty);
      expect(r.messages, isEmpty);
      expect(r.hook, isEmpty);
    });

    testWidgets('IP sheet cancelled', (tester) async {
      final r = await _both(tester, const _Scenario(ip: null));
      expect(r.probed, isEmpty);
      expect(r.target, isEmpty);
      expect(r.messages, [_staticIpReminder]);
      expect(r.hook, isEmpty);
    });

    testWidgets('"Connect" on an empty field', (tester) async {
      final r = await _both(tester, const _Scenario(ip: ''));
      expect(r.probed, isEmpty);
      expect(r.target, isEmpty);
      expect(r.messages, [_staticIpReminder]);
      expect(r.hook, isEmpty);
    });
  });

  group('one request, then the record', () {
    testWidgets('the controller does not answer: saved under an automatic id, '
        'and the installer is told it did not answer', (tester) async {
      final wizard = await _run(tester, _Host.newInstall, const _Scenario());
      final customer =
          await _run(tester, _Host.existingCustomer, const _Scenario());

      for (final r in [wizard, customer]) {
        expect(r.probed, [_ip], reason: 'exactly one request');
        expect(r.target, {'<auto>': _baseRecord});
        expect(r.other, isEmpty);
        expect(r.messages, hasLength(2));
        expect(r.messages.first, _staticIpReminder);
      }
      expect(wizard.hook, ['dig_octa created']);

      // The one message that differs: only the wizard has a Step 3.
      expect(
        wizard.messages.last,
        'Controller saved, but it did not answer at $_ip. '
        'Step 3 (Connection Method) will not let you continue '
        'until it does — check power and cabling, then open '
        'WLED in a browser at this IP → Config → WiFi '
        'Setup → set a Static IP → Save & Reboot.',
      );
      expect(
        customer.messages.last,
        'Controller saved, but it did not answer at $_ip. '
        'Check power and cabling, then open '
        'WLED in a browser at this IP → Config → WiFi '
        'Setup → set a Static IP → Save & Reboot.',
      );
      expect(customer.messages.last, isNot(contains('Step 3')));
    });

    testWidgets('an address that is not an address is not refused: it is '
        'tried, and saved like any controller that did not answer',
        (tester) async {
      // New Install has never checked the shape of what was typed. Pinned so
      // the two hosts cannot drift apart on it.
      final r = await _both(tester, const _Scenario(ip: '1..2'),
          hostMessageAt: 1);
      expect(r.probed, ['1..2']);
      expect(r.target, {
        '<auto>': {..._baseRecord, 'ip': '1..2', 'name': 'Controller (1..2)'},
      });
    });

    testWidgets('it answers but reports no MAC: automatic id, with what it '
        'did report', (tester) async {
      final r = await _both(
        tester,
        _Scenario(
          answer: _answer({
            'leds': {'count': 300, 'maxseg': 16},
            'wifi': {'rssi': -60},
          }),
        ),
      );
      expect(r.probed, [_ip]);
      expect(r.target, {
        '<auto>': {
          ..._baseRecord,
          'connectionMethod': 'wifi',
          'firmwareVersion': '0.15.1',
          'ledCount': 300,
          'arch': 'esp32',
        },
      });
      expect(r.messages, [_staticIpReminder, _added]);
      expect(r.hook, ['dig_octa created']);
    });

    testWidgets('it reports a MAC: the record id is the MAC', (tester) async {
      final r = await _both(
        tester,
        _Scenario(
          pick: ControllerType.genericWled,
          answer: _answer({
            'mac': 'AABBCCDDEE01',
            'ethernet': true,
            'wifi': {'signal': 80},
          }),
        ),
      );
      expect(macToControllerDocId(_mac), _macDocId);
      expect(r.probed, [_ip]);
      expect(r.target, {
        _macDocId: {
          ..._baseRecord,
          'controller_type': 'generic_wled',
          'connectionType': 'ethernet_wifi',
          'connectionMethod': 'ethernet_wifi_active',
          'mac': _mac,
          'firmwareVersion': '0.15.1',
          'arch': 'esp32',
        },
      });
      expect(r.messages, [_staticIpReminder, _added]);
      expect(r.hook, ['generic_wled created']);
    });

    testWidgets('that MAC is already on the account: only its address and '
        'updatedAt change, and no record is added', (tester) async {
      final existing = <String, dynamic>{
        'ip': '192.0.2.10',
        'name': 'Front',
        'mac': _mac,
        'controller_type': 'dig_octa',
        'connectionMethod': 'ethernet',
        'createdAt': _seededAt,
        'updatedAt': _seededAt,
      };
      final r = await _both(
        tester,
        _Scenario(
          pick: ControllerType.genericWled,
          seed: {'front': existing},
          answer: _answer({
            'mac': _mac,
            'wifi': {'rssi': -60},
          }),
        ),
      );
      expect(r.probed, [_ip]);
      expect(r.target, {
        'front': {
          'ip': _ip,
          'name': 'Front',
          'mac': _mac,
          'controller_type': 'dig_octa',
          'connectionMethod': 'ethernet',
          'createdAt': '<seeded>',
          'updatedAt': '<now>',
        },
      });
      expect(r.messages, [_staticIpReminder, _alreadyRegistered, _added]);
      expect(r.hook, ['generic_wled updated']);
    });
  });

  group('the hardware does not match what was picked', () {
    // Two channels reported; the preselected hardware has eight.
    final small = _answer({'mac': _mac}, maxseg: 2);

    testWidgets('"Go Back": one request, nothing written', (tester) async {
      final r = await _both(
          tester, _Scenario(answer: small, continueAnyway: false));
      expect(r.probed, [_ip]);
      expect(r.target, isEmpty);
      expect(r.messages, [_staticIpReminder]);
      expect(r.hook, isEmpty);
    });

    testWidgets('"Continue Anyway": written with the hardware that was PICKED',
        (tester) async {
      final r = await _both(
        tester,
        _Scenario(
          pick: ControllerType.skikbily,
          answer: small,
          continueAnyway: true,
        ),
      );
      expect(r.probed, [_ip]);
      expect(r.target, {
        _macDocId: {
          ..._baseRecord,
          'controller_type': 'skikbily',
          'mac': _mac,
          'firmwareVersion': '0.15.1',
          'arch': 'esp32',
        },
      });
      expect(r.messages, [_staticIpReminder, _added]);
      expect(r.hook, ['skikbily created']);
    });

    testWidgets('the question shows what the controller reported',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => validateControllerTypeAtIp(
                context,
                ip: _ip,
                expected: ControllerType.digOcta,
                probe: (ip) async => small,
              ),
              child: const Text('check'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('check'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Hardware Mismatch'), findsOneWidget);
      expect(
        find.text('This controller reports fewer than 8 channels '
            '(maxseg=2). Verify hardware matches selection.'),
        findsOneWidget,
      );
      expect(find.text('WLED 0.15.1  •  esp32'), findsOneWidget);
      expect(find.text('Go Back'), findsOneWidget);
      expect(find.text('Continue Anyway'), findsOneWidget);
      await tester.tap(find.text('Go Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    });
  });

  group('when it cannot be saved', () {
    // Whichever step of the save is refused — the ones a controller that
    // answers goes through included — the installer is told why, on both
    // hosts, and the host is not told a record was saved.
    for (final at in _FailAt.values) {
      testWidgets('the save fails (${at.name}): the installer is told why',
          (tester) async {
        final r = await _both(
          tester,
          _Scenario(
            failAt: at,
            // No answer = no MAC = a plain add; the other steps need a MAC.
            answer: at == _FailAt.add ? null : _answer({'mac': _mac}),
          ),
        );
        expect(r.probed, [_ip], reason: 'exactly one request');
        expect(r.messages, hasLength(2));
        expect(r.messages.first, _staticIpReminder);
        expect(r.messages.last, startsWith('Failed to add controller: '));
        expect(r.messages.last, contains('permission-denied'));
        expect(r.hook, isEmpty);
      });
    }

    testWidgets('no account to save under: asked for the PIN again, nothing '
        'written (the controller has already been asked by then)',
        (tester) async {
      final r = await _both(
        tester,
        _Scenario(noTarget: true, answer: _answer({'mac': _mac})),
      );
      expect(r.probed, [_ip]);
      expect(r.target, isEmpty);
      expect(r.messages, [_staticIpReminder, _noSession]);
      expect(r.hook, isEmpty);
    });

    testWidgets('a failure in the host\'s own bookkeeping is reported the '
        'same way, after the record is saved', (tester) async {
      final fs = FakeFirebaseFirestore();
      final shown = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => runAddControllerByIp(
                context,
                firestore: fs,
                resolveTargetUid: () => _installer,
                probe: (ip) async => null,
                savedButUnreachable: newInstallSavedButUnreachable,
                onAdded: (docId, type, {required updatedExisting}) =>
                    throw StateError('bookkeeping'),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Continue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byType(TextField), _ip);
      await tester.tap(find.text('Connect'));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 250));
        _noteSnackBar(tester, shown);
      }
      expect(shown, [
        _staticIpReminder,
        'Failed to add controller: Bad state: bookkeeping',
      ]);
      expect((await controllerRecordsRef(fs, _installer).get()).docs,
          hasLength(1));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('Existing Customer', () {
    Future<void> addOne(
      WidgetTester tester, {
      required List<Override> overrides,
      WledInfoResponse? answer,
      void Function(ProviderContainer container)? duringProbe,
    }) async {
      late ProviderContainer container;
      var done = false;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          authStateProvider
              .overrideWith((ref) => Stream<User?>.value(_User(_installer))),
          installerAccessingCustomerProvider.overrideWith((ref) => _customer),
          installerModeActiveProvider
              .overrideWith((ref) => _InstallerMode(ref, active: true)),
          wledInfoProbeProvider.overrideWithValue((ip) async {
            duringProbe?.call(container);
            return answer;
          }),
          ...overrides,
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(builder: (context) {
              container = ProviderScope.containerOf(context);
              return TextButton(
                onPressed: () => addControllerByIpForCustomer(context, _customer)
                    .whenComplete(() => done = true),
                child: const Text('open'),
              );
            }),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Continue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byType(TextField), _ip);
      await tester.tap(find.text('Connect'));
      for (var i = 0; i < 40 && !done; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(done, isTrue);
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 20));
    }

    testWidgets('the record lands in the CUSTOMER\'s account; the '
        'installer\'s own stays empty', (tester) async {
      final fs = FakeFirebaseFirestore();
      await controllerRecordsRef(fs, _customer)
          .doc('front')
          .set({'ip': '192.0.2.10', 'name': 'Front'});

      await addOne(
        tester,
        overrides: [controllersFirestoreProvider.overrideWithValue(fs)],
        answer: _answer({'mac': _mac}),
      );

      final customer = await controllerRecordsRef(fs, _customer).get();
      expect(customer.docs.map((d) => d.id).toSet(), {'front', _macDocId});
      final installer = await controllerRecordsRef(fs, _installer).get();
      expect(installer.docs, isEmpty);
      await finish(tester);
    });

    testWidgets('after a save the controller lists are refreshed',
        (tester) async {
      var listBuilds = 0;
      var areaBuilds = 0;
      late ProviderContainer container;
      await addOne(
        tester,
        overrides: [
          controllersFirestoreProvider
              .overrideWithValue(FakeFirebaseFirestore()),
          controllersStreamProvider.overrideWith((ref) {
            listBuilds++;
            return Stream.value(const <ControllerInfo>[]);
          }),
          activeAreaControllerIpsProvider.overrideWith((ref) {
            areaBuilds++;
            return const <String>[];
          }),
        ],
        duringProbe: (c) {
          container = c;
          c.read(controllersStreamProvider);
          c.read(activeAreaControllerIpsProvider);
        },
      );
      // Built once when first read (before the save) ...
      expect([listBuilds, areaBuilds], [1, 1]);
      // ... and again on the next read, because the save invalidated them.
      container.read(controllersStreamProvider);
      container.read(activeAreaControllerIpsProvider);
      expect([listBuilds, areaBuilds], [2, 2]);
      await finish(tester);
    });

    testWidgets('another account is open by the time of the save: nothing is '
        'written anywhere', (tester) async {
      final fs = FakeFirebaseFirestore();
      await addOne(
        tester,
        overrides: [controllersFirestoreProvider.overrideWithValue(fs)],
        answer: _answer({'mac': _mac}),
        duringProbe: (c) => c
            .read(installerAccessingCustomerProvider.notifier)
            .state = 'customer-d',
      );
      for (final uid in const [_customer, 'customer-d', _installer]) {
        expect((await controllerRecordsRef(fs, uid).get()).docs, isEmpty,
            reason: uid);
      }
      final shown = <String>[];
      for (var i = 0; i < 32; i++) {
        await tester.pump(const Duration(milliseconds: 250));
        _noteSnackBar(tester, shown);
      }
      expect(shown, [_staticIpReminder, _noSession]);
      await finish(tester);
    });

    testWidgets('the customer\'s account was closed by the time of the save: '
        'nothing lands in the installer\'s own account', (tester) async {
      final fs = FakeFirebaseFirestore();
      await addOne(
        tester,
        overrides: [controllersFirestoreProvider.overrideWithValue(fs)],
        answer: _answer({'mac': _mac}),
        duringProbe: (c) =>
            c.read(installerAccessingCustomerProvider.notifier).state = null,
      );
      for (final uid in const [_customer, _installer]) {
        expect((await controllerRecordsRef(fs, uid).get()).docs, isEmpty,
            reason: uid);
      }
      await finish(tester);
    });

    testWidgets('the screen it was started from is gone by the time the '
        'address is entered: nothing is saved', (tester) async {
      // The address sheet sits above the tabs; the System screen underneath
      // can be replaced while it is open. With that screen gone the controller
      // is never asked who it is and nothing can be shown, so nothing may be
      // saved to the customer either.
      final fs = FakeFirebaseFirestore();
      final probed = <String>[];
      final hostShown = ValueNotifier<bool>(true);
      addTearDown(hostShown.dispose);
      var done = false;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          authStateProvider
              .overrideWith((ref) => Stream<User?>.value(_User(_installer))),
          installerAccessingCustomerProvider.overrideWith((ref) => _customer),
          installerModeActiveProvider
              .overrideWith((ref) => _InstallerMode(ref, active: true)),
          controllersFirestoreProvider.overrideWithValue(fs),
          wledInfoProbeProvider.overrideWithValue((ip) async {
            probed.add(ip);
            return _answer({'mac': _mac});
          }),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: hostShown,
              builder: (context, shown, _) => !shown
                  ? const SizedBox.shrink()
                  : Builder(
                      builder: (context) => TextButton(
                        onPressed: () =>
                            addControllerByIpForCustomer(context, _customer)
                                .whenComplete(() => done = true),
                        child: const Text('open'),
                      ),
                    ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Continue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Enter Controller IP'), findsOneWidget);

      hostShown.value = false;
      await tester.pump();
      expect(find.text('open'), findsNothing);
      expect(find.text('Enter Controller IP'), findsOneWidget,
          reason: 'the sheet outlives the screen underneath');

      await tester.enterText(find.byType(TextField), _ip);
      await tester.tap(find.text('Connect'));
      for (var i = 0; i < 40 && !done; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(done, isTrue);

      expect(probed, isEmpty);
      for (final uid in const [_customer, _installer]) {
        expect((await controllerRecordsRef(fs, uid).get()).docs, isEmpty,
            reason: uid);
      }
      await finish(tester);
    });
  });

  group('New Install still runs the shared flow', () {
    final source = File(
            'lib/features/installer/screens/controller_setup_screen.dart')
        .readAsStringSync();

    test('the wizard calls it with its own session, store and message, and '
        'keeps its own bookkeeping — nothing more, nothing less', () {
      // The whole call, compared without regard to line breaks and indenting.
      // The wizard screen cannot be mounted in a test, so this is what holds
      // New Install to the call the cases above were run with: an argument
      // added, or a bookkeeping line dropped, fails here.
      String flat(String code) => code.replaceAll(RegExp(r'\s+'), ' ');
      const call = '''
  Future<void> _addControllerByIp() => runAddControllerByIp(
        context,
        firestore: FirebaseFirestore.instance,
        resolveTargetUid: () => FirebaseAuth.instance.currentUser?.uid,
        probe: ref.read(wledInfoProbeProvider),
        savedButUnreachable: newInstallSavedButUnreachable,
        onAdded: (docId, type, {required updatedExisting}) {
          _controllerTypes[docId] = type;
          ref.invalidate(controllersStreamProvider);
          _checkAllControllerStatus();
        },
      );
''';
      expect(flat(source), contains(flat(call)));
      // That is its only use of the flow, and the only caller of that method
      // is the wizard's own "Enter IP Address" choice.
      expect('runAddControllerByIp('.allMatches(source), hasLength(1));
      expect('_addControllerByIp('.allMatches(source), hasLength(2));
    });

    test('it keeps no private copy of the flow', () {
      for (final gone in const [
        '_pickControllerType',
        '_validateControllerType',
        '_macToDocId',
        'showIpEntrySheet',
      ]) {
        expect(source, isNot(contains(gone)), reason: gone);
      }
      // The Bluetooth / IP choice in front of it is the wizard's own.
      expect(source, contains('BLE Scan (New Device)'));
      expect(source, contains('Enter IP Address'));
    });
  });
}
