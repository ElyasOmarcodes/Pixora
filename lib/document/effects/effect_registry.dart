import 'dart:convert';
import 'dart:ui';

import '../model/blend.dart';
import '../model/effect.dart';
import '../model/fill.dart';
import '../model/warp.dart';
import '../render/color_matrix.dart';
import '../render/filter_engine.dart';
import 'adjust.dart';
import 'tone.dart';

/// adjust / filter: colour; blur / noise: pixel filters (applied before
/// the mask, like smart filters); style: layer styles.
enum EffectCategory { adjust, filter, style, blur, noise }

enum EffectParamKind { number, color }

/// Describes one tweakable value of an effect (drives sliders in the UI and
/// the argument schema exposed to automation / the AI agent).
class EffectParam {
  const EffectParam.number(
    this.key, {
    required this.min,
    required this.max,
    required double defaultValue,
    this.step,
  }) : kind = EffectParamKind.number,
       defaultNumber = defaultValue,
       defaultColor = null;

  const EffectParam.color(this.key, {required Color defaultValue})
    : kind = EffectParamKind.color,
      defaultColor = defaultValue,
      defaultNumber = 0,
      min = 0,
      max = 0,
      step = null;

  final String key;
  final EffectParamKind kind;
  final double min;
  final double max;
  final double? step;
  final double defaultNumber;
  final Color? defaultColor;

  Object get defaultValue =>
      kind == EffectParamKind.color ? defaultColor!.toARGB32() : defaultNumber;
}

/// A drop shadow / glow drawn beneath the layer content.
class ShadowSpec {
  const ShadowSpec({
    required this.offset,
    required this.blur,
    required this.color,
    this.blend = PixBlendMode.normal,
    this.squash = 0,
  });
  final Offset offset;
  final double blur;
  final Color color;

  /// 0..0.95: the shadow flattened onto the ground — squeezed upright
  /// towards the layer's bottom edge, so it reads as a floor shadow under
  /// a standing object (what designers fake in Photoshop by transforming
  /// a copy of the shadow).
  final double squash;

  /// How the shadow composites with what is beneath it (Photoshop's
  /// Blend Mode inside Drop Shadow; Multiply is the classic choice).
  final PixBlendMode blend;
}

/// Bevel & emboss, Photoshop style: a light and a dark edge derived from
/// the layer's shape.
enum BevelStyle { inner, outer, emboss, pillow }

class BevelSpec {
  const BevelSpec({
    required this.style,
    required this.depth,
    required this.size,
    required this.soften,
    required this.angle,
    required this.highlight,
    required this.shadow,
  });
  final BevelStyle style;

  /// Offset of the lit / shaded edges, px.
  final double depth;

  /// Blur of the edges, px.
  final double size;

  /// Extra softening blur, px.
  final double soften;

  /// Light direction, radians (0 = from the right, clockwise).
  final double angle;
  final Color highlight;
  final Color shadow;
}

/// Photoshop's Satin: two blurred, offset copies of the shape, their
/// difference coloured and laid inside the shape.
class SatinSpec {
  const SatinSpec({
    required this.blend,
    required this.color,
    required this.opacity,
    required this.angle,
    required this.distance,
    required this.size,
    required this.invert,
  });

  factory SatinSpec.of(LayerEffect e) => SatinSpec(
    blend:
        PixBlendMode.values[e
            .number('blend', 2)
            .round()
            .clamp(0, PixBlendMode.values.length - 1)],
    color: e.color('color', const Color(0xFF000000)),
    opacity: e.number('opacity', 0.5).clamp(0.0, 1.0),
    angle: e.number('angle', 19),
    distance: e.number('distance', 11).clamp(0.0, 1000.0),
    size: e.number('size', 14).clamp(0.0, 1000.0),
    invert: e.number('invert', 1) >= 1,
  );

  final PixBlendMode blend;
  final Color color;
  final double opacity;

  /// Degrees, Photoshop convention (counter-clockwise from the right).
  final double angle;
  final double distance;
  final double size;
  final bool invert;

  /// Offset of the first copy (document space); the second goes the
  /// other way.
  Offset get offset =>
      Offset.fromDirection(-angle * 3.141592653589793 / 180, distance / 2);
}

/// Photoshop-style 3D extrusion: the layer pushed back along [angle] for
/// [depth] px, its sides lit by a light (each side by the way it faces),
/// in a colour or the layer's own pixels, narrowing ([backScale]) or
/// twisting towards the back.
class ExtrudeSpec {
  const ExtrudeSpec({
    required this.depth,
    required this.angle,
    required this.color,
    required this.shade,
    this.color2 = const Color(0xFF000000),
    this.backMix = 0,
    this.layerMaterial = false,
    this.materialFill,
    this.lightAngle = 120,
    this.altitude = 30,
    this.intensity = 0,
    this.ambient = 1,
    this.gloss = 0,
    this.backScale = 1,
    this.twist = 0,
  });

  factory ExtrudeSpec.of(LayerEffect e) {
    double n(String k, double d) => e.number(k, d);
    final v2 = n('v', 0) >= 2;
    return ExtrudeSpec(
      depth: n('depth', 24).clamp(0.0, 2000.0),
      angle: n('angle', 45) * 3.141592653589793 / 180,
      color: e.color('color', const Color(0xFF1E3A8A)),
      shade: n('shade', 0.5).clamp(0.0, 1.0),
      color2: e.color('color2', const Color(0xFF000000)),
      backMix: n('backMix', 0).clamp(0.0, 100.0) / 100,
      layerMaterial: n('material', 0).round() == 1,
      materialFill: n('material', 0).round() == 2
          ? _fillOf(e.string('matFill'))
          : null,
      lightAngle: n('lightAngle', 120),
      altitude: n('altitude', 30).clamp(0.0, 90.0),
      // Older projects: flat sides, as before.
      intensity: v2 ? n('intensity', 100).clamp(0.0, 200.0) / 100 : 0,
      ambient: v2 ? n('ambient', 50).clamp(0.0, 100.0) / 100 : 1,
      gloss: n('gloss', 0).clamp(0.0, 100.0) / 100,
      backScale: n('scale', 100).clamp(10.0, 300.0) / 100,
      twist: n('twist', 0).clamp(-360.0, 360.0),
    );
  }

  final double depth;

  /// Radians: where the extrusion goes (document space).
  final double angle;

  /// Side colour (Color material).
  final Color color;

  /// 0..1 darkening towards the back.
  final double shade;

  /// Colour material: the sides turn from [color] at the front towards
  /// [color2] at the back, by [backMix] (0..1) — gold to deep gold, pink
  /// to magenta — instead of only darkening.
  final Color color2;
  final double backMix;

  /// The side colour at fraction [u] of the depth (before shading); with
  /// a layer or gradient material, the tint over it (white = none).
  Color colorAt(double u) => Color.lerp(
    layerMaterial || materialFill != null ? const Color(0xFFFFFFFF) : color,
    color2,
    backMix * u,
  )!;

  /// Sides carry the layer's own pixels instead of [color].
  final bool layerMaterial;

  /// Sides carry this gradient / pattern, laid over the layer (each side
  /// takes the colour at its edge, so a many-stop gradient becomes the
  /// streaky reflections of polished metal).
  final PixFill? materialFill;

  static final Map<String, PixFill> _fills = {};
  static PixFill? _fillOf(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final hit = _fills[raw];
    if (hit != null) return hit;
    try {
      final f = PixFill.fromJson(jsonDecode(raw));
      if (_fills.length > 32) _fills.clear();
      return _fills[raw] = f;
    } catch (_) {
      return null;
    }
  }

  /// Light direction (degrees, Photoshop convention) and height.
  final double lightAngle;
  final double altitude;

  /// Diffuse light strength and ambient light, 0..1 (intensity to 2).
  final double intensity;
  final double ambient;

  /// Shine on the sides facing the light.
  final double gloss;

  /// Size of the back face relative to the front.
  final double backScale;

  /// Degrees the back face turns.
  final double twist;

  /// Whether the sides are lit per face (needs the shape's normals).
  bool get lit => intensity > 0 || gloss > 0;
}

/// The behaviour behind an effect type.
///
/// An effect can contribute any combination of: a color matrix (fast,
/// chained with other matrices), a blur, or shadows. More advanced
/// effects (shaders, pixel kernels, AI-powered filters) can be added later
/// by extending this class with new hooks without touching the model.
class EffectDefinition {
  const EffectDefinition({
    required this.type,
    required this.category,
    this.params = const [],
    this.colorMatrix,
    this.blurSigma,
    this.shadow,
    this.inner,
    this.bevel,
    this.extrude,
    this.filter,
  });

  final String type;
  final EffectCategory category;
  final List<EffectParam> params;
  final List<double>? Function(LayerEffect e)? colorMatrix;
  final double Function(LayerEffect e)? blurSigma;
  final ShadowSpec? Function(LayerEffect e)? shadow;

  /// Shadow / glow drawn *inside* the layer's shape.
  final ShadowSpec? Function(LayerEffect e)? inner;
  final BevelSpec? Function(LayerEffect e)? bevel;
  final ExtrudeSpec? Function(LayerEffect e)? extrude;

  /// A pixel filter over the layer's own pixels ([box]: the layer's local
  /// box, for filters with a centre).
  final PixFilter? Function(LayerEffect e, Rect box)? filter;

  EffectParam? param(String key) {
    for (final p in params) {
      if (p.key == key) return p;
    }
    return null;
  }

  LayerEffect create([Map<String, Object> overrides = const {}]) => LayerEffect(
    type: type,
    params: {for (final p in params) p.key: p.defaultValue, ...overrides},
  );
}

/// Central catalogue of effect types. Register new ones at startup.
class EffectRegistry {
  EffectRegistry._();

  static final EffectRegistry instance = EffectRegistry._()..registerBuiltIns();

  final Map<String, EffectDefinition> _defs = {};

  Iterable<EffectDefinition> get all => _defs.values;

  Iterable<EffectDefinition> inCategory(EffectCategory c) =>
      _defs.values.where((d) => d.category == c);

  EffectDefinition? operator [](String type) => _defs[type];

  void register(EffectDefinition def) => _defs[def.type] = def.filter == null
      ? def
      : EffectDefinition(
          type: def.type,
          category: def.category,
          // Every pixel filter has Photoshop's Blending Options.
          params: [
            ...def.params,
            const EffectParam.number(
              'blend',
              min: 0,
              max: 16,
              defaultValue: 0,
              step: 1,
            ),
            const EffectParam.number(
              'opacity',
              min: 0,
              max: 1,
              defaultValue: 1,
            ),
          ],
          filter: def.filter,
        );

  void registerBuiltIns() {
    double n(LayerEffect e, String k) => e.number(k, 0);

    register(
      EffectDefinition(
        type: 'brightness',
        category: EffectCategory.adjust,
        params: const [
          EffectParam.number('value', min: -1, max: 1, defaultValue: 0),
        ],
        colorMatrix: (e) => ColorMatrix.brightness(n(e, 'value') * 0.5),
      ),
    );
    register(
      EffectDefinition(
        type: 'contrast',
        category: EffectCategory.adjust,
        params: const [
          EffectParam.number('value', min: -1, max: 1, defaultValue: 0),
        ],
        colorMatrix: (e) => ColorMatrix.contrast(n(e, 'value') * 0.6),
      ),
    );
    register(
      EffectDefinition(
        type: 'saturation',
        category: EffectCategory.adjust,
        params: const [
          EffectParam.number('value', min: -1, max: 1, defaultValue: 0),
        ],
        colorMatrix: (e) => ColorMatrix.saturation(n(e, 'value')),
      ),
    );
    register(
      EffectDefinition(
        type: 'hue',
        category: EffectCategory.adjust,
        params: const [
          EffectParam.number('value', min: -180, max: 180, defaultValue: 0),
        ],
        colorMatrix: (e) => ColorMatrix.hue(n(e, 'value')),
      ),
    );
    register(
      EffectDefinition(
        type: 'warmth',
        category: EffectCategory.adjust,
        params: const [
          EffectParam.number('value', min: -1, max: 1, defaultValue: 0),
        ],
        colorMatrix: (e) => ColorMatrix.warmth(n(e, 'value')),
      ),
    );
    register(
      EffectDefinition(
        type: 'tint',
        category: EffectCategory.adjust,
        params: const [
          EffectParam.number('value', min: -1, max: 1, defaultValue: 0),
        ],
        colorMatrix: (e) => ColorMatrix.tint(n(e, 'value')),
      ),
    );
    register(
      EffectDefinition(
        type: 'fade',
        category: EffectCategory.adjust,
        params: const [
          EffectParam.number('value', min: 0, max: 1, defaultValue: 0),
        ],
        colorMatrix: (e) => ColorMatrix.fade(n(e, 'value')),
      ),
    );
    register(
      EffectDefinition(
        type: 'blur',
        category: EffectCategory.adjust,
        params: const [
          EffectParam.number('value', min: 0, max: 60, defaultValue: 0),
        ],
        blurSigma: (e) => n(e, 'value'),
      ),
    );

    // Colour fill (Photoshop's Color Overlay): mode 0 = fill with the
    // colour, 1 = tint (colourise, keeps light and shade), 2 = multiply.
    register(
      EffectDefinition(
        type: 'colorFill',
        category: EffectCategory.style,
        params: const [
          EffectParam.color('color', defaultValue: Color(0xFFFF4D6D)),
          EffectParam.number('amount', min: 0, max: 1, defaultValue: 1),
          EffectParam.number('mode', min: 0, max: 2, defaultValue: 0, step: 1),
          // Blend mode of the fill (mode 0): Photoshop's overlay modes.
          EffectParam.number(
            'blend',
            min: 0,
            max: 26,
            defaultValue: 0,
            step: 1,
          ),
        ],
        colorMatrix: (e) => ColorMatrix.colorFill(
          e.color('color', const Color(0xFFFF4D6D)),
          e.number('amount', 1),
          e.number('mode', 0).round(),
        ),
      ),
    );

    // Filters: one-knob looks built from matrices, `amount` 0..1.
    EffectDefinition look(String type, List<double> m) => EffectDefinition(
      type: type,
      category: EffectCategory.filter,
      params: const [
        EffectParam.number('amount', min: 0, max: 1, defaultValue: 1),
      ],
      colorMatrix: (e) => ColorMatrix.mixWithIdentity(m, e.number('amount', 1)),
    );

    register(look('mono', ColorMatrix.grayscale));
    register(look('sepia', ColorMatrix.sepia));
    register(look('invert', ColorMatrix.invert));
    register(
      look(
        'vintage',
        ColorMatrix.concat(
          ColorMatrix.concat(
            ColorMatrix.sepia.toList(),
            ColorMatrix.mixWithIdentity(ColorMatrix.fade(1), 0.8),
          ),
          ColorMatrix.contrast(-0.1),
        ),
      ),
    );
    register(
      look(
        'vivid',
        ColorMatrix.concat(
          ColorMatrix.saturation(0.45),
          ColorMatrix.contrast(0.12),
        ),
      ),
    );
    register(
      look(
        'cool',
        ColorMatrix.concat(
          ColorMatrix.warmth(-0.8),
          ColorMatrix.saturation(0.05),
        ),
      ),
    );
    register(
      look(
        'warm',
        ColorMatrix.concat(
          ColorMatrix.warmth(0.8),
          ColorMatrix.saturation(0.1),
        ),
      ),
    );
    register(
      look(
        'noir',
        ColorMatrix.concat(
          ColorMatrix.grayscale.toList(),
          ColorMatrix.contrast(0.35),
        ),
      ),
    );
    register(
      look(
        'dramatic',
        ColorMatrix.concat(
          ColorMatrix.contrast(0.3),
          ColorMatrix.saturation(-0.25),
        ),
      ),
    );

    // Layer styles.
    register(
      EffectDefinition(
        type: 'shadow',
        category: EffectCategory.style,
        params: const [
          EffectParam.number(
            'global',
            min: 0,
            max: 1,
            defaultValue: 1,
            step: 1,
          ),

          EffectParam.number('dx', min: -200, max: 200, defaultValue: 12),
          EffectParam.number('dy', min: -200, max: 200, defaultValue: 12),
          EffectParam.number('blur', min: 0, max: 100, defaultValue: 16),
          EffectParam.number('spread', min: 0, max: 100, defaultValue: 0),
          EffectParam.number('opacity', min: 0, max: 1, defaultValue: 0.55),
          EffectParam.color('color', defaultValue: Color(0xFF000000)),
          EffectParam.number(
            'blend',
            min: 0,
            max: 16,
            defaultValue: 0,
            step: 1,
          ),
          EffectParam.number('squash', min: 0, max: 95, defaultValue: 0),
        ],
        shadow: (e) => ShadowSpec(
          squash: e.number('squash', 0).clamp(0.0, 95.0) / 100,
          offset: Offset(e.number('dx', 12), e.number('dy', 12)),
          blur: e.number('blur', 16),
          color: e
              .color('color', const Color(0xFF000000))
              .withValues(alpha: e.number('opacity', 0.55).clamp(0.0, 1.0)),
          blend:
              PixBlendMode.values[e
                  .number('blend', 0)
                  .round()
                  .clamp(0, PixBlendMode.values.length - 1)],
        ),
      ),
    );
    // Outer glow (drawn by the renderer: GPU for plain glows, the glow
    // engine for precise / spread / contour / noise / gradient ones).
    // Photoshop's defaults.
    List<EffectParam> glowParams({required bool inner}) => [
      const EffectParam.number('v', min: 2, max: 2, defaultValue: 2, step: 1),
      const EffectParam.number(
        'blend',
        min: 0,
        max: 16,
        defaultValue: 5,
        step: 1,
      ),
      const EffectParam.number('opacity', min: 0, max: 1, defaultValue: 0.75),
      const EffectParam.number('noise', min: 0, max: 100, defaultValue: 0),
      const EffectParam.color('color', defaultValue: Color(0xFFFFFFBE)),
      const EffectParam.number(
        'fill',
        min: 0,
        max: 1,
        defaultValue: 0,
        step: 1,
      ),
      const EffectParam.color('color2', defaultValue: Color(0x00FFFFBE)),
      const EffectParam.number(
        'technique',
        min: 0,
        max: 1,
        defaultValue: 0,
        step: 1,
      ),
      if (inner)
        const EffectParam.number(
          'source',
          min: 0,
          max: 1,
          defaultValue: 0,
          step: 1,
        ),
      const EffectParam.number('spread', min: 0, max: 100, defaultValue: 0),
      const EffectParam.number('size', min: 0, max: 250, defaultValue: 5),
      const EffectParam.number(
        'contour',
        min: 0,
        max: 11,
        defaultValue: 0,
        step: 1,
      ),
      const EffectParam.number(
        'antiAlias',
        min: 0,
        max: 1,
        defaultValue: 0,
        step: 1,
      ),
      const EffectParam.number('range', min: 1, max: 100, defaultValue: 50),
      const EffectParam.number('jitter', min: 0, max: 100, defaultValue: 0),
    ];
    register(
      EffectDefinition(
        type: 'glow',
        category: EffectCategory.style,
        params: glowParams(inner: false),
      ),
    );
    register(
      EffectDefinition(
        type: 'innerGlow',
        category: EffectCategory.style,
        params: glowParams(inner: true),
      ),
    );

    Color withOpacity(
      LayerEffect e,
      String key,
      Color c,
      String opKey,
      double op,
    ) => e.color(key, c).withValues(alpha: e.number(opKey, op).clamp(0.0, 1.0));
    Offset polar(double dist, double deg) =>
        Offset.fromDirection(deg * 3.141592653589793 / 180, dist);

    register(
      EffectDefinition(
        type: 'innerShadow',
        category: EffectCategory.style,
        params: const [
          EffectParam.number(
            'global',
            min: 0,
            max: 1,
            defaultValue: 1,
            step: 1,
          ),

          EffectParam.number('distance', min: 0, max: 100, defaultValue: 8),
          EffectParam.number('angle', min: 0, max: 360, defaultValue: 45),
          EffectParam.number('blur', min: 0, max: 100, defaultValue: 10),
          EffectParam.number('spread', min: 0, max: 100, defaultValue: 0),
          EffectParam.number('opacity', min: 0, max: 1, defaultValue: 0.6),
          EffectParam.color('color', defaultValue: Color(0xFF000000)),
          EffectParam.number(
            'blend',
            min: 0,
            max: 16,
            defaultValue: 0,
            step: 1,
          ),
        ],
        inner: (e) => ShadowSpec(
          blend:
              PixBlendMode.values[e
                  .number('blend', 0)
                  .round()
                  .clamp(0, PixBlendMode.values.length - 1)],
          offset: polar(e.number('distance', 8), e.number('angle', 45)),
          blur: e.number('blur', 10),
          color: withOpacity(
            e,
            'color',
            const Color(0xFF000000),
            'opacity',
            0.6,
          ),
        ),
      ),
    );
    // Bevel & Emboss: drawn by the renderer's bevel engine (a Photoshop
    // height-map bevel); these are its settings and defaults.
    register(
      const EffectDefinition(
        type: 'bevel',
        category: EffectCategory.style,
        params: [
          EffectParam.number(
            'global',
            min: 0,
            max: 1,
            defaultValue: 1,
            step: 1,
          ),

          EffectParam.number('v', min: 2, max: 2, defaultValue: 2, step: 1),
          EffectParam.number('style', min: 0, max: 4, defaultValue: 0, step: 1),
          EffectParam.number(
            'technique',
            min: 0,
            max: 2,
            defaultValue: 0,
            step: 1,
          ),
          EffectParam.number('depth', min: 1, max: 1000, defaultValue: 100),
          EffectParam.number(
            'direction',
            min: 0,
            max: 1,
            defaultValue: 0,
            step: 1,
          ),
          EffectParam.number('size', min: 0, max: 250, defaultValue: 5),
          EffectParam.number('soften', min: 0, max: 16, defaultValue: 0),
          EffectParam.number('angle', min: -180, max: 180, defaultValue: 120),
          EffectParam.number('altitude', min: 0, max: 90, defaultValue: 30),
          EffectParam.number(
            'gloss',
            min: 0,
            max: 11,
            defaultValue: 0,
            step: 1,
          ),
          EffectParam.number(
            'antiAlias',
            min: 0,
            max: 1,
            defaultValue: 0,
            step: 1,
          ),
          EffectParam.number(
            'highlightMode',
            min: 0,
            max: 16,
            defaultValue: 5,
            step: 1,
          ),
          EffectParam.color('highlight', defaultValue: Color(0xFFFFFFFF)),
          EffectParam.number(
            'highlightOpacity',
            min: 0,
            max: 1,
            defaultValue: 0.75,
          ),
          EffectParam.number(
            'shadowMode',
            min: 0,
            max: 16,
            defaultValue: 2,
            step: 1,
          ),
          EffectParam.color('shadowColor', defaultValue: Color(0xFF000000)),
          EffectParam.number(
            'shadowOpacity',
            min: 0,
            max: 1,
            defaultValue: 0.75,
          ),
          EffectParam.number(
            'contourOn',
            min: 0,
            max: 1,
            defaultValue: 0,
            step: 1,
          ),
          EffectParam.number(
            'contour',
            min: 0,
            max: 11,
            defaultValue: 0,
            step: 1,
          ),
          EffectParam.number(
            'contourRange',
            min: 1,
            max: 100,
            defaultValue: 50,
          ),
          EffectParam.number(
            'textureOn',
            min: 0,
            max: 1,
            defaultValue: 0,
            step: 1,
          ),
          EffectParam.number(
            'textureScale',
            min: 1,
            max: 1000,
            defaultValue: 100,
          ),
          EffectParam.number(
            'textureDepth',
            min: -1000,
            max: 1000,
            defaultValue: 100,
          ),
          EffectParam.number(
            'textureInvert',
            min: 0,
            max: 1,
            defaultValue: 0,
            step: 1,
          ),
        ],
      ),
    );
    // Satin (layer style, drawn by the renderer): Photoshop's defaults.
    register(
      const EffectDefinition(
        type: 'satin',
        category: EffectCategory.style,
        params: [
          EffectParam.number(
            'blend',
            min: 0,
            max: 16,
            defaultValue: 2,
            step: 1,
          ),
          EffectParam.color('color', defaultValue: Color(0xFF000000)),
          EffectParam.number('opacity', min: 0, max: 1, defaultValue: 0.5),
          EffectParam.number('angle', min: -180, max: 180, defaultValue: 19),
          EffectParam.number('distance', min: 0, max: 250, defaultValue: 11),
          EffectParam.number('size', min: 0, max: 250, defaultValue: 14),
          EffectParam.number(
            'invert',
            min: 0,
            max: 1,
            defaultValue: 1,
            step: 1,
          ),
        ],
      ),
    );

    // Pixel filters (Filter ▸ Blur / Noise), stackable like smart filters.
    register(
      EffectDefinition(
        type: 'gaussianBlur',
        category: EffectCategory.blur,
        params: const [
          EffectParam.number('radius', min: 0, max: 250, defaultValue: 5),
        ],
        filter: (e, _) => GaussianBlurFilter(e.number('radius', 5)),
      ),
    );
    // Edit ▸ Transform ▸ Distort / Perspective / Warp (see WarpGeometry).
    register(
      EffectDefinition(
        type: 'warp',
        category: EffectCategory.filter,
        params: [
          const EffectParam.number(
            'mode',
            min: 0,
            max: 2,
            defaultValue: 2,
            step: 1,
          ),
          for (final k in WarpGeometry.keys)
            EffectParam.number(k, min: -4, max: 4, defaultValue: 0),
        ],
        filter: (e, box) => WarpFilter(WarpGeometry.of(e), box),
      ),
    );
    register(
      EffectDefinition(
        type: 'boxBlur',
        category: EffectCategory.blur,
        params: const [
          EffectParam.number('radius', min: 0, max: 500, defaultValue: 5),
        ],
        filter: (e, _) => BoxBlurFilter(e.number('radius', 5)),
      ),
    );
    register(
      EffectDefinition(
        type: 'motionBlur',
        category: EffectCategory.blur,
        params: const [
          EffectParam.number('angle', min: -90, max: 90, defaultValue: 0),
          EffectParam.number('distance', min: 1, max: 1000, defaultValue: 20),
        ],
        filter: (e, _) =>
            MotionBlurFilter(e.number('angle', 0), e.number('distance', 20)),
      ),
    );
    register(
      EffectDefinition(
        type: 'radialBlur',
        category: EffectCategory.blur,
        params: const [
          EffectParam.number('amount', min: 1, max: 100, defaultValue: 10),
          EffectParam.number(
            'method',
            min: 0,
            max: 1,
            defaultValue: 0,
            step: 1,
          ),
          EffectParam.number('cx', min: 0, max: 1, defaultValue: 0.5),
          EffectParam.number('cy', min: 0, max: 1, defaultValue: 0.5),
        ],
        filter: (e, box) => RadialBlurFilter(
          amount: e.number('amount', 10),
          zoom: e.number('method', 0) >= 1,
          center: Offset(e.number('cx', 0.5), e.number('cy', 0.5)),
          box: box,
        ),
      ),
    );
    register(
      EffectDefinition(
        type: 'tiltShift',
        category: EffectCategory.blur,
        params: const [
          EffectParam.number('blur', min: 0, max: 100, defaultValue: 15),
          EffectParam.number('angle', min: -90, max: 90, defaultValue: 0),
          EffectParam.number('cy', min: 0, max: 1, defaultValue: 0.5),
          EffectParam.number('focus', min: 0, max: 1, defaultValue: 0.12),
          // Up to twice the layer's short side: a blur that grows across
          // a whole block of text.
          EffectParam.number('transition', min: 0, max: 2, defaultValue: 0.18),
        ],
        filter: (e, box) => TiltShiftFilter(
          blur: e.number('blur', 15),
          angle: e.number('angle', 0),
          center: Offset(0.5, e.number('cy', 0.5)),
          focus: e.number('focus', 0.12),
          transition: e.number('transition', 0.18),
          box: box,
        ),
      ),
    );
    // Filter ▸ Sharpen / Other / Stylize / Pixelate / Distort.
    register(
      EffectDefinition(
        type: 'sharpen',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('amount', min: 0, max: 500, defaultValue: 60),
        ],
        filter: (e, _) => UnsharpMaskFilter(e.number('amount', 60) / 100, 1),
      ),
    );
    register(
      EffectDefinition(
        type: 'unsharpMask',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('amount', min: 0, max: 500, defaultValue: 100),
          EffectParam.number('radius', min: 0.1, max: 250, defaultValue: 2),
        ],
        filter: (e, _) => UnsharpMaskFilter(
          e.number('amount', 100) / 100,
          e.number('radius', 2),
        ),
      ),
    );
    register(
      EffectDefinition(
        type: 'highPass',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('radius', min: 0.1, max: 250, defaultValue: 10),
        ],
        filter: (e, _) => HighPassFilter(e.number('radius', 10)),
      ),
    );
    register(
      EffectDefinition(
        type: 'emboss',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('angle', min: -180, max: 180, defaultValue: 135),
          EffectParam.number('height', min: 1, max: 100, defaultValue: 3),
          EffectParam.number('amount', min: 1, max: 500, defaultValue: 100),
        ],
        filter: (e, _) => EmbossFilter(
          e.number('angle', 135),
          e.number('height', 3),
          e.number('amount', 100) / 100,
        ),
      ),
    );
    register(
      EffectDefinition(
        type: 'mosaic',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('cell', min: 2, max: 200, defaultValue: 12),
        ],
        filter: (e, _) => MosaicFilter(e.number('cell', 12)),
      ),
    );
    for (final (type, maximum) in const [
      ('maximum', true),
      ('minimum', false),
    ]) {
      register(
        EffectDefinition(
          type: type,
          category: EffectCategory.filter,
          params: const [
            EffectParam.number('radius', min: 1, max: 100, defaultValue: 3),
          ],
          filter: (e, _) =>
              MorphologyFilter(e.number('radius', 3), maximum: maximum),
        ),
      );
    }
    register(
      EffectDefinition(
        type: 'offset',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('dx', min: -2000, max: 2000, defaultValue: 50),
          EffectParam.number('dy', min: -2000, max: 2000, defaultValue: 0),
        ],
        filter: (e, box) =>
            OffsetFilter(e.number('dx', 50), e.number('dy', 0), box),
      ),
    );
    register(
      EffectDefinition(
        type: 'vignette',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('amount', min: -100, max: 100, defaultValue: -50),
          EffectParam.number('midpoint', min: 0, max: 100, defaultValue: 40),
        ],
        filter: (e, box) => VignetteFilter(
          e.number('amount', -50) / 100,
          e.number('midpoint', 40) / 100,
          box,
        ),
      ),
    );
    // Image ▸ Adjustments ▸ Curves / Levels (lookup tables on the GPU).
    register(
      EffectDefinition(
        type: 'curves',
        category: EffectCategory.filter,
        params: const [
          // The channel shown in the editor (RGB, R, G, B).
          EffectParam.number(
            'channel',
            min: 0,
            max: 3,
            defaultValue: 0,
            step: 1,
          ),
        ],
        filter: (e, _) {
          final c = ToneCurves.decode(e.string('curves'));
          return c.isIdentity ? null : ToneFilter(c.lut());
        },
      ),
    );
    register(
      EffectDefinition(
        type: 'levels',
        category: EffectCategory.filter,
        params: [
          const EffectParam.number(
            'channel',
            min: 0,
            max: 3,
            defaultValue: 0,
            step: 1,
          ),
          for (final k in ToneLevels.allParams)
            EffectParam.number(
              k,
              min: k.endsWith('Gamma') ? 0.01 : 0,
              max: k.endsWith('Gamma') ? 9.99 : 255,
              defaultValue: ToneLevels.defaultOf(
                k.endsWith('Gamma')
                    ? 'gamma'
                    : k.endsWith('White')
                    ? 'inWhite'
                    : 'inBlack',
              ),
            ),
        ],
        filter: (e, _) {
          final lv = ToneLevels.read(e.number);
          return lv.isIdentity ? null : ToneFilter(lv.lut());
        },
      ),
    );
    // Image ▸ Adjustments in Photoshop's formulas (also the adjustment
    // layers' settings): a colour op on the GPU.
    PixFilter? op(LayerEffect e, Rect _) => switch (Adjust.of(e)) {
      final o? => ColorOpFilter(o),
      null => null,
    };
    for (final (type, params) in [
      (
        'brightnessContrast',
        const [
          EffectParam.number(
            'brightness',
            min: -150,
            max: 150,
            defaultValue: 0,
          ),
          EffectParam.number('contrast', min: -50, max: 100, defaultValue: 0),
          EffectParam.number(
            'legacy',
            min: 0,
            max: 1,
            defaultValue: 0,
            step: 1,
          ),
        ],
      ),
      (
        'exposure',
        const [
          EffectParam.number('exposure', min: -20, max: 20, defaultValue: 0),
          EffectParam.number('offset', min: -0.5, max: 0.5, defaultValue: 0),
          EffectParam.number('gamma', min: 0.01, max: 9.99, defaultValue: 1),
        ],
      ),
      (
        'hueSaturation',
        [
          const EffectParam.number('hue', min: -180, max: 180, defaultValue: 0),
          const EffectParam.number(
            'saturation',
            min: -100,
            max: 100,
            defaultValue: 0,
          ),
          const EffectParam.number(
            'lightness',
            min: -100,
            max: 100,
            defaultValue: 0,
          ),
          const EffectParam.number(
            'range',
            min: 0,
            max: 6,
            defaultValue: 0,
            step: 1,
          ),
          const EffectParam.number(
            'colorize',
            min: 0,
            max: 1,
            defaultValue: 0,
            step: 1,
          ),
          const EffectParam.number(
            'colorHue',
            min: 0,
            max: 360,
            defaultValue: 0,
          ),
          const EffectParam.number(
            'colorSaturation',
            min: 0,
            max: 100,
            defaultValue: 25,
          ),
          const EffectParam.number(
            'colorLightness',
            min: -100,
            max: 100,
            defaultValue: 0,
          ),
          for (final k in HueSat.rangeParams())
            EffectParam.number(
              k,
              min: -360,
              max: 720,
              defaultValue: HueSat.rangeDefault(k),
            ),
        ],
      ),
      (
        'posterize',
        const [
          EffectParam.number(
            'levels',
            min: 2,
            max: 255,
            defaultValue: 4,
            step: 1,
          ),
        ],
      ),
      (
        'threshold',
        const [
          EffectParam.number(
            'level',
            min: 1,
            max: 255,
            defaultValue: 128,
            step: 1,
          ),
        ],
      ),
      (
        'gradientMap',
        const [
          EffectParam.number(
            'reverse',
            min: 0,
            max: 1,
            defaultValue: 0,
            step: 1,
          ),
        ],
      ),
    ]) {
      register(
        EffectDefinition(
          type: type,
          category: EffectCategory.filter,
          params: params,
          filter: op,
        ),
      );
    }

    // Glitch looks: one filter, four starting points.
    for (final (type, d) in const [
      (
        'glitch',
        [
          12.0,
          0.0,
          0.0,
          18.0,
          60.0,
          18.0,
          25.0,
          0.0,
          1.0,
          6.0,
          60.0,
          20.0,
          4.0,
          8.0,
        ],
      ),
      (
        'rgbSplit',
        [
          18.0,
          0.0,
          0.0,
          0.0,
          40.0,
          12.0,
          0.0,
          0.0,
          1.0,
          0.0,
          60.0,
          0.0,
          4.0,
          0.0,
        ],
      ),
      (
        'vhsGlitch',
        [
          6.0,
          0.0,
          0.0,
          8.0,
          14.0,
          6.0,
          10.0,
          0.0,
          1.0,
          0.0,
          60.0,
          45.0,
          3.0,
          18.0,
        ],
      ),
      (
        'dataMosh',
        [
          8.0,
          20.0,
          1.0,
          30.0,
          90.0,
          26.0,
          60.0,
          0.0,
          1.0,
          24.0,
          90.0,
          0.0,
          4.0,
          4.0,
        ],
      ),
    ]) {
      register(
        EffectDefinition(
          type: type,
          category: EffectCategory.filter,
          params: [
            EffectParam.number('split', min: 0, max: 200, defaultValue: d[0]),
            EffectParam.number(
              'splitAngle',
              min: -180,
              max: 180,
              defaultValue: d[1],
            ),
            EffectParam.number(
              'splitMode',
              min: 0,
              max: 2,
              defaultValue: d[2],
              step: 1,
            ),
            EffectParam.number(
              'slices',
              min: 0,
              max: 80,
              defaultValue: d[3],
              step: 1,
            ),
            EffectParam.number(
              'sliceShift',
              min: 0,
              max: 1000,
              defaultValue: d[4],
            ),
            EffectParam.number(
              'sliceHeight',
              min: 1,
              max: 400,
              defaultValue: d[5],
            ),
            EffectParam.number(
              'sliceColor',
              min: 0,
              max: 100,
              defaultValue: d[6],
            ),
            EffectParam.number(
              'vertical',
              min: 0,
              max: 1,
              defaultValue: d[7],
              step: 1,
            ),
            EffectParam.number(
              'wrap',
              min: 0,
              max: 1,
              defaultValue: d[8],
              step: 1,
            ),
            EffectParam.number(
              'blocks',
              min: 0,
              max: 60,
              defaultValue: d[9],
              step: 1,
            ),
            EffectParam.number(
              'blockSize',
              min: 2,
              max: 600,
              defaultValue: d[10],
            ),
            EffectParam.number(
              'scanlines',
              min: 0,
              max: 100,
              defaultValue: d[11],
            ),
            EffectParam.number(
              'scanSpacing',
              min: 2,
              max: 40,
              defaultValue: d[12],
            ),
            EffectParam.number('noise', min: 0, max: 100, defaultValue: d[13]),
            const EffectParam.number(
              'seed',
              min: 0,
              max: 99,
              defaultValue: 0,
              step: 1,
            ),
          ],
          filter: (e, box) => GlitchFilter(
            split: e.number('split', d[0]).clamp(0.0, 2000.0),
            splitAngle: e.number('splitAngle', d[1]),
            splitMode: e.number('splitMode', d[2]).round().clamp(0, 2),
            slices: e.number('slices', d[3]).round().clamp(0, 200),
            sliceShift: e.number('sliceShift', d[4]).clamp(0.0, 5000.0),
            sliceHeight: e.number('sliceHeight', d[5]).clamp(1.0, 2000.0),
            sliceColor: e.number('sliceColor', d[6]).clamp(0.0, 100.0) / 100,
            vertical: e.number('vertical', d[7]) >= 1,
            wrap: e.number('wrap', d[8]) >= 1,
            blocks: e.number('blocks', d[9]).round().clamp(0, 200),
            blockSize: e.number('blockSize', d[10]).clamp(2.0, 3000.0),
            scanlines: e.number('scanlines', d[11]).clamp(0.0, 100.0) / 100,
            scanSpacing: e.number('scanSpacing', d[12]).clamp(2.0, 200.0),
            noise: e.number('noise', d[13]).clamp(0.0, 100.0) / 100,
            seed: e.number('seed', 0).round(),
          ),
        ),
      );
    }
    register(
      EffectDefinition(
        type: 'dispersion',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('angle', min: -180, max: 180, defaultValue: 20),
          EffectParam.number('distance', min: 0, max: 3000, defaultValue: 220),
          EffectParam.number('start', min: 0, max: 100, defaultValue: 30),
          EffectParam.number('transition', min: 1, max: 100, defaultValue: 50),
          EffectParam.number('density', min: 0, max: 100, defaultValue: 85),
          EffectParam.number('size', min: 1, max: 200, defaultValue: 10),
          EffectParam.number('sizeJitter', min: 0, max: 100, defaultValue: 75),
          EffectParam.number('shape', min: 0, max: 3, defaultValue: 3, step: 1),
          EffectParam.number('spread', min: 0, max: 90, defaultValue: 12),
          EffectParam.number('erode', min: 0, max: 100, defaultValue: 100),
          EffectParam.number('stretch', min: 0, max: 100, defaultValue: 0),
          EffectParam.number('fade', min: 0, max: 100, defaultValue: 15),
          EffectParam.number('spin', min: 0, max: 100, defaultValue: 50),
          EffectParam.number('turbulence', min: 0, max: 100, defaultValue: 20),
          EffectParam.number('seed', min: 0, max: 99, defaultValue: 0, step: 1),
        ],
        filter: (e, box) => DispersionFilter(
          angle: e.number('angle', 20),
          distance: e.number('distance', 220),
          start: e.number('start', 30) / 100,
          transition: e.number('transition', 50) / 100,
          density: e.number('density', 85) / 100,
          size: e.number('size', 10),
          sizeJitter: e.number('sizeJitter', 75) / 100,
          shape:
              DispersionShape.values[e
                  .number('shape', 3)
                  .round()
                  .clamp(0, DispersionShape.values.length - 1)],
          spread: e.number('spread', 12),
          erode: e.number('erode', 100) / 100,
          stretch: e.number('stretch', 0) / 100,
          fade: e.number('fade', 15) / 100,
          spin: e.number('spin', 50) / 100,
          turbulence: e.number('turbulence', 20) / 100,
          seed: e.number('seed', 0).round(),
          box: box,
        ),
      ),
    );
    register(
      EffectDefinition(
        type: 'twirl',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('angle', min: -999, max: 999, defaultValue: 50),
        ],
        filter: (e, box) =>
            DistortFilter(DistortKind.twirl, e.number('angle', 50), box),
      ),
    );
    register(
      EffectDefinition(
        type: 'pinch',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('amount', min: -100, max: 100, defaultValue: 50),
        ],
        filter: (e, box) =>
            DistortFilter(DistortKind.pinch, e.number('amount', 50) / 100, box),
      ),
    );
    register(
      EffectDefinition(
        type: 'spherize',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('amount', min: -100, max: 100, defaultValue: 100),
        ],
        filter: (e, box) => DistortFilter(
          DistortKind.spherize,
          e.number('amount', 100) / 100,
          box,
        ),
      ),
    );
    register(
      EffectDefinition(
        type: 'ripple',
        category: EffectCategory.filter,
        params: const [
          EffectParam.number('amount', min: 0, max: 100, defaultValue: 20),
          EffectParam.number('size', min: 1, max: 100, defaultValue: 10),
        ],
        filter: (e, box) => DistortFilter(
          DistortKind.ripple,
          e.number('amount', 20) / 100,
          box,
          size: e.number('size', 10) / 100,
        ),
      ),
    );
    register(
      EffectDefinition(
        type: 'addNoise',
        category: EffectCategory.noise,
        params: const [
          EffectParam.number('amount', min: 0, max: 400, defaultValue: 12),
          EffectParam.number(
            'distribution',
            min: 0,
            max: 1,
            defaultValue: 0,
            step: 1,
          ),
          EffectParam.number('mono', min: 0, max: 1, defaultValue: 0, step: 1),
          EffectParam.number('seed', min: 0, max: 99, defaultValue: 0, step: 1),
        ],
        filter: (e, _) => AddNoiseFilter(
          amount: e.number('amount', 12) / 100,
          gaussian: e.number('distribution', 0) >= 1,
          mono: e.number('mono', 0) >= 1,
          seed: e.number('seed', 0).round(),
        ),
      ),
    );
    register(
      EffectDefinition(
        type: 'filmGrain',
        category: EffectCategory.noise,
        params: const [
          EffectParam.number('amount', min: 0, max: 100, defaultValue: 25),
          EffectParam.number('size', min: 1, max: 8, defaultValue: 1.5),
          EffectParam.number('roughness', min: 0, max: 100, defaultValue: 50),
          EffectParam.number('seed', min: 0, max: 99, defaultValue: 0, step: 1),
        ],
        filter: (e, _) => FilmGrainFilter(
          amount: e.number('amount', 25) / 100,
          size: e.number('size', 1.5),
          roughness: e.number('roughness', 50) / 100,
          seed: e.number('seed', 0).round(),
        ),
      ),
    );
    register(
      EffectDefinition(
        type: 'saltPepper',
        category: EffectCategory.noise,
        params: const [
          EffectParam.number('density', min: 0, max: 50, defaultValue: 4),
          EffectParam.number('size', min: 1, max: 8, defaultValue: 1),
          EffectParam.number('seed', min: 0, max: 99, defaultValue: 0, step: 1),
        ],
        filter: (e, _) => SaltPepperFilter(
          density: e.number('density', 4) / 100,
          size: e.number('size', 1),
          seed: e.number('seed', 0).round(),
        ),
      ),
    );
    register(
      const EffectDefinition(
        type: 'extrude',
        category: EffectCategory.style,
        params: [
          EffectParam.number(
            'global',
            min: 0,
            max: 1,
            defaultValue: 1,
            step: 1,
          ),

          EffectParam.number('v', min: 2, max: 2, defaultValue: 2, step: 1),
          EffectParam.number('depth', min: 1, max: 500, defaultValue: 40),
          EffectParam.number('angle', min: 0, max: 360, defaultValue: 45),
          // Like Photoshop, sides carry the layer's own colours at first.
          EffectParam.number(
            'material',
            min: 0,
            max: 2,
            defaultValue: 1,
            step: 1,
          ),
          EffectParam.color('color', defaultValue: Color(0xFF1E3A8A)),
          EffectParam.number('shade', min: 0, max: 1, defaultValue: 0.3),
          EffectParam.color('color2', defaultValue: Color(0xFF000000)),
          EffectParam.number('backMix', min: 0, max: 100, defaultValue: 0),
          EffectParam.number(
            'lightAngle',
            min: -180,
            max: 180,
            defaultValue: 120,
          ),
          EffectParam.number('altitude', min: 0, max: 90, defaultValue: 30),
          EffectParam.number('intensity', min: 0, max: 200, defaultValue: 100),
          EffectParam.number('ambient', min: 0, max: 100, defaultValue: 50),
          EffectParam.number('gloss', min: 0, max: 100, defaultValue: 0),
          EffectParam.number('scale', min: 10, max: 300, defaultValue: 100),
          EffectParam.number('twist', min: -360, max: 360, defaultValue: 0),
        ],
        extrude: ExtrudeSpec.of,
      ),
    );
  }
}
