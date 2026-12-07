import 'package:flutter/material.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';

/// Explore → Game Day Fan Zone → Local Schools.
///
/// Neighbourhood schools, names and colours only: no logo, no mascot, no
/// artwork, no league and no live score. A card is a plain palette leaf, so
/// tapping it opens the same tuner every Game Day team card opens
/// (ColorwayEffectSelectorPage) with these colours loaded.
///
/// Each school has two cards, `<school> (2 Color)` and `<school> (3 Color)`.
/// The 2 Color card follows the NCAA school cards (ncaa_conferences.dart): two
/// colours, the same suggested effects, no speed or intensity override. It
/// leaves the third colour slot empty, as theirs do; the payload chokepoint
/// sends it as off. The 3 Color card is the same two colours with white
/// third, in the same rotation at the same weight (a card's colours carry no
/// weights), with the same effects. The 2 Color card keeps the school's
/// original id, so saved favourites and recents still open it; the 3 Color
/// card's id adds `_3_color`.
///
/// [LocalSchool.colors] go to the lights exactly as written here
/// (`teamColors` stays false, W is sent as 0). The controller's colour gamma
/// 2.8 then lights 255*(v/255)^2.8 per channel, and each value is chosen for
/// that lit result. Sports team cards set it because their tables hold brand
/// hex that team_led_colors.dart recalibrates; these are not in that table.
///
/// The brand targets are the owner's samples of each school's own artwork
/// (2026-12-04). The values chosen for them, and the lit result each gives
/// (test/data/local_schools_test.dart applies the gamma and checks it):
///  * A saturated colour (green, royal blue) takes team_led_colors.dart's LED
///    value for the nearest brand colour: the hue a fan names, off-hue
///    channels lit near zero, full value (`bri` owns brightness).
///  * Maroon, silver and white light at the brand colour's own share of white
///    light on a screen (sRGB decoded), so the three keep their on-screen
///    ratio: a maroon is a dark red and a silver a dimmed white, and only that
///    ratio says so. Maroon's green and blue are 0; silver and white are equal
///    RGB, so they light neutral (a card cannot set W).
///
/// The folder is not a Game Day league: the Game Day team picker
/// (team_picker_folders.dart) only shows league folders, so it never lists
/// these cards, and Game Day's gating is untouched.
class LocalSchool {
  const LocalSchool(this.id, this.school, this.name, this.colors,
      {this.keywords = const []});

  /// Stable node id. Saved favourites and recents point at it, so it does not
  /// change when [name] does.
  final String id;

  /// The school the card belongs to; each school has a 2 Color and a 3 Color
  /// card.
  final String school;

  /// The card's name: the school and its colour count.
  final String name;
  final List<Color> colors;

  /// Hidden search keywords (metadata 'keywords', as the golf themes carry):
  /// never shown, still found. Any word of the school's name already finds
  /// both its cards through [name].
  final List<String> keywords;
}

// Blue Springs South: green #2D9B52 and royal blue #1A4197.
//
// Green: the LED value of Gladbach Green #1E9E51, the nearest brand green
// (hue 144° against 140°). Lit 0,255,0: green, not lime (no red) or teal (the
// blue lights 0).
const Color _bssGreen = Color(0xFF00FF09);
// Royal blue: the LED value of Cubs Blue #0E3386, the nearest brand blue (hue
// 221.5° against 221.3°). Lit 0,11,255: royal blue, not purple (the red lights
// 0) or cyan (the green lights at 4 %).
const Color _bssRoyalBlue = Color(0xFF0552FF);

// William Bryant Elementary: maroon #64111E and silver #A7A8AB.
//
// Maroon: the brand red's screen light is 32/255. Lit 32,0,0: a deep dim red,
// its red at a third of the silver's level (a fourteenth of its luminance);
// green and blue 0.
const Color _wbMaroon = Color(0xFF7A0000);
// Silver: the brand silver's screen light is 99/255 (98.5, 99.9, 103.8),
// equalised so it lights neutral, not blue. Lit 99,99,99.
const Color _wbSilver = Color(0xFFB6B6B6);

// White, as the holiday palettes' whites: RGB white, W 0. Lit 255,255,255,
// 2.57 times the silver's light, so the William Bryant silver and white stay
// apart.
const Color _white = Color(0xFFFFFFFF);

/// Every Local Schools card, in folder order: each school's 2 Color card, then
/// its 3 Color card. Change a colour in its constant above, so both of a
/// school's cards change together.
const List<LocalSchool> kLocalSchools = [
  LocalSchool('local_school_blue_springs_south', 'Blue Springs South', 'Blue Springs South (2 Color)', [_bssGreen, _bssRoyalBlue], keywords: ['BSS']),
  LocalSchool('local_school_blue_springs_south_3_color', 'Blue Springs South', 'Blue Springs South (3 Color)', [_bssGreen, _bssRoyalBlue, _white], keywords: ['BSS']),
  LocalSchool('local_school_william_bryant_elementary', 'William Bryant Elementary', 'William Bryant Elementary (2 Color)', [_wbMaroon, _wbSilver]),
  LocalSchool('local_school_william_bryant_elementary_3_color', 'William Bryant Elementary', 'William Bryant Elementary (3 Color)', [_wbMaroon, _wbSilver, _white]),
];

/// The Local Schools folder's node id.
const String kLocalSchoolsFolderId = 'sports_local_schools';

class LocalSchoolsLibrary {
  LocalSchoolsLibrary._();

  /// The folder, last under Game Day Fan Zone (after Golf at 10).
  static const LibraryNode folder = LibraryNode(
    id: kLocalSchoolsFolderId,
    name: 'Local Schools',
    nodeType: LibraryNodeType.folder,
    parentId: LibraryCategoryIds.sports,
    sortOrder: 11,
  );

  /// One palette card per [kLocalSchools] entry, in that order.
  static List<LibraryNode> schoolNodes() => [
        for (var i = 0; i < kLocalSchools.length; i++)
          LibraryNode(
            id: kLocalSchools[i].id,
            name: kLocalSchools[i].name,
            nodeType: LibraryNodeType.palette,
            parentId: kLocalSchoolsFolderId,
            themeColors: kLocalSchools[i].colors,
            sortOrder: i,
            metadata: {
              'suggestedEffects': const [12, 41, 0], // Fade, Lighthouse, Solid (as NCAA)
              if (kLocalSchools[i].keywords.isNotEmpty)
                'keywords': kLocalSchools[i].keywords,
            },
          ),
      ];

  /// The folder followed by its cards.
  static List<LibraryNode> buildHierarchy() => [folder, ...schoolNodes()];
}
