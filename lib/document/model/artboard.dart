import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../../core/utils/json.dart';

/// What makes a group an artboard (Photoshop's): a canvas of its own inside
/// the document, at [rect] in document space, with its own background.
/// Its layers are clipped to it, and each artboard exports on its own.
@immutable
class Artboard {
  const Artboard({required this.rect, this.color = const Color(0xFFFFFFFF)});

  final Rect rect;

  /// The artboard's background; null: transparent.
  final Color? color;

  Artboard copyWith({Rect? rect, Color? color, bool clearColor = false}) =>
      Artboard(
        rect: rect ?? this.rect,
        color: clearColor ? null : (color ?? this.color),
      );

  Artboard shifted(Offset d) => copyWith(rect: rect.shift(d));

  Json toJson() => {
    'x': rect.left,
    'y': rect.top,
    'w': rect.width,
    'h': rect.height,
    if (color != null) 'color': writeColor(color!),
  };

  static Artboard? fromJson(Object? v) {
    if (v is! Map) return null;
    final m = readMap(v);
    final w = readDouble(m['w']), h = readDouble(m['h']);
    if (w <= 0 || h <= 0) return null;
    return Artboard(
      rect: Rect.fromLTWH(readDouble(m['x']), readDouble(m['y']), w, h),
      color: m['color'] == null ? null : readColor(m['color']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Artboard && other.rect == rect && other.color == color;

  @override
  int get hashCode => Object.hash(rect, color);
}

/// Common artboard sizes, in pixels.
const artboardPresets = <(String, double, double)>[
  ('Google Play 1920×1080', 1920, 1080),
  ('Google Play 1080×1920', 1080, 1920),
  ('Phone 1080×2340', 1080, 2340),
  ('Instagram post', 1080, 1350),
  ('Instagram square', 1080, 1080),
  ('Story / Reels', 1080, 1920),
  ('YouTube thumbnail', 1280, 720),
  ('A4 (300 dpi)', 2480, 3508),
  ('Business card', 1050, 600),
  ('Web 1440×1024', 1440, 1024),
];
