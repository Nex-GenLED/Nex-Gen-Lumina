// "Add Controller" on the System screens.
//
// A customer's tap goes straight to the Wi-Fi search, exactly as before. An
// installer who has a customer's account open (Installer → Existing Customer)
// is asked how to add it: search the Wi-Fi, or type the controller's IP
// address — two equal options. Typing the address runs the installer's shared
// add-by-IP flow and saves under the CUSTOMER, never the installer.

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:nexgen_command/app_providers.dart';
import 'package:nexgen_command/app_router.dart';
import 'package:nexgen_command/features/installer/installer_access_providers.dart';
import 'package:nexgen_command/features/installer/installer_providers.dart';
import 'package:nexgen_command/features/site/add_controller_entry.dart';
import 'package:nexgen_command/features/site/controller_record_writer.dart';
import 'package:nexgen_command/features/site/controller_selection.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/site/manage_controllers_page.dart';
import 'package:nexgen_command/features/site/site_models.dart';
import 'package:nexgen_command/features/site/system_management_screen.dart';
import 'package:nexgen_command/features/wled/wled_models.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/wled/wled_service.dart';

import '../../helpers/home_dashboard_harness.dart' show SeededWledNotifier;
import '../../helpers/text_scale_harness.dart';

// Synthetic ids and documentation addresses only.
const _installer = 'installer-i';
const _customer = 'customer-c';
const _front = ControllerInfo(id: 'front', ip: '192.0.2.10', name: 'Front');

const _findWifi = ValueKey('add-controller-find-wifi');
const _enterIp = ValueKey('add-controller-enter-ip');

class _User extends Fake implements User {
  _User(this.uid);
  @override
  final String uid;
  @override
  String? get email => null;
  @override
  bool get isAnonymous => false;
}

class _MemoryStore implements ControllerSelectionStore {
  String? saved;
  @override
  Future<String?> readSelected(String uid) async => saved;
  @override
  Future<void> writeSelected(String uid, String? id) async => saved = id;
  @override
  Future<Map<String, DateTime>> readConnected(String uid) async => {};
  @override
  Future<void> writeConnected(String uid, Map<String, DateTime> s) async {}
}

/// An open installer session without a PIN round trip or the real idle
/// timers; counts the activity it is told about.
class _InstallerMode extends InstallerModeNotifier {
  _InstallerMode(super.ref) {
    state = true;
  }

  int activity = 0;

  @override
  void recordActivity() => activity++;
}

/// The app shell arms auto-selection, as MainScaffold does.
class _Shell extends ConsumerWidget {
  const _Shell(this.child);
  final Widget child;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(autoConnectControllerProvider);
    return child;
  }
}

class _Harness {
  /// Customer uids the by-IP launcher was started for.
  final List<String> launched = [];
  late final ProviderContainer container;
  _InstallerMode? installerMode;
}

/// Mounts [page] the way the app does: under a router, so "Add Controller"
/// can navigate. [impersonating] is the customer an installer has open (null
/// = an ordinary customer session). [firestore] switches the controller list
/// to the real reader over that store; otherwise it is [records].
Future<_Harness> _pump(
  WidgetTester tester,
  Widget page, {
  List<ControllerInfo> records = const [_front],
  String? impersonating,
  FakeFirebaseFirestore? firestore,
  bool realLauncher = false,
  List<Override> extra = const [],
}) async {
  final h = _Harness();
  final router = GoRouter(initialLocation: '/screen', routes: [
    GoRoute(path: '/screen', builder: (_, __) => _Shell(page)),
    GoRoute(
      path: AppRoutes.wifiConnect,
      builder: (_, __) =>
          const Scaffold(body: Center(child: Text('PAGE:wifi-connect'))),
    ),
  ]);
  h.container = ProviderContainer(overrides: [
    authStateProvider.overrideWith((ref) => Stream<User?>.value(
        _User(impersonating == null ? _customer : _installer))),
    if (impersonating != null) ...[
      installerAccessingCustomerProvider.overrideWith((ref) => impersonating),
      installerModeActiveProvider
          .overrideWith((ref) => h.installerMode = _InstallerMode(ref)),
    ],
    if (firestore == null)
      // Per account, as the real stream is.
      controllersStreamProvider.overrideWith((ref) {
        ref.watch(effectiveUserUidProvider);
        return Stream.value(records);
      }),
    controllersFirestoreProvider
        .overrideWithValue(firestore ?? FakeFirebaseFirestore()),
    controllerSelectionStoreProvider.overrideWithValue(_MemoryStore()),
    controllerReachabilityProbeProvider
        .overrideWithValue((ip) async => ip == _front.ip),
    wledStateProvider
        .overrideWith(() => SeededWledNotifier(WledStateModel.initial())),
    if (!realLauncher)
      addControllerByIpLauncherProvider.overrideWithValue(
          (context, customerUid) async => h.launched.add(customerUid)),
    ...extra,
  ]);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: h.container,
    child: MaterialApp.router(routerConfig: router),
  ));
  await _settle(tester);
  return h;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Unmounts inside the test body so nothing is left ticking when it ends.
Future<void> _finish(WidgetTester tester, _Harness h) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
  h.container.dispose();
  await tester.pump(const Duration(seconds: 20));
}

/// One "Add Controller" control: the screen it is on, the records that make
/// it appear, and how to find it.
class _Control {
  const _Control(this.label, this.page, this.records, this.finder);
  final String label;
  final Widget page;
  final List<ControllerInfo> records;
  final Finder Function() finder;
}

final _controls = <_Control>[
  _Control(
    'System Management → Controllers, header button',
    const SystemManagementScreen(),
    const [_front],
    () => find.text('Add Controller'),
  ),
  _Control(
    'System Management → Controllers, empty state',
    const SystemManagementScreen(),
    const [],
    () => find.text('Add Your First Controller'),
  ),
  _Control(
    'Controllers page, floating button',
    const ManageControllersPage(),
    const [_front],
    () => find.descendant(
      of: find.byType(FloatingActionButton),
      matching: find.text('Add Controller'),
    ),
  ),
  _Control(
    'Controllers page, empty state',
    const ManageControllersPage(),
    const [],
    () => find.descendant(
      of: find
          .ancestor(
            of: find.text('No controllers yet'),
            matching: find.byType(Column),
          )
          .first,
      matching: find.text('Add Controller'),
    ),
  ),
];

void main() {
  group('a customer: straight to the Wi-Fi search, as before', () {
    for (final control in _controls) {
      testWidgets(control.label, (tester) async {
        final h = await _pump(tester, control.page, records: control.records);
        expect(control.finder(), findsOneWidget);

        await tester.tap(control.finder());
        await _settle(tester);

        expect(find.text('PAGE:wifi-connect'), findsOneWidget);
        expect(find.byType(AddControllerChooserSheet), findsNothing);
        expect(h.launched, isEmpty);
        await _finish(tester, h);
      });
    }

    testWidgets('an empty "customer open" value is not an installer session',
        (tester) async {
      // The same test the data providers apply: with an empty value saves go
      // to the signed-in account, so the installer's choice must not appear.
      final h = await _pump(
        tester,
        const SystemManagementScreen(),
        extra: [installerAccessingCustomerProvider.overrideWith((ref) => '')],
      );
      await tester.tap(find.text('Add Controller'));
      await _settle(tester);

      expect(find.text('PAGE:wifi-connect'), findsOneWidget);
      expect(find.byType(AddControllerChooserSheet), findsNothing);
      expect(h.launched, isEmpty);
      await _finish(tester, h);
    });
  });

  group('an installer with a customer\'s account open', () {
    for (final control in _controls) {
      testWidgets('${control.label}: asks how, with both options',
          (tester) async {
        final h = await _pump(tester, control.page,
            records: control.records, impersonating: _customer);
        expect(control.finder(), findsOneWidget);

        await tester.tap(control.finder());
        await _settle(tester);

        expect(find.byType(AddControllerChooserSheet), findsOneWidget);
        expect(find.byKey(_findWifi), findsOneWidget);
        expect(find.byKey(_enterIp), findsOneWidget);
        expect(find.text('Find on Wi-Fi'), findsOneWidget);
        expect(find.text('Enter IP address'), findsOneWidget);
        // Nothing has happened yet.
        expect(find.text('PAGE:wifi-connect'), findsNothing);
        expect(h.launched, isEmpty);
        expect(h.installerMode!.activity, 1,
            reason: 'opening the choice counts as installer activity');
        await _finish(tester, h);
      });
    }

    testWidgets('"Find on Wi-Fi" goes to the Wi-Fi search', (tester) async {
      final h = await _pump(tester, const SystemManagementScreen(),
          impersonating: _customer);
      await tester.tap(find.text('Add Controller'));
      await _settle(tester);

      await tester.tap(find.byKey(_findWifi));
      await _settle(tester);

      expect(find.byType(AddControllerChooserSheet), findsNothing);
      expect(find.text('PAGE:wifi-connect'), findsOneWidget);
      expect(h.launched, isEmpty);
      await _finish(tester, h);
    });

    testWidgets('"Enter IP address" starts add-by-IP for the CUSTOMER, and '
        'does not leave the screen', (tester) async {
      final h = await _pump(tester, const ManageControllersPage(),
          impersonating: _customer);
      await tester.tap(find.text('Add Controller'));
      await _settle(tester);

      await tester.tap(find.byKey(_enterIp));
      await _settle(tester);

      expect(h.launched, [_customer],
          reason: 'the customer, not the signed-in installer');
      expect(find.byType(AddControllerChooserSheet), findsNothing);
      expect(find.text('PAGE:wifi-connect'), findsNothing);
      expect(find.byType(ManageControllersPage), findsOneWidget);
      await _finish(tester, h);
    });

    testWidgets('dismissing the choice does nothing', (tester) async {
      final h = await _pump(tester, const SystemManagementScreen(),
          impersonating: _customer);
      await tester.tap(find.text('Add Controller'));
      await _settle(tester);
      expect(find.byType(AddControllerChooserSheet), findsOneWidget);

      await tester.tapAt(const Offset(20, 20));
      await _settle(tester);

      expect(find.byType(AddControllerChooserSheet), findsNothing);
      expect(find.text('PAGE:wifi-connect'), findsNothing);
      expect(h.launched, isEmpty);
      await _finish(tester, h);
    });

    testWidgets('"Enter IP address" for real: the installer\'s IP sheet, and '
        'the record lands under the customer', (tester) async {
      final fs = FakeFirebaseFirestore();
      await controllerRecordsRef(fs, _customer).doc(_front.id).set({
        'ip': _front.ip,
        'name': _front.name,
        'createdAt': Timestamp.now(),
      });
      final probed = <String>[];
      final h = await _pump(
        tester,
        const SystemManagementScreen(),
        impersonating: _customer,
        firestore: fs,
        realLauncher: true,
        extra: [
          wledInfoProbeProvider.overrideWithValue((ip) async {
            probed.add(ip);
            return const WledInfoResponse(
              maxseg: 16,
              arch: 'esp32',
              ver: '0.15.1',
              raw: {'mac': 'aabbccddee02'},
            );
          }),
        ],
      );
      expect(find.text('Front'), findsWidgets);
      expect(h.container.read(selectedControllerIdProvider), 'front');

      await tester.tap(find.text('Add Controller'));
      await _settle(tester);
      await tester.tap(find.byKey(_enterIp));
      await _settle(tester);

      // The shared flow, in New Install's order: hardware first ...
      expect(find.text('Select controller hardware'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await _settle(tester);
      // ... then the installer's IP sheet.
      expect(find.text('Enter Controller IP'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '192.0.2.50');
      await tester.tap(find.text('Connect'));
      await _settle(tester);
      await _settle(tester);
      expect(tester.takeException(), isNull);

      expect(probed, ['192.0.2.50'], reason: 'exactly one request');
      final customer = await controllerRecordsRef(fs, _customer).get();
      expect(customer.docs.map((d) => d.id).toSet(),
          {'front', 'aa_bb_cc_dd_ee_02'});
      final added =
          customer.docs.firstWhere((d) => d.id == 'aa_bb_cc_dd_ee_02').data();
      expect(added['ip'], '192.0.2.50');
      expect(added['mac'], 'aabbccddee02');
      final installer = await controllerRecordsRef(fs, _installer).get();
      expect(installer.docs, isEmpty,
          reason: 'nothing under the installer\'s own account');

      // Still on the same screen, with the new controller listed, and the
      // installer still on the controller they had selected.
      expect(find.text('PAGE:wifi-connect'), findsNothing);
      expect(find.byType(SystemManagementScreen), findsOneWidget);
      expect(
          h.container
              .read(controllersStreamProvider)
              .valueOrNull
              ?.map((c) => c.id)
              .toSet(),
          {'front', 'aa_bb_cc_dd_ee_02'});
      expect(find.text('Controller (192.0.2.50)'), findsOneWidget);
      expect(h.container.read(selectedControllerIdProvider), 'front');
      await _finish(tester, h);
    });

    // "Delete the bad record, add it again by IP" is a natural repair, and the
    // controller comes back under the SAME record id (its MAC). A record
    // deleted from this phone is skipped by the controller selection for the
    // rest of the session, so the one just added must stop being skipped.
    const backId = 'aa_bb_cc_dd_ee_02';
    const backIp = '192.0.2.11';

    Future<_Harness> pumpWithBack(
      WidgetTester tester,
      FakeFirebaseFirestore fs,
    ) async {
      await controllerRecordsRef(fs, _customer).doc(backId).set({
        'ip': backIp,
        'name': 'Back',
        'mac': 'aabbccddee02',
        'createdAt': Timestamp.now(),
      });
      return _pump(
        tester,
        const SystemManagementScreen(),
        impersonating: _customer,
        firestore: fs,
        realLauncher: true,
        extra: [
          wledInfoProbeProvider.overrideWithValue((ip) async =>
              const WledInfoResponse(
                maxseg: 16,
                arch: 'esp32',
                ver: '0.15.1',
                raw: {'mac': 'aabbccddee02'},
              )),
        ],
      );
    }

    Future<void> addBackByIp(WidgetTester tester, Finder addControl) async {
      await tester.tap(addControl);
      await _settle(tester);
      await tester.tap(find.byKey(_enterIp));
      await _settle(tester);
      await tester.tap(find.text('Continue'));
      await _settle(tester);
      await tester.enterText(find.byType(TextField), backIp);
      await tester.tap(find.text('Connect'));
      await _settle(tester);
      await _settle(tester);
      expect(tester.takeException(), isNull);
    }

    testWidgets('a controller deleted and then added again by IP can be made '
        'the active one', (tester) async {
      final fs = FakeFirebaseFirestore();
      await controllerRecordsRef(fs, _customer).doc(_front.id).set({
        'ip': _front.ip,
        'name': _front.name,
        'createdAt': Timestamp.now(),
      });
      final h = await pumpWithBack(tester, fs);
      expect(h.container.read(selectedControllerIdProvider), 'front');

      expect(await h.container.read(deleteControllerProvider)(backId), isTrue);
      await _settle(tester);
      expect(h.container.read(deletedControllerIdsProvider), {backId});

      await addBackByIp(tester, find.text('Add Controller'));
      final records = await controllerRecordsRef(fs, _customer).get();
      expect(records.docs.map((d) => d.id).toSet(), {'front', backId},
          reason: 'back under the id it had');

      // Adding it did not move the installer off their controller ...
      expect(h.container.read(selectedControllerIdProvider), 'front');
      // ... and "Use this controller" on the one just added works.
      h.container.read(controllerSelectionProvider.notifier).use(backId);
      await _settle(tester);
      expect(h.container.read(selectedControllerIdProvider), backId);
      await _finish(tester, h);
    });

    testWidgets('the only controller, deleted and then added again by IP, is '
        'the active one again', (tester) async {
      final fs = FakeFirebaseFirestore();
      final h = await pumpWithBack(tester, fs);
      expect(h.container.read(selectedControllerIdProvider), backId);

      expect(await h.container.read(deleteControllerProvider)(backId), isTrue);
      await _settle(tester);
      expect(h.container.read(selectedControllerIdProvider), isNull);

      await addBackByIp(tester, find.text('Add Your First Controller'));

      expect(h.container.read(selectedControllerIdProvider), backId);
      await _finish(tester, h);
    });
  });

  group('the choice sheet', () {
    testWidgets('the two options are the same kind of control and the same '
        'size', (tester) async {
      // Measured the way a phone draws it: the app's theme and real fonts, at
      // each text size of the standard matrix.
      for (final profile in TextScaleProfile.standardMatrix) {
        await pumpAtTextScale(tester, const AddControllerChooserSheet(),
            profile: profile, settle: const Duration(milliseconds: 300));

        final wifi = tester.widget(find.byKey(_findWifi));
        final ip = tester.widget(find.byKey(_enterIp));
        expect(wifi.runtimeType, ip.runtimeType);
        expect(tester.getSize(find.byKey(_findWifi)),
            tester.getSize(find.byKey(_enterIp)),
            reason: '$profile');
        // Stacked, full width: neither is tucked behind the other.
        expect(tester.getTopLeft(find.byKey(_findWifi)).dx,
            tester.getTopLeft(find.byKey(_enterIp)).dx);
        expect(tester.getTopLeft(find.byKey(_enterIp)).dy,
            greaterThan(tester.getBottomLeft(find.byKey(_findWifi)).dy));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('large text (1.0 / 1.75 / 2.0, Bold Text on)', (tester) async {
      await expectNoTextScaleDefectsAcrossMatrix(
        tester,
        const AddControllerChooserSheet(),
        settle: const Duration(milliseconds: 300),
      );
    });
  });
}
