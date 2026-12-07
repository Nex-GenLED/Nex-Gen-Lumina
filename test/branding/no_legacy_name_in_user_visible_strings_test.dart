// Brand guard: the old product name must not come back into anything a
// customer, dealer or installer can read.
//
// The app was renamed from "Lumina" to "Nex-Gen Beyond" at the DISPLAY layer
// only. Every user-visible string builds the product / assistant / accessory
// names from the constants in lib/branding.dart. Identifiers that happen to
// contain the old name (URL scheme, method channels, Firestore values, prefs
// keys, route paths, file and class names) were deliberately NOT renamed.
//
// This test fails when a string literal anywhere under lib/ contains the old
// name (case-insensitive) and is neither structurally invisible nor on the
// allowlist below. It also checks the native and web display surfaces.
//
// HOW TO FIX A FAILURE
//   * The literal is text a person can read: build it from kProductName,
//     kProductShortName, kAssistantName, kBridgeName or kBrandBlueName
//     (lib/branding.dart). Do not allowlist it.
//   * The literal is an identifier that must keep its bytes (a stored value,
//     a key, a channel, a route): add one entry to [kAllowlist] with a reason
//     that says what it is and why it stays.
//
// STRUCTURAL SKIPS (literals the scanner never reports)
//   1. Comments: `//`, `///` and (nested) `/* */`. Comments are not strings
//      and never reach a screen.
//   2. import / export / part / library directives. They hold file paths, and
//      the rename kept the old file names (lumina_brain.dart and friends).
//   3. Arguments of logging calls (see [kLoggingCallees]). Log lines go to the
//      debug console / logcat, never to a widget. The skip ends at the first
//      enclosing `{`, so a closure body passed to a logger is still checked.
//   4. Interpolated EXPRESSIONS. In 'Hi ${luminaBrain.name}' the expression is
//      code, not prose, so an identifier inside `${...}` or after `$` does not
//      count. The literal text around it does, and so does any string literal
//      nested inside the expression.
//   5. Words that merely contain the letters: illuminate, illumination,
//      luminance, luminous, luminaire, luminary ... (see [containsLegacyName]).
//
// Everything else is matched against [kAllowlist], which is keyed by file and
// literal so that a NEW old-name string anywhere in lib/ fails.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/branding.dart';

// ---------------------------------------------------------------------------
// Old-name detection
// ---------------------------------------------------------------------------

final RegExp _camelBoundary = RegExp(r'([a-z])([A-Z])');
final RegExp _letterRun = RegExp(r'[A-Za-z]+');
final RegExp _legacyNameAnyCase = RegExp('lumina', caseSensitive: false);

/// Ordinary English words that contain the letters "lumina" and are not the
/// product name. Matched against a whole, lower-cased word.
final RegExp _benignWord = RegExp(r'^(il)?lumina('
    r'nce|nces|nt|te|tes|ted|ting|tion|tions|tor|tors|'
    r'ry|ries|ire|ires|ria|rias|l)$');

/// True when [text] contains the old product name in any casing, in any
/// position ("Lumina", "lumina_ai", "LuminaAI", "LUMINA_STARTUP",
/// "com.nexgen.lumina"), ignoring the benign words above.
///
/// The text is cut into words at non-letters and at lower-to-upper camelCase
/// steps, so "illuminatedRoof" is benign while "LuminaStudio" is not.
bool containsLegacyName(String text) {
  if (!_legacyNameAnyCase.hasMatch(text)) {
    return false;
  }
  final spaced =
      text.replaceAllMapped(_camelBoundary, (m) => '${m[1]} ${m[2]}');
  for (final m in _letterRun.allMatches(spaced)) {
    final word = m[0]!.toLowerCase();
    if (word.contains('lumina') && !_benignWord.hasMatch(word)) {
      return true;
    }
  }
  return false;
}

// ---------------------------------------------------------------------------
// Lexical scanner for Dart string literals
// ---------------------------------------------------------------------------

/// Where a string literal sits, as far as this guard cares.
enum LiteralContext {
  /// Ordinary code. Treated as potentially user-visible.
  code,

  /// Inside an import / export / part / library directive.
  directive,

  /// An argument of a logging call.
  logging,
}

/// Calls whose string arguments are log output, not user-visible text.
///
/// Matched against the dotted name written directly before the `(`. This
/// codebase logs through `debugPrint` (about 1,900 calls) and `print` (the
/// startup tag in main.dart); `_log` is the private debugPrint wrapper in
/// lib/features/wled/base_ladder_repair.dart. `log` / `developer.log` /
/// `dev.log` are the dart:developer forms, listed so that adopting them does
/// not trip the guard. A qualified `something.print(` (for example a PDF
/// printing call) is NOT a logging call and is still checked.
const Set<String> kLoggingCallees = <String>{
  'debugPrint',
  'debugPrintStack',
  'print',
  'log',
  'developer.log',
  'dev.log',
  '_log',
};

const Set<String> _directiveKeywords = <String>{
  'import',
  'export',
  'part',
  'library',
};

/// One string literal found in a Dart source file.
class ScannedLiteral {
  const ScannedLiteral({
    required this.line,
    required this.raw,
    required this.text,
    required this.lead,
    required this.context,
    required this.group,
  });

  /// 1-based line of the opening quote.
  final int line;

  /// The source between the quotes, exactly as written.
  final String raw;

  /// [raw] with interpolations masked: `${expr}` becomes `${}` and `$name`
  /// becomes `$_`. This is the prose of the literal, and the form allowlist
  /// entries are written in.
  final String text;

  /// The source on the same line before the opening quote, trimmed.
  final String lead;

  final LiteralContext context;

  /// Adjacent literals ('a' 'b') share a group: Dart joins them into one
  /// string.
  final int group;
}

const int _tokNone = -1;
const int _tokIdent = -2;
const int _tokNumber = -3;
const int _tokString = -4;

const int _tab = 0x09;
const int _lf = 0x0A;
const int _cr = 0x0D;
const int _space = 0x20;
const int _doubleQuote = 0x22;
const int _dollar = 0x24;
const int _singleQuote = 0x27;
const int _lparen = 0x28;
const int _rparen = 0x29;
const int _star = 0x2A;
const int _dot = 0x2E;
const int _slash = 0x2F;
const int _semicolon = 0x3B;
const int _lbracket = 0x5B;
const int _backslash = 0x5C;
const int _rbracket = 0x5D;
const int _underscore = 0x5F;
const int _lowerR = 0x72;
const int _lbrace = 0x7B;
const int _rbrace = 0x7D;

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

bool _isIdentStart(int c) =>
    (c >= 0x41 && c <= 0x5A) ||
    (c >= 0x61 && c <= 0x7A) ||
    c == _underscore ||
    c == _dollar;

bool _isIdentPart(int c) => _isIdentStart(c) || _isDigit(c);

class _Frame {
  const _Frame(this.kind, this.callee);

  /// Code unit of the opener: `(`, `[`, `{`, or `$` for a `${` interpolation.
  final int kind;

  /// For `(`: the dotted name written directly before it, if any.
  final String? callee;
}

/// A small hand-written lexer: enough Dart to find every string literal and
/// to know whether it sits in a directive or in a logging call. It handles
/// single and double quotes, triple-quoted and raw strings, escapes,
/// `$name` / `${expr}` interpolation (recursively, so literals nested inside
/// an expression are found too), adjacent literals, and line, doc and nested
/// block comments.
class DartLiteralScanner {
  DartLiteralScanner(this.source);

  final String source;
  final List<ScannedLiteral> literals = <ScannedLiteral>[];

  final List<_Frame> _frames = <_Frame>[];
  int _i = 0;
  int _line = 1;
  int _prev = _tokNone;
  String? _chain;
  bool _inDirective = false;
  int _groupCounter = 0;
  int _lastGroup = 0;

  List<ScannedLiteral> scan() {
    _code();
    return literals;
  }

  int _peek(int offset) {
    final j = _i + offset;
    return j < source.length ? source.codeUnitAt(j) : -1;
  }

  void _advance(int count) {
    for (var k = 0; k < count && _i < source.length; k++) {
      if (source.codeUnitAt(_i) == _lf) {
        _line++;
      }
      _i++;
    }
  }

  /// Lexes code until the end of the file, or until the `}` that closes the
  /// `${` interpolation this call was started for.
  void _code() {
    final n = source.length;
    while (_i < n) {
      final c = source.codeUnitAt(_i);
      if (c == _space || c == _tab || c == _cr || c == _lf) {
        _advance(1);
        continue;
      }
      if (c == _slash && _peek(1) == _slash) {
        // Line comment or doc comment: skip to the end of the line.
        while (_i < n && source.codeUnitAt(_i) != _lf) {
          _i++;
        }
        continue;
      }
      if (c == _slash && _peek(1) == _star) {
        _blockComment();
        continue;
      }
      if (c == _singleQuote || c == _doubleQuote) {
        _string(raw: false);
        continue;
      }
      if (c == _lowerR &&
          (_peek(1) == _singleQuote || _peek(1) == _doubleQuote)) {
        _i++;
        _string(raw: true);
        continue;
      }
      if (_isIdentStart(c)) {
        _identifier();
        continue;
      }
      if (_isDigit(c)) {
        _number();
        continue;
      }
      // Punctuation.
      if (c == _lparen || c == _lbracket || c == _lbrace) {
        _frames.add(
            _Frame(c, c == _lparen && _prev == _tokIdent ? _chain : null));
      } else if (c == _rparen || c == _rbracket || c == _rbrace) {
        if (c == _rbrace &&
            _frames.isNotEmpty &&
            _frames.last.kind == _dollar) {
          // End of a `${...}` interpolation: hand back to the string.
          _frames.removeLast();
          _i++;
          return;
        }
        if (_frames.isNotEmpty) {
          _frames.removeLast();
        }
      } else if (c == _semicolon && _frames.isEmpty) {
        _inDirective = false;
      }
      if (c != _dot) {
        _chain = null;
      }
      _prev = c;
      _i++;
    }
  }

  void _blockComment() {
    var depth = 1;
    _advance(2);
    while (_i < source.length && depth > 0) {
      final c = source.codeUnitAt(_i);
      if (c == _slash && _peek(1) == _star) {
        depth++;
        _advance(2);
      } else if (c == _star && _peek(1) == _slash) {
        depth--;
        _advance(2);
      } else {
        _advance(1);
      }
    }
  }

  void _identifier() {
    final start = _i;
    while (_i < source.length && _isIdentPart(source.codeUnitAt(_i))) {
      _i++;
    }
    final ident = source.substring(start, _i);
    final chain = _chain;
    if (_prev == _dot && chain != null) {
      _chain = '$chain.$ident';
    } else {
      if (_frames.isEmpty &&
          (_prev == _tokNone || _prev == _semicolon) &&
          _directiveKeywords.contains(ident)) {
        _inDirective = true;
      }
      _chain = ident;
    }
    _prev = _tokIdent;
  }

  void _number() {
    while (_i < source.length) {
      final c = source.codeUnitAt(_i);
      if (_isIdentPart(c) || (c == _dot && _isDigit(_peek(1)))) {
        _i++;
      } else {
        break;
      }
    }
    _prev = _tokNumber;
    _chain = null;
  }

  LiteralContext _currentContext() {
    if (_inDirective) {
      return LiteralContext.directive;
    }
    for (var f = _frames.length - 1; f >= 0; f--) {
      final frame = _frames[f];
      if (frame.kind == _lbrace) {
        // A block or collection body: stop looking for an enclosing logger.
        break;
      }
      if (frame.kind == _lparen &&
          frame.callee != null &&
          kLoggingCallees.contains(frame.callee)) {
        return LiteralContext.logging;
      }
    }
    return LiteralContext.code;
  }

  /// Lexes one string literal. `_i` is at the opening quote.
  void _string({required bool raw}) {
    final n = source.length;
    final quoteIndex = _i;
    final quote = source.codeUnitAt(_i);
    final triple = _peek(1) == quote && _peek(2) == quote;
    final line = _line;
    final context = _currentContext();
    final int group;
    if (_prev == _tokString) {
      group = _lastGroup;
    } else {
      _groupCounter++;
      group = _groupCounter;
    }
    final lineStart =
        quoteIndex == 0 ? 0 : source.lastIndexOf('\n', quoteIndex - 1) + 1;
    final lead = source.substring(lineStart, quoteIndex).trim();

    _i += triple ? 3 : 1;
    final contentStart = _i;
    var segmentStart = _i;
    final text = StringBuffer();

    while (_i < n) {
      final c = source.codeUnitAt(_i);
      if (!raw && c == _backslash) {
        _advance(2);
        continue;
      }
      if (!raw && c == _dollar) {
        final next = _peek(1);
        if (next == _lbrace) {
          text
            ..write(source.substring(segmentStart, _i))
            ..write(r'${}');
          _i += 2;
          _frames.add(const _Frame(_dollar, null));
          _prev = _lbrace;
          _chain = null;
          _code();
          segmentStart = _i;
          continue;
        }
        if (next != _dollar && next >= 0 && _isIdentStart(next)) {
          text
            ..write(source.substring(segmentStart, _i))
            ..write(r'$_');
          _i++;
          while (_i < n) {
            final d = source.codeUnitAt(_i);
            if (d == _dollar || !_isIdentPart(d)) {
              break;
            }
            _i++;
          }
          segmentStart = _i;
          continue;
        }
      }
      if (triple) {
        if (c == quote && _peek(1) == quote && _peek(2) == quote) {
          break;
        }
      } else if (c == quote || c == _lf) {
        // The closing quote, or an unterminated single-line literal.
        break;
      }
      _advance(1);
    }

    final end = _i > n ? n : _i;
    text.write(source.substring(segmentStart, end));
    final rawText = source.substring(contentStart, end);
    if (_i < n && source.codeUnitAt(_i) == quote) {
      _i += triple ? 3 : 1;
    }

    literals.add(ScannedLiteral(
      line: line,
      raw: rawText,
      text: text.toString(),
      lead: lead,
      context: context,
      group: group,
    ));
    _lastGroup = group;
    _prev = _tokString;
    _chain = null;
  }
}

// ---------------------------------------------------------------------------
// Allowlist
// ---------------------------------------------------------------------------

enum AllowKind { exact, token, pattern }

/// One literal (or one tight family of literals) in one file that keeps the
/// old name. [why] is the entry's comment: what the literal is and why it
/// stays. It is required, and it is printed when an entry goes stale.
///
/// All three forms match the literal's [ScannedLiteral.text], i.e. with
/// interpolations masked (`${expr}` written as `${}`, `$name` as `$_`).
class Allowed {
  /// The whole literal equals [value]. [after], when given, must also end the
  /// source on the same line before the literal; use it to pin a short value
  /// such as 'Lumina' to the one place it is an identifier.
  const Allowed.exact(this.file, this.value, this.why, {this.after})
      : kind = AllowKind.exact;

  /// The literal contains [value], and has no other occurrence of the old
  /// name once [value] is taken out. For an identifier quoted inside longer
  /// text (a schema value inside a prompt, a network-name pattern in help
  /// copy): the surrounding words may change, a second "Lumina" may not.
  const Allowed.token(this.file, this.value, this.why)
      : kind = AllowKind.token,
        after = null;

  /// The literal matches the regular expression [value] (write the anchors).
  /// For one identifier family in one file.
  const Allowed.pattern(this.file, this.value, this.why)
      : kind = AllowKind.pattern,
        after = null;

  /// Path from the package root, with forward slashes.
  final String file;
  final String value;
  final String why;
  final String? after;
  final AllowKind kind;

  bool matches(String path, ScannedLiteral literal) {
    if (path != file) {
      return false;
    }
    final anchor = after;
    if (anchor != null && !literal.lead.endsWith(anchor)) {
      return false;
    }
    if (kind == AllowKind.exact) {
      return literal.text == value;
    }
    if (kind == AllowKind.token) {
      return literal.text.contains(value) &&
          !containsLegacyName(literal.text.replaceAll(value, ' '));
    }
    return RegExp(value).hasMatch(literal.text);
  }

  @override
  String toString() => '$file  [${kind.name}]  $value';
}

/// Every string literal under lib/ that still contains the old name and is
/// allowed to. Built by classifying each literal left in the tree after the
/// rename; a literal that is plainly prose must be fixed, not added here.
///
/// Entries whose reason starts with "Left for Tyler's decision" are NOT
/// settled identifiers: they are stored or diagnostic text that the rename
/// left untouched on purpose and that still needs an owner's call.
const List<Allowed> kAllowlist = <Allowed>[
  // -- lib/branding.dart: the single place the old name is spelled out -----
  Allowed.exact(
    'lib/branding.dart',
    'Lumina',
    'kLegacyProductName itself. The constant exists so alias matching and '
        'migration copy never hard-code the old name; it is never shown as '
        'the current name.',
    after: 'kLegacyProductName =',
  ),
  Allowed.exact(
    'lib/branding.dart',
    'lumina',
    'Assistant alias token in kAssistantAddressTokens. Matched against what '
        'the user says or types ("lumina, turn on the lights") so existing '
        'habits keep working; never displayed.',
  ),
  Allowed.exact(
    'lib/branding.dart',
    'lumina ai',
    'Assistant alias phrase in kAssistantAddressPhrases. Recognised and '
        'stripped from user input; never displayed.',
  ),

  // -- Routes -------------------------------------------------------------
  Allowed.exact(
    'lib/app_router.dart',
    'lumina-ai',
    'GoRouter route NAME (an identifier used by goNamed / analytics), not a '
        'title.',
  ),
  Allowed.exact(
    'lib/app_router.dart',
    'lumina-studio',
    'GoRouter route NAME (identifier), not a title.',
  ),
  Allowed.exact(
    'lib/app_router.dart',
    '/lumina-ai',
    'Route path constant AppRoutes.luminaAI. Paths are identifiers: deep '
        'links and restored navigation state carry them.',
  ),
  Allowed.exact(
    'lib/app_router.dart',
    '/demo/lumina',
    'Route path constant AppRoutes.demoLumina (identifier).',
  ),
  Allowed.exact(
    'lib/features/dashboard/main_scaffold.dart',
    '/lumina-ai',
    'Route path literal passed to context.push; must equal '
        'AppRoutes.luminaAI.',
  ),

  // -- Assistant: stored values, schema values and legacy-name matchers ---
  Allowed.exact(
    'lib/features/ai/defaults_learning_tracker.dart',
    'lumina_adjusted',
    'Value written to the pattern_usage "source" field in Firestore and '
        'compared when reading it back. Renaming would orphan stored rows.',
  ),
  Allowed.exact(
    'lib/features/ai/defaults_learning_tracker.dart',
    'lumina_accepted',
    'Value written to the pattern_usage "source" field in Firestore '
        '(stored value).',
  ),
  Allowed.exact(
    'lib/features/ai/entry_delete_intent.dart',
    'lumina_all',
    'Delete-intent scope value: the model emits it, the parser switches on '
        'it and toJson writes it. A wire-format identifier.',
  ),
  Allowed.token(
    'lib/features/ai/entry_delete_intent.dart',
    '"lumina_all"',
    'The same scope value quoted inside the prompt schema text sent to the '
        'model. It must stay byte-identical to the value the parser matches.',
  ),
  Allowed.token(
    'lib/lumina_ai/lumina_ai_service.dart',
    '"lumina_all"',
    'The delete-intent scope value quoted inside the Smart prompt schema. '
        'Must match the parser in entry_delete_intent.dart.',
  ),
  Allowed.exact(
    'lib/features/ai/lumina_schedule_persistence.dart',
    'lumina_ai',
    'kLuminaAiSourceTag: the sourceTag stored on calendar entries and '
        'matched by the delete resolver and calendar providers.',
  ),
  Allowed.exact(
    'lib/features/schedule/calendar_entry.dart',
    'lumina_ai',
    'CalendarEntrySourceTag.luminaAi: the same stored Firestore sourceTag '
        'value.',
  ),
  Allowed.exact(
    'lib/features/ai/lumina_schedule_persistence.dart',
    r'lumina_${}_${}',
    'Calendar entry id ("lumina_<batch>_<night>") persisted in Firestore. '
        'An id, never rendered.',
  ),
  Allowed.exact(
    'lib/features/ai/lumina_conversation_driver.dart',
    r'lumina_${}',
    'Stable favourite id ("lumina_<hash>") written to Firestore; changing '
        'the prefix would duplicate existing favourites.',
  ),
  Allowed.exact(
    'lib/features/schedule/calendar_providers.dart',
    r'lumina-chat-${}',
    'Persisted ScheduleItem id prefix ("lumina-chat-<uuid>"). An id, never '
        'rendered.',
  ),
  Allowed.exact(
    'lib/features/ai/lumina_command_router.dart',
    'lumina',
    'Legacy-name word in the _ackFillers matcher set: lets "thanks lumina" '
        'still count as an acknowledgement. Matched against input, never '
        'displayed. The new name comes from the branding constants.',
  ),
  Allowed.exact(
    'lib/features/ai/lumina_command_router.dart',
    'lumina?',
    'Legacy-name status probe in _statusPhrases ("lumina?"). Matched '
        'against input, never displayed.',
  ),
  Allowed.exact(
    'lib/features/ai/pattern_label_resolver.dart',
    'lumina',
    'Legacy-name filler word in _fillers, dropped when a pattern label is '
        'synthesised from the prompt. A matcher, never displayed.',
  ),
  Allowed.exact(
    'lib/features/ai/lumina_brain.dart',
    'lumina',
    'Legacy-name entry in the known-words set of describeMisunderstanding. '
        'A matcher against the user message, never displayed.',
  ),
  Allowed.exact(
    'lib/features/ai/lumina_conversation_driver.dart',
    r'Apply from Lumina ${}',
    'logLabel argument: only ever printed through debugPrint by the apply '
        'helper. Log text, not user-visible.',
  ),
  Allowed.exact(
    'lib/features/ai/lumina_conversation_driver.dart',
    r'Apply (ephemeral) from Lumina ${}',
    'logLabel argument for the ephemeral apply path: debugPrint only. Log '
        'text, not user-visible.',
  ),
  Allowed.token(
    'lib/features/ai/lumina_command.dart',
    'LuminaCommand(',
    'Dart class name inside LuminaCommand.toString(). A debugging aid that '
        'names the class; no widget renders it.',
  ),
  Allowed.token(
    'lib/features/ai/lumina_smart_scheduler.dart',
    'LuminaSmartScheduler.generatePlan',
    'Dart class and method name inside an ArgumentError for a programming '
        'error (missing temporal intent). Developer diagnostic.',
  ),
  Allowed.token(
    'lib/lumina_ai/lumina_ai_service.dart',
    'LuminaResponseTruncatedException',
    'Dart class name inside that exception\'s toString(). Every caller '
        'catches the type and shows its own friendly message.',
  ),
  Allowed.exact(
    'lib/services/commercial/event_lumina_service.dart',
    r'EventLuminaException: $_',
    'Dart class name inside EventLuminaException.toString(). The create-'
        'event screen renders e.message, not toString().',
  ),

  // -- Assistant / autopilot: stored text left for an owner decision -------
  Allowed.exact(
    'lib/features/ai/lumina_conversation_driver.dart',
    'Lumina design',
    'Left for Tyler\'s decision: fallback favourite name. It is written to '
        'Firestore and shown in Favorites and the "Saved ..." snackbar. '
        'Unchanged because it is persisted; nothing matches on it.',
  ),
  Allowed.exact(
    'lib/features/ai/lumina_schedule_persistence.dart',
    r'Lumina $_',
    'Left for Tyler\'s decision: fallback pattern name for AI-planned '
        'nights ("Lumina <effect>"). Persisted on calendar entries and '
        'written to controllers as a preset name; can be shown.',
  ),
  Allowed.exact(
    'lib/features/ai/lumina_schedule_persistence.dart',
    r'Lumina: ${}',
    'Left for Tyler\'s decision: calendar-entry note ("Lumina: <effect>"). '
        'Persisted, and rendered in the entry editor and My Schedule. '
        'Existing entries keep the old text either way.',
  ),
  Allowed.token(
    'lib/lumina_ai/lumina_ai_service.dart',
    'Lumina WLED JSON:',
    'Left for Tyler\'s decision: internal exception text from '
        'generateWledJson. No rendering caller was found, but not every '
        'caller was traced.',
  ),
  Allowed.exact(
    'lib/services/autopilot_scheduler.dart',
    r'Lumina $_',
    'Left for Tyler\'s decision: fallback pattern name on imported '
        'autopilot schedule items. Persisted, hashed and written to '
        'controllers; can be shown.',
  ),
  Allowed.exact(
    'lib/services/autopilot_scheduler.dart',
    r'Lumina AI: $_ on $_ ',
    'Left for Tyler\'s decision: autopilot reason WRITER. Persisted and '
        'matched by the startsWith reader below; may be rendered in the '
        'autopilot UI. Writer and reader must change together.',
  ),
  Allowed.exact(
    'lib/services/autopilot_scheduler.dart',
    'Lumina AI:',
    'Left for Tyler\'s decision: the reason-prefix MATCHER '
        '(reason.startsWith) paired with the writer above. It must stay '
        'byte-identical to what stored reasons begin with.',
  ),
  Allowed.exact(
    'lib/services/autopilot_scheduler.dart',
    'LuminaAI',
    'Left for Tyler\'s decision: AutopilotActivityEntry.source value stored '
        'in the activity log. Not traced whether the log renders this '
        'field.',
  ),
  Allowed.exact(
    'lib/features/site/settings_page.dart',
    'Lumina',
    'Left for Tyler\'s decision: the "app" field value written to the '
        'Firestore support_requests document. Stored, possibly read by '
        'support tooling, not shown in the app.',
    after: "'app':",
  ),
  Allowed.token(
    'lib/features/wled/cloud_relay_repository.dart',
    'the Lumina bridge cannot write controller config',
    'Left for Tyler\'s decision: CfgWriteUnsupportedException reason. Every '
        'traced caller catches it before a widget (logged, or replaced by '
        'a fixed message). If renamed it should use kBridgeName.',
  ),

  // -- Stored keys, flags and ids -----------------------------------------
  Allowed.exact(
    'lib/services/user_service.dart',
    'lumina',
    'Default value of the pattern_usage "source" field written to '
        'Firestore (logPatternUsage). A stored value.',
    after: 'String source =',
  ),
  Allowed.exact(
    'lib/features/favorites/favorite_brightness.dart',
    'lumina_bri_stated',
    'kFavoriteBrightnessStatedKey: a key inside the persisted favourite '
        'payload.',
  ),
  Allowed.exact(
    'lib/features/favorites/favorite_design_payload.dart',
    'lumina_design',
    'kFavoriteDesignKey: a key inside the persisted favourite payload.',
  ),
  Allowed.exact(
    'lib/features/installer/staff_auth_telemetry.dart',
    'lumina_staff_auth_device_id',
    'SharedPreferences key holding the install\'s device identifier. '
        'Renaming would mint a new id on every existing install.',
  ),
  Allowed.exact(
    'lib/services/encryption_service.dart',
    'lumina_encryption_key',
    'Secure-storage key id for the encryption key. Renaming would lose the '
        'stored key.',
  ),
  Allowed.exact(
    'lib/features/sports_alerts/services/sports_background_service.dart',
    'lumina_sports_alerts',
    'Android notification channel ID. Channel ids are permanent once '
        'created on a device; the channel NAME shown to users is separate.',
  ),
  Allowed.exact(
    'lib/features/onboarding/feature_tour.dart',
    'lumina_ai',
    'Feature-tour step id (identifier used to look the step up); the '
        'displayed title is a separate string.',
  ),
  Allowed.exact(
    'lib/features/wled/pattern_category_detail.dart',
    'category-ask-lumina',
    'Widget ValueKey used as a test finder. Not display text.',
  ),
  Allowed.exact(
    'lib/features/dashboard/wled_dashboard_page.dart',
    'LUMINA_SMART_PRESETS',
    'Name of a --dart-define build flag (bool.fromEnvironment). Build '
        'scripts pass it by this name.',
  ),
  Allowed.exact(
    'lib/features/users/manage_family_members_flag.dart',
    'LUMINA_MANAGE_FAMILY_MEMBERS',
    'Name of a --dart-define build flag (bool.fromEnvironment).',
  ),

  // -- Platform identifiers shared with native code -----------------------
  Allowed.exact(
    'lib/features/voice/siri_shortcut_service.dart',
    'com.nexgen.lumina/siri',
    'Method-channel name; must equal the one in '
        'ios/Runner/SiriShortcutsPlugin.swift.',
  ),
  Allowed.pattern(
    'lib/features/voice/siri_shortcut_service.dart',
    r'^com\.nexgen\.lumina\.'
        r'(applyScene|powerOn|powerOff|setBrightness|setColor)$',
    'NSUserActivity types. They must equal Info.plist NSUserActivityTypes, '
        'the Swift supportedTypes list and already-donated shortcuts.',
  ),
  Allowed.exact(
    'lib/features/voice/android_shortcut_service.dart',
    'com.nexgen.lumina/shortcuts',
    'Method-channel name; must equal the one in ShortcutManagerPlugin.kt.',
  ),
  Allowed.exact(
    'lib/features/voice/android_shortcut_service.dart',
    r'lumina://scene/apply?id=${}',
    'Deep-link URI on the lumina:// URL scheme, stored inside published '
        'and pinned launcher shortcuts.',
  ),
  Allowed.exact(
    'lib/features/voice/deep_link_service.dart',
    'lumina',
    'URL-scheme matcher (uri.scheme != "lumina"). The scheme is registered '
        'natively on both platforms and was not renamed.',
    after: 'uri.scheme !=',
  ),

  // -- Controller / bridge hardware names ---------------------------------
  Allowed.token(
    'lib/features/ble/wled_manual_setup.dart',
    'Lumina-XXXX',
    'The setup Wi-Fi network name a controller really broadcasts '
        '("Lumina-XXXX"). Firmware-defined, so the help line must show it '
        'as is. This copy is owned by another branch.',
  ),
  Allowed.token(
    'lib/features/site/help_center_screen.dart',
    'Lumina-XXXX',
    'The controller access-point name ("Lumina-XXXX") quoted in a help '
        'answer. Firmware-defined network name; copy owned by another '
        'branch.',
  ),
  Allowed.exact(
    'lib/services/bridge_discovery_service.dart',
    'Lumina-MOCK',
    'Simulated bridge device name, following the real "Lumina-XXXX" '
        'hardware naming pattern (demo / simulation mode).',
  ),
];

// ---------------------------------------------------------------------------
// Audit
// ---------------------------------------------------------------------------

class Finding {
  const Finding(this.path, this.line, this.literal);

  final String path;
  final int line;
  final String literal;

  @override
  String toString() => '$path:$line: $literal';
}

/// What one source file's scan produced. The two skip counters count only
/// literals that carry the old name, so a test can tell "skipped on purpose"
/// from "never seen".
class SourceAudit {
  final List<Finding> findings = <Finding>[];
  int literalCount = 0;
  int skippedInDirectives = 0;
  int skippedInLogging = 0;
}

String _display(String literal) {
  var oneLine = literal.replaceAll('\r', '').replaceAll('\n', r'\n');
  if (oneLine.length > 200) {
    oneLine = '${oneLine.substring(0, 200)}...';
  }
  return "'$oneLine'";
}

/// The line the old name is on (a multi-line literal starts earlier).
int _hitLine(ScannedLiteral literal) {
  final hit = _legacyNameAnyCase.firstMatch(literal.raw);
  if (hit == null || hit.start == 0) {
    return literal.line;
  }
  return literal.line +
      '\n'.allMatches(literal.raw.substring(0, hit.start)).length;
}

/// Scans one Dart source and reports every literal that carries the old name,
/// is not structurally skipped and is not on [allowlist]. Entries that match
/// something are added to [used].
SourceAudit auditDartSource(
  String path,
  String source,
  List<Allowed> allowlist, {
  Set<Allowed>? used,
}) {
  final audit = SourceAudit();
  final literals = DartLiteralScanner(source).scan();
  audit.literalCount = literals.length;
  final groups = <int, List<ScannedLiteral>>{};

  for (final literal in literals) {
    groups.putIfAbsent(literal.group, () => <ScannedLiteral>[]).add(literal);
    if (!containsLegacyName(literal.text)) {
      continue;
    }
    if (literal.context == LiteralContext.directive) {
      audit.skippedInDirectives++;
      continue;
    }
    if (literal.context == LiteralContext.logging) {
      audit.skippedInLogging++;
      continue;
    }
    var allowed = false;
    for (final entry in allowlist) {
      if (entry.matches(path, literal)) {
        allowed = true;
        used?.add(entry);
      }
    }
    if (allowed) {
      continue;
    }
    final masked = literal.text == literal.raw
        ? ''
        : '   (allowlist form: ${_display(literal.text)})';
    audit.findings.add(
        Finding(path, _hitLine(literal), '${_display(literal.raw)}$masked'));
  }

  // Adjacent literals are one string to Dart. Catch a name split across the
  // seam ('Lumi' 'na'), which no single piece would show.
  for (final pieces in groups.values) {
    if (pieces.length < 2 ||
        pieces.first.context != LiteralContext.code ||
        pieces.any((p) => containsLegacyName(p.text))) {
      continue;
    }
    final joined = pieces.map((p) => p.text).join();
    if (containsLegacyName(joined)) {
      audit.findings.add(Finding(path, pieces.first.line,
          '${_display(joined)}   (split across adjacent literals)'));
    }
  }

  audit.findings.sort((a, b) => a.line.compareTo(b.line));
  return audit;
}

String _relative(FileSystemEntity entity) => entity.path.replaceAll(r'\', '/');

List<File> _dartFilesUnder(String dir) {
  final files = Directory(dir)
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();
  files.sort((a, b) => _relative(a).compareTo(_relative(b)));
  return files;
}

String _report(String headline, Iterable<Object> lines) =>
    '$headline\n${lines.map((l) => '  $l').join('\n')}\n';

// ---------------------------------------------------------------------------
// Native / web helpers
// ---------------------------------------------------------------------------

/// Blanks XML / HTML comments, keeping line numbers intact.
String blankMarkupComments(String markup) => markup.replaceAllMapped(
    RegExp(r'<!--[\s\S]*?-->'), (m) => '\n' * '\n'.allMatches(m[0]!).length);

int _lineAt(String text, int offset) =>
    '\n'.allMatches(text.substring(0, offset)).length + 1;

/// The `<string>` that follows `<key>[key]</key>` in a plist.
String? plistString(String plist, String key) => RegExp(
        '<key>${RegExp.escape(key)}</key>\\s*<string>([^<]*)</string>')
    .firstMatch(plist)
    ?.group(1);

/// Old-name `<string>` values that are identifiers, not display text:
/// the `lumina` URL scheme and the `com.nexgen.lumina.<type>` NSUserActivity
/// types (which must match the Dart and Swift sides).
bool isPlistIdentifier(String value) =>
    value == 'lumina' ||
    RegExp(r'^com\.nexgen\.lumina\.[A-Za-z]+$').hasMatch(value);

/// `<string name="...">value</string>` resources, comments ignored.
Map<String, String> androidStringResources(String xml) {
  final out = <String, String>{};
  final element =
      RegExp(r'<string\s[^>]*\bname="([^"]+)"[^>]*>([\s\S]*?)</string>');
  for (final m in element.allMatches(blankMarkupComments(xml))) {
    out[m[1]!] = m[2]!;
  }
  return out;
}

const String _androidRes = 'android/app/src/main/res';

Map<String, String> _appStringResources() => androidStringResources(
    File('$_androidRes/values/strings.xml').readAsStringSync());

/// Resolves `@string/name` through strings.xml; any other value is literal.
String? _resolveAndroidLabel(String value, Map<String, String> strings) =>
    value.startsWith('@string/')
        ? strings[value.substring('@string/'.length)]
        : value;

void main() {
  group('branding constants', () {
    test('the display names are pinned', () {
      expect(kProductName, 'Nex-Gen Beyond');
      expect(kProductShortName, 'Beyond');
      expect(kAssistantName, 'Beyond AI');
      expect(kBrandBlueName, 'Nex-Gen Blue');
    });

    test('the assistant still answers to the old name and to the new one', () {
      expect(kAssistantAddressTokens, contains('lumina'));
      expect(kAssistantAddressTokens, contains('beyond'));
    });

    test('no display constant carries the old name', () {
      const display = <String, String>{
        'kProductName': kProductName,
        'kProductShortName': kProductShortName,
        'kAssistantName': kAssistantName,
        'kBridgeName': kBridgeName,
        'kBrandBlueName': kBrandBlueName,
      };
      for (final entry in display.entries) {
        expect(containsLegacyName(entry.value), isFalse,
            reason: '${entry.key} is "${entry.value}"');
      }
      // The one constant that IS the old name, kept for alias matching.
      expect(kLegacyProductName, 'Lumina');
    });
  });

  group('scanner self-test', () {
    SourceAudit auditOf(
      String source, {
      List<Allowed> allowlist = const <Allowed>[],
      String path = 'lib/sample.dart',
    }) =>
        auditDartSource(path, source, allowlist);

    List<Finding> findingsIn(
      String source, {
      List<Allowed> allowlist = const <Allowed>[],
      String path = 'lib/sample.dart',
    }) =>
        auditOf(source, allowlist: allowlist, path: path).findings;

    test('flags a user-visible literal and reports file, line and text', () {
      final findings = findingsIn(r'''
import 'package:flutter/material.dart';

Widget build() {
  return const Text('Welcome to Lumina');
}
''');
      expect(findings, hasLength(1));
      expect(findings.single.path, 'lib/sample.dart');
      expect(findings.single.line, 4);
      expect(findings.single.literal, contains('Welcome to Lumina'));
      expect(findings.single.toString(),
          "lib/sample.dart:4: 'Welcome to Lumina'");
    });

    test('ignores line, doc and nested block comments', () {
      final findings = findingsIn(r'''
// Text('Welcome to Lumina') is what the old screen said.
/// Lumina 'Welcome to Lumina'
/* 'Lumina' /* nested 'Lumina' */ still a comment 'Lumina' */
const greeting = 'Welcome'; // not 'Lumina'
''');
      expect(findings, isEmpty);
    });

    test('ignores import, export, part and library directives', () {
      final audit = auditOf(r'''
library;

import 'package:nexgen_command/features/ai/lumina_brain.dart';
import 'lumina_stub.dart' if (dart.library.io) 'lumina_io.dart';
export 'package:nexgen_command/lumina_ai/lumina_ai_service.dart'
    show LuminaAiService;
part 'lumina_part.dart';

const title = 'Beyond';
''');
      expect(audit.findings, isEmpty);
      // Skipped as directives, not merely overlooked: five file paths.
      expect(audit.skippedInDirectives, 5);
      expect(audit.skippedInLogging, 0);
    });

    test('a directive does not hide the declarations after it', () {
      final findings = findingsIn(r'''
import 'lumina_brain.dart';

const title = 'Lumina Studio';
''');
      expect(findings, hasLength(1));
      expect(findings.single.line, 3);
    });

    test('ignores arguments of logging calls', () {
      final audit = auditOf(r'''
void f(Object e, bool ok) {
  debugPrint('Lumina STT error: $e');
  debugPrint(
      'LuminaCalendar: first part '
      'second Lumina part ${ok ? 'Lumina yes' : 'no'}');
  print('LUMINA_STARTUP: $e');
  log('Lumina trace');
  developer.log('Lumina trace', name: 'Lumina');
  _log('Lumina repair step');
}
''');
      expect(audit.findings, isEmpty);
      // Skipped as log output, not merely overlooked: nine literals, counting
      // each adjacent piece and the one nested inside an interpolation.
      expect(audit.skippedInLogging, 9);
      expect(audit.skippedInDirectives, 0);
    });

    test('the logging skip ends with the call', () {
      final findings = findingsIn(r'''
void f() {
  debugPrint('Lumina log line');
  show('Ask Lumina');
  printer.print('Lumina receipt');
  debugPrint(run(() {
    return label('Lumina in a closure body');
  }));
}
''');
      expect(findings.map((f) => f.line), <int>[3, 4, 6]);
    });

    test('does not flag an allowlisted identifier, in its own file only', () {
      const allowlist = <Allowed>[
        Allowed.exact('lib/sample.dart', 'lumina_ai', 'stored source tag'),
      ];
      const source = r'''
const String kSourceTag = 'lumina_ai';
''';
      expect(findingsIn(source, allowlist: allowlist), isEmpty);
      expect(findingsIn(source), hasLength(1));
      expect(
          findingsIn(source, allowlist: allowlist, path: 'lib/other.dart'),
          hasLength(1));
    });

    test('an exact entry can be pinned to the code before the literal', () {
      const allowlist = <Allowed>[
        Allowed.exact('lib/sample.dart', 'Lumina', 'stored app field',
            after: "'app':"),
      ];
      final findings = findingsIn(r'''
final doc = <String, Object>{
  'app': 'Lumina',
  'title': 'Lumina',
};
''', allowlist: allowlist);
      expect(findings, hasLength(1));
      expect(findings.single.line, 3);
    });

    test('a token entry allows the token and nothing else', () {
      const allowlist = <Allowed>[
        Allowed.token('lib/sample.dart', 'Lumina-XXXX', 'network name'),
      ];
      expect(
          findingsIn(r'''
const help = 'Join the "Lumina-XXXX" network.';
''', allowlist: allowlist),
          isEmpty);
      expect(
          findingsIn(r'''
const help = 'Join the "Lumina-XXXX" network from Lumina.';
''', allowlist: allowlist),
          hasLength(1));
    });

    test('a pattern entry allows one identifier family', () {
      const allowlist = <Allowed>[
        Allowed.pattern('lib/sample.dart',
            r'^com\.nexgen\.lumina\.(powerOn|powerOff)$', 'activity types'),
      ];
      final findings = findingsIn(r'''
const a = 'com.nexgen.lumina.powerOn';
const b = 'com.nexgen.lumina.powerOff';
const c = 'com.nexgen.lumina.somethingElse';
''', allowlist: allowlist);
      expect(findings, hasLength(1));
      expect(findings.single.line, 3);
    });

    test('reads every quoting form', () {
      final findings = findingsIn(r"""
const a = "Lumina in double quotes";
const b = 'It\'s Lumina after an escaped quote';
const c = "say \"Lumina\" out loud";
const d = r'Lumina in a raw string \';
const e = '''
first line
Lumina on the third line of a triple-quoted string
''';
const f = 'plain';
""");
      expect(findings.map((f) => f.line), <int>[1, 2, 3, 4, 7]);
    });

    test('interpolated expressions are code, the text around them is prose',
        () {
      final findings = findingsIn(r'''
String a(Object luminaBrain) => '${luminaBrain.hashCode} is ready';
String b(String luminaName) => 'Hello $luminaName';
String c(String name) => 'Ask $name about Lumina';
String d(bool ok) => 'Now ${ok ? 'Lumina' : 'nothing'} is on';
String e(Map<String, String> m) => 'Value ${m['key']} from Lumina';
''');
      expect(findings.map((f) => f.line), <int>[3, 4, 5]);
      expect(findings[0].literal,
          contains(r"(allowlist form: 'Ask $_ about Lumina')"));
      expect(findings[2].literal,
          contains(r"(allowlist form: 'Value ${} from Lumina')"));
    });

    test('catches every casing and spelling of the name', () {
      for (final text in <String>[
        'Lumina',
        'lumina',
        'LUMINA',
        'Nex-Gen Lumina',
        'LuminaAI',
        'lumina_ai',
        'LUMINA_STARTUP',
        'com.nexgen.lumina/siri',
        'lumina://power/on',
        'askLuminaNow',
        'Lumina-XXXX',
      ]) {
        expect(containsLegacyName(text), isTrue, reason: text);
      }
    });

    test('does not flag ordinary words that contain the letters', () {
      for (final text in <String>[
        'Illuminate your home',
        'Roofline illumination',
        'illuminated',
        'Relative luminance',
        'LUMINANCE',
        'Luminous',
        'luminosity',
        'Holiday luminaries',
        'Each luminaire',
        'illuminatedRoof',
        'Beyond',
        '',
      ]) {
        expect(containsLegacyName(text), isFalse, reason: text);
      }
    });

    test('catches a name split across adjacent literals', () {
      final findings = findingsIn(r'''
const title = 'Welcome to Lumi'
    'na';
''');
      expect(findings, hasLength(1));
      expect(findings.single.line, 1);
      expect(findings.single.literal, contains('Welcome to Lumina'));
    });

    test('adjacent literals are checked piece by piece', () {
      final findings = findingsIn(r'''
const body = 'Thanks for choosing us. '
    'Lumina keeps your lights on schedule.';
''');
      expect(findings, hasLength(1));
      expect(findings.single.line, 2);
    });
  });

  group('lib/ user-visible strings', () {
    final used = <Allowed>{};
    final findings = <Finding>[];
    var files = 0;
    var literals = 0;

    setUpAll(() {
      for (final file in _dartFilesUnder('lib')) {
        final audit = auditDartSource(
            _relative(file), file.readAsStringSync(), kAllowlist,
            used: used);
        files++;
        literals += audit.literalCount;
        findings.addAll(audit.findings);
      }
    });

    test('the scan covered the app source', () {
      // Run from the package root, like every other source-scanning test.
      expect(files, greaterThan(100), reason: 'lib/ was not found');
      expect(literals, greaterThan(5000),
          reason: 'the scanner stopped finding string literals');
    });

    test('no user-visible string contains the old product name', () {
      if (findings.isNotEmpty) {
        fail(_report(
            '${findings.length} string literal(s) under lib/ still contain '
            'the old product name.\n'
            'If a person can read the text, build it from the constants in '
            'lib/branding.dart (kProductName, kProductShortName, '
            'kAssistantName, kBridgeName, kBrandBlueName).\n'
            'If it is an identifier that must keep its bytes, add an entry '
            'with a reason to kAllowlist in this file.',
            findings));
      }
    });

    test('every allowlist entry still matches a literal in the tree', () {
      final stale = kAllowlist.where((e) => !used.contains(e)).toList();
      if (stale.isNotEmpty) {
        fail(_report(
            '${stale.length} allowlist entr(y/ies) no longer match any '
            'literal. The literal was renamed, moved or removed: delete the '
            'entry (or update its file / text) so the allowlist stays tight.',
            stale));
      }
    });

    test('every allowlist entry names a real file, the old name and a reason',
        () {
      for (final entry in kAllowlist) {
        expect(entry.file, startsWith('lib/'), reason: '$entry');
        expect(File(entry.file).existsSync(), isTrue,
            reason: 'missing file for $entry');
        expect(containsLegacyName(entry.value), isTrue,
            reason: 'entry does not involve the old name: $entry');
        expect(entry.why.trim().length, greaterThanOrEqualTo(20),
            reason: 'entry needs a reason saying what it is and why it '
                'stays: $entry');
      }
    });
  });

  group('native and web display surfaces', () {
    test('iOS Info.plist: the bundle display names are the short name', () {
      final plist =
          blankMarkupComments(File('ios/Runner/Info.plist').readAsStringSync());
      expect(plistString(plist, 'CFBundleDisplayName'), kProductShortName);
      expect(plistString(plist, 'CFBundleName'), kProductShortName);
    });

    test('iOS Info.plist: no <string> shows the old name', () {
      final plist =
          blankMarkupComments(File('ios/Runner/Info.plist').readAsStringSync());
      final values = RegExp(r'<string>([\s\S]*?)</string>').allMatches(plist);
      expect(values, isNotEmpty);
      final offenders = <String>[];
      for (final m in values) {
        final value = m[1]!.trim();
        // Allowed: the `lumina` URL scheme and the com.nexgen.lumina.*
        // NSUserActivity types. Everything else (the permission prompts in
        // particular) is read by the user.
        if (containsLegacyName(value) && !isPlistIdentifier(value)) {
          offenders.add('ios/Runner/Info.plist:${_lineAt(plist, m.start)}: '
              '${_display(value)}');
        }
      }
      if (offenders.isNotEmpty) {
        fail(_report(
            'Info.plist <string> value(s) still contain the old product '
            'name:',
            offenders));
      }
    });

    test('the plist identifier exemption is narrow', () {
      expect(isPlistIdentifier('lumina'), isTrue);
      expect(isPlistIdentifier('com.nexgen.lumina.applyScene'), isTrue);
      expect(isPlistIdentifier('Lumina'), isFalse);
      expect(isPlistIdentifier('Nex-Gen Lumina uses the camera.'), isFalse);
      expect(isPlistIdentifier('com.nexgen.lumina.apply scene'), isFalse);
    });

    test('Android strings.xml: app_name is the short name', () {
      expect(_appStringResources()['app_name'], kProductShortName);
    });

    test('Android string resources: no value shows the old name', () {
      final offenders = <String>[];
      var seen = 0;
      final valueDirs = Directory(_androidRes)
          .listSync()
          .whereType<Directory>()
          .where((d) => _relative(d).split('/').last.startsWith('values'));
      for (final dir in valueDirs) {
        final xmlFiles = dir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.xml'));
        for (final file in xmlFiles) {
          final strings = androidStringResources(file.readAsStringSync());
          seen += strings.length;
          for (final entry in strings.entries) {
            if (containsLegacyName(entry.value)) {
              offenders.add('${_relative(file)}: ${entry.key} = '
                  '${_display(entry.value)}');
            }
          }
        }
      }
      expect(seen, greaterThan(0), reason: 'no <string> resources were read');
      if (offenders.isNotEmpty) {
        fail(_report(
            'Android string resource(s) still contain the old product name:',
            offenders));
      }
    });

    test('AndroidManifest.xml: labels are the short name, never the old one',
        () {
      final manifest = blankMarkupComments(
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync());
      final strings = _appStringResources();

      final appLabel =
          RegExp(r'<application\b[^>]*?\bandroid:label="([^"]*)"')
              .firstMatch(manifest)
              ?.group(1);
      expect(appLabel, isNotNull,
          reason: '<application> has no android:label');
      expect(_resolveAndroidLabel(appLabel!, strings), kProductShortName);

      final labels = RegExp(r'\bandroid:label="([^"]*)"')
          .allMatches(manifest)
          .map((m) => m[1]!)
          .toList();
      expect(labels, isNotEmpty);
      for (final label in labels) {
        final shown = _resolveAndroidLabel(label, strings);
        expect(shown, isNotNull, reason: '$label is not in strings.xml');
        expect(containsLegacyName(shown!), isFalse,
            reason: 'android:label="$label" shows "$shown"');
      }
    });

    test('shortcuts.xml: launcher shortcut labels never show the old name',
        () {
      final shortcuts = blankMarkupComments(
          File('$_androidRes/xml/shortcuts.xml').readAsStringSync());
      final strings = _appStringResources();
      final labels = RegExp(r'\bandroid:shortcut'
              r'(?:ShortLabel|LongLabel|DisabledMessage)="([^"]*)"')
          .allMatches(shortcuts)
          .map((m) => m[1]!)
          .toList();
      expect(labels, isNotEmpty, reason: 'no shortcut labels were read');
      for (final label in labels) {
        final shown = _resolveAndroidLabel(label, strings);
        expect(shown, isNotNull, reason: '$label is not in strings.xml');
        expect(containsLegacyName(shown!), isFalse,
            reason: 'shortcut label "$label" shows "$shown"');
      }
    });

    test('web/index.html: the title is the product name', () {
      final html =
          blankMarkupComments(File('web/index.html').readAsStringSync());
      final title =
          RegExp(r'<title>([^<]*)</title>').firstMatch(html)?.group(1);
      expect(title?.trim(), kProductName);
      // Names and descriptions in <meta content="..."> are shown by browsers
      // and home-screen installs too.
      for (final m in RegExp(r'\bcontent="([^"]*)"').allMatches(html)) {
        expect(containsLegacyName(m[1]!), isFalse,
            reason: 'web/index.html:${_lineAt(html, m.start)}: ${m[0]}');
      }
    });

    test('web/manifest.json: name and short_name are the product names', () {
      final manifest = jsonDecode(File('web/manifest.json').readAsStringSync())
          as Map<String, dynamic>;
      expect(manifest['name'], kProductName);
      expect(manifest['short_name'], kProductShortName);
      for (final entry in manifest.entries) {
        final value = entry.value;
        if (value is String) {
          expect(containsLegacyName(value), isFalse,
              reason: 'web/manifest.json "${entry.key}" is "$value"');
        }
      }
    });
  });
}
