import 'package:flutter/material.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';

/// Explore → Game Day Fan Zone → Local Schools.
///
/// Neighbourhood schools, names and colours only: no logo, no mascot, no
/// artwork, no league and no live score. A card is a plain palette leaf, so
/// tapping it opens the same tuner every Game Day team card opens
/// (ColorwayEffectSelectorPage) with these colours loaded.
///
/// Cards follow the NCAA school cards (ncaa_conferences.dart): two colours,
/// the same suggested effects, no speed or intensity override. A two-colour
/// card leaves the third colour slot empty, as theirs do; the payload
/// chokepoint sends it as off.
///
/// [LocalSchool.colors] go to the lights exactly as written here
/// (`teamColors` stays false). The controller's colour gamma 2.8 then lights
/// 255*(v/255)^2.8 per channel, and each value is chosen for that lit result. Sports team cards set it because their tables
/// hold brand hex that team_led_colors.dart recalibrates; these are not in
/// that table.
///
/// The folder is not a Game Day league: the Game Day team picker
/// (team_picker_folders.dart) only shows league folders, so it never lists
/// these cards, and Game Day's gating is untouched.
class LocalSchool {
  const LocalSchool(this.id, this.name, this.colors);

  /// Stable node id. Saved favourites and recents point at it, so it does not
  /// change when [name] does.
  final String id;
  final String name;
  final List<Color> colors;
}

/// Every local school, in folder order. One line per school: edit a line to
/// change a colour, add a line to add a school.
const List<LocalSchool> kLocalSchools = [
  LocalSchool('local_school_blue_springs_south', 'Blue Springs South', [Color(0xFF00B8FF), Color(0xFF0028C8)]), // electric blue, royal blue
  LocalSchool('local_school_william_bryant_elementary', 'William Bryant Elementary', [Color(0xFFBE0000), Color(0xFFBEC3D2)]), // maroon, grey/silver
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
            metadata: const {
              'suggestedEffects': [12, 41, 0], // Fade, Lighthouse, Solid (as NCAA)
            },
          ),
      ];

  /// The folder followed by its cards.
  static List<LibraryNode> buildHierarchy() => [folder, ...schoolNodes()];
}
