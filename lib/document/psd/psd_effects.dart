import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import '../../core/psd/psd_descriptor.dart';
import '../../core/psd/psd_reader.dart' show CmykToRgb;
import '../model/blend.dart';
import '../model/effect.dart';
import '../model/fill.dart';
import '../model/layer_stroke.dart';
import '../render/document_renderer.dart';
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
    PixFill? Function(PsdDescriptor d)? pattern,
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
    // Photoshop stacks Pattern, then Gradient, then Color Overlay on top:
    // Pixora paints Color Fills in list order, so they go in that order.
    final overlays = <LayerEffect>[];
    for (final d in all('GrFl', 'gradientFillMulti')) {
      if (!present(d)) continue;
      final g = PsdMapping.gradient(d, cmyk: cmyk);
      if (g == null) continue;
      if (d.boolean('Algn') == false) {
        unsupported.add('Gradient Overlay (align)');
      }
      overlays.add(
        LayerEffect(
          type: 'colorFill',
          enabled: on(d),
          params: {
            'color': g.colorAt(0.5).withValues(alpha: 1).toARGB32(),
            'amount': pct(d, 'Opct', 100),
            'mode': 0,
            'blend': PsdMapping.blendOfEnum(d.enumValue('Md  ')).index,
            'fill': jsonEncode(g.toJson()),
          },
        ),
      );
    }
    for (final d in all('SoFi', 'solidFillMulti')) {
      if (!present(d)) continue;
      overlays.add(
        LayerEffect(
          type: 'colorFill',
          enabled: on(d),
          params: {
            'color': col(d).toARGB32(),
            'amount': pct(d, 'Opct', 100),
            'mode': 0,
            'blend': PsdMapping.blendOfEnum(d.enumValue('Md  ')).index,
          },
        ),
      );
    }
    final patterns = <LayerEffect>[];
    for (final d in all('patternFill', 'patternFillMulti')) {
      if (!present(d)) continue;
      final f = pattern?.call(d);
      if (f == null) {
        unsupported.add('Pattern Overlay');
        continue;
      }
      patterns.add(
        LayerEffect(
          type: 'colorFill',
          enabled: on(d),
          params: {
            'color': 0xFF808080,
            'amount': pct(d, 'Opct', 100),
            'mode': 0,
            'blend': PsdMapping.blendOfEnum(d.enumValue('Md  ')).index,
            'fill': jsonEncode(f.toJson()),
          },
        ),
      );
    }
    effects
      ..addAll(patterns)
      ..addAll(overlays);
    for (final d in all('FrFX', 'frameFXMulti')) {
      if (!present(d) || stroke != null) {
        if (stroke != null) unsupported.add('Stroke (2nd)');
        continue;
      }
      final paint = d.enumValue('PntT');
      PixFill fill;
      if (paint == 'GrFl') {
        fill = PsdMapping.gradient(d, cmyk: cmyk) ?? PixFill.color(col(d));
      } else if (paint == 'Ptrn') {
        final f = pattern?.call(d);
        if (f == null) unsupported.add('Stroke (pattern)');
        fill = f ?? PixFill.color(col(d));
      } else {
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

  /// Effect types [write] can express.
  static bool canWrite(LayerEffect e) => switch (e.type) {
    'shadow' || 'innerShadow' || 'glow' || 'innerGlow' => true,
    'bevel' || 'satin' => true,
    'colorFill' =>
      e.number('mode', 0).round() == 0 &&
          !(DocumentRenderer.colorFillOverlay(e)?.isPattern ?? false),
    _ => false,
  };

  /// Whether Photoshop's Stroke style draws [s] the same: its outside and
  /// centre strokes always have round corners.
  static bool canWriteStroke(LayerStroke s) =>
      s.join == StrokeJoin.round || s.position == StrokePosition.inside;

  /// Pixora styles as an `lfx2` descriptor (null when there are none).
  static PsdDescriptor? write(
    List<LayerEffect> effects,
    LayerStroke? stroke, {
    required double globalAngle,
    required double globalAltitude,
  }) {
    final items = <String, PsdItem>{
      'Scl ': PsdItem.unit('#Prc', 100),
      'masterFXSwitch': PsdItem.boolean(true),
    };
    PsdItem color(Color c) => PsdItem.obj(PsdMapping.colorDescriptor(c));
    PsdItem blend(LayerEffect e, String key, int def) => PsdItem.enumv(
      'BlnM',
      PsdMapping.enumOfBlend(
        PixBlendMode.values[e
            .number(key, def.toDouble())
            .round()
            .clamp(0, PixBlendMode.values.length - 1)],
      ),
    );
    PsdItem pct(double v) => PsdItem.unit('#Prc', (v * 100).clamp(0, 100));
    PsdItem px(double v) => PsdItem.unit('#Pxl', v);
    PsdItem ang(double v) => PsdItem.unit('#Ang', v);
    PsdItem contour() => PsdItem.obj(
      PsdDescriptor('ShpC', {
        'Nm  ': PsdItem.text('Linear'),
        'Crv ': PsdItem.list([
          for (final v in const [0.0, 255.0])
            PsdItem.obj(
              PsdDescriptor('CrPt', {
                'Hrzn': PsdItem.doub(v),
                'Vrtc': PsdItem.doub(v),
              }),
            ),
        ]),
      }),
    );
    Map<String, PsdItem> head(LayerEffect e) => {
      'enab': PsdItem.boolean(e.enabled),
      'present': PsdItem.boolean(true),
      'showInDialog': PsdItem.boolean(true),
    };
    bool global(LayerEffect e) => e.number('global', 0) >= 1;

    final shadows = <PsdItem>[], inner = <PsdItem>[], fills = <PsdItem>[];
    final gradients = <PsdItem>[];
    for (final e in effects) {
      if (!canWrite(e)) continue;
      switch (e.type) {
        case 'shadow':
          final dx = e.number('dx', 12), dy = e.number('dy', 12);
          final g = global(e);
          final a = g ? globalAngle : math.atan2(dy, -dx) * 180 / math.pi;
          shadows.add(
            PsdItem.obj(
              PsdDescriptor('DrSh', {
                ...head(e),
                'Md  ': blend(e, 'blend', 0),
                'Clr ': color(e.color('color', const Color(0xFF000000))),
                'Opct': pct(e.number('opacity', 0.55)),
                'uglg': PsdItem.boolean(g),
                'lagl': ang(_r(a)),
                'Dstn': px(_r(math.sqrt(dx * dx + dy * dy))),
                'Ckmt': px(e.number('spread', 0)),
                'blur': px(e.number('blur', 16)),
                'Nose': pct(0),
                'AntA': PsdItem.boolean(false),
                'TrnS': contour(),
                'layerConceals': PsdItem.boolean(true),
              }),
            ),
          );
        case 'innerShadow':
          final g = global(e);
          inner.add(
            PsdItem.obj(
              PsdDescriptor('IrSh', {
                ...head(e),
                'Md  ': blend(e, 'blend', 0),
                'Clr ': color(e.color('color', const Color(0xFF000000))),
                'Opct': pct(e.number('opacity', 0.6)),
                'uglg': PsdItem.boolean(g),
                'lagl': ang(g ? globalAngle : e.number('angle', 45)),
                'Dstn': px(e.number('distance', 8)),
                'Ckmt': px(e.number('spread', 0)),
                'blur': px(e.number('blur', 10)),
                'Nose': pct(0),
                'AntA': PsdItem.boolean(false),
                'TrnS': contour(),
              }),
            ),
          );
        case 'glow' || 'innerGlow':
          final isInner = e.type == 'innerGlow';
          items[isInner ? 'IrGl' : 'OrGl'] = PsdItem.obj(
            PsdDescriptor(isInner ? 'IrGl' : 'OrGl', {
              ...head(e),
              'Md  ': blend(e, 'blend', 5),
              'Clr ': color(e.color('color', const Color(0xFFFFFFBE))),
              'Opct': pct(e.number('opacity', 0.75)),
              'GlwT': PsdItem.enumv(
                'BETE',
                e.number('technique', 0) >= 1 ? 'PrBL' : 'SfBL',
              ),
              'Ckmt': px(e.number('spread', 0)),
              'blur': px(e.number('size', 5)),
              'Nose': PsdItem.unit('#Prc', e.number('noise', 0)),
              'ShdN': PsdItem.unit('#Prc', e.number('jitter', 0)),
              'AntA': PsdItem.boolean(false),
              'TrnS': contour(),
              'Inpr': PsdItem.unit('#Prc', e.number('range', 50)),
              if (isInner)
                'glwS': PsdItem.enumv(
                  'IGSr',
                  e.number('source', 0) >= 1 ? 'SrcC' : 'SrcE',
                ),
            }),
          );
        case 'bevel':
          final g = global(e);
          items['ebbl'] = PsdItem.obj(
            PsdDescriptor('ebbl', {
              ...head(e),
              'hglM': blend(e, 'highlightMode', 5),
              'hglC': color(e.color('highlight', const Color(0xFFFFFFFF))),
              'hglO': pct(e.number('highlightOpacity', 0.75)),
              'sdwM': blend(e, 'shadowMode', 2),
              'sdwC': color(e.color('shadowColor', const Color(0xFF000000))),
              'sdwO': pct(e.number('shadowOpacity', 0.75)),
              'bvlT': PsdItem.enumv(
                'bvlT',
                const ['SfBL', 'PrBL', 'Slmt'][e
                    .number('technique', 0)
                    .round()
                    .clamp(0, 2)],
              ),
              'bvlS': PsdItem.enumv(
                'BESl',
                const ['InrB', 'OtrB', 'Embs', 'PlEb', 'strokeEmboss'][e
                    .number('style', 0)
                    .round()
                    .clamp(0, 4)],
              ),
              'uglg': PsdItem.boolean(g),
              'lagl': ang(g ? globalAngle : e.number('angle', 120)),
              'Lald': ang(g ? globalAltitude : e.number('altitude', 30)),
              'srgR': PsdItem.unit('#Prc', e.number('depth', 100)),
              'blur': px(e.number('size', 5)),
              'bvlD': PsdItem.enumv(
                'BESs',
                e.number('direction', 0) >= 1 ? 'Out ' : 'In  ',
              ),
              'TrnS': contour(),
              'antialiasGloss': PsdItem.boolean(false),
              'Sftn': px(e.number('soften', 0)),
              'useShape': PsdItem.boolean(false),
              'useTexture': PsdItem.boolean(false),
            }),
          );
        case 'satin':
          items['ChFX'] = PsdItem.obj(
            PsdDescriptor('ChFX', {
              ...head(e),
              'Md  ': blend(e, 'blend', 2),
              'Clr ': color(e.color('color', const Color(0xFF000000))),
              'AntA': PsdItem.boolean(true),
              'Invr': PsdItem.boolean(e.number('invert', 1) >= 1),
              'Opct': pct(e.number('opacity', 0.5)),
              'lagl': ang(e.number('angle', 19)),
              'Dstn': px(e.number('distance', 11)),
              'blur': px(e.number('size', 14)),
              'MpgS': contour(),
            }),
          );
        case 'colorFill':
          final g = DocumentRenderer.colorFillOverlay(e);
          if (g != null) {
            gradients.add(
              PsdItem.obj(
                PsdDescriptor('GrFl', {
                  ...head(e),
                  'Md  ': blend(e, 'blend', 0),
                  'Opct': pct(e.number('amount', 1)),
                  ...PsdMapping.gradientItems(g),
                }),
              ),
            );
            break;
          }
          fills.add(
            PsdItem.obj(
              PsdDescriptor('SoFi', {
                ...head(e),
                'Md  ': blend(e, 'blend', 0),
                'Opct': pct(e.number('amount', 1)),
                'Clr ': color(e.color('color', const Color(0xFFFF4D6D))),
              }),
            ),
          );
      }
    }
    if (shadows.isNotEmpty) items['dropShadowMulti'] = PsdItem.list(shadows);
    if (inner.isNotEmpty) items['innerShadowMulti'] = PsdItem.list(inner);
    if (fills.isNotEmpty) items['solidFillMulti'] = PsdItem.list(fills);
    if (gradients.isNotEmpty) {
      items['gradientFillMulti'] = PsdItem.list(gradients);
    }
    final st = stroke;
    if (st != null) {
      items['frameFXMulti'] = PsdItem.list([
        PsdItem.obj(
          PsdDescriptor('FrFX', {
            'enab': PsdItem.boolean(st.enabled),
            'present': PsdItem.boolean(true),
            'showInDialog': PsdItem.boolean(true),
            'Styl': PsdItem.enumv('FStl', switch (st.position) {
              StrokePosition.inside => 'InsF',
              StrokePosition.center => 'CtrF',
              StrokePosition.outside => 'OutF',
            }),
            'PntT': PsdItem.enumv('FrFl', st.fill.isGradient ? 'GrFl' : 'SClr'),
            'Md  ': PsdItem.enumv('BlnM', PsdMapping.enumOfBlend(st.blend)),
            'Opct': pct(st.opacity),
            'Sz  ': px(st.size),
            'Clr ': color(st.fill.primary),
            if (st.fill.isGradient) ...PsdMapping.gradientItems(st.fill),
          }),
        ),
      ]);
    }
    if (items.length == 2) return null;
    return PsdDescriptor('null', items);
  }

  static double _r(double v) => double.parse(v.toStringAsFixed(2));
}
