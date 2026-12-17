import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/utils/calendars.dart';

import 'package:flutter/services.dart';

import '../../../app/app_scope.dart';
import '../../../app/theme/app_theme.dart';
import '../../../core/fonts/font_catalog.dart';
import '../../../document/render/text_layout.dart';
import '../../../l10n/app_localizations.dart';
import 'font_picker.dart';
import '../../../document/model/text_span_style.dart';
import '../widgets/rich_text_field.dart';

/// Result of [showTextDialog].
class TextDialogResult {
  const TextDialogResult(this.text, this.fontFamily, [this.spans = const []]);
  final String text;
  final String fontFamily;

  /// Fonts for parts of the text chosen in the editor.
  final List<TextSpanStyle> spans;
}

/// Full-page text editor: a big, calm writing area in the chosen font,
/// a strip of quick fonts and tools above the keyboard. Right-to-left is
/// picked automatically for Pashto, Dari, Arabic and Urdu.
Future<TextDialogResult?> showTextDialog(
  BuildContext context, {
  String initial = '',
  required String fontFamily,
  List<TextSpanStyle> spans = const [],
}) => Navigator.of(context).push<TextDialogResult>(
  PageRouteBuilder(
    fullscreenDialog: true,
    transitionDuration: PixTokens.medium,
    reverseTransitionDuration: PixTokens.fast,
    pageBuilder: (_, _, _) =>
        _TextEditorPage(initial: initial, fontFamily: fontFamily, spans: spans),
    transitionsBuilder: (_, a, _, child) => FadeTransition(
      opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, 0.05),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: a, curve: PixTokens.emphasized)),
        child: child,
      ),
    ),
  ),
);

class _TextEditorPage extends StatefulWidget {
  const _TextEditorPage({
    required this.initial,
    required this.fontFamily,
    this.spans = const [],
  });
  final String initial;
  final String fontFamily;
  final List<TextSpanStyle> spans;

  @override
  State<_TextEditorPage> createState() => _TextEditorPageState();
}

class _TextEditorPageState extends State<_TextEditorPage> {
  late final RichTextController _c =
      RichTextController(text: widget.initial, spans: widget.spans)
        ..selection = TextSelection(
          baseOffset: 0,
          extentOffset: widget.initial.length,
        )
        ..addListener(() => setState(() {}));
  late String _font = widget.fontFamily;
  final FocusNode _focus = FocusNode();

  /// Size of the writing field's text: small by default so a whole
  /// paragraph fits and any part of it is easy to reach. Only this field
  /// changes; the text on the canvas keeps its own size. Remembered.
  static double _fieldSize = 18;
  static bool _sizeLoaded = false;
  static const _sizeKey = 'text.fieldSize';
  final Map<int, Offset> _pointers = {};
  double? _pinchStart;
  double _pinchFrom = 18;

  double get _spread {
    final p = _pointers.values.toList();
    return (p[0] - p[1]).distance;
  }

  void _pinchDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.position;
    if (_pointers.length == 2) {
      _pinchStart = _spread;
      _pinchFrom = _fieldSize;
    }
  }

  void _pinchMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.position;
    final start = _pinchStart;
    if (_pointers.length == 2 && start != null && start > 20) {
      _setFieldSize(_pinchFrom * _spread / start);
    }
  }

  void _pinchUp(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length < 2) _pinchStart = null;
  }

  @override
  void initState() {
    super.initState();
    if (!_sizeLoaded) {
      _sizeLoaded = true;
      SharedPreferences.getInstance().then((p) {
        final v = p.getDouble(_sizeKey);
        if (v != null && mounted) setState(() => _fieldSize = v);
      });
    }
  }

  void _setFieldSize(double v) {
    final next = v.clamp(12.0, 48.0).roundToDouble();
    if (next == _fieldSize) return;
    setState(() => _fieldSize = next);
    SharedPreferences.getInstance().then((p) => p.setDouble(_sizeKey, next));
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _canSave => _c.text.trim().isNotEmpty;

  void _done() {
    if (!_canSave) return;
    Navigator.pop(context, TextDialogResult(_c.text, _font, _c.spans));
  }

  /// The selected part of the text, if any.
  TextRange? get _selection {
    final s = _c.selection;
    return s.isValid && !s.isCollapsed
        ? TextRange(start: s.start, end: s.end)
        : null;
  }

  /// Applies [family] to the selected part, or to the whole text.
  void _useFont(String family) {
    final r = _selection;
    setState(() {
      if (r == null) {
        _font = family;
      } else {
        _c.spans = TextSpans.apply(
          _c.spans,
          r.start,
          r.end,
          fontFamily: family,
        );
      }
    });
  }

  Future<void> _allFonts() async {
    final sel = _c.selection;
    final f = await showFontPicker(context, current: _font, sample: _c.text);
    if (f != null) {
      _c.selection = sel;
      _useFont(f.family);
    }
    _focus.requestFocus();
  }

  void _clearPartStyle() {
    final r = _selection;
    if (r == null) return;
    setState(() => _c.spans = TextSpans.clear(_c.spans, r.start, r.end));
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final t = data?.text;
    if (t == null || t.isEmpty) return;
    _insert(t);
  }

  Future<void> _insertMenu() async {
    final t = await showInsertSheet(context);
    if (t != null) _insert(t);
    _focus.requestFocus();
  }

  void _insert(String t) {
    final sel = _c.selection;
    final text = _c.text;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    _c.value = TextEditingValue(
      text: text.replaceRange(start, end, t),
      selection: TextSelection.collapsed(offset: start + t.length),
    );
  }

  /// Recent and favourite fonts first, then a few bundled ones.
  List<String> _quickFonts(FontCatalog c) {
    final out = <String>[];
    void add(String f) {
      if (!out.contains(f) && c.isAvailable(f)) out.add(f);
    }

    add(_font);
    c.recent.forEach(add);
    c.favorites.forEach(add);
    for (final f in FontCatalog.bundled.take(14)) {
      add(f.family);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final catalog = AppScope.of(context).fonts;
    final dir = _c.text.trim().isEmpty
        ? Directionality.of(context)
        : detectTextDirection(_c.text);
    final fontFamily = _font == 'System' ? null : _font;

    return Scaffold(
      backgroundColor: scheme.surface,
      resizeToAvoidBottomInset: true,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              scheme.primary.withValues(alpha: 0.10),
              scheme.surface,
              scheme.surface,
            ],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              // Header.
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 12, 0),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: l.cancel,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        widget.initial.isEmpty ? l.text : l.editText,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    AnimatedOpacity(
                      duration: PixTokens.fast,
                      opacity: _canSave ? 1 : 0.5,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 44),
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                        ),
                        onPressed: _canSave ? _done : null,
                        icon: const Icon(Icons.check_rounded),
                        label: Text(l.done),
                      ),
                    ),
                  ],
                ),
              ),
              // Writing area.
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Container(
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(
                        color: _focus.hasFocus
                            ? scheme.primary.withValues(alpha: 0.6)
                            : scheme.outlineVariant,
                        width: 1.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: scheme.primary.withValues(alpha: 0.08),
                          blurRadius: 24,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Focus(
                      onFocusChange: (_) => setState(() {}),
                      child: Stack(
                        children: [
                          // Two fingers resize the field's text (raw
                          // pointers: scrolling and selecting still work).
                          Listener(
                            onPointerDown: _pinchDown,
                            onPointerMove: _pinchMove,
                            onPointerUp: _pinchUp,
                            onPointerCancel: _pinchUp,
                            child: Center(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.fromLTRB(
                                  18,
                                  18,
                                  18,
                                  56,
                                ),
                                child: TextField(
                                  controller: _c,
                                  focusNode: _focus,
                                  autofocus: true,
                                  maxLines: null,
                                  // Short titles centred; paragraphs from the
                                  // start of the line, easier to read and edit.
                                  textAlign:
                                      _c.text.length > 40 ||
                                          _c.text.contains('\n')
                                      ? TextAlign.start
                                      : TextAlign.center,
                                  textDirection: dir,
                                  keyboardType: TextInputType.multiline,
                                  cursorColor: scheme.primary,
                                  cursorWidth: 2.5,
                                  style: TextStyle(
                                    fontFamily: fontFamily,
                                    fontFamilyFallback: FontCatalog.fallback,
                                    fontSize: _fieldSize,
                                    height: 1.5,
                                    color: scheme.onSurface,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: l.typeSomething,
                                    hintStyle: TextStyle(
                                      fontFamily: fontFamily,
                                      color: scheme.onSurfaceVariant.withValues(
                                        alpha: 0.5,
                                      ),
                                    ),
                                    filled: false,
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          PositionedDirectional(
                            end: 10,
                            bottom: 10,
                            child: _FieldZoom(
                              size: _fieldSize,
                              onChanged: _setFieldSize,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // What the fonts apply to.
              AnimatedSwitcher(
                duration: PixTokens.fast,
                child: Padding(
                  key: ValueKey(_selection != null),
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 2),
                  child: Row(
                    children: [
                      Icon(
                        _selection == null
                            ? Icons.notes_rounded
                            : Icons.highlight_alt_rounded,
                        size: 16,
                        color: _selection == null
                            ? scheme.onSurfaceVariant
                            : scheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _selection == null
                              ? l.fontForWholeHint
                              : l.fontForSelection,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: _selection == null
                                ? scheme.onSurfaceVariant
                                : scheme.primary,
                            fontWeight: _selection == null
                                ? null
                                : FontWeight.w700,
                          ),
                        ),
                      ),
                      if (_selection != null)
                        TextButton(
                          onPressed: _clearPartStyle,
                          child: Text(l.resetStyle),
                        ),
                    ],
                  ),
                ),
              ),
              // Quick fonts.
              ListenableBuilder(
                listenable: catalog,
                builder: (context, _) {
                  final fonts = _quickFonts(catalog);
                  return SizedBox(
                    height: 76,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        _FontChip(
                          label: l.allFonts,
                          preview: null,
                          selected: false,
                          onTap: _allFonts,
                        ),
                        for (final f in fonts)
                          _FontChip(
                            label: f,
                            preview: f,
                            selected: _selection == null && f == _font,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              _useFont(f);
                            },
                          ),
                      ],
                    ),
                  );
                },
              ),
              // Tools.
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _Tool(
                              icon: Icons.content_paste_rounded,
                              label: l.paste,
                              onTap: _paste,
                            ),
                            const SizedBox(width: 8),
                            _Tool(
                              icon: Icons.more_time_rounded,
                              label: l.insertMenu,
                              onTap: _insertMenu,
                            ),
                            const SizedBox(width: 8),
                            _Tool(
                              icon: Icons.backspace_rounded,
                              label: l.clearText,
                              onTap: _c.text.isEmpty ? null : _c.clear,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${_c.text.characters.length}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FontChip extends StatelessWidget {
  const _FontChip({
    required this.label,
    required this.preview,
    required this.selected,
    required this.onTap,
  });

  final String label;

  /// Font family to preview in; null for the "all fonts" chip.
  final String? preview;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final all = preview == null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Material(
        color: all
            ? scheme.primary
            : selected
            ? scheme.primary.withValues(alpha: 0.12)
            : scheme.onSurface.withValues(alpha: 0.05),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: selected ? scheme.primary : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minWidth: 76),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (all)
                  Icon(Icons.font_download_rounded, color: scheme.onPrimary)
                else
                  Text(
                    'Aa اب',
                    style: TextStyle(
                      fontFamily: preview == 'System' ? null : preview,
                      fontFamilyFallback: FontCatalog.fallback,
                      fontSize: 20,
                      height: 1.2,
                      color: selected ? scheme.primary : scheme.onSurface,
                    ),
                  ),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: all
                        ? scheme.onPrimary
                        : selected
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                    fontWeight: selected || all ? FontWeight.w800 : null,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Tool extends StatelessWidget {
  const _Tool({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FilledButton.tonalIcon(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 42),
        padding: const EdgeInsets.symmetric(horizontal: 14),
      ),
      onPressed: onTap,
      icon: Icon(icon, size: 18, color: onTap == null ? null : scheme.primary),
      label: Text(label),
    );
  }
}

/// The Insert sheet: today's date in the Gregorian, Hijri and Solar Hijri
/// calendars, the time, the weekday and common symbols, with a choice of
/// digit shapes. Returns the text to insert.
Future<String?> showInsertSheet(BuildContext context) =>
    showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _InsertSheet(),
    );

class _InsertSheet extends StatefulWidget {
  const _InsertSheet();

  @override
  State<_InsertSheet> createState() => _InsertSheetState();
}

class _InsertSheetState extends State<_InsertSheet> {
  DigitStyle? _digits;
  final DateTime _now = DateTime.now();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lang = Localizations.localeOf(context).languageCode;
    final digits =
        _digits ??
        (lang == 'ar'
            ? DigitStyle.arabic
            : lang == 'fa' || lang == 'ps' || lang == 'ur'
            ? DigitStyle.persian
            : DigitStyle.latin);
    final items = insertItems(_now, lang, digits);
    String title(InsertGroup g) => switch (g) {
      InsertGroup.gregorian => l.dateGregorian,
      InsertGroup.hijri => l.dateHijri,
      InsertGroup.solar => l.dateSolar,
      InsertGroup.time => l.timeLabel,
      InsertGroup.weekday => l.weekdayLabel,
      InsertGroup.symbols => l.symbolsLabel,
    };
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.62,
      minChildSize: 0.35,
      maxChildSize: 0.92,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          Row(
            children: [
              Icon(Icons.more_time_rounded, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l.insertMenu,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              SegmentedButton<DigitStyle>(
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: const [
                  ButtonSegment(value: DigitStyle.latin, label: Text('123')),
                  ButtonSegment(value: DigitStyle.arabic, label: Text('١٢٣')),
                  ButtonSegment(value: DigitStyle.persian, label: Text('۱۲۳')),
                ],
                selected: {digits},
                onSelectionChanged: (s) => setState(() => _digits = s.first),
              ),
            ],
          ),
          for (final g in InsertGroup.values) ...[
            Padding(
              padding: const EdgeInsets.only(top: 18, bottom: 8),
              child: Text(
                title(g),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final i in items.where((i) => i.group == g))
                  ActionChip(
                    label: Text(
                      i.text,
                      style: g == InsertGroup.symbols
                          ? const TextStyle(fontSize: 18)
                          : null,
                    ),
                    onPressed: () => Navigator.pop(context, i.text),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// − size + : the writing field's text size (not the layer's).
class _FieldZoom extends StatelessWidget {
  const _FieldZoom({required this.size, required this.onChanged});
  final double size;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    Widget button(IconData icon, double delta, String tip) => IconButton(
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      iconSize: 20,
      onPressed: () => onChanged(size + delta),
      icon: Icon(icon),
    );
    return Material(
      color: scheme.surfaceContainerHigh,
      shape: const StadiumBorder(),
      elevation: 1,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          button(Icons.text_decrease_rounded, -2, l.fieldTextSmaller),
          Text(
            '${size.round()}',
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          button(Icons.text_increase_rounded, 2, l.fieldTextLarger),
        ],
      ),
    );
  }
}
