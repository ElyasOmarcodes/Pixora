import 'package:flutter/material.dart';

import '../../../document/model/fill.dart';
import '../../../document/model/layer.dart';
import '../../../editor/editor_controller.dart';
import '../../../l10n/app_localizations.dart';
import '../../../document/render/text_layout.dart';
import '../../../ui/widgets/fill_picker.dart';
import '../../../ui/widgets/pix_slider.dart';
import 'panel_common.dart';

void _edit(
  EditorController editor,
  TextLayer Function(TextLayer t) f, {
  bool live = false,
}) => editor.editSelected<TextLayer>(f, live: live, label: 'text');

/// Alignment, weight, italic, underline, strike-through and letter case.
class TextStylePanel extends StatelessWidget {
  const TextStylePanel({super.key, required this.editor, required this.layer});
  final EditorController editor;
  final TextLayer layer;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    void edit(TextLayer Function(TextLayer t) f, {bool live = false}) =>
        _edit(editor, f, live: live);

    Widget toggle(IconData icon, String tip, bool on, VoidCallback onTap) =>
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: IconButton.filledTonal(
            tooltip: tip,
            isSelected: on,
            onPressed: onTap,
            icon: Icon(icon),
          ),
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _AlignRows(
          layer: layer,
          onChanged: (a) => edit((t) => t.copyWith(align: a)),
          onKashida: (k) => edit((t) => t.copyWith(kashida: k)),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          child: Row(
            children: [
              toggle(
                Icons.format_bold_rounded,
                l.bold,
                layer.fontWeight >= 700,
                () => edit(
                  (t) => t.copyWith(fontWeight: t.fontWeight >= 700 ? 0 : 700),
                ),
              ),
              toggle(
                Icons.format_italic_rounded,
                l.italic,
                layer.italic,
                () => edit((t) => t.copyWith(italic: !t.italic)),
              ),
              toggle(
                Icons.format_underline_rounded,
                l.underline,
                layer.underline,
                () => edit((t) => t.copyWith(underline: !t.underline)),
              ),
              toggle(
                Icons.format_strikethrough_rounded,
                l.strikethrough,
                layer.strike,
                () => edit((t) => t.copyWith(strike: !t.strike)),
              ),
              const SizedBox(width: 8),
              for (final (c, label) in [
                (PixTextCase.none, 'Aa'),
                (PixTextCase.upper, 'AA'),
                (PixTextCase.lower, 'aa'),
                (PixTextCase.title, 'Ab'),
              ])
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: ChoiceChip(
                    label: Text(label, textDirection: TextDirection.ltr),
                    tooltip: switch (c) {
                      PixTextCase.none => l.caseNone,
                      PixTextCase.upper => l.caseUpper,
                      PixTextCase.lower => l.caseLower,
                      PixTextCase.title => l.caseTitle,
                    },
                    selected: layer.textCase == c,
                    onSelected: (_) => edit((t) => t.copyWith(textCase: c)),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        PixSlider(
          label: l.weight,
          value: layer.fontWeight.toDouble(),
          min: 0,
          max: 900,
          defaultValue: 0,
          // 0: the font exactly as designed (no synthetic bold).
          format: (v) =>
              v < 50 ? l.fontOwnWeight : ((v / 100).round() * 100).toString(),
          onChanged: (v) => edit(
            (t) => t.copyWith(fontWeight: (v / 100).round() * 100),
            live: true,
          ),
          onChangeEnd: (_) => editor.commit('text'),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Bends the text along an arc.
class CurvePanel extends StatelessWidget {
  const CurvePanel({super.key, required this.editor, required this.layer});
  final EditorController editor;
  final TextLayer layer;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PixSlider(
          label: l.curve,
          value: layer.curve,
          min: -360,
          max: 360,
          defaultValue: 0,
          format: (v) => '${v.round()}°',
          onChanged: (v) => _edit(
            editor,
            (t) => t.copyWith(curve: v.roundToDouble()),
            live: true,
          ),
          onChangeEnd: (_) => editor.commit('text'),
        ),
        TileRow(
          children: [
            for (final (v, icon) in [
              (-180.0, Icons.sentiment_satisfied_rounded),
              (-90.0, Icons.expand_more_rounded),
              (0.0, Icons.horizontal_rule_rounded),
              (90.0, Icons.expand_less_rounded),
              (180.0, Icons.panorama_fish_eye_rounded),
              (360.0, Icons.circle_outlined),
            ])
              PanelTile(
                icon: icon,
                label: '${v.round()}°',
                selected: layer.curve == v,
                onTap: () => _edit(editor, (t) => t.copyWith(curve: v)),
              ),
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Coloured box behind the text: colour, padding and corner roundness.
class TextBackgroundPanel extends StatelessWidget {
  const TextBackgroundPanel({
    super.key,
    required this.editor,
    required this.layer,
  });
  final EditorController editor;
  final TextLayer layer;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final bg = layer.background;
    // How far a side can pull in: across the whole text.
    final laid = TextLayoutCache.instance.fill(layer);
    final textBox = Size(laid.width, laid.height);
    void edit(TextLayer Function(TextLayer t) f, {bool live = false}) =>
        _edit(editor, f, live: live);
    void commit([_]) => editor.commit('text');
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SwitchListTile.adaptive(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          title: Text(
            l.textBackground,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          value: bg != null,
          onChanged: (on) => edit(
            (t) => on
                ? t.copyWith(
                    // A box that contrasts with the text colour.
                    background: PixFill.color(
                      t.fill.primary.computeLuminance() > 0.5
                          ? const Color(0xFF111827)
                          : const Color(0xFFFFE066),
                    ),
                  )
                : t.copyWith(noBackground: true),
          ),
        ),
        if (bg != null) ...[
          FillPicker(
            value: bg,
            aspect: () {
              final z = TextLayoutCache.instance.sizeOf(layer);
              return z.height <= 0 ? 1.0 : z.width / z.height;
            }(),
            onChanged: (f, {required live}) {
              if (f != null) {
                edit((t) => t.copyWith(background: f), live: live);
              }
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: Text(
              l.bgSidesHint,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          // Each side from the text's edge, in % of the font size: past 0
          // it grows, below 0 it pulls in, as far as the text's middle.
          for (final (label, value, inward, set)
              in <
                (String, double, double, TextLayer Function(TextLayer, double))
              >[
                (
                  l.bgSideTop,
                  layer.bgTopSide,
                  textBox.height,
                  (t, v) => t.copyWith(bgTop: v),
                ),
                (
                  l.bgSideBottom,
                  layer.bgBottomSide,
                  textBox.height,
                  (t, v) => t.copyWith(bgBottom: v),
                ),
                (
                  l.bgSideLeft,
                  layer.bgLeftSide,
                  textBox.width,
                  (t, v) => t.copyWith(bgLeft: v),
                ),
                (
                  l.bgSideRight,
                  layer.bgRightSide,
                  textBox.width,
                  (t, v) => t.copyWith(bgRight: v),
                ),
              ])
            PixSlider(
              label: label,
              value: value.clamp(-inward / layer.fontSize, 2.0).toDouble(),
              min: -inward / layer.fontSize,
              max: 2,
              defaultValue: 0.2,
              format: (v) => '${(v * 100).round()}%',
              onChanged: (v) => edit((t) => set(t, v), live: true),
              onChangeEnd: commit,
            ),
          PixSlider(
            label: l.corners,
            value: layer.bgRadius,
            min: 0,
            max: 2,
            defaultValue: 0.2,
            format: (v) => '${(v * 100).round()}%',
            onChanged: (v) => edit((t) => t.copyWith(bgRadius: v), live: true),
            onChangeEnd: commit,
          ),
        ],
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Letter, word and line spacing.
class SpacingPanel extends StatelessWidget {
  const SpacingPanel({super.key, required this.editor, required this.layer});
  final EditorController editor;
  final TextLayer layer;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final fs = layer.fontSize;
    void commit([_]) => editor.commit('text');
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PixSlider(
          label: l.letterSpacing,
          value: layer.letterSpacing,
          min: -fs * 0.2,
          max: fs,
          defaultValue: 0,
          onChanged: (v) => _edit(
            editor,
            (t) => t.copyWith(letterSpacing: v.roundToDouble()),
            live: true,
          ),
          onChangeEnd: commit,
        ),
        PixSlider(
          label: l.wordSpacing,
          value: layer.wordSpacing,
          min: -fs * 0.3,
          max: fs * 2,
          defaultValue: 0,
          onChanged: (v) => _edit(
            editor,
            (t) => t.copyWith(wordSpacing: v.roundToDouble()),
            live: true,
          ),
          onChangeEnd: commit,
        ),
        PixSlider(
          label: l.lineHeight,
          value: layer.lineHeight,
          min: 0.6,
          max: 3,
          defaultValue: 1.3,
          format: (v) => v.toStringAsFixed(2),
          onChanged: (v) =>
              _edit(editor, (t) => t.copyWith(lineHeight: v), live: true),
          onChangeEnd: commit,
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Alignment buttons laid out visually (left → right, whatever the text
/// direction), the four Photoshop justify modes when justifying, and the
/// kashida length for right-to-left text.
class _AlignRows extends StatelessWidget {
  const _AlignRows({
    required this.layer,
    required this.onChanged,
    required this.onKashida,
  });
  final TextLayer layer;
  final ValueChanged<PixTextAlign> onChanged;
  final ValueChanged<PixKashida> onKashida;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final rtl = detectTextDirection(layer.displayText) == TextDirection.rtl;
    final a = layer.align;
    // Visual left / right in the layer's own direction.
    final left = rtl ? PixTextAlign.end : PixTextAlign.start;
    final right = rtl ? PixTextAlign.start : PixTextAlign.end;
    final jLeft = rtl ? PixTextAlign.justifyEnd : PixTextAlign.justify;
    final jRight = rtl ? PixTextAlign.justify : PixTextAlign.justifyEnd;
    const justifyKey = PixTextAlign.justifyAll; // stands for any justify
    final scheme = Theme.of(context).colorScheme;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: SegmentedButton<PixTextAlign>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: left,
                  icon: const Icon(Icons.format_align_left_rounded),
                  tooltip: rtl ? l.alignEnd : l.alignStart,
                ),
                ButtonSegment(
                  value: PixTextAlign.center,
                  icon: const Icon(Icons.format_align_center_rounded),
                  tooltip: l.alignCenter,
                ),
                ButtonSegment(
                  value: right,
                  icon: const Icon(Icons.format_align_right_rounded),
                  tooltip: rtl ? l.alignStart : l.alignEnd,
                ),
                ButtonSegment(
                  value: justifyKey,
                  icon: const Icon(Icons.format_align_justify_rounded),
                  tooltip: l.justify,
                ),
              ],
              selected: {a.isJustify ? justifyKey : a},
              onSelectionChanged: (s) {
                final v = s.first;
                if (v == justifyKey) {
                  if (!a.isJustify) onChanged(PixTextAlign.justify);
                } else {
                  onChanged(v);
                }
              },
            ),
          ),
          if (a.isJustify) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: SegmentedButton<PixTextAlign>(
                showSelectedIcon: false,
                segments: [
                  for (final (v, last, tip) in [
                    (jLeft, TextAlign.left, l.justifyLastLeft),
                    (
                      PixTextAlign.justifyCenter,
                      TextAlign.center,
                      l.justifyLastCenter,
                    ),
                    (jRight, TextAlign.right, l.justifyLastRight),
                    (PixTextAlign.justifyAll, TextAlign.justify, l.justifyAll),
                  ])
                    ButtonSegment(
                      value: v,
                      tooltip: tip,
                      icon: CustomPaint(
                        size: const Size(22, 20),
                        painter: _JustifyIcon(
                          last,
                          a == v
                              ? scheme.onSecondaryContainer
                              : scheme.onSurface,
                        ),
                      ),
                    ),
                ],
                selected: {a},
                onSelectionChanged: (s) => onChanged(s.first),
              ),
            ),
            if (rtl)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Directionality(
                  textDirection: Directionality.of(context),
                  child: Row(
                    children: [
                      Text(
                        l.kashida,
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final (k, label) in [
                                (PixKashida.none, l.kashidaNone),
                                (PixKashida.short, l.kashidaShort),
                                (PixKashida.medium, l.kashidaMedium),
                                (PixKashida.long, l.kashidaLong),
                              ])
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 6,
                                  ),
                                  child: ChoiceChip(
                                    label: Text(label),
                                    selected: layer.kashida == k,
                                    onSelected: (_) => onKashida(k),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// Photoshop-style justify icon: full lines with the last one placed left,
/// centred, right or full width.
class _JustifyIcon extends CustomPainter {
  _JustifyIcon(this.last, this.color);
  final TextAlign last;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    const rows = 4;
    final gap = (size.height - 4) / (rows - 1);
    for (var i = 0; i < rows; i++) {
      final y = 2 + i * gap;
      var x0 = 2.0, x1 = size.width - 2;
      if (i == rows - 1 && last != TextAlign.justify) {
        final w = (x1 - x0) * 0.5;
        switch (last) {
          case TextAlign.left:
            x1 = x0 + w;
          case TextAlign.right:
            x0 = x1 - w;
          default:
            x0 = (size.width - w) / 2;
            x1 = x0 + w;
        }
      }
      canvas.drawLine(Offset(x0, y), Offset(x1, y), p);
    }
  }

  @override
  bool shouldRepaint(_JustifyIcon old) =>
      old.last != last || old.color != color;
}
