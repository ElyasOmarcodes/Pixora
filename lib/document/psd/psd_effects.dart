import 'dart:math' as math;
import 'dart:ui';

import '../../core/psd/psd_descriptor.dart';
import '../../core/psd/psd_reader.dart' show CmykToRgb;
import '../model/effect.dart';
import '../model/fill.dart';
import '../model/layer_stroke.dart';
import 'psd_mapping.dart';

/// Photoshop layer styles (the `lfx2` / `lmfx` descriptor) as Pixora
/// effects and the Stroke style.
class PsdStyles {
  PsdStyles(this.effects, this.stroke, this.unsupported);

  final List<LayerEffect> effects;
  final LayerStroke? stroke;

  /// Photoshop names of styles that had no Pixora equivalent (or were
  /// only approximated).
  final List<String> unsupported;

  static PsdStyles read(
    PsdDescriptor fx, {
    required double globalAngle,
    required double globalAltitude,
    CmykToRgb? cmyk,
  }) {
    final master = fx.boolean('masterFXSwitch') ?? true;
    final effects = <LayerEffect>[];
    final unsupported = <String>[];
    LayerStroke? stroke;

    Iterable<PsdDescriptor> all(String single, String multi) sync* {
      final list = fx.list(multi);
      if (list != null) {
        for (final it in list) {
          if (it.value is PsdDescriptor) yield it.value as PsdDescriptor;
        }
        return;
      }
      final one = fx.obj(single);
      if (one != null) yield one;
    }

    bool on(PsdDescriptor d) => master && (d.boolean('enab') ?? true);
    bool present(PsdDescriptor d) => d.boolean('present') ?? true;
    Color col(PsdDescriptor d, [String key = 'Clr ']) =>
        PsdMapping.color(d.obj(key), cmyk: cmyk) ?? const Color(0xFF000000);
    double pct(PsdDescriptor d, String key, double def) =>
        ((d.number(key) ?? def) / 100).clamp(0.0, 1.0);
    int blend(PsdDescriptor d, String key) =>
        PsdMapping.styleBlendIndex(PsdMapping.blendOfEnum(d.enumValue(key)));
    double num(PsdDescriptor d, String key, double def) => d.number(key) ?? def;
    (double, double, bool) light(PsdDescriptor d) {
      final global = d.boolean('uglg') ?? true;
      return (
        global ? globalAngle : num(d, 'lagl', 120),
        global ? globalAltitude : num(d, 'Lald', 30),
        global,
      );
    }

    for (final d in all('DrSh', 'dropShadowMulti')) {
      if (!present(d)) continue;
      final (angle, _, global) = light(d);
      final dist = num(d, 'Dstn', 5);
      final r = angle * math.pi / 180;
      effects.add(
        LayerEffect(
          type: 'shadow',
          enabled: on(d),
          params: {
            'global': global ? 1 : 0,
            'dx': _r(-dist * math.cos(r)),
            'dy': _r(dist * math.sin(r)),
            'blur': num(d, 'blur', 5),
            'spread': num(d, 'Ckmt', 0),
            'opacity': pct(d, 'Opct', 75),
            'color': col(d).toARGB32(),
            'blend': blend(d, 'Md  '),
            'squash': 0,
          },
        ),
      );
    }
    for (final d in all('IrSh', 'innerShadowMulti')) {
      if (!present(d)) continue;
      final (angle, _, global) = light(d);
      effects.add(
        LayerEffect(
          type: 'innerShadow',
          enabled: on(d),
          params: {
            'global': global ? 1 : 0,
            'distance': num(d, 'Dstn', 5),
            'angle': (angle % 360 + 360) % 360,
            'blur': num(d, 'blur', 5),
            'spread': num(d, 'Ckmt', 0),
            'opacity': pct(d, 'Opct', 75),
            'color': col(d).toARGB32(),
            'blend': blend(d, 'Md  '),
          },
        ),
      );
    }
    for (final (key, type) in const [('OrGl', 'glow'), ('IrGl', 'innerGlow')]) {
      final d = fx.obj(key);
      if (d == null || !present(d)) continue;
      final grad = PsdMapping.gradient(d, cmyk: cmyk);
      effects.add(
        LayerEffect(
          type: type,
          enabled: on(d),
          params: {
            'v': 2,
            'blend': blend(d, 'Md  '),
            'opacity': pct(d, 'Opct', 75),
            'noise': num(d, 'Nose', 0),
            'color': (grad?.primary ?? col(d)).toARGB32(),
            'fill': grad != null ? 1 : 0,
            if (grad != null) 'color2': grad.colors.last.toARGB32(),
            'technique': d.enumValue('GlwT') == 'PrBL' ? 1 : 0,
            'source': d.enumValue('glwS') == 'SrcC' ? 1 : 0,
            'spread': num(d, 'Ckmt', 0),
            'size': num(d, 'blur', 5),
            'range': num(d, 'Inpr', 50).clamp(1, 100),
            'jitter': num(d, 'ShdN', 0),
          },
        ),
      );
    }
    final bevel = fx.obj('ebbl');
    if (bevel != null && present(bevel)) {
      final (angle, altitude, global) = light(bevel);
      effects.add(
        LayerEffect(
          type: 'bevel',
          enabled: on(bevel),
          params: {
            'global': global ? 1 : 0,
            'v': 2,
            'style': switch (bevel.enumValue('bvlS')) {
              'OtrB' => 1,
              'Embs' => 2,
              'PlEb' => 3,
              'strokeEmboss' => 4,
              _ => 0,
            },
            'technique': switch (bevel.enumValue('bvlT')) {
              'PrBL' => 1,
              'Slmt' => 2,
              _ => 0,
            },
            'depth': num(bevel, 'srgR', 100).clamp(1, 1000),
            'direction': bevel.enumValue('bvlD') == 'Out ' ? 1 : 0,
            'size': num(bevel, 'blur', 5).clamp(0, 250),
            'soften': num(bevel, 'Sftn', 0).clamp(0, 16),
            'angle': _r(((angle + 180) % 360 + 360) % 360 - 180),
            'altitude': altitude.clamp(0, 90),
            'highlightMode': blend(bevel, 'hglM'),
            'highlight': col(bevel, 'hglC').toARGB32(),
            'highlightOpacity': pct(bevel, 'hglO', 75),
            'shadowMode': blend(bevel, 'sdwM'),
            'shadowColor': col(bevel, 'sdwC').toARGB32(),
            'shadowOpacity': pct(bevel, 'sdwO', 75),
          },
        ),
      );
    }
    final satin = fx.obj('ChFX');
    if (satin != null && present(satin)) {
      effects.add(
        LayerEffect(
          type: 'satin',
          enabled: on(satin),
          params: {
            'blend': blend(satin, 'Md  '),
            'color': col(satin).toARGB32(),
            'opacity': pct(satin, 'Opct', 50),
            'angle': _r(
              ((num(satin, 'lagl', 19) + 180) % 360 + 360) % 360 - 180,
            ),
            'distance': num(satin, 'Dstn', 11),
            'size': num(satin, 'blur', 14),
            'invert': (satin.boolean('Invr') ?? true) ? 1 : 0,
          },
        ),
      );
    }
    for (final d in all('SoFi', 'solidFillMulti')) {
      if (!present(d)) continue;
      if (PsdMapping.blendOfEnum(d.enumValue('Md  ')).index != 0) {
        unsupported.add('Color Overlay (blend)');
      }
      effects.add(
        LayerEffect(
          type: 'colorFill',
          enabled: on(d),
          params: {
            'color': col(d).toARGB32(),
            'amount': pct(d, 'Opct', 100),
            'mode': 0,
          },
        ),
      );
    }
    for (final d in all('GrFl', 'gradientFillMulti')) {
      if (!present(d)) continue;
      // No gradient overlay in Pixora: its mid colour as a colour overlay.
      final g = PsdMapping.gradient(d, cmyk: cmyk);
      unsupported.add('Gradient Overlay');
      if (g == null) continue;
      effects.add(
        LayerEffect(
          type: 'colorFill',
          enabled: on(d),
          params: {
            'color': g.colorAt(0.5).withValues(alpha: 1).toARGB32(),
            'amount': pct(d, 'Opct', 100),
            'mode': 0,
          },
        ),
      );
    }
    if (fx.obj('patternFill') != null ||
        (fx.list('patternFillMulti')?.isNotEmpty ?? false)) {
      unsupported.add('Pattern Overlay');
    }
    for (final d in all('FrFX', 'frameFXMulti')) {
      if (!present(d) || stroke != null) {
        if (stroke != null) unsupported.add('Stroke (2nd)');
        continue;
      }
      final paint = d.enumValue('PntT');
      PixFill fill;
      if (paint == 'GrFl') {
        fill = PsdMapping.gradient(d, cmyk: cmyk) ?? PixFill.color(col(d));
      } else {
        if (paint == 'Ptrn') unsupported.add('Stroke (pattern)');
        fill = PixFill.color(col(d));
      }
      stroke = LayerStroke(
        size: num(d, 'Sz  ', 3),
        fill: fill,
        position: switch (d.enumValue('Styl')) {
          'InsF' => StrokePosition.inside,
          'CtrF' => StrokePosition.center,
          _ => StrokePosition.outside,
        },
        opacity: pct(d, 'Opct', 100),
        blend: PsdMapping.blendOfEnum(d.enumValue('Md  ')),
        enabled: on(d),
      );
    }
    return PsdStyles(effects, stroke, unsupported);
  }

  static double _r(double v) => double.parse(v.toStringAsFixed(2));
}
