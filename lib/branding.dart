/// Product naming: the single source of truth for user-visible brand text.
///
/// Every string a customer, dealer or installer can read should build the
/// product, assistant and accessory names from these constants, so a future
/// rename is a one-line edit here. `test/branding/` holds the guard that
/// fails when the old name comes back into a user-visible string.
///
/// These are DISPLAY names only. Identifiers that happen to contain the old
/// name (the `lumina://` URL scheme, `com.nexgen.lumina/*` channels and
/// activity types, the Android package, Firestore collection / field names
/// and stored values, the `lumina-main` voice device id, the bridge's
/// `Lumina-XXXX` device name, and class / file / function names) are
/// deliberately NOT derived from these constants and must not be renamed.
library;

/// Full product name. Use on the first reference on each screen, dialog,
/// notification or message.
const String kProductName = 'Nex-Gen Beyond';

/// Short product name. Fine for repeated references on the same screen and
/// for button labels. Also the name under the home-screen icon (set natively
/// in `ios/Runner/Info.plist` and `android/.../strings.xml`; keep in step).
const String kProductShortName = 'Beyond';

/// The in-app assistant's name (chat title, intro copy, persona prompts).
const String kAssistantName = 'Beyond AI';

/// The remote-access bridge accessory as named in prose. The bridge's own
/// device / setup-network name stays `Lumina-XXXX` (firmware + rules).
const String kBridgeName = '$kProductShortName Bridge';

/// Display name of the house brand blue (formerly shown as "Lumina Blue").
/// The identifier and the colour value are unchanged.
const String kBrandBlueName = 'Nex-Gen Blue';

/// Square brand tile for the centre navigation button (bundled asset).
const String kBrandButtonAsset = 'assets/images/beyond_button.png';

/// The product's previous name. Only for alias matching and migration copy;
/// never show it as the current name.
const String kLegacyProductName = 'Lumina';

/// Lower-case single-word names the assistant answers to when a user
/// addresses it by name ("hey beyond…", "lumina, turn on the lights").
/// The old name stays so existing habits keep working.
const List<String> kAssistantAddressTokens = <String>['beyond', 'lumina'];

/// Lower-case multi-word forms of the assistant / product name that should
/// be recognised (and stripped) when a user addresses the assistant.
const List<String> kAssistantAddressPhrases = <String>[
  'nex-gen beyond',
  'nex gen beyond',
  'nexgen beyond',
  'beyond ai',
  'lumina ai',
];
