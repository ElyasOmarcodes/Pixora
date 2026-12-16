import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../document/effects/adjust.dart';
import '../../../document/model/fill.dart';
import '../../../l10n/app_localizations.dart';
import '../../../ui/widgets/fill_picker.dart';
import '../../../ui/widgets/pix_slider.dart';
import 'effect_panels.dart';

/// Photoshop's Hue/Saturation: Master or one colour range, Colorize.
class HueSatEditor extends StatelessWidget {
  const HueSatEditor({super.key, required this.ctx});
  final FxEffectContext ctx;

  static const _rangeColors = [
    Color(0xFF9E9E9E),
    Color(0xFFE53935),
    Color(0xFFFDD835),
    Color(0xFF43A047),
    Color(0xFF00ACC1),
    Color(0xFF1E88E5),
    Color(0xFFD81B60),
  ];

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final e = ctx.effect;
    final colorize = e.number('colorize', 0) >= 1;
    final range = e.number('range', 0).round().clamp(0, 6);
    final names = [
      l.fxMaster,
      l.fxReds,
      l.fxYellows,
      l.fxGreens,
      l.fxCyans,
      l.fxBlues,
      l.fxMagentas,
    ];
    final prefix = range == 0 ? null : HueSat.rangeNames[range - 1];
    String key(String master, String suffix) =>
        prefix == null ? master : '$prefix$suffix';

    Widget slider(
      String k,
      String label,
      double min,
      double max,
      double fallback,
    ) => PixSlider(
      label: label,
      value: e.number(k, fallback).clamp(min, max),
      min: min,
      max: max,
      defaultValue: fallback,
      format: (v) => v.round().toString(),
      onChanged: (v) => ctx.set(k, v.roundToDouble(), live: true),
      onChangeEnd: (v) => ctx.set(k, v.roundToDouble()),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!colorize)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < names.length; i++)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      avatar: CircleAvatar(
                        radius: 5,
                        backgroundColor: _rangeColors[i],
                      ),
                      label: Text(names[i]),
                      selected: range == i,
                      onSelected: (_) => ctx.set('range', i),
                    ),
                  ),
              ],
            ),
          ),
        if (colorize) ...[
          slider('colorHue', l.hue, 0, 360, 0),
          slider('colorSaturation', l.saturation, 0, 100, 25),
          slider('colorLightness', l.fxLightness, -100, 100, 0),
        ] else ...[
          slider(key('hue', 'Hue'), l.hue, -180, 180, 0),
          slider(key('saturation', 'Sat'), l.saturation, -100, 100, 0),
          slider(key('lightness', 'Light'), l.fxLightness, -100, 100, 0),
        ],
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l.fxColorize),
          value: colorize,
          onChanged: (v) => ctx.set('colorize', v ? 1 : 0),
        ),
      ],
    );
  }
}

/// Gradient Map: the gradient dark → light tones are mapped to.
class GradientMapEditor extends StatelessWidget {
  const GradientMapEditor({super.key, required this.ctx});
  final FxEffectContext ctx;

  @override
  Widget build(BuildContext context) {
    final f = Adjust.gradientOf(ctx.effect);
    return FillPicker(
      value: f,
      allowPattern: false,
      aspect: 4,
      onChanged: (fill, {required live}) {
        if (fill == null) return;
        // A single colour maps every tone to it.
        final g = fill.kind == FillKind.solid
            ? PixFill.linear([fill.primary, fill.primary], angle: 0)
            : fill;
        ctx.set('fill', jsonEncode(g.toJson()), live: live);
      },
    );
  }
}
