import 'package:flutter/material.dart';
import 'package:nexgen_command/widgets/glass_app_bar.dart';
import 'package:nexgen_command/theme.dart';

/// Strings proposal item 6 (docs/overhaul-2026-10/APP_STRINGS_PROPOSAL.md,
/// FACTS T-R9): the strip-cutting answer is gone. The install is permanent
/// and professional, and that advice was dangerous. The remaining questions
/// are unchanged here (item 8 is not in this build).
const List<(String, String)> kHelpCenterFaqs = [
  (
    'Lights are not responding.',
    'Ensure controller is powered (green LED). Try unplugging for 10 seconds to reboot.'
  ),
  (
    'How to reset Wi-Fi?',
    "Go to Device Setup > Select Controller > Wi-Fi Settings. You may need to connect to the controller's own setup Wi-Fi network first."
  ),
  (
    "Schedule didn't run.",
    "Check 'Time & Macro' settings in Hardware Config to ensure your time zone is correct."
  ),
];

class HelpCenterScreen extends StatelessWidget {
  const HelpCenterScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final faqs = kHelpCenterFaqs;

    final cs = Theme.of(context).colorScheme;
    final darkTile = cs.surfaceVariant; // dark grey-like surface on dark themes
    final textColor = cs.onSurface; // high-contrast text
    final iconColor = NexGenPalette.cyan; // brand accent

    return Scaffold(
      appBar: const GlassAppBar(title: Text('Help Center')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Troubleshooting & FAQ', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 12),
          // FAQ list
          Expanded(
            child: Card(
              child: ListView.separated(
                padding: EdgeInsets.fromLTRB(8, 8, 8, navBarTotalHeight(context)),
                itemCount: faqs.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final (q, a) = faqs[index];
                  return Container(
                    decoration: BoxDecoration(
                      color: darkTile,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: cs.outline.withValues(alpha: 0.2)),
                    ),
                    child: Theme(
                      data: Theme.of(context).copyWith(
                        dividerColor: Colors.transparent,
                        listTileTheme: Theme.of(context).listTileTheme.copyWith(iconColor: iconColor),
                        expansionTileTheme: Theme.of(context).expansionTileTheme.copyWith(
                          collapsedIconColor: iconColor,
                          iconColor: iconColor,
                          textColor: textColor,
                          collapsedTextColor: textColor,
                          backgroundColor: Colors.transparent,
                          collapsedBackgroundColor: Colors.transparent,
                        ),
                      ),
                      child: ExpansionTile(
                        tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        title: Text(q, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: textColor)),
                        leading: Icon(Icons.help_outline, color: iconColor),
                        children: [
                          Text(a, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: textColor.withValues(alpha: 0.9))),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
