// [gameDayRowsForRemovedTeam] — which upcoming Game Day rows go when a team
// is removed.
//
// A Game Day row does not carry a team id: the writer leaves `entryId` at the
// legacy `primary` and the team is the name at the front of the row's note.
// These pin how that note is read, the today boundary, and the two cases the
// picker refuses to guess at (a name two enabled teams share, and a row whose
// note names no team).

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/autopilot/game_day_autopilot_config.dart';
import 'package:nexgen_command/features/autopilot/game_day_autopilot_providers.dart';
import 'package:nexgen_command/features/schedule/calendar_entry.dart';
import 'package:nexgen_command/features/sports_alerts/models/sport_type.dart';

final _today = DateTime(2026, 12, 2);
const _past = '2026-11-27';
const _todayKey = '2026-12-02';
const _tomorrow = '2026-12-03';
const _later = '2026-12-06';

const _chiefs = 'Kansas City Chiefs';
const _royals = 'Kansas City Royals';
const _tigers = 'Missouri Tigers';

CalendarEntry _row(
  String dateKey,
  String? team, {
  String entryId = CalendarEntryId.legacy,
  CalendarEntryType type = CalendarEntryType.autopilot,
  String? sourceTag = CalendarEntrySourceTag.gameDay,
  bool away = false,
  String? note,
}) =>
    CalendarEntry(
      entryId: entryId,
      dateKey: dateKey,
      patternName: 'Team look',
      onTime: '18:00',
      offTime: '22:30',
      type: type,
      sourceTag: sourceTag,
      note: note ??
          (team == null
              ? null
              : '$team ${away ? '@' : 'vs'} Opponent — Game Day autopilot'),
    );

GameDayAutopilotConfig _config(
  String slug,
  String name, {
  bool enabled = true,
  SportType sport = SportType.nfl,
}) =>
    GameDayAutopilotConfig(
      teamSlug: slug,
      teamName: name,
      espnTeamId: '1',
      sport: sport,
      primaryColorValue: 0xFFCC0000,
      secondaryColorValue: 0xFFFFB612,
      enabled: enabled,
      createdAt: DateTime(2026, 9, 1),
      updatedAt: DateTime(2026, 9, 1),
    );

List<String> _dates(
        ({List<({String dateKey, String entryId})> toRemove, int leftUnattributed})
            picked) =>
    [for (final r in picked.toRemove) r.dateKey];

void main() {
  group('rows named for the removed team', () {
    test('today and later are picked; a past row is history and stays', () {
      final picked = gameDayRowsForRemovedTeam(
        entries: [
          _row(_past, _chiefs),
          _row(_todayKey, _chiefs),
          _row(_tomorrow, _chiefs, away: true),
          _row(_later, _chiefs),
        ],
        removedSlugs: {'nfl_chiefs'},
        removedTeamNames: {_chiefs},
        knownConfigs: [_config('nfl_chiefs', _chiefs)],
        todayStart: _today,
      );
      expect(_dates(picked), [_todayKey, _tomorrow, _later]);
      expect(picked.leftUnattributed, 0);
      expect(picked.toRemove.map((r) => r.entryId).toSet(),
          {CalendarEntryId.legacy},
          reason: 'the id handed to removeEntryById is the row\'s own');
    });

    test("another team's rows are not picked", () {
      final picked = gameDayRowsForRemovedTeam(
        entries: [
          _row(_tomorrow, _chiefs),
          _row(_later, _royals),
          _row(_todayKey, _royals, away: true),
        ],
        removedSlugs: {'nfl_chiefs'},
        removedTeamNames: {_chiefs},
        knownConfigs: [
          _config('nfl_chiefs', _chiefs),
          _config('mlb_royals', _royals, sport: SportType.mlb),
        ],
        todayStart: _today,
      );
      expect(_dates(picked), [_tomorrow]);
      expect(picked.leftUnattributed, 0,
          reason: 'a row that names another team is attributed, just not ours');
    });

    test('the name is compared the way Edit Profile compares it — case and '
        'punctuation do not matter', () {
      final picked = gameDayRowsForRemovedTeam(
        entries: [_row(_tomorrow, 'St. Louis Blues')],
        removedSlugs: {'nhl_blues'},
        removedTeamNames: {'st louis blues'},
        knownConfigs: const [],
        todayStart: _today,
      );
      expect(_dates(picked), [_tomorrow]);
    });

    test('the removed team still listed (the stream lags the delete) does not '
        'block its own rows', () {
      final picked = gameDayRowsForRemovedTeam(
        entries: [_row(_tomorrow, _chiefs)],
        removedSlugs: {'nfl_chiefs'},
        removedTeamNames: {_chiefs},
        // Still present and still enabled in the snapshot.
        knownConfigs: [_config('nfl_chiefs', _chiefs)],
        todayStart: _today,
      );
      expect(_dates(picked), [_tomorrow]);
    });
  });

  group('rows that are never picked', () {
    test("the customer's own entry, an edited Game Day row, a holiday and a "
        'Neighborhood Sync row stay, whatever their note says', () {
      final picked = gameDayRowsForRemovedTeam(
        entries: [
          _row(_tomorrow, _chiefs,
              entryId: 'user_1', type: CalendarEntryType.user, sourceTag: null),
          // "This game only" edit: type user, Game Day tag kept.
          _row(_tomorrow, _chiefs, type: CalendarEntryType.user),
          _row(_later, _chiefs,
              entryId: CalendarEntryId.holiday,
              type: CalendarEntryType.holiday,
              sourceTag: null),
          _row(_later, _chiefs,
              entryId: 'ns_1',
              sourceTag: CalendarEntrySourceTag.neighborhoodSync),
          _row(_later, _chiefs,
              entryId: 'gdg_1', sourceTag: CalendarEntrySourceTag.gameDayGroup),
        ],
        removedSlugs: {'nfl_chiefs'},
        removedTeamNames: {_chiefs},
        knownConfigs: const [],
        todayStart: _today,
      );
      expect(picked.toRemove, isEmpty);
      expect(picked.leftUnattributed, 0);
    });
  });

  group('a gd_<slug> entry id is honoured first', () {
    test('the id decides, not the note', () {
      final picked = gameDayRowsForRemovedTeam(
        entries: [
          _row(_tomorrow, _royals, entryId: 'gd_nfl_chiefs'),
          _row(_later, _chiefs, entryId: 'gd_mlb_royals'),
        ],
        removedSlugs: {'nfl_chiefs'},
        removedTeamNames: {_chiefs},
        knownConfigs: const [],
        todayStart: _today,
      );
      expect(picked.toRemove,
          [(dateKey: _tomorrow, entryId: 'gd_nfl_chiefs')]);
    });
  });

  group('a display name two teams share (college football + basketball)', () {
    final rows = [_row(_tomorrow, _tigers), _row(_later, _tigers)];

    test('the other sport is still enabled → the rows may be its, so they '
        'stay and are counted', () {
      final picked = gameDayRowsForRemovedTeam(
        entries: rows,
        removedSlugs: {'ncaa_missouri'},
        removedTeamNames: {_tigers},
        knownConfigs: [
          _config('ncaa_missouri', _tigers, sport: SportType.ncaaFB),
          _config('ncaamb_missouri', _tigers,
              sport: SportType.ncaaMB),
        ],
        todayStart: _today,
      );
      expect(picked.toRemove, isEmpty);
      expect(picked.leftUnattributed, 2);
    });

    test('the other sport exists but is NOT enabled → it writes no rows, so '
        'they are the removed team\'s', () {
      final picked = gameDayRowsForRemovedTeam(
        entries: rows,
        removedSlugs: {'ncaa_missouri'},
        removedTeamNames: {_tigers},
        knownConfigs: [
          _config('ncaamb_missouri', _tigers,
              enabled: false, sport: SportType.ncaaMB),
        ],
        todayStart: _today,
      );
      expect(_dates(picked), [_tomorrow, _later]);
      expect(picked.leftUnattributed, 0);
    });

    test('both sports removed in one gesture (Edit Profile) → the rows go',
        () {
      final picked = gameDayRowsForRemovedTeam(
        entries: rows,
        removedSlugs: {'ncaa_missouri', 'ncaamb_missouri'},
        removedTeamNames: {_tigers},
        // Both still in the lagging snapshot, both enabled.
        knownConfigs: [
          _config('ncaa_missouri', _tigers, sport: SportType.ncaaFB),
          _config('ncaamb_missouri', _tigers,
              sport: SportType.ncaaMB),
        ],
        todayStart: _today,
      );
      expect(_dates(picked), [_tomorrow, _later]);
    });

    test('team list not loaded → the catalogue decides: a name another '
        'catalogue team shares stays, a name no other team has goes', () {
      final shared = gameDayRowsForRemovedTeam(
        entries: rows,
        removedSlugs: {'ncaa_missouri'},
        removedTeamNames: {_tigers},
        knownConfigs: null,
        todayStart: _today,
      );
      expect(shared.toRemove, isEmpty);
      expect(shared.leftUnattributed, 2);

      final unique = gameDayRowsForRemovedTeam(
        entries: [_row(_tomorrow, _chiefs)],
        removedSlugs: {'nfl_chiefs'},
        removedTeamNames: {_chiefs},
        knownConfigs: null,
        todayStart: _today,
      );
      expect(_dates(unique), [_tomorrow]);
    });
  });

  group('a Game Day row whose note names no team', () {
    final rows = [
      _row(_tomorrow, null),
      _row(_later, null, note: 'Game Day autopilot'),
      _row(_past, null),
    ];

    test('no other team has an enabled doc → every upcoming one is cleared',
        () {
      final picked = gameDayRowsForRemovedTeam(
        entries: rows,
        removedSlugs: {'nfl_chiefs'},
        removedTeamNames: {_chiefs},
        knownConfigs: [
          _config('nfl_chiefs', _chiefs),
          _config('mlb_royals', _royals,
              enabled: false, sport: SportType.mlb),
        ],
        todayStart: _today,
      );
      expect(_dates(picked), [_tomorrow, _later]);
      expect(picked.leftUnattributed, 0);
    });

    test('another team is still enabled → they stay and are counted', () {
      final picked = gameDayRowsForRemovedTeam(
        entries: rows,
        removedSlugs: {'nfl_chiefs'},
        removedTeamNames: {_chiefs},
        knownConfigs: [_config('mlb_royals', _royals, sport: SportType.mlb)],
        todayStart: _today,
      );
      expect(picked.toRemove, isEmpty);
      expect(picked.leftUnattributed, 2, reason: 'the past row is not counted');
    });

    test('team list not loaded → they stay', () {
      final picked = gameDayRowsForRemovedTeam(
        entries: rows,
        removedSlugs: {'nfl_chiefs'},
        removedTeamNames: {_chiefs},
        knownConfigs: null,
        todayStart: _today,
      );
      expect(picked.toRemove, isEmpty);
      expect(picked.leftUnattributed, 2);
    });
  });
}
