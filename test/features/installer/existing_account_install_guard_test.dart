// New Install must not overwrite a customer who is already set up.
//
// When the email typed into New Install already has an account, the wizard
// reuses that account and merges a freshly built profile over it. That profile
// is mostly constructor defaults, including `schedules: []`, so running New
// Install on an installed customer (to add a second controller, say) emptied
// their schedules and reset their settings.
//
// Two guards, both exported as top-level functions because the wizard itself
// cannot be mounted cheaply (Firebase in initState; same pattern as
// installer_setup_completion_test.dart):
//
//   1. decideExistingAccountInstall / readExistingAccountInstallDecision:
//      an account that already has an installation stops New Install before
//      anything is written for it.
//   2. filterInstallProfilePayload: on the one remaining legitimate path (an
//      account that exists but was never installed) the merge only writes what
//      the install owns plus what the account is missing, never `schedules`.
//
// Because the wizard cannot be mounted, the tests of those functions would
// stay green if the wizard stopped calling them. The last group therefore
// reads the wizard's source and pins that `_completeSetup` still calls both
// guards, in an order that protects the customer.

import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/installer/installer_setup_wizard.dart';
import 'package:nexgen_command/models/user_model.dart';
import 'package:nexgen_command/models/user_role.dart';
import 'package:nexgen_command/services/user_service.dart';

const _customer = 'customer-c';
const _email = 'pat@example.test';
const _newInstallation = 'installation-new';

final _signedUp = Timestamp.fromDate(DateTime.utc(2025, 3, 4, 12));
final _installNow = DateTime.utc(2026, 12, 7, 15);

/// Two schedules in the shape the app stores them on the profile.
List<Map<String, dynamic>> _twoSchedules() => [
      {
        'id': 'sched-1',
        'timeLabel': '7:00 PM',
        'offTimeLabel': '11:00 PM',
        'repeatDays': ['Mon', 'Tue', 'Wed'],
        'actionLabel': 'Warm White',
        'enabled': true,
      },
      {
        'id': 'sched-2',
        'timeLabel': 'Sunset',
        'repeatDays': ['Sat', 'Sun'],
        'actionLabel': 'Weekend Colors',
        'enabled': false,
      },
    ];

/// What the app writes when someone signs in before they are linked.
Map<String, dynamic> _signInSkeleton() => {
      'id': _customer,
      'email': _email,
      'display_name': 'Pat',
      'owner_id': _customer,
      'created_at': _signedUp,
      'updated_at': _signedUp,
      'installation_role': 'unlinked',
      'welcome_completed': false,
    };

/// A push-token stub: a document with no profile in it at all.
Map<String, dynamic> _stub() => {
      'fcmToken': 'tok-abc123',
      'fcmTokenUpdatedAt': _signedUp,
      'referralCode': 'ABC123',
    };

/// A customer created from the sales pipeline, waiting for their first
/// install: already marked `primary`, but with no installation yet.
Map<String, dynamic> _salesSeed() => {
      ..._signInSkeleton(),
      'installation_role': 'primary',
      'dealer_code': '77',
      'job_id': 'job-1',
    };

/// A customer whose lights are already set up and who has made the app theirs.
Map<String, dynamic> _installedCustomer() => {
      ..._signInSkeleton(),
      'installation_role': 'primary',
      'installation_id': 'abc',
      'primary_user_id': _customer,
      'dealer_code': '77',
      'welcome_completed': true,
      'schedules': _twoSchedules(),
    };

/// The profile payload exactly as the wizard builds it for a residential
/// install: the same constructor arguments, then the same sanitizer.
Map<String, dynamic> _wizardPayload() {
  final model = UserModel(
    id: _customer,
    email: _email,
    displayName: 'Pat Example',
    phoneNumber: '5555550100',
    address: '1 Example St\nSpringfield, MO 00000',
    latitude: 1.5,
    longitude: -2.5,
    timeZone: 'America/Chicago',
    ownerId: _customer,
    createdAt: _installNow,
    updatedAt: _installNow,
    installationId: _newInstallation,
    installationRole: InstallationRole.primary,
    primaryUserId: _customer,
    linkedAt: _installNow,
    dealerCode: '77',
    dealerName: 'Example Lighting',
    dealerPhone: '5555550101',
    dealerEmail: 'dealer@example.test',
    sportsTeams: const [],
    sportsTeamPriority: const [],
    favoriteHolidays: const [],
    vibeLevel: 0.5,
    changeToleranceLevel: 2,
    autonomyLevel: 1,
    profileType: 'residential',
    managerEmail: 'manager@example.test',
    welcomeCompleted: false,
  );
  return UserService.sanitizeForFirestore(model.toJson());
}

enum _ReadMode { passThrough, denied, offline, neverAnswers }

/// A fake Firestore whose `collection(..).doc(..).get(..)` can be made to
/// fail, and which records the source every read asked for. Seed and inspect
/// through [real], which is the plain fake underneath.
class _ReadProbeFirestore extends FakeFirebaseFirestore {
  _ReadProbeFirestore([this.mode = _ReadMode.passThrough]);

  final _ReadMode mode;
  final List<Source?> requestedSources = [];

  CollectionReference<Map<String, dynamic>> real(String path) =>
      super.collection(path);

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _ProbeCollection(this, super.collection(path));
}

// Firestore's reference types are sealed; a scoped test fake is the only way
// to make a single read fail or hang.
// ignore: subtype_of_sealed_class
class _ProbeCollection implements CollectionReference<Map<String, dynamic>> {
  _ProbeCollection(this._owner, this._inner);

  final _ReadProbeFirestore _owner;
  final CollectionReference<Map<String, dynamic>> _inner;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) =>
      _ProbeDocument(_owner, _inner.doc(path));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('The guard only reads one document by id');
}

// Sealed as well, same reason.
// ignore: subtype_of_sealed_class
class _ProbeDocument implements DocumentReference<Map<String, dynamic>> {
  _ProbeDocument(this._owner, this._inner);

  final _ReadProbeFirestore _owner;
  final DocumentReference<Map<String, dynamic>> _inner;

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([GetOptions? options]) {
    _owner.requestedSources.add(options?.source);
    switch (_owner.mode) {
      case _ReadMode.passThrough:
        return _inner.get(options);
      case _ReadMode.denied:
        return Future.error(FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
          message: 'Missing or insufficient permissions.',
        ));
      case _ReadMode.offline:
        return Future.error(FirebaseException(
          plugin: 'cloud_firestore',
          code: 'unavailable',
          message: 'Failed to get document from server.',
        ));
      case _ReadMode.neverAnswers:
        return Completer<DocumentSnapshot<Map<String, dynamic>>>().future;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('The guard must only read, never write');
}

const _wizardPath = 'lib/features/installer/installer_setup_wizard.dart';
const _completeSetupSignature = 'Future<void> _completeSetup() async {';

/// A pattern for [code] that allows any whitespace (or none) wherever it has
/// a space, so re-wrapping a line in the wizard does not trip the source pins.
RegExp _loosely(String code) =>
    RegExp(code.split(' ').map(RegExp.escape).join(r'\s*'));

/// What is wrong with how the wizard source [wizard] wires the two guards
/// into `_completeSetup`. Empty when the wiring is intact.
List<String> _installGuardWiringProblems(String wizard) {
  final start = wizard.indexOf(_completeSetupSignature);
  // The method ends at the first closing brace at class-member indent.
  final end = start < 0 ? -1 : wizard.indexOf('\n  }\n', start);
  if (end < 0) return ['_completeSetup was not found'];
  final body = wizard.substring(start, end);

  // The branch taken when the email already has an account: from the error
  // code test down to the catch that fails closed.
  final branchStart = body.indexOf("e.code == 'email-already-in-use'");
  final branchEnd = branchStart < 0
      ? -1
      : body.indexOf('} catch (queryError)', branchStart);
  if (branchEnd < 0) return ['the existing-email branch was not found'];
  final branch = body.substring(branchStart, branchEnd);

  final problems = <String>[];
  void need(bool ok, String problem) {
    if (!ok) problems.add(problem);
  }

  bool has(String text, String code) => text.contains(_loosely(code));

  // Reads: the dealer-scoped lookup exists, and nothing in the branch may be
  // answered from the local cache (a cached profile can predate the install).
  need(has(branch, ".where('dealer_code', isEqualTo: dealerCode)"),
      'the dealer-scoped lookup is missing');
  final cacheableRead = RegExp(r'\.get\((?!\s*const\s+GetOptions\(\s*'
      r'source:\s*Source\.server\s*,?\s*\)\s*\))');
  need(!cacheableRead.hasMatch(branch),
      'a read in the existing-email branch is not forced to the server');

  // Lookup hit: decide on the profile the lookup returned, and keep it.
  need(
      has(branch, 'existingProfile = existingQuery.docs.first.data();') &&
          has(branch, 'decideExistingAccountInstall(existingProfile)'),
      'the lookup-hit path does not decide on, and keep, the profile it found');

  // Lookup miss: after the claim, read the profile, decide, and keep it.
  final claim = branch.indexOf('_claimCustomerByEmail(');
  final read = branch.indexOf('readExistingAccountInstallDecision(');
  need(
      claim >= 0 &&
          read > claim &&
          has(branch, 'existingProfile = check.existing;'),
      'the claimed path does not read, decide on, and keep the profile');

  // The stop: after both decisions, releases the busy latch and returns.
  final stop = branch.indexOf(
      _loosely('if (guardOutcome != ExistingAccountInstallOutcome.allow) {'));
  if (stop < 0 || stop < read) {
    problems.add('the stop for a non-allow outcome is missing or too early');
  } else {
    final stopBlock = branch.substring(stop);
    need(
        has(stopBlock, 'setState(() => _isProcessing = false)') &&
            stopBlock.contains('return;'),
        'the stop does not release the busy latch and return');
    // Nothing is written for this install until the stop has been passed.
    final stopAt = branchStart + stop;
    for (final write in [
      '_migrateControllersWithRetry(',
      "collection('installations')",
      ".collection('users') .doc(userId) .set(",
    ]) {
      need(body.indexOf(_loosely(write)) > stopAt,
          'the first $write is not after the stop');
    }
  }
  need(!RegExp(r'\.(set|update|add|delete|commit)\(').hasMatch(branch),
      'the existing-email branch writes to the database');

  // The profile merge writes the filtered payload, and the unfiltered one has
  // no second route to the database.
  final filter = body.indexOf(_loosely('final userJson = '
      'filterInstallProfilePayload( '
      'payload: UserService.sanitizeForFirestore(userModel.toJson()), '
      'existing: existingProfile, );'));
  final merge = body.indexOf(_loosely(".collection('users') .doc(userId) "
      '.set( userJson, SetOptions(merge: true)'));
  need(filter >= 0 && merge > filter,
      'the profile merge does not write the filtered payload');
  need('userModel.toJson()'.allMatches(body).length == 1,
      'the unfiltered profile payload is used somewhere else');

  return problems;
}

void main() {
  group('decideExistingAccountInstall', () {
    test('a profile that could not be read stops as unverified', () {
      final d = decideExistingAccountInstall(null);
      expect(d.outcome, ExistingAccountInstallOutcome.stopUnverified);
      expect(d.message, kInstallUnableToVerifyCustomerMessage);
      expect(d.message, startsWith('Unable to verify customer account.'));
    });

    test('accounts that were never installed are allowed', () {
      final neverInstalled = <String, Map<String, dynamic>>{
        'empty document': {},
        'push-token stub': _stub(),
        'sign-in skeleton': _signInSkeleton(),
        'claimed skeleton': {..._signInSkeleton(), 'dealer_code': '77'},
        'blank installation id': {..._signInSkeleton(), 'installation_id': ''},
        'whitespace installation id': {
          ..._signInSkeleton(),
          'installation_id': '   ',
        },
        'null installation id': {..._signInSkeleton(), 'installation_id': null},
      };
      neverInstalled.forEach((name, doc) {
        final d = decideExistingAccountInstall(doc);
        expect(d.outcome, ExistingAccountInstallOutcome.allow, reason: name);
        expect(d.message, isNull, reason: name);
      });
    });

    test(
        'a sales-pipeline customer awaiting first install is allowed, even '
        'though they are already marked primary', () {
      // The false positive a role-based test would produce: this customer has
      // never had lights and New Install is exactly what they need.
      final d = decideExistingAccountInstall(_salesSeed());
      expect(d.outcome, ExistingAccountInstallOutcome.allow);
    });

    test('the role alone never stops an account with no installation', () {
      for (final role in ['primary', 'subUser', 'installer', 'admin']) {
        final d = decideExistingAccountInstall(
          {..._signInSkeleton(), 'installation_role': role},
        );
        expect(d.outcome, ExistingAccountInstallOutcome.allow, reason: role);
      }
      final d = decideExistingAccountInstall(
        {..._signInSkeleton(), 'user_role': 'admin'},
      );
      expect(d.outcome, ExistingAccountInstallOutcome.allow);
    });

    test('an installed customer stops, and is told where Add Controller is',
        () {
      final d = decideExistingAccountInstall(_installedCustomer());
      expect(d.outcome, ExistingAccountInstallOutcome.stopAlreadyInstalled);
      expect(d.message, kInstallStoppedAlreadyInstalledMessage);
      expect(d.message, contains('Existing Customer'));
      expect(d.message, contains('Add Controller'));
      expect(d.message, contains('schedules and settings were not changed'));
      expect(d.message, contains('fix the email'));
    });

    test('an installation id stops whatever the role says', () {
      for (final role in ['primary', 'unlinked', 'installer', 'admin', null]) {
        final d = decideExistingAccountInstall({
          ..._signInSkeleton(),
          'installation_id': 'abc',
          'installation_role': role,
        });
        expect(d.outcome, ExistingAccountInstallOutcome.stopAlreadyInstalled,
            reason: '$role');
      }
      final noRole = Map<String, dynamic>.from(_signInSkeleton())
        ..remove('installation_role')
        ..['installation_id'] = 'abc';
      expect(decideExistingAccountInstall(noRole).outcome,
          ExistingAccountInstallOutcome.stopAlreadyInstalled);
    });

    test("a family member on someone else's system gets their own message",
        () {
      final d = decideExistingAccountInstall({
        ..._signInSkeleton(),
        'installation_id': 'abc',
        'installation_role': 'subUser',
        'primary_user_id': 'customer-other',
      });
      expect(d.outcome, ExistingAccountInstallOutcome.stopSubUser);
      expect(d.message, kInstallStoppedSubUserMessage);
      expect(d.message, contains('family member'));
      expect(d.message, contains('Use a different email'));
    });

    test('an installation id of an unexpected type still stops', () {
      for (final Object odd in [123, 0, false, <String>[], <String, dynamic>{}]) {
        final d = decideExistingAccountInstall(
          {..._signInSkeleton(), 'installation_id': odd},
        );
        expect(d.outcome, ExistingAccountInstallOutcome.stopAlreadyInstalled,
            reason: '${odd.runtimeType} $odd');
      }
    });

    test('a fully populated demo-style profile stops', () {
      final demo = UserService.sanitizeForFirestore(UserModel(
        id: 'customer-demo',
        email: 'demo@example.test',
        displayName: 'Demo Home',
        ownerId: 'customer-demo',
        createdAt: _installNow,
        updatedAt: _installNow,
        installationId: 'installation-demo',
        installationRole: InstallationRole.primary,
        primaryUserId: 'customer-demo',
        linkedAt: _installNow,
        welcomeCompleted: true,
        autopilotEnabled: true,
      ).toJson());
      expect(decideExistingAccountInstall(demo).outcome,
          ExistingAccountInstallOutcome.stopAlreadyInstalled);
    });

    test('no message names the customer', () {
      final docs = [
        _installedCustomer(),
        {..._installedCustomer(), 'installation_role': 'subUser'},
      ];
      for (final doc in docs) {
        final message = decideExistingAccountInstall(doc).message!;
        expect(message, isNot(contains(_customer)));
        expect(message, isNot(contains(_email)));
        expect(message, isNot(contains('abc')));
      }
      expect(kInstallUnableToVerifyCustomerMessage, isNot(contains(_email)));
    });
  });

  group('readExistingAccountInstallDecision', () {
    test('an installed customer stops, and the read writes nothing', () async {
      final db = FakeFirebaseFirestore();
      await db.collection('users').doc(_customer).set(_installedCustomer());
      final before = db.dump();

      final check = await readExistingAccountInstallDecision(
        firestore: db,
        uid: _customer,
      );

      expect(check.outcome, ExistingAccountInstallOutcome.stopAlreadyInstalled);
      expect(check.message, kInstallStoppedAlreadyInstalledMessage);
      expect(check.existing?['schedules'], _twoSchedules());
      expect(db.dump(), before,
          reason: 'deciding to stop must leave the database byte-identical');
    });

    test('a never-installed account is allowed and its profile is returned',
        () async {
      final db = FakeFirebaseFirestore();
      await db.collection('users').doc(_customer).set(_salesSeed());
      final before = db.dump();

      final check = await readExistingAccountInstallDecision(
        firestore: db,
        uid: _customer,
      );

      expect(check.outcome, ExistingAccountInstallOutcome.allow);
      expect(check.message, isNull);
      expect(check.existing, _salesSeed());
      expect(db.dump(), before);
    });

    test('it reads one profile, from the server and never from the cache',
        () async {
      final db = _ReadProbeFirestore();
      await db.real('users').doc(_customer).set(_installedCustomer());

      final check = await readExistingAccountInstallDecision(
        firestore: db,
        uid: _customer,
      );

      expect(check.outcome, ExistingAccountInstallOutcome.stopAlreadyInstalled);
      expect(db.requestedSources, [Source.server]);
    });

    test('a missing document cannot be verified, and is not created',
        () async {
      final db = FakeFirebaseFirestore();
      await db.collection('users').doc('customer-other').set(_salesSeed());

      final check = await readExistingAccountInstallDecision(
        firestore: db,
        uid: _customer,
      );

      expect(check.outcome, ExistingAccountInstallOutcome.stopUnverified);
      expect(check.message, kInstallUnableToVerifyCustomerMessage);
      expect(check.existing, isNull);
      // Asserted on documents, not on dump(): merely addressing a path adds an
      // empty node to the fake's dump without creating a document.
      final users = await db.collection('users').get();
      expect(users.docs.map((d) => d.id), ['customer-other']);
      expect((await db.collection('users').doc(_customer).get()).exists,
          isFalse);
    });

    test('a denied read fails closed instead of throwing', () async {
      final db = _ReadProbeFirestore(_ReadMode.denied);
      await db.real('users').doc(_customer).set(_salesSeed());

      final check = await readExistingAccountInstallDecision(
        firestore: db,
        uid: _customer,
      );

      expect(check.outcome, ExistingAccountInstallOutcome.stopUnverified,
          reason: 'the account underneath is installable, but nobody could '
              'see that, so the install must not go ahead');
      expect(check.message, kInstallUnableToVerifyCustomerMessage);
      expect(check.existing, isNull);
    });

    test('an offline read fails closed', () async {
      final db = _ReadProbeFirestore(_ReadMode.offline);
      await db.real('users').doc(_customer).set(_salesSeed());

      final check = await readExistingAccountInstallDecision(
        firestore: db,
        uid: _customer,
      );

      expect(check.outcome, ExistingAccountInstallOutcome.stopUnverified);
    });

    test('a read that never answers fails closed after the timeout', () async {
      final db = _ReadProbeFirestore(_ReadMode.neverAnswers);
      await db.real('users').doc(_customer).set(_salesSeed());

      final check = await readExistingAccountInstallDecision(
        firestore: db,
        uid: _customer,
        timeout: const Duration(milliseconds: 20),
      );

      expect(check.outcome, ExistingAccountInstallOutcome.stopUnverified);
      expect(check.message, kInstallUnableToVerifyCustomerMessage);
    });
  });

  group('filterInstallProfilePayload', () {
    test('a brand-new account gets the whole payload, exactly as before', () {
      final payload = _wizardPayload();
      final expected = Map<String, dynamic>.from(payload);

      final out = filterInstallProfilePayload(payload: payload, existing: null);

      expect(out, expected);
      expect(out['schedules'], isEmpty,
          reason: 'a new account still starts with an empty schedule list');
      expect(out.containsKey('schedules'), isTrue);
    });

    test('schedules are never written to an existing account', () {
      final withSchedules = filterInstallProfilePayload(
        payload: _wizardPayload(),
        existing: {..._signInSkeleton(), 'schedules': _twoSchedules()},
      );
      expect(withSchedules.containsKey('schedules'), isFalse);

      // Not even when the account has none: the subcollection store may hold
      // them, and an empty array has nothing to add either way.
      final withoutSchedules = filterInstallProfilePayload(
        payload: _wizardPayload(),
        existing: _signInSkeleton(),
      );
      expect(withoutSchedules.containsKey('schedules'), isFalse);

      final emptyDoc = filterInstallProfilePayload(
        payload: _wizardPayload(),
        existing: const {},
      );
      expect(emptyDoc.containsKey('schedules'), isFalse);
    });

    test("the customer's own settings are left alone", () {
      final customerOwned = <String, dynamic>{
        'created_at': _signedUp,
        'user_role': 'admin',
        'welcome_completed': true,
        'feature_tour_completed': true,
        'analytics_enabled': false,
        'autopilot_enabled': true,
        'bridge_paired': true,
        'remote_access_enabled': true,
        'sports_teams': ['Example FC'],
        'sports_team_priority': ['Example FC'],
        'favorite_holidays': ['Halloween'],
        'time_format': '24h',
        'vibe_level': 0.9,
        'sunrise_off_enabled': true,
        'autopilot_conflict_policy': 'skip',
      };
      final payload = _wizardPayload();
      // Every one of these is something the unfiltered merge would overwrite.
      for (final key in customerOwned.keys) {
        expect(payload.containsKey(key), isTrue, reason: key);
        expect(payload[key], isNot(customerOwned[key]), reason: key);
      }

      final out = filterInstallProfilePayload(
        payload: payload,
        existing: {..._signInSkeleton(), ...customerOwned},
      );

      for (final key in customerOwned.keys) {
        expect(out.containsKey(key), isFalse,
            reason: '$key belongs to the customer and must not be written');
      }
    });

    test('what the install owns is written even when a value exists', () {
      final stale = <String, dynamic>{
        for (final key in kInstallOwnedProfileKeys) key: 'stale-$key',
      };
      final payload = _wizardPayload();

      final out = filterInstallProfilePayload(payload: payload, existing: stale);

      for (final key in kInstallOwnedProfileKeys) {
        expect(out[key], payload[key], reason: key);
        expect(out[key], isNot('stale-$key'), reason: key);
      }
      expect(out['installation_id'], _newInstallation);
      expect(out['installation_role'], 'primary');
    });

    test('a skeleton account still receives every default it lacks', () {
      final payload = _wizardPayload();
      final skeleton = _signInSkeleton();

      final out =
          filterInstallProfilePayload(payload: payload, existing: skeleton);

      // Everything the skeleton does not have arrives, except schedules.
      final absent = payload.keys
          .where((k) => !skeleton.containsKey(k) && k != 'schedules')
          .toSet();
      expect(absent, isNotEmpty);
      for (final key in absent) {
        expect(out[key], payload[key], reason: key);
      }
      expect(out['analytics_enabled'], isTrue);
      expect(out['preferred_effect_styles'], ['static', 'animated']);
      // What it does have is kept unless the install owns it.
      expect(out.containsKey('created_at'), isFalse);
      expect(out.containsKey('welcome_completed'), isFalse);
      expect(out['display_name'], 'Pat Example');
      expect(out['installation_role'], 'primary');
    });

    test('merged over a push-token stub, the result is a readable profile',
        () {
      final stub = _stub();
      final out =
          filterInstallProfilePayload(payload: _wizardPayload(), existing: stub);
      final merged = {...stub, ...out};

      final model = UserModel.fromJson(merged);
      expect(model.installationId, _newInstallation);
      expect(model.installationRole, InstallationRole.primary);
      expect(model.createdAt.isAtSameMomentAs(_installNow), isTrue);
      expect(merged['fcmToken'], 'tok-abc123');
      expect(merged.containsKey('schedules'), isFalse);
    });

    test('a stored null counts as missing and is filled in', () {
      final out = filterInstallProfilePayload(
        payload: _wizardPayload(),
        existing: {
          ..._signInSkeleton(),
          'created_at': null,
          'time_format': null,
        },
      );
      expect(out['created_at'], Timestamp.fromDate(_installNow));
      expect(out['time_format'], '12h');
    });

    test('neither input is modified', () {
      final payload = _wizardPayload();
      final payloadBefore = Map<String, dynamic>.from(payload);
      final existing = {..._signInSkeleton(), 'schedules': _twoSchedules()};
      final existingBefore = Map<String, dynamic>.from(existing);

      filterInstallProfilePayload(payload: payload, existing: existing);

      expect(payload, payloadBefore);
      expect(existing, existingBefore);
    });

    test(
        'round trip: linking a never-installed account keeps its schedules '
        'and gives it the installation', () async {
      final db = FakeFirebaseFirestore();
      final doc = db.collection('users').doc(_customer);
      await doc.set({
        ..._signInSkeleton(),
        'dealer_code': '77',
        'welcome_completed': true,
        'analytics_enabled': false,
        'schedules': _twoSchedules(),
      });

      final check = await readExistingAccountInstallDecision(
        firestore: db,
        uid: _customer,
      );
      expect(check.outcome, ExistingAccountInstallOutcome.allow);

      await doc.set(
        filterInstallProfilePayload(
          payload: _wizardPayload(),
          existing: check.existing,
        ),
        SetOptions(merge: true),
      );

      final after = (await doc.get()).data()!;
      expect(after['schedules'], _twoSchedules());
      expect(after['installation_id'], _newInstallation);
      expect(after['installation_role'], 'primary');
      expect(after['primary_user_id'], _customer);
      expect(after['display_name'], 'Pat Example');
      expect(after['created_at'], _signedUp);
      expect(after['welcome_completed'], isTrue);
      expect(after['analytics_enabled'], isFalse);
      // The profile the app will load is whole, schedules included.
      final model = UserModel.fromJson(after);
      expect(model.installationId, _newInstallation);
      expect(model.schedules.map((s) => s.id), ['sched-1', 'sched-2']);
    });

    test('the defect this replaces: the unfiltered merge empties the schedules',
        () async {
      // Pins why the filter exists. If this ever stops being true the filter
      // is no longer what protects the schedules and should be re-examined.
      final db = FakeFirebaseFirestore();
      final doc = db.collection('users').doc(_customer);
      await doc.set({..._signInSkeleton(), 'schedules': _twoSchedules()});

      await doc.set(_wizardPayload(), SetOptions(merge: true));

      expect((await doc.get()).data()!['schedules'], isEmpty);
    });
  });

  group('completeness of the install-owned key list', () {
    test('the list is exactly the keys the install decides', () {
      expect(kInstallOwnedProfileKeys, {
        'id',
        'owner_id',
        'email',
        'display_name',
        'updated_at',
        'phone_number',
        'address',
        'latitude',
        'longitude',
        'time_zone',
        'installation_id',
        'installation_role',
        'primary_user_id',
        'linked_at',
        'dealer_code',
        'dealer_name',
        'dealer_phone',
        'dealer_email',
        'profile_type',
        'manager_email',
      });
      expect(kInstallOwnedProfileKeys, isNot(contains('schedules')));
      expect(kInstallOwnedProfileKeys, isNot(contains('created_at')));
      expect(kInstallOwnedProfileKeys, isNot(contains('user_role')));
    });

    test('every install-owned key is a real key of the wizard payload', () {
      // A renamed model key would otherwise leave a dead name in the list and
      // silently demote that field to "only when missing".
      final payload = _wizardPayload();
      for (final key in kInstallOwnedProfileKeys) {
        expect(payload.containsKey(key), isTrue, reason: key);
      }
    });

    test(
        'every key of the wizard payload is either install-owned or written '
        'only when the account lacks it; schedules never passes', () {
      final payload = _wizardPayload();
      expect(payload.containsKey('schedules'), isTrue);

      // An account that already has a value for every key: only the
      // install-owned keys may get through.
      final full = <String, dynamic>{
        for (final key in payload.keys) key: 'existing-$key',
      };
      final overFull =
          filterInstallProfilePayload(payload: payload, existing: full);
      expect(overFull.keys.toSet(), kInstallOwnedProfileKeys);

      // An account with nothing: every key gets through except schedules.
      final overEmpty =
          filterInstallProfilePayload(payload: payload, existing: const {});
      expect(overEmpty.keys.toSet(), payload.keys.toSet()..remove('schedules'));

      // One key at a time: a customer-owned key is written only when absent.
      for (final key in payload.keys) {
        if (kInstallOwnedProfileKeys.contains(key)) continue;
        final present = filterInstallProfilePayload(
          payload: payload,
          existing: {key: 'existing-$key'},
        );
        expect(present.containsKey(key), isFalse,
            reason: '$key must not overwrite an existing value');
        final absent = filterInstallProfilePayload(
          payload: payload,
          existing: {'some_other_key': true},
        );
        expect(absent.containsKey(key), key != 'schedules',
            reason: '$key should be filled in only when missing');
      }
    });
  });

  group('the guards are wired into New Install', () {
    test(
        'an existing account is checked from the server and stopped before '
        'the controller move, the installation record and the profile merge; '
        'the merge writes the filtered payload', () {
      final wizard = File(_wizardPath).readAsStringSync();
      expect(_installGuardWiringProblems(wizard), isEmpty);
    });

    test('the wiring check notices each guard being taken out', () {
      // Proves the check above is not vacuous: each edit below undoes one
      // piece of the wiring in a copy of the real source (the kind of thing a
      // bad merge does) and must be reported.
      const beforeTheStop =
          'final ExistingAccountInstallOutcome guardOutcome;';
      const edits = <({String what, String from, String to})>[
        (
          what: 'the stop is gone',
          from: 'if (guardOutcome != ExistingAccountInstallOutcome.allow) {',
          to: 'if (false) {',
        ),
        (
          what: 'the lookup may be answered from the cache',
          from: '.get(const GetOptions(source: Source.server));',
          to: '.get();',
        ),
        (
          what: 'the lookup-hit profile is not kept for the merge',
          from: 'existingProfile = existingQuery.docs.first.data();',
          to: '',
        ),
        (
          what: 'the claimed profile is not kept for the merge',
          from: 'existingProfile = check.existing;',
          to: '',
        ),
        (
          what: 'the claimed account is not read',
          from: 'await readExistingAccountInstallDecision(',
          to: 'await somethingElse(',
        ),
        (
          what: 'the merge is unfiltered',
          from: 'existing: existingProfile, );',
          to: 'existing: null, );',
        ),
        (
          what: 'the controllers are moved before the stop',
          from: beforeTheStop,
          to: 'await _migrateControllersWithRetry(a, b, c); $beforeTheStop',
        ),
        (
          what: 'the profile is written before the stop',
          from: beforeTheStop,
          to: "await FirebaseFirestore.instance.collection('users')"
              '.doc(userId).set(const {}); $beforeTheStop',
        ),
      ];

      final wizard = File(_wizardPath).readAsStringSync();
      final start = wizard.indexOf(_completeSetupSignature);
      expect(start, isNonNegative);
      for (final edit in edits) {
        final edited =
            wizard.replaceFirst(_loosely(edit.from), edit.to, start);
        expect(edited != wizard, isTrue,
            reason: 'this self-check is out of date: "${edit.from}" is no '
                'longer in _completeSetup');
        expect(_installGuardWiringProblems(edited), isNotEmpty,
            reason: edit.what);
      }
    });
  });
}
