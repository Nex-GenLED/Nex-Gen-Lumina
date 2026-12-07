import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/branding.dart';
import 'package:nexgen_command/features/autopilot/autopilot_providers.dart';
import 'package:nexgen_command/services/autopilot_scheduler.dart';
import 'package:nexgen_command/theme.dart';
import 'package:nexgen_command/utils/time_format.dart';
import 'package:nexgen_command/features/schedule/schedule_off_warning.dart';

/// A card displaying pending autopilot suggestions.
///
/// Shows when `autonomyLevel == 1` (Suggest mode) and there are
/// pending suggestions that need user approval.
class AutopilotSuggestionsCard extends ConsumerStatefulWidget {
  const AutopilotSuggestionsCard({super.key});

  @override
  ConsumerState<AutopilotSuggestionsCard> createState() =>
      _AutopilotSuggestionsCardState();
}

class _AutopilotSuggestionsCardState
    extends ConsumerState<AutopilotSuggestionsCard> {
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final suggestions = ref.watch(autopilotSuggestionsProvider);
    final pendingSuggestions =
        suggestions.where((s) => s.status == SuggestionStatus.pending).toList();

    if (pendingSuggestions.isEmpty) {
      return const SizedBox.shrink();
    }

    final displayCount =
        _showAll ? pendingSuggestions.length : pendingSuggestions.length.clamp(0, 3);

    // Collect narrative messages for the voice card
    final narratives = pendingSuggestions
        .where((s) => s.message != null && s.message!.isNotEmpty)
        .map((s) => s.message!)
        .toList();

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              children: [
                const Icon(Icons.auto_awesome, color: NexGenPalette.cyan),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$kAssistantName Suggestions',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: NexGenPalette.cyan.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '${pendingSuggestions.length} pending',
                    style: const TextStyle(
                      fontSize: 12,
                      color: NexGenPalette.cyan,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // Lumina AI narrative card — above the suggestions list
          if (narratives.isNotEmpty)
            _LuminaVoiceCard(narratives: narratives),
          const Divider(),
          // Suggestions list
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: displayCount,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final suggestion = pendingSuggestions[index];
              return _SuggestionTile(
                suggestion: suggestion,
                onApply: () async {
                  // Use scheduler to properly apply pattern and record feedback
                  final scheduler = ref.read(autopilotSchedulerProvider);
                  await scheduler.approveSuggestion(suggestion.id);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Applied "${suggestion.displayName}"'),
                        backgroundColor: Colors.green.shade700,
                      ),
                    );
                  }
                  maybeShowManualApplyOffWarning(ref);
                },
                onReject: () async {
                  // Use scheduler to record rejection feedback
                  final scheduler = ref.read(autopilotSchedulerProvider);
                  await scheduler.rejectSuggestion(suggestion.id);
                },
              );
            },
          ),
          if (pendingSuggestions.length > 3) ...[
            const Divider(),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Center(
                child: TextButton(
                  onPressed: () {
                    setState(() => _showAll = !_showAll);
                  },
                  child: Text(
                    _showAll
                        ? 'Show fewer'
                        : 'View all ${pendingSuggestions.length} suggestions',
                    style: const TextStyle(color: NexGenPalette.cyan),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Individual suggestion tile with swipe actions.
class _SuggestionTile extends ConsumerStatefulWidget {
  final AutopilotSuggestion suggestion;
  final Future<void> Function() onApply;
  final Future<void> Function() onReject;

  const _SuggestionTile({
    required this.suggestion,
    required this.onApply,
    required this.onReject,
  });

  @override
  ConsumerState<_SuggestionTile> createState() => _SuggestionTileState();
}

class _SuggestionTileState extends ConsumerState<_SuggestionTile> {
  bool _isApplying = false;
  bool _reasonExpanded = false;

  @override
  Widget build(BuildContext context) {
    return Dismissible(
      key: Key(widget.suggestion.id),
      background: Container(
        color: Colors.green,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 16),
        child: const Icon(Icons.check, color: Colors.white),
      ),
      secondaryBackground: Container(
        color: Colors.red,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 16),
        child: const Icon(Icons.close, color: Colors.white),
      ),
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.startToEnd) {
          await widget.onApply();
        } else {
          await widget.onReject();
        }
        return true;
      },
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: _buildPatternPreview(),
        title: Text(
          widget.suggestion.displayName,
          style: const TextStyle(fontWeight: FontWeight.w500),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildTriggerChip(),
            const SizedBox(height: 4),
            _buildExpandableReason(),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  Icons.schedule,
                  size: 14,
                  color: Colors.grey[500],
                ),
                const SizedBox(width: 4),
                Text(
                  _formatScheduledTime(widget.suggestion.scheduledTime),
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey[500],
                  ),
                ),
                const SizedBox(width: 12),
                _buildConfidenceIndicator(),
              ],
            ),
          ],
        ),
        trailing: _isApplying
            ? const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.check_circle_outline, color: Colors.green),
                    onPressed: () async {
                      setState(() => _isApplying = true);
                      await widget.onApply();
                      if (mounted) setState(() => _isApplying = false);
                    },
                    tooltip: 'Apply',
                  ),
                  IconButton(
                    icon: const Icon(Icons.cancel_outlined, color: Colors.red),
                    onPressed: () => widget.onReject(),
                    tooltip: 'Skip',
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildPatternPreview() {
    // Create a simple color preview from the pattern
    final colors = widget.suggestion.wledPayload['seg']?[0]?['col'] as List?;

    if (colors == null || colors.isEmpty) {
      return Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: Colors.grey[300],
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Icon(Icons.lightbulb_outline, color: Colors.white),
      );
    }

    final displayColors = <Color>[];
    for (final colorArray in colors.take(3)) {
      if (colorArray is List && colorArray.length >= 3) {
        displayColors.add(Color.fromRGBO(
          colorArray[0] as int,
          colorArray[1] as int,
          colorArray[2] as int,
          1.0,
        ));
      }
    }

    if (displayColors.isEmpty) {
      displayColors.add(Colors.grey);
    }

    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        gradient: displayColors.length > 1
            ? LinearGradient(colors: displayColors)
            : null,
        color: displayColors.length == 1 ? displayColors.first : null,
      ),
    );
  }

  Widget _buildTriggerChip() {
    final reason = widget.suggestion.reason.toLowerCase();
    final String label;
    final Color chipColor;

    if (reason.contains('game') || reason.contains('playoff')) {
      label = '\u{1F3C8} Game Day';
      chipColor = Colors.red;
    } else if (reason.contains('holiday')) {
      label = '\u{1F386} Holiday';
      chipColor = const Color(0xFFFFD700); // gold
    } else if (reason.contains('sunset') || reason.contains('evening')) {
      label = '\u{1F305} Evening';
      chipColor = Colors.orange;
    } else {
      label = '\u2728 AI Pick';
      chipColor = NexGenPalette.cyan;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: chipColor),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 10, color: chipColor, fontWeight: FontWeight.w500),
      ),
    );
  }

  Widget _buildExpandableReason() {
    final reason = widget.suggestion.reason;
    final needsTruncation = reason.length > 60;

    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeInOut,
      alignment: Alignment.topLeft,
      child: GestureDetector(
        onTap: needsTruncation
            ? () => setState(() => _reasonExpanded = !_reasonExpanded)
            : null,
        child: RichText(
          text: TextSpan(
            style: TextStyle(color: Colors.grey[600], fontSize: 13),
            children: [
              TextSpan(
                text: (!_reasonExpanded && needsTruncation)
                    ? '${reason.substring(0, 60)}... '
                    : reason,
              ),
              if (needsTruncation && !_reasonExpanded)
                const TextSpan(
                  text: 'more',
                  style: TextStyle(color: NexGenPalette.cyan, fontWeight: FontWeight.w500),
                ),
              if (needsTruncation && _reasonExpanded)
                const TextSpan(
                  text: ' less',
                  style: TextStyle(color: NexGenPalette.cyan, fontWeight: FontWeight.w500),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConfidenceIndicator() {
    final confidence = widget.suggestion.confidenceScore;
    final color = confidence >= 0.7
        ? Colors.green
        : confidence >= 0.4
            ? Colors.orange
            : Colors.red;

    final explanation = confidence >= 0.7
        ? 'High confidence \u2014 based on a holiday or sports event matching your saved teams'
        : confidence >= 0.4
            ? 'Moderate confidence \u2014 based on seasonal patterns or recent usage habits'
            : 'Low confidence \u2014 exploratory suggestion, feel free to skip';

    return GestureDetector(
      onTap: () {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Row(
              children: [
                Icon(Icons.psychology, color: color, size: 20),
                const SizedBox(width: 8),
                Text(
                  '${(confidence * 100).toStringAsFixed(0)}% Confidence',
                  style: const TextStyle(fontSize: 16),
                ),
              ],
            ),
            content: Text(explanation, style: const TextStyle(fontSize: 14)),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Got it'),
              ),
            ],
          ),
        );
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.psychology,
            size: 14,
            color: color,
          ),
          const SizedBox(width: 4),
          Text(
            '${(confidence * 100).toStringAsFixed(0)}%',
            style: TextStyle(
              fontSize: 12,
              color: color,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  String _formatScheduledTime(DateTime time) {
    final local = time.toLocal();
    final timeFormat = ref.watch(timeFormatPreferenceProvider);
    final monthDay = '${local.month}/${local.day}';
    return '$monthDay at ${formatTime(time, timeFormat: timeFormat)}';
  }
}

/// Lumina AI response card — gradient border, glassmorphic, narrative voice.
///
/// Displays above the pending changes list to give Lumina a visible
/// personality. Each narrative is a one-liner generated per event:
/// "Thursday: Chiefs vs. Raiders kickoff — red and gold pulse at game time."
class _LuminaVoiceCard extends StatelessWidget {
  final List<String> narratives;

  const _LuminaVoiceCard({required this.narratives});

  static const _gradientColors = [
    NexGenPalette.cyan,
    NexGenPalette.violet,
    NexGenPalette.cyan,
  ];

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: const LinearGradient(
            colors: _gradientColors,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        padding: const EdgeInsets.all(1.5), // gradient border thickness
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12.5),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
            child: Container(
              decoration: BoxDecoration(
                color: NexGenPalette.gunmetal.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(12.5),
              ),
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Lumina header row
                  Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(
                            colors: [
                              NexGenPalette.cyan,
                              NexGenPalette.violet.withValues(alpha: 0.8),
                            ],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                        ),
                        child: const Icon(
                          Icons.auto_awesome,
                          size: 15,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 8),
                      ShaderMask(
                        shaderCallback: (bounds) => const LinearGradient(
                          colors: [NexGenPalette.cyan, NexGenPalette.violet],
                        ).createShader(bounds),
                        child: const Text(
                          kAssistantName,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Narrative lines
                  ...narratives.map(
                    (line) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        line,
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.white.withValues(alpha: 0.88),
                          height: 1.4,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact suggestion badge for dashboard header.
class AutopilotSuggestionsBadge extends ConsumerWidget {
  const AutopilotSuggestionsBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(pendingSuggestionsCountProvider);

    if (count == 0) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: NexGenPalette.cyan.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NexGenPalette.cyan.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.auto_awesome,
            size: 14,
            color: NexGenPalette.cyan,
          ),
          const SizedBox(width: 4),
          Text(
            '$count suggestion${count > 1 ? 's' : ''}',
            style: const TextStyle(
              fontSize: 12,
              color: NexGenPalette.cyan,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
