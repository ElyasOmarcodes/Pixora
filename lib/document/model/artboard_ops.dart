import 'dart:math' as math;
import 'dart:ui';

import 'document.dart';
import 'fill.dart';
import 'layer.dart';
import 'layer_geometry.dart';
import 'layer_transform.dart';

/// Which side of an artboard a new one is added on.
enum ArtboardSide { left, top, right, bottom }

/// Document-level artboard helpers: the canvas of a document with
/// artboards is the area they span, every one a page of its own.
abstract final class Artboards {
  static const gap = 100.0;

  static bool isBoard(Layer l) => l is GroupLayer && l.artboard != null;

  static List<GroupLayer> of(PixDocument d) => [
    for (final l in d.layers)
      if (l is GroupLayer && l.artboard != null) l,
  ];

  static bool any(PixDocument d) => d.layers.any(isBoard);

  /// The top-level artboard holding [id] (or being it).
  static GroupLayer? holding(PixDocument d, String id) {
    for (final b in of(d)) {
      if (b.id == id || d.ancestorsOf(id).any((g) => g.id == b.id)) return b;
    }
    return null;
  }

  /// Topmost artboard under [p].
  static GroupLayer? at(PixDocument d, Offset p) {
    for (final b in of(d).reversed) {
      if (b.props.visible && b.artboard!.rect.contains(p)) return b;
    }
    return null;
  }

  /// [d] with its canvas fitted to its artboards: none left of or above
  /// the origin (those move back), the canvas as wide and tall as they
  /// reach. Unchanged when there are no artboards.
  static PixDocument fit(PixDocument d) {
    final boards = of(d);
    if (boards.isEmpty) return d;
    var minX = 0.0, minY = 0.0;
    for (final b in boards) {
      minX = math.min(minX, b.artboard!.rect.left);
      minY = math.min(minY, b.artboard!.rect.top);
    }
    var layers = d.layers;
    if (minX < 0 || minY < 0) {
      // Everything moves together, so artboards keep their places.
      final s = Similarity(
        translate: Offset(-minX.floorToDouble(), -minY.floorToDouble()),
      );
      layers = [for (final l in layers) applySimilarity(l, s)];
    }
    var w = 1.0, h = 1.0;
    for (final l in layers) {
      if (l is GroupLayer && l.artboard != null) {
        w = math.max(w, l.artboard!.rect.right.ceilToDouble());
        h = math.max(h, l.artboard!.rect.bottom.ceilToDouble());
      }
    }
    if (identical(layers, d.layers) && w == d.width && h == d.height) {
      return d;
    }
    return d.copyWith(width: w, height: h, layers: layers);
  }

  /// Where a new [size] artboard goes: right of the rightmost one, level
  /// with the first.
  static Rect nextSlot(PixDocument d, Size size) {
    final boards = of(d);
    if (boards.isEmpty) return Offset.zero & size;
    var right = 0.0;
    for (final b in boards) {
      right = math.max(right, b.artboard!.rect.right);
    }
    return Offset(right + gap, boards.first.artboard!.rect.top) & size;
  }

  /// A rect the size of [r] on [side] of it — further that way while it
  /// would cover an artboard of [d].
  static Rect beside(Rect r, ArtboardSide side, [Size? size, PixDocument? d]) {
    final s = size ?? r.size;
    var next = switch (side) {
      ArtboardSide.right => Offset(r.right + gap, r.top) & s,
      ArtboardSide.left => Offset(r.left - gap - s.width, r.top) & s,
      ArtboardSide.bottom => Offset(r.left, r.bottom + gap) & s,
      ArtboardSide.top => Offset(r.left, r.top - gap - s.height) & s,
    };
    final others = d == null
        ? const <Rect>[]
        : [for (final b in of(d)) b.artboard!.rect];
    for (var i = 0; i < 1000; i++) {
      final hit = others.where((o) => o.overlaps(next.inflate(gap / 2 - 1)));
      if (hit.isEmpty) break;
      final o = hit.first;
      next = switch (side) {
        ArtboardSide.right => next.shift(Offset(o.right + gap - next.left, 0)),
        ArtboardSide.left => next.shift(Offset(o.left - gap - next.right, 0)),
        ArtboardSide.bottom => next.shift(Offset(0, o.bottom + gap - next.top)),
        ArtboardSide.top => next.shift(Offset(0, o.top - gap - next.bottom)),
      };
    }
    return next;
  }

  /// A new, empty artboard.
  static GroupLayer create(String name, Rect rect, {Color? color}) =>
      GroupLayer(
        LayerProps(name: name),
        artboard: Artboard(rect: rect, color: color ?? const Color(0xFFFFFFFF)),
      );

  /// A free name: "Artboard 2", "Artboard 3", …
  static String nextName(PixDocument d, [String base = 'Artboard']) {
    final names = {for (final b in of(d)) b.props.name};
    var n = of(d).length + 1;
    while (names.contains('$base $n')) {
      n++;
    }
    return '$base $n';
  }

  /// [d] turned into a document with artboards: everything there is
  /// becomes the first artboard, its background the artboard's.
  static PixDocument convert(PixDocument d, {String name = 'Artboard 1'}) {
    if (any(d)) return d;
    final bg = d.background;
    final plain =
        d.backgroundEffects.every((e) => !e.enabled) &&
        (bg == null || bg.kind == FillKind.solid);
    final children = [
      if (!plain)
        ShapeLayer(
          LayerProps(
            name: 'Background',
            locked: true,
            transform: LayerTransform(x: d.width / 2, y: d.height / 2),
            effects: d.backgroundEffects,
          ),
          shape: ShapeKind.rectangle,
          width: d.width,
          height: d.height,
          fill: bg ?? PixFill.white,
        ),
      ...d.layers,
    ];
    final board = GroupLayer(
      LayerProps(name: name),
      children: children,
      artboard: Artboard(rect: d.bounds, color: plain ? bg?.primary : null),
    );
    return d.copyWith(
      clearBackground: true,
      backgroundEffects: const [],
      layers: [board],
    );
  }

  /// One artboard as a document of its own, for exporting it: the
  /// artboard at the origin, the canvas its size.
  static PixDocument page(PixDocument d, GroupLayer board) {
    final r = board.artboard!.rect;
    return d.copyWith(
      name: board.props.name,
      width: r.width.roundToDouble(),
      height: r.height.roundToDouble(),
      clearBackground: true,
      backgroundEffects: const [],
      clearExportName: true,
      layers: [applySimilarity(board, Similarity(translate: -r.topLeft))],
    );
  }
}
