// Which controllers make up "the house" for a whole-house power or brightness
// command.
//
// Before this, the house was the installation's linked list as it stood on
// install day: a controller added afterwards was never in it, so the Home
// power circle skipped it. The house is now the union of the customer's
// controller records and the linked list, minus a controller the installer
// deliberately left out.

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/discovery/device_discovery.dart';
import 'package:nexgen_command/features/installer/installer_access_providers.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/site/site_models.dart';
import 'package:nexgen_command/features/site/site_providers.dart';
import 'package:nexgen_command/models/installation_model.dart';
import 'package:nexgen_command/shared/controller_targeting.dart';
import 'package:nexgen_command/shared/house_controllers.dart';

// Documentation addresses and plain record ids — no real device.
const _front = ControllerInfo(id: 'front', ip: '192.0.2.10', name: 'Front');
const _back = ControllerInfo(id: 'back', ip: '192.0.2.11', name: 'Back');
const _shed = ControllerInfo(id: 'shed', ip: '192.0.2.12', name: 'Shed');
const _noAddress = ControllerInfo(id: 'pending', ip: '');

const _uid = 'customer-c';

InstallationHouseFacts _facts({
  String uid = _uid,
  Set<String> linked = const {},
  Set<String> installed = const {},
}) =>
    InstallationHouseFacts(
        uid: uid, linkedIds: linked, installedIds: installed);

Future<ProviderContainer> _container({
  required List<ControllerInfo> controllers,
  String? selectedIp,
  Set<String> linked = const {},
  SiteMode mode = SiteMode.residential,
  InstallationHouseFacts? facts,
  bool? fanOut,
}) async {
  final c = ProviderContainer(overrides: [
    controllersStreamProvider.overrideWith((ref) => Stream.value(controllers)),
    effectiveUserUidProvider.overrideWith((ref) => _uid),
    if (fanOut != null) wholeHouseFanOutProvider.overrideWithValue(fanOut),
  ]);
  addTearDown(c.dispose);
  c.read(selectedDeviceIpProvider.notifier).state = selectedIp;
  c.read(siteModeProvider.notifier).state = mode;
  c.read(linkedControllersProvider.notifier).setAll(linked);
  c.read(installationHouseFactsProvider.notifier).state = facts;
  await c.read(controllersStreamProvider.future);
  return c;
}

/// Everything a target carries, so two lists can be compared field by field
/// (`ControllerTarget ==` leaves the name out).
List<String> _describe(List<ControllerTarget> targets) => [
      for (final t in targets) '${t.controllerId}|${t.ip}|${t.name}',
    ];

List<String?> _ids(List<ControllerTarget> targets) =>
    [for (final t in targets) t.controllerId];

void main() {
  test('the whole-house switch ships ON and keeps install-time exclusions', () {
    expect(kWholeHouseFanOut, isTrue);
    expect(kHouseKeepsInstallTimeExclusions, isTrue);
    final c = ProviderContainer();
    addTearDown(c.dispose);
    expect(c.read(wholeHouseFanOutProvider), kWholeHouseFanOut);
  });

  group('houseMemberIds — the membership rule', () {
    test(
        'a controller that exists ONLY as a record (added after the install) '
        'and one that exists ONLY in the linked list are both in, once each',
        () {
      final members = houseMemberIds(
        // 'shed' was added after the install: not linked, not installed.
        recordIds: const ['front', 'shed'],
        // 'gone' is linked but its record no longer exists.
        facts: _facts(
          linked: const {'front', 'gone'},
          installed: const {'front', 'gone'},
        ),
      );
      expect(members, ['front', 'shed', 'gone']);
      expect(members.toSet(), hasLength(members.length),
          reason: 'no duplicates');
    });

    test('a linked record is in exactly once', () {
      final members = houseMemberIds(
        recordIds: const ['front', 'back'],
        facts: _facts(
          linked: const {'back', 'front'},
          installed: const {'front', 'back'},
        ),
      );
      expect(members, ['front', 'back']);
    });

    test('a record listed twice is still in once', () {
      expect(
        houseMemberIds(recordIds: const ['front', 'front'], facts: null),
        ['front'],
      );
    });

    test(
        'a controller that was on the install but was left out of the linked '
        'list stays out', () {
      final facts = _facts(
        linked: const {'front'},
        installed: const {'front', 'back'},
      );
      expect(
        houseMemberIds(recordIds: const ['front', 'back'], facts: facts),
        ['front'],
      );
      // The plain-union setting takes every record.
      expect(
        houseMemberIds(
          recordIds: const ['front', 'back'],
          facts: facts,
          keepInstallTimeExclusions: false,
        ),
        ['front', 'back'],
      );
    });

    test('no installation facts → every record', () {
      expect(
        houseMemberIds(recordIds: const ['front', 'back'], facts: null),
        ['front', 'back'],
      );
    });

    test('an empty linked list → every record, installed or not', () {
      expect(
        houseMemberIds(
          recordIds: const ['front', 'back'],
          facts: _facts(installed: const {'front', 'back'}),
        ),
        ['front', 'back'],
      );
    });

    test('the order is stable: records as given, then linked-only ids', () {
      final facts = _facts(
        linked: const {'zeta', 'back', 'alpha'},
        installed: const {'back'},
      );
      final first = houseMemberIds(
          recordIds: const ['shed', 'back', 'front'], facts: facts);
      expect(first, ['shed', 'back', 'front', 'zeta', 'alpha']);
      expect(
        houseMemberIds(
            recordIds: const ['shed', 'back', 'front'], facts: facts),
        first,
      );
    });
  });

  group('InstallationHouseFacts.fromInstallation', () {
    Installation installation(Map<String, dynamic> json) =>
        Installation.fromJson(<String, dynamic>{'id': 'install-1', ...json});

    test('a residential installation publishes its linked and installed ids',
        () {
      final facts = InstallationHouseFacts.fromInstallation(
        uid: _uid,
        installation: installation(<String, dynamic>{
          'site_mode': 'residential',
          'controller_serials': ['front', 'back'],
          'system_config': {
            'linkedControllerIds': ['front'],
          },
        }),
      );
      expect(
        facts,
        _facts(linked: const {'front'}, installed: const {'front', 'back'}),
      );
      expect(facts!.uid, _uid);
    });

    test('no linked list on the installation → empty, not missing', () {
      final facts = InstallationHouseFacts.fromInstallation(
        uid: _uid,
        installation: installation(<String, dynamic>{
          'site_mode': 'residential',
          'controller_serials': ['front'],
        }),
      );
      expect(facts, _facts(installed: const {'front'}));
      expect(facts!.linkedIds, isEmpty);
    });

    test('a commercial installation publishes nothing', () {
      expect(
        InstallationHouseFacts.fromInstallation(
          uid: _uid,
          installation: installation(<String, dynamic>{
            'site_mode': 'commercial',
            'controller_serials': ['front', 'back'],
          }),
        ),
        isNull,
      );
    });

    test('facts compare by value, so an unchanged reload is not a change', () {
      const both = {'front', 'back'};
      final a = _facts(linked: both, installed: const {'back'});
      final b = _facts(
        linked: const {'back', 'front'},
        installed: const {'back'},
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
        a ==
            _facts(
              uid: 'installer-i',
              linked: both,
              installed: const {'back'},
            ),
        isFalse,
      );
      expect(
        a == _facts(linked: const {'front'}, installed: const {'back'}),
        isFalse,
      );
      expect(a == _facts(linked: both), isFalse);
    });
  });

  group('publishInstallationHouseFacts — what the sign-in load publishes', () {
    Installation installation(Map<String, dynamic> json) =>
        Installation.fromJson(<String, dynamic>{'id': 'install-1', ...json});

    final residential = installation(<String, dynamic>{
      'site_mode': 'residential',
      'controller_serials': ['front', 'back'],
      'system_config': {
        'linkedControllerIds': ['front'],
      },
    });

    test(
        'a residential installation is published under the account it was '
        'loaded for, and the left-out controller then stays out', () async {
      final c = await _container(controllers: const [_front, _back, _shed]);
      expect(c.read(installationHouseFactsProvider), isNull);

      publishInstallationHouseFacts(c.read,
          uid: _uid, installation: residential);

      expect(
        c.read(installationHouseFactsProvider),
        _facts(linked: const {'front'}, installed: const {'front', 'back'}),
      );
      // 'back' was on the install and left unlinked; 'shed' came later.
      expect(_ids(c.read(houseControllerTargetsProvider)), ['front', 'shed']);
    });

    test('a commercial installation publishes nothing', () async {
      final c = await _container(controllers: const [_front, _back]);

      publishInstallationHouseFacts(
        c.read,
        uid: _uid,
        installation: installation(<String, dynamic>{
          'site_mode': 'commercial',
          'controller_serials': ['front', 'back'],
          'system_config': {
            'linkedControllerIds': ['front'],
          },
        }),
      );

      expect(c.read(installationHouseFactsProvider), isNull);
    });

    test('no account → nothing is published', () async {
      final c = await _container(controllers: const [_front, _back]);

      publishInstallationHouseFacts(c.read,
          uid: null, installation: residential);
      publishInstallationHouseFacts(c.read, uid: '', installation: residential);

      expect(c.read(installationHouseFactsProvider), isNull);
    });

    test('an unchanged reload writes nothing; a changed one replaces the facts',
        () async {
      final c = await _container(controllers: const [_front, _back]);
      var changes = 0;
      c.listen(installationHouseFactsProvider, (_, __) => changes++);

      publishInstallationHouseFacts(c.read,
          uid: _uid, installation: residential);
      publishInstallationHouseFacts(c.read,
          uid: _uid, installation: residential);
      expect(changes, 1);

      publishInstallationHouseFacts(
        c.read,
        uid: _uid,
        installation: installation(<String, dynamic>{
          'site_mode': 'residential',
          'controller_serials': ['front', 'back'],
          'system_config': {
            'linkedControllerIds': ['front', 'back'],
          },
        }),
      );
      expect(changes, 2);
      expect(c.read(installationHouseFactsProvider)!.linkedIds,
          {'front', 'back'});
    });

    test(
        'the sign-in load publishes after it has read the installation, keyed '
        'on the signed-in account and not on an id stored in the profile', () {
      // Source guard. The loader reads the installation straight from the
      // store, so it cannot run here; this keeps its one call from quietly
      // going away or going back to the profile document's own `id` field.
      final source = File('lib/features/site/user_profile_providers.dart')
          .readAsStringSync();
      final loader = source.substring(
          source.indexOf('final installationConfigLoaderProvider'));
      final read = loader.indexOf('Installation.fromFirestore(doc)');
      final publish = loader.indexOf('publishInstallationHouseFacts(');
      expect(read, isNonNegative);
      expect(publish, greaterThan(read),
          reason: 'published only after the installation has been read');
      expect(loader.contains('uid: accountUid,'), isTrue);
      expect(loader.contains('watch(authStateProvider)'), isTrue);
      expect(loader.contains('profile?.id'), isFalse);
      expect(loader.contains('profile.id'), isFalse);
    });
  });

  group('houseControllerTargetsProvider', () {
    test('a controller added after the install is a target', () async {
      final c = await _container(
        controllers: const [_front, _back, _shed],
        linked: const {'front', 'back'},
        facts: _facts(
          linked: const {'front', 'back'},
          installed: const {'front', 'back'},
        ),
      );
      expect(_ids(c.read(houseControllerTargetsProvider)),
          ['front', 'back', 'shed']);
      // Build 135 stopped at the linked list.
      expect(_ids(c.read(linkedControllerTargetsProvider)), ['front', 'back']);
    });

    test('a target carries the record id, the address and the name', () async {
      final c = await _container(controllers: const [_front, _back]);
      expect(_describe(c.read(houseControllerTargetsProvider)), [
        'front|192.0.2.10|Front',
        'back|192.0.2.11|Back',
      ]);
    });

    test('an install-time controller left unlinked is not a target', () async {
      final c = await _container(
        controllers: const [_front, _back, _shed],
        facts: _facts(
          linked: const {'front'},
          installed: const {'front', 'back'},
        ),
      );
      expect(_ids(c.read(houseControllerTargetsProvider)), ['front', 'shed']);
    });

    test('a linked id with no record is not a target and breaks nothing',
        () async {
      final c = await _container(
        controllers: const [_front, _back],
        facts: _facts(
          linked: const {'front', 'gone'},
          installed: const {'front', 'gone'},
        ),
      );
      expect(_ids(c.read(houseControllerTargetsProvider)), ['front', 'back']);
    });

    test('no facts → every record with an address', () async {
      final c = await _container(
        controllers: const [_front, _back, _noAddress],
      );
      expect(_ids(c.read(houseControllerTargetsProvider)), ['front', 'back']);
    });

    test("facts for ANOTHER account say nothing about these records → all",
        () async {
      final c = await _container(
        controllers: const [_front, _back],
        facts: _facts(
          uid: 'installer-i',
          linked: const {'front'},
          installed: const {'front', 'back'},
        ),
      );
      expect(_ids(c.read(houseControllerTargetsProvider)), ['front', 'back']);
    });

    test('an empty linked list → all', () async {
      final c = await _container(
        controllers: const [_front, _back],
        facts: _facts(installed: const {'front', 'back'}),
      );
      expect(_ids(c.read(houseControllerTargetsProvider)), ['front', 'back']);
    });

    test(
        'every record excluded (only a stale id is linked) → falls back to '
        'every record, as build 135 did', () async {
      final c = await _container(
        controllers: const [_front, _back],
        facts: _facts(
          linked: const {'gone'},
          installed: const {'front', 'back', 'gone'},
        ),
      );
      expect(_ids(c.read(houseControllerTargetsProvider)), ['front', 'back']);
    });

    test('the only member has no address → falls back to every record',
        () async {
      final c = await _container(
        controllers: const [_noAddress, _back],
        facts: _facts(
          linked: const {'pending'},
          installed: const {'pending', 'back'},
        ),
      );
      expect(_ids(c.read(houseControllerTargetsProvider)), ['back']);
    });

    test('a record with no address is never a target', () async {
      final c = await _container(
        controllers: const [_front, _noAddress],
        facts: _facts(linked: const {'front', 'pending'}),
      );
      expect(_ids(c.read(houseControllerTargetsProvider)), ['front']);
    });

    test('no records → the selected device alone, with no record id',
        () async {
      final c = await _container(
        controllers: const [],
        selectedIp: '192.0.2.50',
        facts: _facts(linked: const {'front'}),
      );
      final targets = c.read(houseControllerTargetsProvider);
      expect(_describe(targets), ['null|192.0.2.50|null']);
      expect(_describe(targets),
          _describe(c.read(linkedControllerTargetsProvider)));
    });

    test('no records and nothing selected → no targets', () async {
      final c = await _container(controllers: const []);
      expect(c.read(houseControllerTargetsProvider), isEmpty);
    });

    test('commercial mode is the linked set, unchanged', () async {
      final c = await _container(
        controllers: const [_front, _back, _shed],
        mode: SiteMode.commercial,
        linked: const {'front'},
        facts: _facts(
          linked: const {'front'},
          installed: const {'front', 'back', 'shed'},
        ),
      );
      expect(_describe(c.read(houseControllerTargetsProvider)),
          _describe(c.read(linkedControllerTargetsProvider)));
      expect(_ids(c.read(houseControllerTargetsProvider)),
          ['front', 'back', 'shed']);
    });

    test('target order follows the records and does not move between reads',
        () async {
      final c = await _container(
        controllers: const [_shed, _front, _back],
        facts: _facts(
          linked: const {'back', 'front'},
          installed: const {'front', 'back'},
        ),
      );
      final first = _ids(c.read(houseControllerTargetsProvider));
      expect(first, ['shed', 'front', 'back']);
      c.invalidate(houseControllerTargetsProvider);
      expect(_ids(c.read(houseControllerTargetsProvider)), first);
    });

    test('new facts take effect without a restart', () async {
      final c = await _container(controllers: const [_front, _back]);
      expect(_ids(c.read(houseControllerTargetsProvider)), ['front', 'back']);
      c.read(installationHouseFactsProvider.notifier).state = _facts(
        linked: const {'front'},
        installed: const {'front', 'back'},
      );
      expect(_ids(c.read(houseControllerTargetsProvider)), ['front']);
    });

    test(
        'switch OFF: identical to linkedControllerTargetsProvider for every '
        'combination of records, linked set, site mode, facts and selection',
        () async {
      const recordSets = <List<ControllerInfo>>[
        [],
        [_front],
        [_noAddress],
        [_front, _back],
        [_front, _back, _shed, _noAddress],
      ];
      const linkedSets = <Set<String>>[
        {},
        {'front'},
        {'back', 'shed'},
        {'gone'},
        {'pending'},
      ];
      final factsOptions = <InstallationHouseFacts?>[
        null,
        _facts(linked: const {'front'}, installed: const {'front', 'back'}),
        _facts(linked: const {'gone'}, installed: const {'front', 'back'}),
      ];
      var compared = 0;
      for (final records in recordSets) {
        for (final linked in linkedSets) {
          for (final mode in SiteMode.values) {
            for (final facts in factsOptions) {
              for (final selected in const <String?>[null, '192.0.2.10']) {
                final c = await _container(
                  controllers: records,
                  linked: linked,
                  mode: mode,
                  facts: facts,
                  selectedIp: selected,
                  fanOut: false,
                );
                final reason = 'records=${[for (final r in records) r.id]} '
                    'linked=$linked mode=${mode.name} '
                    'facts=${facts?.linkedIds} selected=$selected';
                expect(
                  _describe(c.read(houseControllerTargetsProvider)),
                  _describe(c.read(linkedControllerTargetsProvider)),
                  reason: reason,
                );
                expect(
                  identical(c.read(houseControllerTargetsProvider),
                      c.read(linkedControllerTargetsProvider)),
                  isTrue,
                  reason: 'the very same list, not a copy — $reason',
                );
                c.dispose();
                compared++;
              }
            }
          }
        }
      }
      expect(compared, 5 * 5 * SiteMode.values.length * 3 * 2);
    });
  });
}
