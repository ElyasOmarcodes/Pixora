import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';

import '../../../app/app_scope.dart';
import '../../../core/fonts/font_catalog.dart';
import '../../../core/fonts/font_names.dart';
import '../../../document/psd/psd_importer.dart';
import '../../../l10n/app_localizations.dart';
import '../../../projects/project_store.dart';

/// Photoshop's file header: enough to describe the file before reading it.
class PsdHeader {
  const PsdHeader(this.width, this.height, this.depth, this.mode, this.psb);

  final int width, height, depth, mode;
  final bool psb;

  static PsdHeader? parse(Uint8List b) {
    if (b.length < 26 ||
        b[0] != 0x38 ||
        b[1] != 0x42 ||
        b[2] != 0x50 ||
        b[3] != 0x53) {
      return null;
    }
    final d = ByteData.sublistView(b);
    final version = d.getUint16(4);
    if (version != 1 && version != 2) return null;
    return PsdHeader(
      d.getUint32(18),
      d.getUint32(14),
      d.getUint16(22),
      d.getUint16(24),
      version == 2,
    );
  }

  /// Whether [b] starts like a PSD / PSB file.
  static bool sniff(Uint8List b) => parse(b) != null;

  String get modeName => switch (mode) {
    0 => 'Bitmap',
    1 => 'Grayscale',
    2 => 'Indexed',
    3 => 'RGB',
    4 => 'CMYK',
    7 => 'Multichannel',
    8 => 'Duotone',
    9 => 'Lab',
    _ => '?',
  };
}

/// Opens a Photoshop file: asks how text and smart objects should come in,
/// reads it in the background and, when something couldn't be carried over
/// exactly, says what before the editor opens. Returns the project, or null
/// when cancelled or unreadable.
Future<StoredProject?> openPsdFile(
  BuildContext context,
  String fileName,
  Uint8List bytes,
) async {
  final l = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final header = PsdHeader.parse(bytes);
  if (header == null) {
    messenger.showSnackBar(SnackBar(content: Text(l.psdNotPsd)));
    return null;
  }
  final services = AppScope.of(context);
  final name = fileName.replaceAll(RegExp(r'\.[^.]+$'), '');
  final choice = await showModalBottomSheet<_PsdChoice>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _PsdOptionsSheet(
      fileName: fileName,
      header: header,
      size: bytes.length,
    ),
  );
  if (choice == null || !context.mounted) return null;
  final nav = Navigator.of(context, rootNavigator: true);

  // Reading happens off the UI thread; a blocking dialog shows progress.
  Future<PsdImportResult?> read() async {
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PopScope(
          canPop: false,
          child: AlertDialog(
            content: Row(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(width: 20),
                Expanded(child: Text(l.psdReading)),
              ],
            ),
          ),
        ),
      ),
    );
    try {
      // Fonts imported earlier are still loading right after launch.
      await services.fonts.ready;
      final options = PsdImportOptions(
        name: name.isEmpty ? 'PSD' : name,
        textMode: choice.text,
        smartObjects: choice.smartObjects,
        preserveLook: choice.preserveLook,
        availableFonts: {
          for (final f in FontCatalog.bundled) f.family,
          for (final f in services.fonts.userFonts) f.family,
        },
        fontNames: FontRegistry.snapshot(),
      );
      final r = await compute(importPsdInIsolate, (bytes, options));
      nav.pop();
      return r;
    } catch (e) {
      nav.pop();
      messenger.showSnackBar(SnackBar(content: Text('${l.psdFailed}: $e')));
      return null;
    }
  }

  var result = await read();
  if (result == null || !context.mounted) return null;
  final r = result.report;
  if (r.notes.isNotEmpty || r.missingFonts.isNotEmpty) {
    final go = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => PsdReportSheet(report: r),
    );
    if (go != true || !context.mounted) return null;
    // Fonts added from the report: read the file again so its texts use
    // them (the right face for each weight), as if they had been there.
    final found = r.missingFonts.entries.any(
      (e) => FontRegistry.knows(e.key) || FontRegistry.knows(e.value),
    );
    if (found) {
      result = await read();
      if (result == null) return null;
    }
  }
  return StoredProject(result.document, result.assets);
}

class _PsdChoice {
  const _PsdChoice(this.text, this.smartObjects, this.preserveLook);
  final PsdTextMode text;
  final bool smartObjects, preserveLook;
}

class _PsdOptionsSheet extends StatefulWidget {
  const _PsdOptionsSheet({
    required this.fileName,
    required this.header,
    required this.size,
  });

  final String fileName;
  final PsdHeader header;
  final int size;

  @override
  State<_PsdOptionsSheet> createState() => _PsdOptionsSheetState();
}

class _PsdOptionsSheetState extends State<_PsdOptionsSheet> {
  var _text = PsdTextMode.editable;
  var _smart = true;
  var _look = true;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final h = widget.header;
    final mb = widget.size / (1024 * 1024);
    final big = mb > 150 || h.width * h.height > 60e6;

    Widget textOption(PsdTextMode mode, IconData icon, String t, String s) {
      final on = _text == mode;
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: on ? scheme.primaryContainer : scheme.surfaceContainerHighest,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: on
                ? BorderSide(color: scheme.primary, width: 2)
                : BorderSide.none,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => setState(() => _text = mode),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Icon(icon, color: scheme.primary, size: 26),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          s,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    on
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: on ? scheme.primary : scheme.outline,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ---- the file
            Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFF001E36),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    h.psb ? 'Psb' : 'Psd',
                    style: const TextStyle(
                      color: Color(0xFF31A8FF),
                      fontWeight: FontWeight.w800,
                      fontSize: 18,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${l.psdInfo('${h.width}', '${h.height}', '${h.depth}', h.modeName)} · ${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB',
                        textDirection: TextDirection.ltr,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (big) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(Icons.memory_rounded, size: 18, color: scheme.tertiary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l.psdLargeWarning,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 18),

            // ---- text
            textOption(
              PsdTextMode.editable,
              Icons.text_fields_rounded,
              l.psdTextEditable,
              l.psdTextEditableHint,
            ),
            textOption(
              PsdTextMode.image,
              Icons.image_outlined,
              l.psdTextImage,
              l.psdTextImageHint,
            ),
            const SizedBox(height: 6),

            // ---- smart objects and look
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              secondary: Icon(Icons.layers_rounded, color: scheme.primary),
              title: Text(l.psdSmartObjects),
              subtitle: Text(l.psdSmartObjectsHint),
              value: _smart,
              onChanged: (v) => setState(() => _smart = v),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              secondary: Icon(
                Icons.auto_awesome_rounded,
                color: scheme.primary,
              ),
              title: Text(l.psdPreserveLook),
              subtitle: Text(l.psdPreserveLookHint),
              value: _look,
              onChanged: (v) => setState(() => _look = v),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
              ),
              onPressed: () =>
                  Navigator.pop(context, _PsdChoice(_text, _smart, _look)),
              icon: const Icon(Icons.file_open_rounded),
              label: Text(l.psdOpenButton),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the import couldn't carry over exactly: missing fonts (with a way
/// to add them) and approximations by kind, with the layers they touch.
class PsdReportSheet extends StatefulWidget {
  const PsdReportSheet({super.key, required this.report});
  final PsdImportReport report;

  @override
  State<PsdReportSheet> createState() => _PsdReportSheetState();
}

class _PsdReportSheetState extends State<PsdReportSheet> {
  final Set<String> _added = {};

  static (IconData, String) _describe(
    AppLocalizations l,
    PsdNoteKind k,
  ) => switch (k) {
    PsdNoteKind.adjustmentSkipped => (
      Icons.tune_rounded,
      l.psdNoteAdjustmentSkipped,
    ),
    PsdNoteKind.fontMissing => (
      Icons.font_download_off_rounded,
      l.psdMissingFonts,
    ),
    PsdNoteKind.textAsImage => (Icons.image_outlined, l.psdNoteTextAsImage),
    PsdNoteKind.textApprox => (Icons.format_size_rounded, l.psdNoteTextApprox),
    PsdNoteKind.textWarp => (Icons.gesture_rounded, l.psdNoteTextWarp),
    PsdNoteKind.textVertical => (
      Icons.text_rotate_vertical_rounded,
      l.psdNoteTextVertical,
    ),
    PsdNoteKind.smartAsImage => (
      Icons.layers_clear_rounded,
      l.psdNoteSmartAsImage,
    ),
    PsdNoteKind.smartMissing => (Icons.link_off_rounded, l.psdNoteSmartMissing),
    PsdNoteKind.smartFilters => (
      Icons.filter_alt_rounded,
      l.psdNoteSmartFilters,
    ),
    PsdNoteKind.smartWarp => (Icons.grid_on_rounded, l.psdNoteSmartWarp),
    PsdNoteKind.styleUnsupported => (
      Icons.auto_awesome_rounded,
      l.psdNoteStyleUnsupported,
    ),
    PsdNoteKind.passThrough => (Icons.folder_rounded, l.psdNotePassThrough),
    PsdNoteKind.vectorApprox => (Icons.polyline_rounded, l.psdNoteVectorApprox),
    PsdNoteKind.fillApprox => (
      Icons.format_color_fill_rounded,
      l.psdNoteFillApprox,
    ),
    PsdNoteKind.colorConverted => (
      Icons.palette_rounded,
      l.psdNoteColorConverted,
    ),
    PsdNoteKind.depthReduced => (Icons.gradient_rounded, l.psdNoteDepthReduced),
    PsdNoteKind.maskApprox => (Icons.masks_rounded, l.psdNoteMaskApprox),
    PsdNoteKind.lookKept => (Icons.auto_fix_high_rounded, l.psdNoteLookKept),
  };

  Future<void> _importFonts() async {
    final added = await AppScope.of(context).fonts.import();
    if (mounted) setState(() => _added.addAll(added));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final r = widget.report;
    final groups = <PsdNoteKind, List<String>>{};
    for (final n in r.notes) {
      if (n.kind == PsdNoteKind.fontMissing) continue;
      (groups[n.kind] ??= []).add(n.layer);
    }
    final missing = {
      for (final e in r.missingFonts.entries)
        // Found once imported by any of its names (the PostScript name the
        // PSD asks for, or the family), not by the file's name.
        if (!_added.contains(e.value) &&
            !FontRegistry.knows(e.key) &&
            !FontRegistry.knows(e.value))
          e.key: e.value,
    };

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text(
                l.psdReportTitle,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(
                l.psdReportSummary(r.layers, r.texts, r.smartObjects),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  if (missing.isNotEmpty)
                    Card(
                      elevation: 0,
                      color: scheme.errorContainer.withValues(alpha: 0.55),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.font_download_off_rounded,
                                  color: scheme.onErrorContainer,
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  l.psdMissingFonts,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    color: scheme.onErrorContainer,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              l.psdMissingFontsHint,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onErrorContainer,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final ps in missing.keys)
                                  Chip(
                                    visualDensity: VisualDensity.compact,
                                    label: Text(
                                      ps,
                                      textDirection: TextDirection.ltr,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: FilledButton.tonalIcon(
                                onPressed: _importFonts,
                                icon: const Icon(Icons.upload_file_rounded),
                                label: Text(l.psdImportFonts),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (groups.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                      child: Text(
                        l.psdChanges,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  for (final e in groups.entries)
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      leading: Icon(
                        _describe(l, e.key).$1,
                        color: scheme.onSurfaceVariant,
                      ),
                      title: Text(_describe(l, e.key).$2),
                      subtitle: Text(
                        _names(e.value),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                ),
                onPressed: () => Navigator.pop(context, true),
                child: Text(l.psdContinue),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _names(List<String> layers) {
    final unique = layers.toSet().toList();
    final shown = unique.take(4).join('، ');
    return unique.length > 4 ? '$shown … (+${unique.length - 4})' : shown;
  }
}
