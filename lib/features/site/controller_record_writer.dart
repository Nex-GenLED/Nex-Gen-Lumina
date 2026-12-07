import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/features/site/connection_method.dart';
import 'package:nexgen_command/features/wled/wled_service.dart';
import 'package:nexgen_command/models/controller_type.dart';

// The data half of "add a controller by its IP address": the one request made
// to the controller, what is read out of its answer, and the record written to
// the account. It was private to the New Install wizard; it lives here so the
// Existing Customer flow writes exactly the same record instead of a copy that
// drifts. The screens are in add_controller_by_ip.dart.

/// Formats a MAC address for use as a Firestore document ID: lowercase
/// hex with underscores between each octet (e.g. `aa_bb_cc_dd_ee_01`).
/// Tolerates input with or without colon separators — WLED firmware
/// varies by version.
String macToControllerDocId(String mac) {
  final clean =
      mac.toLowerCase().replaceAll(RegExp(r'[^0-9a-f]'), '');
  if (clean.length != 12) {
    // Not a standard 48-bit MAC — fall back to a sanitized form so we
    // still produce a legal doc ID.
    return clean.isEmpty ? mac.replaceAll(':', '_') : clean;
  }
  final buf = StringBuffer();
  for (int i = 0; i < 12; i += 2) {
    if (i > 0) buf.write('_');
    buf.write(clean.substring(i, i + 2));
  }
  return buf.toString();
}

/// Asks the controller at [ip] who it is. Null = no usable answer.
typedef ControllerInfoProbe = Future<WledInfoResponse?> Function(String ip);

/// The one request an add makes: a single `GET /json/info`, given 10 seconds.
Future<WledInfoResponse?> wledInfoProbe(String ip) {
  final service = WledService('http://$ip');
  return service.getInfo().timeout(
    const Duration(seconds: 10),
    onTimeout: () => null,
  );
}

/// The probe both add-by-IP hosts use; overridden in tests.
///
/// Not `controllerInfoProbeProvider` (the Wi-Fi search page's): that one is a
/// different client with a different contract, and swapping it in would change
/// what this flow sends.
final wledInfoProbeProvider =
    Provider<ControllerInfoProbe>((ref) => wledInfoProbe);

/// What an add keeps from a controller's `/json/info` answer.
class ControllerProbeFacts {
  /// As the controller reported it, trimmed and lower-cased; null when it did
  /// not answer or reported none.
  final String? mac;
  final String? firmwareVersion;
  final String? arch;
  final int? ledCount;
  final ConnectionMethod connectionMethod;

  /// The older `connectionType` field: `'ethernet_wifi'` or `'wifi'`.
  final String connectionType;

  const ControllerProbeFacts({
    required this.mac,
    required this.firmwareVersion,
    required this.arch,
    required this.ledCount,
    required this.connectionMethod,
    required this.connectionType,
  });

  /// [info] is null when the controller did not answer.
  factory ControllerProbeFacts.fromInfo(WledInfoResponse? info) {
    // Pull enrichment fields from /json/info. Any of these may be null if
    // the device is unreachable or running older firmware — we include
    // them in the doc only when present.
    final rawMac = (info?.raw['mac'] as String?)?.trim();
    final mac =
        (rawMac == null || rawMac.isEmpty) ? null : rawMac.toLowerCase();
    final firmwareVersion =
        (info == null || info.ver.isEmpty) ? null : info.ver;
    final arch = (info == null || info.arch.isEmpty) ? null : info.arch;
    final ledsRaw = info?.raw['leds'];
    final ledCount = (ledsRaw is Map && ledsRaw['count'] is num)
        ? (ledsRaw['count'] as num).toInt()
        : null;
    final ethRaw = info?.raw['ethernet'];
    final hasEthernet = ethRaw == true ||
        (ethRaw is Map && ethRaw.isNotEmpty) ||
        (ethRaw is num && ethRaw != 0);
    // Symmetric WiFi-active heuristic: WLED reports the wifi object on every
    // build, but signal == 0 (or absent bssid) means the station isn't
    // associated. Same shape as wled_manual_setup.dart's check.
    final wifiRaw = info?.raw['wifi'];
    bool hasWifi = false;
    if (wifiRaw is Map) {
      final signal = wifiRaw['signal'];
      final rssi = wifiRaw['rssi'];
      final bssid = wifiRaw['bssid'];
      hasWifi = (signal is num && signal > 0) ||
          (rssi is num && rssi < 0) ||
          (bssid is String && bssid.isNotEmpty);
    }
    final ConnectionMethod connectionMethod;
    if (info == null) {
      connectionMethod = ConnectionMethod.unknown;
    } else if (hasEthernet && hasWifi) {
      connectionMethod = ConnectionMethod.ethernetWifiActive;
    } else if (hasEthernet) {
      connectionMethod = ConnectionMethod.ethernet;
    } else if (hasWifi) {
      connectionMethod = ConnectionMethod.wifi;
    } else {
      connectionMethod = ConnectionMethod.unknown;
    }
    // Legacy field — kept for one release cycle so any downstream consumer
    // that still reads `connectionType` doesn't regress while we roll out
    // the migration. Drop once telemetry confirms 100% adoption of
    // `connectionMethod`.
    // TODO: remove after migration confirms 100% adoption
    final connectionType = hasEthernet ? 'ethernet_wifi' : 'wifi';

    return ControllerProbeFacts(
      mac: mac,
      firmwareVersion: firmwareVersion,
      arch: arch,
      ledCount: ledCount,
      connectionMethod: connectionMethod,
      connectionType: connectionType,
    );
  }
}

/// The record an add-by-IP creates.
Map<String, dynamic> buildControllerDocData({
  required String ip,
  required ControllerType type,
  required ControllerProbeFacts facts,
}) {
  // Name field was dropped when the IP entry dialog became a single-
  // input bottom sheet (Bug-1 keyboard occlusion fix). Default name
  // uses the IP — installer can rename from the controllers list
  // afterward.
  final name = 'Controller ($ip)';
  final mac = facts.mac;
  final firmwareVersion = facts.firmwareVersion;
  final ledCount = facts.ledCount;
  final arch = facts.arch;

  return <String, dynamic>{
    'ip': ip,
    'name': name,
    'wifiConfigured': true,
    'controller_type': type.toFirestore(),
    // TODO: remove after migration confirms 100% adoption
    'connectionType': facts.connectionType,
    'connectionMethod': connectionMethodToJson(facts.connectionMethod),
    'createdAt': FieldValue.serverTimestamp(),
    'updatedAt': FieldValue.serverTimestamp(),
    if (mac != null) 'mac': mac,
    if (firmwareVersion != null) 'firmwareVersion': firmwareVersion,
    if (ledCount != null) 'ledCount': ledCount,
    if (arch != null) 'arch': arch,
  };
}

/// Where the controller records of account [uid] live.
CollectionReference<Map<String, dynamic>> controllerRecordsRef(
  FirebaseFirestore firestore,
  String uid,
) =>
    firestore.collection('users').doc(uid).collection('controllers');

/// What [writeControllerRecordByIp] did.
class ControllerRecordWrite {
  final String docId;

  /// True when a record with this controller's MAC was already in the
  /// collection: its address was updated and nothing was created.
  final bool updatedExisting;

  const ControllerRecordWrite({
    required this.docId,
    required this.updatedExisting,
  });
}

/// Saves the controller at [ip] into [controllers] (one account's records,
/// see [controllerRecordsRef]). Firestore errors are the caller's to report.
Future<ControllerRecordWrite> writeControllerRecordByIp({
  required CollectionReference<Map<String, dynamic>> controllers,
  required String ip,
  required ControllerType type,
  required ControllerProbeFacts facts,
}) async {
  final mac = facts.mac;

  // Duplicate check by MAC: if this physical controller is already
  // registered under this user, update the existing doc's IP instead
  // of creating a second record. MAC survives IP changes and router
  // swaps, so it's the stable identity.
  if (mac != null) {
    final dup = await controllers
        .where('mac', isEqualTo: mac)
        .limit(1)
        .get();
    if (dup.docs.isNotEmpty) {
      final existing = dup.docs.first;
      await existing.reference.update({
        'ip': ip,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return ControllerRecordWrite(docId: existing.id, updatedExisting: true);
    }
  }

  final docData = buildControllerDocData(ip: ip, type: type, facts: facts);

  // Use the MAC as the document ID so records are stable across IP
  // changes and router swaps. Fall back to an auto-generated ID only
  // when the device didn't report a MAC (unreachable / old firmware).
  final String newDocId;
  if (mac != null) {
    newDocId = macToControllerDocId(mac);
    await controllers.doc(newDocId).set(docData);
  } else {
    final added = await controllers.add(docData);
    newDocId = added.id;
  }
  return ControllerRecordWrite(docId: newDocId, updatedExisting: false);
}
