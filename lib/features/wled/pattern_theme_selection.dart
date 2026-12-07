import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/app_colors.dart';
import 'package:nexgen_command/features/wled/pattern_models.dart';
import 'package:nexgen_command/features/wled/pattern_providers.dart';
import 'package:nexgen_command/features/schedule/schedule_off_warning.dart';
import 'package:nexgen_command/features/wled/wled_effects_catalog.dart'
    show WledEffectsCatalog;
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';
import 'package:nexgen_command/features/wled/pattern_repository.dart';
import 'package:nexgen_command/features/wled/colorway_effect_selector.dart';
import 'package:nexgen_command/theme.dart';
import 'package:nexgen_command/widgets/glass_app_bar.dart';
import 'package:nexgen_command/features/wled/pattern_grid_widgets.dart';
import 'package:nexgen_command/features/dashboard/widgets/channel_selector_bar.dart';
import 'package:nexgen_command/features/explore_patterns/ui/explore_design_system.dart';
import 'package:go_router/go_router.dart';
// Additional imports required by the full _CompactPatternItemCard implementation
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/wled/wled_payload_utils.dart';
import 'package:nexgen_command/features/wled/wled_service.dart' show rgbToRgbw;
import 'package:nexgen_command/features/wled/zone_providers.dart';
import 'package:nexgen_command/app_providers.dart';
import 'package:nexgen_command/features/neighborhood/widgets/sync_warning_dialog.dart';
import 'package:nexgen_command/features/design/apply_saved_design.dart';
import 'package:nexgen_command/features/design/design_card_route.dart';
import 'package:nexgen_command/features/design/design_models.dart';
import 'package:nexgen_command/features/design/design_deletion.dart';
import 'package:nexgen_command/features/design/design_providers.dart';
import 'package:nexgen_command/features/design/per_pixel_payload_guard.dart'
    show kPerPixelFavoritesPickerDetail, perPixelPickerRefusalMessage;
import 'package:nexgen_command/features/design/screens/design_detail_screen.dart';
import 'package:nexgen_command/features/design/manual_editor/manual_design_editor.dart';
import 'package:nexgen_command/features/schedule/schedule_models.dart'
    show kSchedulePresetKindApi;
import 'package:nexgen_command/features/wled/design_schedule_pick.dart';
import 'package:nexgen_command/features/schedule/design_api_preset.dart'
    show DesignScheduleEligibility;
import 'package:nexgen_command/features/wled/pattern_apply_gate.dart';
import 'package:nexgen_command/features/wled/usage_tracking_extension.dart';
import 'package:nexgen_command/shared/write_result.dart';

// ---------------------------------------------------------------------------
// Private helper widgets
// ---------------------------------------------------------------------------

class _ErrorState extends StatelessWidget {
  final String error;
  const _ErrorState({required this.error});
  @override
  Widget build(BuildContext context) => Center(child: Text(error));
}

class _CenteredText extends StatelessWidget {
  final String text;
  const _CenteredText(this.text);
  @override
  Widget build(BuildContext context) => Center(child: Text(text));
}

class _ColorDot extends StatelessWidget {
  final Color color;
  const _ColorDot({required this.color});
  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color, border: Border.all(color: NexGenPalette.matteBlack, width: 1)),
    );
  }
}

// ---------------------------------------------------------------------------
// ThemeSelectionScreen
// ---------------------------------------------------------------------------

/// Screen 3: Theme Selection for a Sub-Category
class ThemeSelectionScreen extends ConsumerWidget {
  final String categoryId;
  final String subCategoryId;
  final String? subCategoryName;
  const ThemeSelectionScreen({super.key, required this.categoryId, required this.subCategoryId, this.subCategoryName});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncSub = ref.watch(subCategoryByIdProvider(subCategoryId));
    return asyncSub.when(
      data: (sub) {
        if (sub == null) {
          return const Scaffold(body: _CenteredText('Sub-category not found'));
        }
        final colors = sub.themeColors;
        final asyncItems = ref.watch(patternGeneratedItemsBySubCategoryProvider(sub.id));
        return DefaultTabController(
          length: 4,
          child: Scaffold(
            appBar: GlassAppBar(
              title: Text(subCategoryName ?? sub.name),
              bottom: const TabBar(
                isScrollable: true,
                tabs: [
                  Tab(text: 'All'),
                  Tab(text: 'Elegant'),
                  Tab(text: 'Motion'),
                  Tab(text: 'Energy'),
                ],
              ),
            ),
            body: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: ChannelSelectorBar(
                    powerLayout: ChannelPowerLayout.sheet,
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: asyncItems.when(
                      data: (items) {
                        if (items.isEmpty) return const _CenteredText('No generated items');

                        List<PatternItem> filterBy(String vibe) {
                          if (vibe == 'All') return items;
                          return items.where((it) {
                            final fx = PatternRepository.effectIdFromPayload(it.wledPayload);
                            if (fx == null) return false;
                            final v = PatternRepository.vibeForFx(fx);
                            return v == vibe;
                          }).toList(growable: false);
                        }

                        final all = items;
                        final elegant = filterBy('Elegant');
                        final motion = filterBy('Motion');
                        final energy = filterBy('Energy');

                        Widget buildGrid(List<PatternItem> list) {
                          if (list.isEmpty) return const _CenteredText('No items for this vibe');
                          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              Text('Auto-generated patterns', style: Theme.of(context).textTheme.bodyLarge),
                              const SizedBox(width: 8),
                              Wrap(spacing: 6, children: colors.take(3).map((c) => _ColorDot(color: c)).toList(growable: false)),
                            ]),
                            const SizedBox(height: 12),
                            Expanded(
                              child: GridView.builder(
                                padding: EdgeInsets.only(bottom: navBarTotalHeight(context)),
                                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  crossAxisSpacing: 10,
                                  mainAxisSpacing: 10,
                                  childAspectRatio: 1.1,
                                ),
                                itemCount: list.length,
                                itemBuilder: (_, i) => _CompactPatternItemCard(item: list[i], themeColors: colors),
                              ),
                            ),
                          ]);
                        }

                        return TabBarView(children: [
                          buildGrid(all),
                          buildGrid(elegant),
                          buildGrid(motion),
                          buildGrid(energy),
                        ]);
                      },
                      error: (e, st) => _ErrorState(error: '$e'),
                      loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
      error: (e, st) => Scaffold(appBar: const GlassAppBar(), body: _ErrorState(error: '$e')),
      loading: () => const Scaffold(body: Center(child: CircularProgressIndicator(strokeWidth: 2))),
    );
  }
}

// ============================================================================
// LIBRARY BROWSER SCREEN
// ============================================================================

class LibraryBrowserScreen extends ConsumerStatefulWidget {
  final String? nodeId;
  final String? nodeName;
  final Color? parentAccent;
  final List<Color>? parentGradient;

  /// When non-null, the picker is operating in Game Day mode. Tapping
  /// a design will both apply it via WLED and persist it to the
  /// GameDayAutopilotConfig for [teamSlug] via the saveDesign method
  /// on gameDayAutopilotNotifierProvider. When null, the picker is
  /// operating as a general library browser (Explore mount) and design
  /// taps only apply to lights without persisting to any Game Day
  /// config.
  final String? teamSlug;

  /// When non-null, the browser is in SELECTION mode (e.g. the schedule
  /// pattern picker): tapping a saved design or committing a catalog design
  /// RETURNS it via this callback instead of applying to lights / Game Day.
  /// Threaded to the leaf ([ColorwayEffectSelectorPage]) and, for drill-down,
  /// to [LibraryNodeGrid] exactly like [teamSlug]. Null == normal browse.
  final void Function(LibraryDesignSelection selection)? onDesignSelected;

  /// SAVE mode's destination, for the leaf selector's commit button
  /// ("Save to Favorites", "Save to Game Day", "Save to schedule").
  final String? saveDestinationLabel;

  /// Seed for the leaf selector, so a picker opens on the destination's
  /// CURRENT design (the Game Day plan's effect) rather than a default.
  final int? initialEffectId;
  final int? initialSpeed;
  final int? initialIntensity;

  const LibraryBrowserScreen({
    super.key,
    this.nodeId,
    this.nodeName,
    this.parentAccent,
    this.parentGradient,
    this.teamSlug,
    this.onDesignSelected,
    this.saveDestinationLabel,
    this.initialEffectId,
    this.initialSpeed,
    this.initialIntensity,
  });

  @override
  ConsumerState<LibraryBrowserScreen> createState() => _LibraryBrowserScreenState();
}

class _LibraryBrowserScreenState extends ConsumerState<LibraryBrowserScreen> {
  /// Resets the mood filter. Captured while `ref` is valid so [dispose] can
  /// run it without touching `ref`.
  late final void Function() _clearMoodFilter;

  bool _isPaletteView = false;

  /// One-shot guard so the saved-design intercept fires its post-frame apply
  /// + pop exactly once per mount. Without this, rebuilds during the async
  /// apply would re-schedule the callback and stack snackbars / double-pop.
  bool _savedDesignApplyKicked = false;

  @override
  void initState() {
    super.initState();
    final moodFilter = ref.read(selectedMoodFilterProvider.notifier);
    _clearMoodFilter = () => moodFilter.state = null;
  }

  @override
  void dispose() {
    if (_isPaletteView) {
      // Reset mood filter when leaving a palette view. The microtask
      // defers the state mutation past dispose() to avoid modifying
      // providers during the dispose tree (downstream rebuilds mid-
      // teardown). But the microtask body must NOT touch `ref` — by the
      // time it runs the widget is gone and `ref` is dead, throwing
      // "Cannot use ref after the widget was disposed" (StateError —
      // observed as #84 save-design crash, /debug_errors/ doc
      // NxZSc4Xlo5iAalrPYMuf). Capture the notifier here (while `ref`
      // is valid); the notifier itself is owned by Riverpod's
      // ProviderContainer, independent of this widget's lifecycle, so
      // mutating it from the microtask is safe.
      // Captured in initState, NOT read here: by the time dispose() runs the
      // element is already marked disposed, so `ref.read` throws the very
      // StateError this block was written to avoid (seen tearing down the
      // browser in test/features/game_day/entry_point_wiring_test.dart).
      final clear = _clearMoodFilter;
      Future.microtask(clear);
    }
    super.dispose();
  }

  /// Selection-mode handler: resolve the saved
  /// design and hand it back via [LibraryBrowserScreen.onDesignSelected] (its
  /// RAW payload) WITHOUT applying it. The callback owns dismissing the picker.
  Future<void> _returnSavedDesignSelection(String? designId) async {
    if (!mounted) return;
    final cb = widget.onDesignSelected;
    if (cb == null) return;
    if (designId == null || designId.isEmpty) {
      if (context.canPop()) context.pop();
      return;
    }
    final designs =
        ref.read(designsStreamProvider).valueOrNull ?? const <CustomDesign>[];
    CustomDesign? match;
    for (final d in designs) {
      if (d.id == designId) {
        match = d;
        break;
      }
    }
    if (match == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Design not found')),
      );
      if (context.canPop()) context.pop();
      return;
    }
    // A POSITIONAL design (painted / AI-composed) cannot be handed to a
    // schedule or a Game Day slot. Both replay their stored payload
    // UNATTENDED through a WLED preset, and a preset stores segment settings,
    // not the pixel buffer — so the picture is lost at save time and what
    // fires later is the bare base (dark, for a painted design). This picker
    // used to hand back the lossy effect-shaped payload instead (first three
    // colours, positions dropped, fx:83 — audit F3), which scheduled a look
    // the user never made. Refuse plainly rather than schedule the wrong
    // thing; the design still applies faithfully from My Designs.
    // Roofline slice 1, item 4: the sentence names the destination (Game
    // Day has its own), and the plan write refuses the same payload itself
    // (game_day_design_write.dart), so this is the early word, not the gate.
    //
    // Roofline slice 2 (A2): the SCHEDULE destination never reaches this
    // handler with a painted design — the card builder routes it to
    // _ScheduleDesignGate, which decides in place and hands an allowed
    // design back itself. This branch is the other destinations' word.
    if (match.isPositional) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(perPixelPickerRefusalMessage(
              match.name, widget.saveDestinationLabel)),
          duration: const Duration(seconds: 7),
        ));
      return; // stay in the picker so another design can be chosen
    }
    cb(LibraryDesignSelection(
      id: match.id,
      name: match.name,
      wledPayload: match.toWledPayload(),
    ));
  }

  /// Roofline slice 2 — the repair a too-detailed design is offered: the
  /// paint editor over the live buses (the same door the detail screen's Edit
  /// opens). Pushed on the root navigator, above the picker.
  Future<void> _openDesignEditor(CustomDesign design) async {
    if (!mounted) return;
    await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
      builder: (_) => Scaffold(
        backgroundColor: NexGenPalette.matteBlack,
        appBar: GlassAppBar(title: Text('Edit ${design.name}')),
        body: ManualDesignEditor(initialDesign: design),
      ),
    ));
  }

  /// Quick actions for a My Designs row. Returns null for anything else, so
  /// no catalog card ever grows an overflow button.
  ///
  /// Apply lives here so ONE-TAP apply survives the move to a detail screen —
  /// tapping the row now browses, and this menu is the fast path. Duplicate
  /// and Rename are deliberately detail-screen-only: they need a name field
  /// and a place to land.
  List<LibraryNodeAction>? _savedDesignActions(LibraryNode node) {
    if (widget.onDesignSelected != null || widget.teamSlug != null) return null;
    if (node.metadata?['isSavedDesign'] != true) return null;
    final designId = node.metadata?['sourceDesignId'] as String?;
    if (designId == null || designId.isEmpty) return null;
    return [
      LibraryNodeAction(
        label: 'Apply',
        icon: Icons.play_arrow_rounded,
        onSelected: () => _applyDesignById(designId),
      ),
      LibraryNodeAction(
        label: 'Delete',
        icon: Icons.delete_outline_rounded,
        isDestructive: true,
        onSelected: () => _deleteDesignById(designId),
      ),
    ];
  }

  CustomDesign? _resolveDesign(String designId) {
    final designs =
        ref.read(designsStreamProvider).valueOrNull ?? const <CustomDesign>[];
    for (final d in designs) {
      if (d.id == designId) return d;
    }
    return null;
  }

  Future<void> _applyDesignById(String designId) async {
    final design = _resolveDesign(designId);
    if (design == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Design not found')),
        );
      }
      return;
    }
    // Same canonical routine the detail screen's Apply button calls.
    await applySavedDesign(context, ref, design);
  }

  Future<void> _deleteDesignById(String designId) async {
    final design = _resolveDesign(designId);
    if (design == null) return;
    await confirmAndDeleteDesign(context, ref, design);
  }

  @override
  Widget build(BuildContext context) {
    final nodeAsync = widget.nodeId != null
        ? ref.watch(libraryNodeByIdProvider(widget.nodeId!))
        : const AsyncValue<LibraryNode?>.data(null);
    final childrenAsync = ref.watch(libraryChildNodesProvider(widget.nodeId));
    final ancestorsAsync = widget.nodeId != null
        ? ref.watch(libraryAncestorsProvider(widget.nodeId!))
        : const AsyncValue<List<LibraryNode>>.data([]);

    final displayName = widget.nodeName ?? nodeAsync.whenOrNull(data: (n) => n?.name) ?? 'Design Library';
    final folderTheme = getFolderTheme(displayName);
    final gradientColors = widget.parentGradient ?? folderTheme.gradientColors;

    return PopScope(
      onPopInvokedWithResult: (didPop, result) {
        if (_isPaletteView && didPop) {
          ref.read(selectedMoodFilterProvider.notifier).state = null;
        }
      },
      child: Scaffold(
        backgroundColor: ExploreDesignTokens.backgroundBase,
        appBar: AppBar(
          backgroundColor: const Color(0xFF0E0E1A),
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white, size: 20),
            onPressed: () => context.pop(),
          ),
          title: Text(
            displayName,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 20),
            overflow: TextOverflow.ellipsis,
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(3),
            child: Container(
              height: 3,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: gradientColors.length >= 2
                      ? gradientColors
                      : [gradientColors.first, gradientColors.first.withValues(alpha: 0.4)],
                ),
              ),
            ),
          ),
        ),
        body: Column(
          children: [
            if (widget.nodeId != null)
              ancestorsAsync.when(
                data: (ancestors) {
                  final crumbs = [
                    'Library',
                    ...ancestors.map((a) => a.name),
                    if (widget.nodeName != null) widget.nodeName!,
                  ];
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: BreadcrumbTrail(crumbs: crumbs),
                  );
                },
                loading: () => const SizedBox.shrink(),
                error: (_, __) => const SizedBox.shrink(),
              ),
            Expanded(
              child: childrenAsync.when(
                data: (children) {
                  return nodeAsync.when(
                    data: (node) {
                      // Saved-design intercept (#62): when the resolved
                      // node carries the `isSavedDesign` metadata flag, do
                      // NOT route through ColorwayEffectSelectorPage —
                      // saved designs are already fully-configured payloads
                      // and don't need a palette/effect tuner.
                      //
                      // BROWSE mode now renders DesignDetailScreen here.
                      // Previously this returned a bare spinner and ran
                      // applySavedDesign + pop from a post-frame callback,
                      // which consumed the only route that could host a
                      // detail card and made the surface apply-only with no
                      // edit / rename / delete (audit/MY_DESIGNS_AUDIT.md
                      // §3.1, §8). Apply is now a button on that screen and
                      // still calls the SAME applySavedDesign routine —
                      // there is no second apply path.
                      //
                      // SELECTION mode is unchanged: the schedule / Game Day
                      // pickers still want the design HANDED BACK, not
                      // browsed, so they keep the post-frame return.
                      if (node != null &&
                          node.metadata?['isSavedDesign'] == true) {
                        final designId =
                            node.metadata?['sourceDesignId'] as String?;
                        if (widget.onDesignSelected != null) {
                          // Row 92: a per-pixel design cannot be handed to a
                          // schedule or Game Day. The picker used to show a
                          // spinner that never resolved while a snackbar said
                          // so; it now says so in place, with a way back.
                          //
                          // Roofline slice 2 (A2): for the SCHEDULE
                          // destination a painted design CAN be scheduled —
                          // as the API-command preset the sync writes — when
                          // the owner's gates pass (design_schedule_pick.dart:
                          // stamped, on the LAN, the live layout fits the
                          // stamp, a proven firmware and model, under the
                          // caps). The gate decides IN PLACE: allowed hands
                          // the design back once; refused shows the gate's
                          // own sentence here, with a way back. Every other
                          // destination keeps row 92's card exactly.
                          final pending = _resolveDesign(designId ?? '');
                          if (pending != null && pending.isPositional) {
                            if (widget.saveDestinationLabel?.toLowerCase() ==
                                'schedule') {
                              return _ScheduleDesignGate(
                                key: ValueKey(
                                    'schedule-design-gate-${pending.id}'),
                                design: pending,
                                onAllowed: widget.onDesignSelected!,
                                onOpenEditor: _openDesignEditor,
                              );
                            }
                            // Favorites gets its own reason (build 132); the
                            // timer sentence is the schedule's, and Game Day
                            // keeps it as before.
                            return _PerPixelNotSelectable(
                              designName: pending.name,
                              detail: widget.saveDestinationLabel
                                          ?.toLowerCase() ==
                                      'favorites'
                                  ? kPerPixelFavoritesPickerDetail
                                  : null,
                            );
                          }
                          if (!_savedDesignApplyKicked) {
                            _savedDesignApplyKicked = true;
                            WidgetsBinding.instance
                                .addPostFrameCallback((_) async {
                              _returnSavedDesignSelection(designId);
                            });
                          }
                          return const Center(
                              child: CircularProgressIndicator());
                        }
                        if (designId == null || designId.isEmpty) {
                          return const Center(
                            child: Text('Design not found',
                                style: TextStyle(color: Colors.white70)),
                          );
                        }
                        // A saved design opens the SAME tuner as an Explore
                        // card — its effect, speed, intensity and layout,
                        // live, with Apply and "Save to design" — whenever
                        // that page can show it unchanged. Item C opened only
                        // Pattern Editor designs here; build 132 opens every
                        // effect design whose channels share ONE look. The
                        // page's "Save to design" writes one look to every
                        // channel, so channels that differ, painted and AI
                        // designs, and a Solid colour keep the detail screen
                        // (design_card_route.dart).
                        final savedDesign = _resolveDesign(designId);
                        if (savedDesign != null &&
                            designOpensOnCardPage(savedDesign)) {
                          return ColorwayEffectSelectorPage.forDesign(
                            key: ValueKey('design-tuner-$designId'),
                            design: savedDesign,
                          );
                        }
                        // embedded: this Scaffold already provides the app
                        // bar (titled with the design name) and the
                        // breadcrumb above. Without the flag the detail screen
                        // rendered its OWN Scaffold + GlassAppBar underneath
                        // ours — a second header carrying the same title.
                        return DesignDetailScreen(
                            designId: designId, embedded: true);
                      }
                      if (node != null && node.isPalette) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted && !_isPaletteView) {
                            setState(() => _isPaletteView = true);
                          }
                        });
                        return ColorwayEffectSelectorPage(
                          paletteNode: node,
                          onDesignSelected: widget.onDesignSelected,
                          saveDestinationLabel: widget.saveDestinationLabel,
                          initialEffectId: widget.initialEffectId,
                          initialSpeed: widget.initialSpeed,
                          initialIntensity: widget.initialIntensity,
                        );
                      }
                      if (widget.nodeId == LibraryCategoryIds.architectural) {
                        return Column(
                          children: [
                            const _KelvinReferenceChart(),
                            Expanded(child: LibraryNodeGrid(children: children, parentAccent: widget.parentAccent, parentGradient: widget.parentGradient, folderAspectRatio: 2.2, teamSlug: widget.teamSlug, onDesignSelected: widget.onDesignSelected, saveDestinationLabel: widget.saveDestinationLabel)),
                          ],
                        );
                      }
                      return LibraryNodeGrid(
                        children: children,
                        parentAccent: widget.parentAccent,
                        parentGradient: widget.parentGradient,
                        teamSlug: widget.teamSlug,
                        onDesignSelected: widget.onDesignSelected,
                        saveDestinationLabel: widget.saveDestinationLabel,
                        // Opt-in row actions, My Designs BROWSE mode only.
                        // Catalog folders and every picker pass null and
                        // render exactly as before — the three card builders
                        // are shared across all of Explore, so this must not
                        // become unconditional (audit §2b.4).
                        actionsBuilder: _savedDesignActions,
                        // #85 companion: meaningful empty-state when the My
                        // Designs surface is reached but no designs exist yet.
                        // The surface is always rendered (no longer gated on
                        // designs.isNotEmpty) so the user sees the category
                        // and the next-step guidance, not a missing folder.
                        // Names controls that exist (foundation walk B6: there
                        // is no "Save Custom" anywhere).
                        emptyMessage: widget.nodeId == kMyDesignsCategoryId
                            ? 'No saved designs yet.\n\nOpen any pattern in '
                                'Explore, tap the tune icon to edit it, then '
                                'tap SAVE. Or on Home, open Adjust Pattern '
                                'and tap "Save As Custom Pattern".'
                            : null,
                      );
                    },
                    loading: () => const ExploreShimmerGrid(crossAxisCount: 2, itemCount: 6),
                    error: (_, __) => LibraryNodeGrid(children: children, parentAccent: widget.parentAccent, parentGradient: widget.parentGradient, teamSlug: widget.teamSlug, onDesignSelected: widget.onDesignSelected, saveDestinationLabel: widget.saveDestinationLabel),
                  );
                },
                loading: () => const ExploreShimmerGrid(crossAxisCount: 2, itemCount: 6),
                error: (err, __) => Center(
                  child: Text('Unable to load content', style: TextStyle(color: ExploreDesignTokens.textSecondary)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Roofline slice 2 (A2) — a painted design in the SCHEDULE picker. The
/// owner's gates (design_schedule_pick.dart) decide IN PLACE: a spinner while
/// the verdict is pending (one firmware read on the LAN); allowed → the
/// design is handed back ONCE through [onAllowed] with the API body the sync
/// will write (the callback owns dismissing the picker); refused → the
/// gate's own sentence under row 92's title, a way back, and the editor when
/// the gate offers it (a body over the caps). Nothing is handed back on a
/// refusal.
class _ScheduleDesignGate extends ConsumerStatefulWidget {
  const _ScheduleDesignGate({
    super.key,
    required this.design,
    required this.onAllowed,
    required this.onOpenEditor,
  });

  final CustomDesign design;
  final void Function(LibraryDesignSelection selection) onAllowed;
  final void Function(CustomDesign design) onOpenEditor;

  @override
  ConsumerState<_ScheduleDesignGate> createState() =>
      _ScheduleDesignGateState();
}

class _ScheduleDesignGateState extends ConsumerState<_ScheduleDesignGate> {
  late final Future<DesignScheduleEligibility> _verdict;
  bool _handedBack = false;

  @override
  void initState() {
    super.initState();
    _verdict = designSchedulePickVerdict(ref.read, widget.design);
  }

  @override
  Widget build(BuildContext context) {
    final design = widget.design;
    return FutureBuilder<DesignScheduleEligibility>(
      future: _verdict,
      builder: (context, snap) {
        if (snap.hasError) {
          return _PerPixelNotSelectable(designName: design.name);
        }
        final verdict = snap.data;
        if (verdict == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (verdict.allowed) {
          if (!_handedBack) {
            _handedBack = true;
            final body = verdict.body!;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              widget.onAllowed(LibraryDesignSelection(
                id: design.id,
                name: design.name,
                wledPayload: body,
                designId: design.id,
                presetKind: kSchedulePresetKindApi,
              ));
            });
          }
          return const Center(child: CircularProgressIndicator());
        }
        return _PerPixelNotSelectable(
          designName: design.name,
          detail: verdict.message ??
              perPixelPickerRefusalMessage(design.name, 'schedule'),
          onOpenEditor:
              verdict.offersEditor ? () => widget.onOpenEditor(design) : null,
        );
      },
    );
  }
}

/// Row 92 — shown in place of the never-ending spinner when a schedule or Game
/// Day picker lands on a per-pixel design. [detail] replaces the generic
/// sentence when a gate has a more exact one (A2); [onOpenEditor] adds the
/// editor when that gate offers it.
class _PerPixelNotSelectable extends StatelessWidget {
  final String designName;
  final String? detail;
  final VoidCallback? onOpenEditor;
  const _PerPixelNotSelectable({
    required this.designName,
    this.detail,
    this.onOpenEditor,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.grid_on_rounded,
                color: NexGenPalette.textMedium, size: 40),
            const SizedBox(height: 12),
            Text(
              '"$designName" is a per-pixel design',
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              detail ??
                  "Your controller's timers can replay colours and effects, "
                      'not a painted picture, so this one can\'t be chosen '
                      'here. You can still apply it any time from My Designs.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: NexGenPalette.textMedium, fontSize: 13),
            ),
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey('per-pixel-choose-another'),
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('Choose another design'),
            ),
            if (onOpenEditor != null) ...[
              const SizedBox(height: 8),
              TextButton(
                key: const ValueKey('per-pixel-open-editor'),
                onPressed: onOpenEditor,
                child: const Text('Open editor'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _KelvinReferenceChart extends StatelessWidget {
  const _KelvinReferenceChart();

  static Color _kelvinToColor(int kelvin) {
    final temp = kelvin / 100.0;
    double r, g, b;
    if (temp <= 66) { r = 255; } else { r = (329.698727446 * pow(temp - 60, -0.1332047592)).clamp(0, 255); }
    if (temp <= 66) { g = (99.4708025861 * log(temp) - 161.1195681661).clamp(0, 255); } else { g = (288.1221695283 * pow(temp - 60, -0.0755148492)).clamp(0, 255); }
    if (temp >= 66) { b = 255; } else if (temp <= 19) { b = 0; } else { b = (138.5177312231 * log(temp - 10) - 305.0447927307).clamp(0, 255); }
    return Color.fromARGB(255, r.round(), g.round(), b.round());
  }

  static const _stops = [
    (kelvin: 2000, label: '2000K', name: 'Candle'),
    (kelvin: 2700, label: '2700K', name: 'Warm'),
    (kelvin: 3000, label: '3000K', name: ''),
    (kelvin: 3500, label: '3500K', name: 'Soft'),
    (kelvin: 4000, label: '4000K', name: 'Neutral'),
    (kelvin: 4500, label: '4500K', name: ''),
    (kelvin: 5000, label: '5000K', name: 'Day'),
    (kelvin: 5500, label: '5500K', name: ''),
    (kelvin: 6500, label: '6500K', name: 'Moon'),
  ];

  @override
  Widget build(BuildContext context) {
    final gradientColors = <Color>[];
    final gradientStops = <double>[];
    const minK = 2000;
    const maxK = 6500;
    for (var k = minK; k <= maxK; k += 250) {
      gradientColors.add(_kelvinToColor(k));
      gradientStops.add((k - minK) / (maxK - minK));
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.thermostat, color: NexGenPalette.textSecondary, size: 14),
              const SizedBox(width: 6),
              Text(
                'Color Temperature Reference',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: NexGenPalette.textSecondary,
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 32,
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: gradientColors, stops: gradientStops),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: NexGenPalette.line, width: 0.5),
              ),
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 32,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final totalWidth = constraints.maxWidth;
                return Stack(
                  clipBehavior: Clip.none,
                  children: _stops.map((stop) {
                    final fraction = (stop.kelvin - minK) / (maxK - minK);
                    final left = fraction * totalWidth;
                    return Positioned(
                      left: left - 18,
                      top: 0,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(stop.label, style: const TextStyle(color: Colors.white, fontSize: 8, fontWeight: FontWeight.w600)),
                          if (stop.name.isNotEmpty)
                            Text(stop.name, style: TextStyle(color: NexGenPalette.textSecondary, fontSize: 7)),
                        ],
                      ),
                    );
                  }).toList(),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// _CompactPatternItemCard — full effect-aware implementation
// Previously this was a stub that only rendered a static themeColors gradient.
// Now it reads the actual WLED payload (effect ID, speed, colors) and renders
// _EffectPreviewStrip so the card accurately previews the assigned motion effect.
// ---------------------------------------------------------------------------

class _CompactPatternItemCard extends ConsumerWidget {
  final PatternItem item;
  final List<Color> themeColors;
  const _CompactPatternItemCard({required this.item, required this.themeColors});

  /// The controller's own name for [effectId] (#167 — a local table named a
  /// different effect for 16 of its 23 ids).
  static String _effectDisplayName(int effectId) =>
      WledEffectsCatalog.getById(effectId)?.name ?? 'Effect';

  static double _speedFromPayload(Map<String, dynamic> payload) {
    try {
      final seg = payload['seg'];
      if (seg is List && seg.isNotEmpty) {
        final first = seg.first;
        if (first is Map) {
          final sx = first['sx'];
          if (sx is num) return sx.toDouble();
        }
      }
    } catch (e) {
      debugPrint('Error in ThemePatternCard _speedFromPayload: $e');
    }
    return 128;
  }

  static List<Color> _colorsFromPayload(Map<String, dynamic> payload) {
    try {
      final seg = payload['seg'];
      if (seg is List && seg.isNotEmpty) {
        final first = seg.first;
        if (first is Map) {
          final col = first['col'];
          if (col is List) {
            final result = <Color>[];
            for (final c in col) {
              if (c is List && c.length >= 3) {
                result.add(Color.fromARGB(
                  255,
                  (c[0] as num).toInt().clamp(0, 255),
                  (c[1] as num).toInt().clamp(0, 255),
                  (c[2] as num).toInt().clamp(0, 255),
                ));
              }
            }
            if (result.isNotEmpty) return result;
          }
        }
      }
    } catch (e) {
      debugPrint('Error in ThemePatternCard _colorsFromPayload: $e');
    }
    return const [Colors.white];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final effectId = PatternRepository.effectIdFromPayload(item.wledPayload) ?? 0;
    // Use actual colors from the WLED payload — not the subcategory themeColors.
    // themeColors represents the team/theme palette but the payload already has
    // the exact colors baked in (possibly the same, possibly a subset/variation).
    final displayColors = _colorsFromPayload(item.wledPayload);
    final speed = _speedFromPayload(item.wledPayload);
    final effectName = _effectDisplayName(effectId);

    return InkWell(
      onTap: () => _handleTap(context, ref, effectId),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        decoration: BoxDecoration(
          color: NexGenPalette.matteBlack,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: NexGenPalette.line.withValues(alpha: 0.6)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Effect preview strip — reflects actual effect motion + colors
            Expanded(
              flex: 3,
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
                child: _EffectPreviewStrip(
                  colors: displayColors,
                  effectId: effectId,
                  speed: speed,
                ),
              ),
            ),
            // Name + effect badge
            Expanded(
              flex: 2,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      displayColors.first.withValues(alpha: 0.15),
                      NexGenPalette.matteBlack,
                    ],
                  ),
                  borderRadius: const BorderRadius.vertical(bottom: Radius.circular(9)),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      item.name,
                      style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w600, color: Colors.white, height: 1.1),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 2),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: displayColors.first.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        effectName,
                        style: TextStyle(fontSize: 7, fontWeight: FontWeight.w500, color: Colors.white.withValues(alpha: 0.9)),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleTap(BuildContext context, WidgetRef ref, int effectId) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final shouldProceed = await SyncWarningDialog.checkAndProceed(context, ref);
    if (!shouldProceed || !context.mounted) return;

    // Solid effect with multiple theme colors — let user pick which one
    if (effectId == 0 && themeColors.length > 1) {
      final selectedColor = await _showSolidColorPicker(context, themeColors);
      if (selectedColor == null || !context.mounted) return;
      final payload = Map<String, dynamic>.from(item.wledPayload);
      final seg = payload['seg'];
      if (seg is List && seg.isNotEmpty) {
        final s0 = Map<String, dynamic>.from(seg.first as Map);
        s0['col'] = [rgbToRgbw(selectedColor.red, selectedColor.green, selectedColor.blue, forceZeroWhite: true)];
        payload['seg'] = [s0];
      }
      await _apply(context, ref, container, payload);
      return;
    }
    await _apply(context, ref, container, Map<String, dynamic>.from(item.wledPayload));
  }

  /// The theme card's ONE apply. Rows 1, 20, 21:
  ///  * a closed channel gate is explained, never a silent return;
  ///  * after the write, the preview follows the as-sent payload ONLY. The old
  ///    "sync local state" helper called setBrightness / setSpeed / setColor —
  ///    three more DEVICE writes — and setColor re-sent colour 1 alone, which
  ///    the wire pads to three slots with black: a 2- or 3-colour theme was
  ///    replaced by its first colour right after "Applied";
  ///  * the payload states `on: true` and a brightness — the house's own
  ///    current level — because a theme payload carried neither, so tapping a
  ///    card while the house was off lit nothing under an "Applied" toast.
  ///    Stating the current level (not a catalogue one) is what lets the house
  ///    come on without the jump to a fixed brightness that Explore's Apply
  ///    and Favorites no longer make.
  Future<void> _apply(
    BuildContext context,
    WidgetRef ref,
    ProviderContainer container,
    Map<String, dynamic> raw,
  ) async {
    final repo = container.read(wledRepositoryProvider);
    final channels = await resolveChannelsForTap(container);
    if (channels == null || repo == null) {
      if (repo == null && channels != null) await reportApplyBlocked(container);
      return;
    }
    final live = container.read(wledStateProvider);
    final stated = <String, dynamic>{
      ...raw,
      'on': true,
      'bri': live.brightness.clamp(1, 255),
    };
    final payload = applyChannelFilter(
        stated, channels, container.read(applyFilterChannelsProvider));
    final notifier = container.read(wledStateProvider.notifier);
    final result = await notifier.runAndReport(
      repo.applyJson(payload).then(WriteResult.fromBool),
      onFailure: "Couldn't apply ${item.name} — check your connection",
    );
    if (!result.ok) return;
    container
        .read(activePresetLabelProvider.notifier)
        .setLabelWithFingerprint(item.name, container.read(wledStateProvider));
    _syncPreview(container, payload);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Applied: ${item.name}')));
    ref.trackWledPayload(payload: payload, patternName: item.name, source: 'explore');
    maybeShowManualApplyOffWarning(ref);
  }

  /// Preview only — no device write. The same sync every other card uses.
  void _syncPreview(ProviderContainer container, Map<String, dynamic> sent) {
    final seg = firstRealDesignSegment(sent);
    if (seg == null) return;
    final cols = <Color>[
      for (final c in (seg['col'] as List? ?? const []))
        if (c is List && c.length >= 3)
          Color.fromARGB(255, (c[0] as num).toInt().clamp(0, 255),
              (c[1] as num).toInt().clamp(0, 255), (c[2] as num).toInt().clamp(0, 255)),
    ];
    container.read(wledStateProvider.notifier).applyPreviewSync(
          colors: cols.isEmpty ? const [Colors.white] : cols,
          effectId: (seg['fx'] as num?)?.toInt() ?? 0,
          effectName: item.name,
          speed: (seg['sx'] as num?)?.toInt() ?? 128,
          intensity: (seg['ix'] as num?)?.toInt() ?? 128,
          brightness: (sent['bri'] as num?)?.toInt() ?? 255,
          colorGroupSize: (seg['grp'] as num?)?.toInt() ?? 1,
          spacing: (seg['spc'] as num?)?.toInt() ?? 0,
          paletteId: (seg['pal'] as num?)?.toInt(),
        );
  }

  Future<Color?> _showSolidColorPicker(BuildContext context, List<Color> colors) async {
    return showModalBottomSheet<Color>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _SolidColorPickerSheet(colors: colors),
    );
  }

}

class _SolidColorPickerSheet extends StatelessWidget {
  final List<Color> colors;
  const _SolidColorPickerSheet({required this.colors});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + navBarTotalHeight(context)),
      decoration: BoxDecoration(
        color: NexGenPalette.gunmetal90,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border.all(color: NexGenPalette.line),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.palette, color: NexGenPalette.cyan, size: 20),
            const SizedBox(width: 8),
            Text('Choose Solid Color',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(color: NexGenPalette.textHigh, fontWeight: FontWeight.w600)),
          ]),
          const SizedBox(height: 8),
          Text('Solid effect displays one color. Which should we use?',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: NexGenPalette.textMedium)),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: colors.map((color) => _ColorPickerTile(color: color, onTap: () => Navigator.pop(context, color))).toList(),
          ),
          const SizedBox(height: 16),
          SizedBox(width: double.infinity, child: TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))),
        ],
      ),
    );
  }
}

class _ColorPickerTile extends StatelessWidget {
  final Color color;
  final VoidCallback onTap;
  const _ColorPickerTile({required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: NexGenPalette.line, width: 2),
          boxShadow: [BoxShadow(color: color.withValues(alpha: 0.4), blurRadius: 8, offset: const Offset(0, 2))],
        ),
        child: const Center(child: Icon(Icons.touch_app, color: Colors.white54, size: 20)),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// _EffectPreviewStrip — animates the card preview based on actual effect type
// ---------------------------------------------------------------------------

class _EffectPreviewStrip extends StatefulWidget {
  final List<Color> colors;
  final int effectId;
  final double speed;
  const _EffectPreviewStrip({required this.colors, required this.effectId, this.speed = 128});

  @override
  State<_EffectPreviewStrip> createState() => _EffectPreviewStripState();
}

class _EffectPreviewStripState extends State<_EffectPreviewStrip>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    final durationMs = (3000 - (widget.speed / 255) * 2500).clamp(500, 5000).round();
    _controller = AnimationController(vsync: this, duration: Duration(milliseconds: durationMs));
    if (widget.effectId != 0) _controller.repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => CustomPaint(
        painter: _EffectPainter(colors: widget.colors, effectId: widget.effectId, progress: _controller.value),
        size: Size.infinite,
      ),
    );
  }
}

class _EffectPainter extends CustomPainter {
  final List<Color> colors;
  final int effectId;
  final double progress;
  _EffectPainter({required this.colors, required this.effectId, required this.progress});

  @override
  void paint(Canvas canvas, Size size) {
    if (colors.isEmpty) return;
    final paint = Paint()..style = PaintingStyle.fill;
    const ledCount = 30;
    final ledWidth = size.width / ledCount;
    final ledHeight = size.height;

    switch (_effectType) {
      case _ET.solid:
        paint.color = colors.first;
        canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint);
      case _ET.breathing:
        final v = (sin(progress * 2 * pi) + 1) / 2;
        paint.color = colors.first.withValues(alpha: 0.3 + v * 0.7);
        canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint);
      case _ET.wipe:
        final pos = progress * size.width;
        paint.color = colors.first;
        canvas.drawRect(Rect.fromLTWH(0, 0, pos, size.height), paint);
        paint.color = colors.length > 1 ? colors[1] : colors.first.withValues(alpha: 0.3);
        canvas.drawRect(Rect.fromLTWH(pos, 0, size.width - pos, size.height), paint);
      case _ET.scan:
        paint.color = colors.last.withValues(alpha: 0.1);
        canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint);
        final bounce = (sin(progress * 2 * pi) + 1) / 2;
        final scanPos = bounce * (size.width - ledWidth * 3);
        final sw = ledWidth * 3;
        paint.shader = LinearGradient(colors: [colors.first.withValues(alpha: 0), colors.first.withValues(alpha: 0.5), colors.first, colors.first.withValues(alpha: 0.5), colors.first.withValues(alpha: 0)])
            .createShader(Rect.fromLTWH(scanPos - sw, 0, sw * 3, ledHeight));
        canvas.drawRect(Rect.fromLTWH(scanPos - sw, 0, sw * 3, ledHeight), paint);
        paint.shader = null;
      case _ET.fade:
        final n = colors.length;
        final cp = progress * n;
        final ci = cp.floor() % n;
        final ni = (ci + 1) % n;
        paint.color = Color.lerp(colors[ci], colors[ni], cp - cp.floor())!;
        canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint);
      case _ET.running:
        final seg = ledCount ~/ colors.length;
        final offset = (progress * ledCount).floor();
        for (int i = 0; i < ledCount; i++) {
          final adj = (i + offset) % ledCount;
          paint.color = colors[(adj ~/ seg) % colors.length];
          canvas.drawRect(Rect.fromLTWH(i * ledWidth, 0, ledWidth + 1, ledHeight), paint);
        }
      case _ET.theater:
        final offset = (progress * 3).floor() % 3;
        for (int i = 0; i < ledCount; i++) {
          final lit = (i + offset) % 3 == 0;
          paint.color = lit ? colors[((i + offset) ~/ 3) % colors.length] : Colors.black.withValues(alpha: 0.3);
          canvas.drawRect(Rect.fromLTWH(i * ledWidth, 0, ledWidth + 1, ledHeight), paint);
        }
      case _ET.twinkle:
        paint.shader = LinearGradient(colors: colors).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
        canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint);
        paint.shader = null;
        for (int i = 0; i < 6; i++) {
          final seed = (i * 17 + 7) % ledCount;
          final br = (sin(((progress * 2 + i * 0.2) % 1.0) * 2 * pi) + 1) / 2;
          paint.color = Colors.white.withValues(alpha: br * 0.7);
          canvas.drawCircle(Offset(seed * ledWidth + ledWidth / 2, size.height / 2), ledWidth * 0.6, paint);
        }
      case _ET.gradient:
        final ext = [...colors, ...colors];
        final stops = List.generate(ext.length, (i) => ((i / (ext.length - 1)) + progress * 2) % 2 / 2)..sort();
        paint.shader = LinearGradient(colors: ext, stops: stops).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
        canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint);
        paint.shader = null;
      case _ET.fire:
        final fc = colors.isNotEmpty ? colors : [Colors.red, Colors.orange, Colors.yellow];
        for (int i = 0; i < ledCount; i++) {
          final fl = (sin(progress * 10 + i * 0.5) + sin(progress * 7 + i * 0.3)) / 4 + 0.5;
          paint.color = fc[((fl * fc.length).floor()).clamp(0, fc.length - 1)].withValues(alpha: (0.5 + fl * 0.5).clamp(0, 1));
          canvas.drawRect(Rect.fromLTWH(i * ledWidth, 0, ledWidth + 1, ledHeight), paint);
        }
      case _ET.meteor:
        paint.color = Colors.black.withValues(alpha: 0.8);
        canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint);
        final mp = (progress * (ledCount + 10)).floor() - 5;
        for (int i = 0; i < 8; i++) {
          final pos = mp - i;
          if (pos >= 0 && pos < ledCount) {
            paint.color = colors[i % colors.length].withValues(alpha: 1.0 - i / 8);
            canvas.drawRect(Rect.fromLTWH(pos * ledWidth, 0, ledWidth + 1, ledHeight), paint);
          }
        }
      case _ET.sparkle:
        paint.color = colors.last.withValues(alpha: 0.15);
        canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), paint);
        for (int i = 0; i < 8; i++) {
          final seed = (progress * 1000 + i * 137).floor() % ledCount;
          final fp = (progress * 3 + i * 0.3) % 1.0;
          final op = (fp < 0.5 ? fp * 2 : (1 - fp) * 2).clamp(0.0, 1.0);
          paint.color = colors[i % colors.length].withValues(alpha: op);
          canvas.drawCircle(Offset(seed * ledWidth + ledWidth / 2, size.height / 2), ledWidth * 0.8, paint);
        }
      case _ET.wave:
        for (int i = 0; i < ledCount; i++) {
          final br = (sin(progress * 2 * pi + i * 0.3) + 1) / 2;
          paint.color = colors[(i * colors.length / ledCount).floor() % colors.length].withValues(alpha: 0.3 + br * 0.7);
          canvas.drawRect(Rect.fromLTWH(i * ledWidth, 0, ledWidth + 1, ledHeight), paint);
        }
      case _ET.chase:
        final cp = (progress * ledCount).floor();
        for (int i = 0; i < ledCount; i++) {
          final d = (i - cp + ledCount) % ledCount;
          paint.color = d < 5
              ? colors[d % colors.length].withValues(alpha: 1.0 - d / 5)
              : colors.last.withValues(alpha: 0.1);
          canvas.drawRect(Rect.fromLTWH(i * ledWidth, 0, ledWidth + 1, ledHeight), paint);
        }
    }
  }

  // Render category derived from the single authoritative effect-id → category
  // map ([WledEffectsCatalog]) shared by every preview surface (#6). The old
  // hardcoded id switch disagreed with canonical WLED — e.g. it mislabeled id
  // 54 ("Chase 3") as fire and id 37 ("Chase 2") as twinkle — so the same
  // effect previewed differently here than on the roofline / tile.
  _ET get _effectType {
    final effect = WledEffectsCatalog.getById(effectId);
    if (effect == null) return _ET.chase;
    switch (effect.category) {
      case 'Basic':
        if (effectId == 2 ||
            effectId == 56 ||
            effectId == 86 ||
            effectId == 100) {
          return _ET.breathing;
        }
        if (effectId == 12 || effectId == 18) return _ET.fade;
        return _ET.solid;
      case 'Wipe':
        return _ET.wipe;
      case 'Chase':
        return _ET.chase;
      case 'Meteor':
        return _ET.meteor;
      case 'Scanner':
        return _ET.scan;
      case 'Sparkle':
        return _ET.sparkle;
      case 'Holiday':
        return _ET.twinkle;
      case 'Fire':
        return _ET.fire;
      case 'Fireworks':
        return _ET.sparkle;
      case 'Ripple':
      case 'Ambient':
      case 'Noise':
        return _ET.wave;
      case 'Rainbow':
        return _ET.gradient;
      case 'Strobe':
        return _ET.breathing;
      case 'Game':
        return _ET.running;
      case '2D':
      case 'Audio':
      default:
        return _ET.chase;
    }
  }

  @override
  bool shouldRepaint(covariant _EffectPainter old) =>
      old.progress != progress || old.effectId != effectId || old.colors != colors;
}

enum _ET { solid, breathing, chase, wipe, sparkle, scan, fade, gradient, theater, running, twinkle, fire, meteor, wave }