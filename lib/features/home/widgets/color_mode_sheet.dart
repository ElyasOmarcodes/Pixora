import '../../premium/premium_page.dart';
import '../../../core/premium/premium.dart';

import 'package:flutter/material.dart';

import '../../../core/colors/print_profile.dart';
import '../../../l10n/app_localizations.dart';

/// What a new document is for (Photoshop's Color Mode): the screen (RGB)
/// or print (CMYK on coated or uncoated paper). Returns null for screen,
/// the paper for print, or `false` when dismissed.
Future<Object?> showColorModeSheet(
  BuildContext context, {
  bool printLikely = false,
}) => showModalBottomSheet<Object>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => _ColorModeSheet(printLikely: printLikely),
).then((v) => v ?? false);

class _ColorModeSheet extends StatelessWidget {
  const _ColorModeSheet({required this.printLikely});
  final bool printLikely;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget option({
      required IconData icon,
      required String title,
      required String hint,
      required Object value,
      required bool suggested,
      required List<Color> swatch,
    }) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Material(
        color: suggested
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () async {
            // Print documents are part of Premium.
            if (value is PrintPaper &&
                !await requirePremium(context, PremiumFeature.printMode)) {
              return;
            }
            if (context.mounted) Navigator.pop(context, value);
          },
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Icon(icon, size: 30, color: scheme.primary),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        hint,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                for (final c in swatch)
                  Container(
                    width: 14,
                    height: 28,
                    margin: const EdgeInsetsDirectional.only(start: 2),
                    decoration: BoxDecoration(
                      color: c,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(l.colorModeTitle, style: theme.textTheme.titleLarge),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Text(
              l.colorModeHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          option(
            icon: Icons.phone_android_rounded,
            title: l.colorModeScreen,
            hint: l.colorModeScreenHint,
            value: 'screen',
            suggested: !printLikely,
            swatch: const [
              Color(0xFFFF0000),
              Color(0xFF00FF00),
              Color(0xFF0000FF),
            ],
          ),
          option(
            icon: Icons.print_rounded,
            title: l.colorModePrintCoated,
            hint: l.colorModePrintCoatedHint,
            value: PrintPaper.coated,
            suggested: printLikely,
            swatch: const [
              Color(0xFF00A0E3),
              Color(0xFFE5007E),
              Color(0xFFFFED00),
              Color(0xFF1D1D1B),
            ],
          ),
          option(
            icon: Icons.description_outlined,
            title: l.colorModePrintUncoated,
            hint: l.colorModePrintUncoatedHint,
            value: PrintPaper.uncoated,
            suggested: false,
            swatch: const [
              Color(0xFF3CA3D8),
              Color(0xFFD9468A),
              Color(0xFFF2E33C),
              Color(0xFF3A3A38),
            ],
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }
}
