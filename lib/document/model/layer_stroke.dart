import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../../core/utils/json.dart';
import 'blend.dart';
import 'fill.dart';

/// Where a stroke sits relative to the layer's edge (Photoshop's Position).
enum StrokePosition { outside, center, inside }

/// Photoshop's Stroke layer style: a band of [size] pixels around the
/// layer's shape, filled with a colour, gradient or pattern, composited
/// with its own [opacity] and [blend] mode. It follows the layer's pixels
/// (text, shapes, icons…) and is not faded by Fill opacity.
@immutable
class LayerStroke {
  const LayerStroke({
    required this.size,
    required this.fill,
    this.position = StrokePosition.outside,
    this.opacity = 1,
    this.blend = PixBlendMode.normal,
    this.enabled = true,
    this.burst = false,
    this.hardness = 1,
    this.join = StrokeJoin.round,
  });

  /// Width of the band in layer pixels.
  final double size;
  final StrokePosition position;
  final PixFill fill;
  final double opacity;
  final PixBlendMode blend;

  /// Switched off from the layer's effects list (kept, not drawn).
  final bool enabled;

  /// Photoshop's Shape Burst gradient: the fill's gradient runs across
  /// the band, from its inner edge (start) to its outer edge (end), so
  /// it follows every curve — metallic rims, neon tubes.
  final bool burst;

  /// How crisp the band's edges are (0..1): 1 = sharp, lower values feather
  /// them, like a brush's hardness.
  final double hardness;

  /// The band's outer corners, as Photoshop's stroke options: round (the
  /// layer style's own look), miter (sharp) or bevel (cut). Inside
  /// strokes have the shape's own corners whatever this says.
  final StrokeJoin join;

  /// How far a miter corner may reach (× half the width) before it is
  /// cut, as Photoshop's default.
  static const double miterLimit = 4;

  /// Shape Burst with a gradient to lay across the band.
  bool get bursts => burst && fill.isGradient;

  bool get visible => enabled && size > 0 && opacity > 0;

  /// How far it reaches outside the shape.
  double get outside => switch (position) {
    StrokePosition.outside => size,
    StrokePosition.center => size / 2,
    StrokePosition.inside => 0,
  };

  /// How far it reaches into the shape.
  double get inside => switch (position) {
    StrokePosition.outside => 0,
    StrokePosition.center => size / 2,
    StrokePosition.inside => size,
  };

  LayerStroke copyWith({
    double? size,
    StrokePosition? position,
    PixFill? fill,
    double? opacity,
    PixBlendMode? blend,
    bool? enabled,
    bool? burst,
    double? hardness,
    StrokeJoin? join,
  }) => LayerStroke(
    size: size ?? this.size,
    position: position ?? this.position,
    fill: fill ?? this.fill,
    opacity: opacity ?? this.opacity,
    blend: blend ?? this.blend,
    enabled: enabled ?? this.enabled,
    burst: burst ?? this.burst,
    hardness: hardness ?? this.hardness,
    join: join ?? this.join,
  );

  Json toJson() => {
    'size': size,
    if (position != StrokePosition.outside) 'pos': position.name,
    'fill': fill.toJson(),
    if (opacity != 1) 'opacity': opacity,
    if (blend != PixBlendMode.normal) 'blend': blend.name,
    if (!enabled) 'off': true,
    if (burst) 'burst': true,
    if (hardness < 1) 'hard': hardness,
    if (join != StrokeJoin.round) 'join': join.name,
  };

  static LayerStroke fromJson(Json m) => LayerStroke(
    size: readDouble(m['size'], 3).clamp(0.0, 1000.0),
    position: readEnum(StrokePosition.values, m['pos'], StrokePosition.outside),
    fill: PixFill.fromJson(m['fill'], PixFill.color(const Color(0xFF000000))),
    opacity: readDouble(m['opacity'], 1).clamp(0.0, 1.0),
    blend: readEnum(PixBlendMode.values, m['blend'], PixBlendMode.normal),
    enabled: !readBool(m['off']),
    burst: readBool(m['burst']),
    hardness: readDouble(m['hard'], 1).clamp(0.0, 1.0),
    join: readEnum(StrokeJoin.values, m['join'], StrokeJoin.round),
  );

  @override
  bool operator ==(Object other) =>
      other is LayerStroke &&
      other.size == size &&
      other.position == position &&
      other.fill == fill &&
      other.opacity == opacity &&
      other.blend == blend &&
      other.enabled == enabled &&
      other.burst == burst &&
      other.hardness == hardness &&
      other.join == join;

  @override
  int get hashCode => Object.hash(
    size,
    position,
    fill,
    opacity,
    blend,
    enabled,
    burst,
    hardness,
    join,
  );
}
