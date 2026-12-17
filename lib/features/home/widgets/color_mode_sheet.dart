import '../../premium/premium_page.dart';
import '../../../core/premium/premium.dart';

import 'package:flutter/material.dart';

import '../../../core/colors/print_profile.dart';
import '../../../l10n/app_localizations.dart';
import '../../premium/pro_badge.dart';

/// What a new document is for (Photoshop's Color Mode): the screen (RGB)
/// or print (CMYK on coated or uncoated paper). Returns null for screen,
/// the paper for print, or `false` when dismissed.
///
/// [current] is the document's mode when changing it ('screen' or a
/// [PrintPaper]): it is marked as chosen instead of a suggestion.
Future<Object?> showColorModeSheet(
  BuildContext context, {
  bool printLikely = false,
  Object? current,
}) => showModalBottomSheet<Object>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => _ColorModeSheet(printLikely: printLikely, current: current),
).then((v) => v ?? false);

class _ColorModeSheet extends StatelessWidget {
  const _ColorModeSheet({required this.printLikely, this.current});
  final bool printLikely;
  final Object? current;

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
    }) {
      final chosen = current == null ? suggested : current == value;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Material(
          color: chosen
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: current != null && chosen
                ? BorderSide(color: scheme.primary, width: 2)
                : BorderSide.none,
          ),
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
                  if (value is PrintPaper) ...[
                    const ProBadge(),
                    const SizedBox(width: 8),
                  ],
                  if (current != null && chosen) ...[
                    Icon(Icons.check_circle_rounded, color: scheme.primary),
                    const SizedBox(width: 8),
                  ],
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
    }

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

/// Photoshop-style warning before a document changes colour mode: what
/// will change, and for print how much of the design can't be printed.
/// [gamut] measures the share of unprintable pixels for a paper.
Future<bool> confirmColorModeChange(
  BuildContext context, {
  required PrintPaper? from,
  required PrintPaper? to,
  Future<double?> Function(PrintPaper paper)? gamut,
}) async {
  final l = AppLocalizations.of(context);
  final points = <(IconData, String)>[
    if (to != null && from == null) ...[
      (Icons.palette_outlined, l.cmToPrint1),
      (Icons.colorize_rounded, l.cmToPrint2),
      (Icons.picture_as_pdf_outlined, l.cmToPrint3),
    ],
    if (to == null) ...[
      (Icons.phone_android_rounded, l.cmToScreen1),
      (Icons.print_disabled_outlined, l.cmToScreen2),
    ],
    if (to == PrintPaper.uncoated && from != null)
      (Icons.description_outlined, l.cmPaper1),
    if (to == PrintPaper.uncoated && from == null)
      (Icons.description_outlined, l.cmPaper1),
    (Icons.layers_outlined, l.cmKeep),
  ];
  final share = to == null || gamut == null ? null : gamut(to);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      final scheme = theme.colorScheme;
      return AlertDialog(
        icon: Icon(
          to == null ? Icons.phone_android_rounded : Icons.print_rounded,
        ),
        title: Text(l.cmChangeTitle),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (share != null)
                FutureBuilder<double?>(
                  future: share,
                  builder: (_, snap) {
                    final v = snap.data;
                    if (snap.connectionState != ConnectionState.done) {
                      return const Padding(
                        padding: EdgeInsets.only(bottom: 12),
                        child: LinearProgressIndicator(),
                      );
                    }
                    if (v == null) return const SizedBox.shrink();
                    final pct = (v * 100).round();
                    final bad = pct >= 1;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: bad
                            ? scheme.errorContainer
                            : scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            bad
                                ? Icons.warning_amber_rounded
                                : Icons.check_circle_outline_rounded,
                            color: bad ? scheme.error : scheme.primary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              bad ? l.cmGamut(pct) : l.cmGamutOk,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              for (final (icon, text) in points)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(icon, size: 20, color: scheme.primary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(text, style: theme.textTheme.bodyMedium),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(MaterialLocalizations.of(ctx).cancelButtonLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.cmConvert),
          ),
        ],
      );
    },
  );
  return ok ?? false;
}
