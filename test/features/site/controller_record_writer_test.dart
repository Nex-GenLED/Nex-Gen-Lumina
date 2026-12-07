// The data half of the installer's add-by-IP flow: the document id, what is
// kept from the controller's /json/info answer, the record's exact shape, and
// the write (update the address of a record with the same MAC, else create).
//
// These pin the behaviour New Install had when this code was private to the
// setup wizard, so sharing it with Existing Customer cannot change it.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/site/connection_method.dart';
import 'package:nexgen_command/features/site/controller_record_writer.dart';
import 'package:nexgen_command/features/wled/device_identity.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart'
    show canonicalIdFromMac;
import 'package:nexgen_command/features/wled/wled_service.dart';
import 'package:nexgen_command/models/controller_type.dart';

// Synthetic ids and documentation addresses only.
const _customer = 'customer-c';
const _installer = 'installer-i';
const _ip = '192.0.2.50';

WledInfoResponse _info(Map<String, dynamic> raw,
        {String ver = '0.15.1', String arch = 'esp32', int maxseg = 16}) =>
    WledInfoResponse(maxseg: maxseg, arch: arch, ver: ver, raw: raw);

Future<Map<String, Map<String, dynamic>>> _docs(
    FirebaseFirestore fs, String uid) async {
  final snap = await controllerRecordsRef(fs, uid).get();
  return {for (final d in snap.docs) d.id: d.data()};
}

void main() {
  // The fake store installs its own FieldValue factory, and the first
  // FieldValue made in a test process fixes which factory is used from then
  // on. Create a store before anything builds a record.
  setUpAll(FakeFirebaseFirestore.new);

  group('macToControllerDocId', () {
    test('a well-formed MAC gives the same id as the identity code does '
        '(bare, colons, hyphens, upper case)', () {
      for (final mac in const [
        'aabbccddee01',
        'aa:bb:cc:dd:ee:01',
        'AA:BB:CC:DD:EE:01',
        'AABBCCDDEE01',
        'aa-bb-cc-dd-ee-01',
      ]) {
        expect(macToControllerDocId(mac), 'aa_bb_cc_dd_ee_01', reason: mac);
        expect(
          macToControllerDocId(mac),
          canonicalIdFromMac(canonicalDeviceId(mac)),
          reason: mac,
        );
      }
    });

    test('anything that is not twelve hex digits still gives a legal id', () {
      expect(macToControllerDocId('abc'), 'abc');
      expect(macToControllerDocId('aabbccddee0102'), 'aabbccddee0102');
      expect(macToControllerDocId('zz:yy'), 'zz_yy');
    });
  });

  group('ControllerProbeFacts.fromInfo', () {
    test('no answer: nothing known, connection unknown', () {
      final f = ControllerProbeFacts.fromInfo(null);
      expect(f.mac, isNull);
      expect(f.firmwareVersion, isNull);
      expect(f.arch, isNull);
      expect(f.ledCount, isNull);
      expect(f.connectionMethod, ConnectionMethod.unknown);
      expect(f.connectionType, 'wifi');
    });

    test('the MAC is trimmed and lower-cased; empty counts as none', () {
      expect(
          ControllerProbeFacts.fromInfo(_info({'mac': '  AABBCCDDEE01 '})).mac,
          'aabbccddee01');
      expect(
          ControllerProbeFacts.fromInfo(_info({'mac': 'AA:BB:CC:DD:EE:01'}))
              .mac,
          'aa:bb:cc:dd:ee:01',
          reason: 'separators are kept in the stored field');
      expect(ControllerProbeFacts.fromInfo(_info({'mac': '  '})).mac, isNull);
      expect(ControllerProbeFacts.fromInfo(_info({})).mac, isNull);
    });

    test('firmware, architecture and LED count are kept when reported', () {
      final f = ControllerProbeFacts.fromInfo(_info({
        'leds': {'count': 490, 'maxseg': 16},
      }));
      expect(f.firmwareVersion, '0.15.1');
      expect(f.arch, 'esp32');
      expect(f.ledCount, 490);

      final blank =
          ControllerProbeFacts.fromInfo(_info({}, ver: '', arch: ''));
      expect(blank.firmwareVersion, isNull);
      expect(blank.arch, isNull);
      expect(blank.ledCount, isNull);
    });

    test('connection: Ethernet and Wi-Fi are read separately', () {
      ControllerProbeFacts facts(Map<String, dynamic> raw) =>
          ControllerProbeFacts.fromInfo(_info(raw));

      final both = facts({
        'ethernet': true,
        'wifi': {'signal': 80},
      });
      expect(both.connectionMethod, ConnectionMethod.ethernetWifiActive);
      expect(both.connectionType, 'ethernet_wifi');

      final wired = facts({
        'ethernet': {'ip': '192.0.2.60'},
        'wifi': {'signal': 0, 'bssid': ''},
      });
      expect(wired.connectionMethod, ConnectionMethod.ethernet);
      expect(wired.connectionType, 'ethernet_wifi');

      for (final wifi in const [
        {'signal': 70},
        {'rssi': -55},
        {'bssid': 'aa:bb:cc:dd:ee:ff'},
      ]) {
        final wireless = facts({'wifi': wifi});
        expect(wireless.connectionMethod, ConnectionMethod.wifi,
            reason: '$wifi');
        expect(wireless.connectionType, 'wifi');
      }

      final neither = facts({
        'ethernet': 0,
        'wifi': {'signal': 0},
      });
      expect(neither.connectionMethod, ConnectionMethod.unknown);
      expect(neither.connectionType, 'wifi');
    });

    test('a signal reading counts as Wi-Fi only when it is above zero', () {
      // The wizard's rule. The Connection Method step has its own resolver
      // with a different test (not zero); the two must not be swapped.
      final f = ControllerProbeFacts.fromInfo(_info({
        'wifi': {'signal': -1},
      }));
      expect(f.connectionMethod, ConnectionMethod.unknown);
    });
  });

  group('buildControllerDocData', () {
    test('no answer from the controller: the base key set only', () {
      final data = buildControllerDocData(
        ip: _ip,
        type: ControllerType.digOcta,
        facts: ControllerProbeFacts.fromInfo(null),
      );
      expect(data.keys.toList(), [
        'ip',
        'name',
        'wifiConfigured',
        'controller_type',
        'connectionType',
        'connectionMethod',
        'createdAt',
        'updatedAt',
      ]);
      expect(data['ip'], _ip);
      expect(data['name'], 'Controller ($_ip)');
      expect(data['wifiConfigured'], true);
      expect(data['controller_type'], 'dig_octa');
      expect(data['connectionType'], 'wifi');
      expect(data['connectionMethod'], 'unknown');
      expect(data['createdAt'], isA<FieldValue>());
      expect(data['updatedAt'], isA<FieldValue>());
    });

    test('a full answer adds mac, firmware, LED count and architecture', () {
      final data = buildControllerDocData(
        ip: _ip,
        type: ControllerType.skikbily,
        facts: ControllerProbeFacts.fromInfo(_info({
          'mac': 'aabbccddee01',
          'leds': {'count': 300},
          'wifi': {'rssi': -60},
        })),
      );
      expect(data.keys.toList(), [
        'ip',
        'name',
        'wifiConfigured',
        'controller_type',
        'connectionType',
        'connectionMethod',
        'createdAt',
        'updatedAt',
        'mac',
        'firmwareVersion',
        'ledCount',
        'arch',
      ]);
      expect(data['controller_type'], 'skikbily');
      expect(data['connectionMethod'], 'wifi');
      expect(data['mac'], 'aabbccddee01');
      expect(data['firmwareVersion'], '0.15.1');
      expect(data['ledCount'], 300);
      expect(data['arch'], 'esp32');
      // Fields this flow has never written.
      for (final absent in const ['serial', 'ssid', 'canonical_id']) {
        expect(data.containsKey(absent), isFalse, reason: absent);
      }
    });
  });

  group('writeControllerRecordByIp', () {
    test('no MAC: a new record under an automatic id, every time', () async {
      final fs = FakeFirebaseFirestore();
      final facts = ControllerProbeFacts.fromInfo(null);

      final first = await writeControllerRecordByIp(
        controllers: controllerRecordsRef(fs, _customer),
        ip: _ip,
        type: ControllerType.genericWled,
        facts: facts,
      );
      expect(first.updatedExisting, isFalse);
      var docs = await _docs(fs, _customer);
      expect(docs.keys, [first.docId]);
      expect(docs[first.docId]!.keys.toSet(), {
        'ip',
        'name',
        'wifiConfigured',
        'controller_type',
        'connectionType',
        'connectionMethod',
        'createdAt',
        'updatedAt',
      });
      expect(docs[first.docId]!['controller_type'], 'generic_wled');

      // Without a MAC there is nothing to recognise the controller by: the
      // same address again is a second record. (Pinned, not endorsed.)
      final second = await writeControllerRecordByIp(
        controllers: controllerRecordsRef(fs, _customer),
        ip: _ip,
        type: ControllerType.genericWled,
        facts: facts,
      );
      expect(second.docId, isNot(first.docId));
      docs = await _docs(fs, _customer);
      expect(docs, hasLength(2));
    });

    test('a MAC: the record id is the MAC, and it lands in the account that '
        'was asked for and nowhere else', () async {
      final fs = FakeFirebaseFirestore();
      final written = await writeControllerRecordByIp(
        controllers: controllerRecordsRef(fs, _customer),
        ip: _ip,
        type: ControllerType.digOcta,
        facts: ControllerProbeFacts.fromInfo(_info({'mac': 'AABBCCDDEE01'})),
      );
      expect(written.docId, macToControllerDocId('aabbccddee01'));
      expect(written.docId, 'aa_bb_cc_dd_ee_01');
      expect(written.updatedExisting, isFalse);

      final docs = await _docs(fs, _customer);
      expect(docs.keys, ['aa_bb_cc_dd_ee_01']);
      expect(docs.values.single['mac'], 'aabbccddee01');
      expect(docs.values.single['ip'], _ip);
      expect(docs.values.single['createdAt'], isA<Timestamp>());
      expect(await _docs(fs, _installer), isEmpty);
    });

    test('the same MAC again: only the address and updatedAt change; no '
        'second record', () async {
      final fs = FakeFirebaseFirestore();
      final created = Timestamp.fromMillisecondsSinceEpoch(1000);
      await controllerRecordsRef(fs, _customer).doc('front').set({
        'ip': '192.0.2.10',
        'name': 'Front',
        'mac': 'aabbccddee01',
        'controller_type': 'dig_octa',
        'connectionMethod': 'ethernet',
        'firmwareVersion': '0.15.0',
        'createdAt': created,
        'updatedAt': created,
      });

      final written = await writeControllerRecordByIp(
        controllers: controllerRecordsRef(fs, _customer),
        ip: _ip,
        // A different pick and a different answer: neither is saved.
        type: ControllerType.skikbily,
        facts: ControllerProbeFacts.fromInfo(_info({
          'mac': 'aabbccddee01',
          'wifi': {'rssi': -50},
        })),
      );
      expect(written.docId, 'front');
      expect(written.updatedExisting, isTrue);

      final docs = await _docs(fs, _customer);
      expect(docs.keys, ['front']);
      final doc = docs['front']!;
      expect(doc['ip'], _ip);
      expect(doc['updatedAt'], isNot(created));
      expect(doc['name'], 'Front');
      expect(doc['controller_type'], 'dig_octa');
      expect(doc['connectionMethod'], 'ethernet');
      expect(doc['firmwareVersion'], '0.15.0');
      expect(doc['createdAt'], created);
    });

    test('a record with that MAC in ANOTHER account is not a duplicate',
        () async {
      final fs = FakeFirebaseFirestore();
      await controllerRecordsRef(fs, _installer).doc('staged').set({
        'ip': '192.0.2.10',
        'mac': 'aabbccddee01',
      });

      final written = await writeControllerRecordByIp(
        controllers: controllerRecordsRef(fs, _customer),
        ip: _ip,
        type: ControllerType.digOcta,
        facts: ControllerProbeFacts.fromInfo(_info({'mac': 'aabbccddee01'})),
      );
      expect(written.updatedExisting, isFalse);
      expect((await _docs(fs, _customer)).keys, ['aa_bb_cc_dd_ee_01']);
      final other = await _docs(fs, _installer);
      expect(other.keys, ['staged']);
      expect(other['staged']!['ip'], '192.0.2.10');
    });
  });
}
