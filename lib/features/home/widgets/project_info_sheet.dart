import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../../app/app_scope.dart';
import '../../../core/colors/print_profile.dart';
import '../../../l10n/app_localizations.dart';
import '../../../projects/project_store.dart';
import 'color_mode_sheet.dart';

/// "RGB" or "CMYK", for badges.
String colorModeBadge(ProjectSummary s) => s.print == null ? 'RGB' : 'CMYK';

/// The colour mode in words: "Screen (RGB)", "Print — coated paper (CMYK)".
String colorModeName(AppLocalizations l, String? print) =>
    switch (PrintPaper.of(print)) {
      null => l.colorModeScreen,
      PrintPaper.coated => l.colorModePrintCoated,
      PrintPaper.uncoated => l.colorModePrintUncoated,
    };

/// "2.4 MB", "830 KB".
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// Physical size at the document's DPI: "21.0 × 29.7 cm".
String printSizeOf(ProjectSummary s) {
  final w = s.width / s.dpi * 2.54, h = s.height / s.dpi * 2.54;
  return '${w.toStringAsFixed(1)} × ${h.toStringAsFixed(1)} cm';
}

/// All about a project: colour mode, size in pixels and on paper,
/// resolution, layers, file size and date, with a button to change the
/// colour mode (Photoshop-style warnings first).
Future<void> showProjectInfo(BuildContext context, ProjectSummary s) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _InfoSheet(summary: s),
    );

class _InfoSheet extends StatelessWidget {
  const _InfoSheet({required this.summary});
  final ProjectSummary summary;

  Future<void> _change(BuildContext context) async {
    final l = AppLocalizations.of(context);
    final repo = AppScope.of(context).projects;
    final messenger = ScaffoldMessenger.of(context);
    final from = PrintPaper.of(summary.print);
    final mode = await showColorModeSheet(
      context,
      printLikely: summary.print != null,
      current: from ?? 'screen',
    );
    if (mode == false || !context.mounted) return;
    final to = mode is PrintPaper ? mode : null;
    if (to == from) return;
    final go = await confirmColorModeChange(
      context,
      from: from,
      to: to,
      gamut: _gamut,
    );
    if (!go || !context.mounted) return;
    await repo.setColorMode(summary.id, to?.id);
    if (context.mounted) Navigator.pop(context);
    messenger.showSnackBar(SnackBar(content: Text(l.colorModeChanged)));
  }

  /// Out-of-gamut share measured on the project's thumbnail.
  Future<double?> _gamut(PrintPaper paper) async {
    final thumb = summary.thumbnail;
    if (thumb == null) return null;
    try {
      final profile = await PrintProfile.load(paper);
      if (profile == null) return null;
      final codec = await ui.instantiateImageCodec(thumb, targetWidth: 220);
      final img = (await codec.getNextFrame()).image;
      codec.dispose();
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final n = img.width * img.height;
      img.dispose();
      if (data == null) return null;
      return profile.outOfGamutShare(data.buffer.asUint8List(), n);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final s = summary;
    final locale = Localizations.localeOf(context).toString();
    String date;
    try {
      date = DateFormat.yMMMd(locale).add_Hm().format(s.updatedAt);
    } catch (_) {
      date = DateFormat.yMMMd().add_Hm().format(s.updatedAt);
    }
    final print = s.print != null;
    Widget row(IconData icon, String label, String value, {bool ltr = false}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(
            children: [
              Icon(icon, size: 20, color: scheme.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  textDirection: ltr ? TextDirection.ltr : null,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (s.thumbnail != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.memory(
                      s.thumbnail!,
                      width: 64,
                      height: 64,
                      fit: BoxFit.cover,
                      cacheWidth: 160,
                    ),
                  ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        l.documentInfo,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                ColorModeBadge(summary: s, large: true),
              ],
            ),
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 6),
            row(
              print ? Icons.print_rounded : Icons.smartphone_rounded,
              l.colorModeLabel,
              colorModeName(l, s.print),
            ),
            row(
              Icons.aspect_ratio_rounded,
              l.pixelSize,
              '${s.width.round()} × ${s.height.round()} px',
              ltr: true,
            ),
            row(
              Icons.straighten_rounded,
              l.printSize,
              printSizeOf(s),
              ltr: true,
            ),
            row(
              Icons.grain_rounded,
              l.resolution,
              '${s.dpi.round()} DPI',
              ltr: true,
            ),
            if (s.layerCount != null)
              row(Icons.layers_rounded, l.layers, l.layerCountN(s.layerCount!)),
            if (s.fileSize != null)
              row(
                Icons.sd_storage_rounded,
                l.fileSizeLabel,
                formatBytes(s.fileSize!),
                ltr: true,
              ),
            row(Icons.schedule_rounded, l.modifiedLabel, date),
            const SizedBox(height: 14),
            FilledButton.tonalIcon(
              onPressed: () => _change(context),
              icon: const Icon(Icons.palette_outlined),
              label: Text(l.changeColorMode),
            ),
          ],
        ),
      ),
    );
  }
}

/// A small "RGB" / "CMYK" chip.
class ColorModeBadge extends StatelessWidget {
  const ColorModeBadge({super.key, required this.summary, this.large = false});
  final ProjectSummary summary;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final print = summary.print != null;
    final color = print ? const Color(0xFFD81B78) : const Color(0xFF2F6BFF);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: large ? 10 : 6,
        vertical: large ? 4 : 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        colorModeBadge(summary),
        textDirection: TextDirection.ltr,
        style: TextStyle(
          color: color,
          fontSize: large ? 13 : 10,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}
