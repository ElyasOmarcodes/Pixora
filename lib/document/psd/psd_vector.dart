import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../../core/psd/psd_model.dart';

/// Vector-mask geometry: flattening Photoshop's Bézier knots, rasterising
/// them with their path operations, and orienting contours.
abstract final class PsdVector {
  /// The points of [sp] as a polyline (document pixels), closed.
  static List<Offset> flatten(PsdSubpath sp, {double tolerance = 0.25}) {
    final k = sp.knots;
    if (k.isEmpty) return const [];
    Offset o((double, double) p) => Offset(p.$1, p.$2);
    final pts = <Offset>[o(k.first.anchor)];
    final n = k.length;
    final segs = sp.closed ? n : n - 1;
    for (var i = 0; i < segs; i++) {
      final a = k[i], b = k[(i + 1) % n];
      final p0 = o(a.anchor), p1 = o(a.after), p2 = o(b.before);
      final p3 = o(b.anchor);
      final straight = p1 == p0 && p2 == p3;
      if (straight) {
        pts.add(p3);
        continue;
      }
      final len = (p1 - p0).distance + (p2 - p1).distance + (p3 - p2).distance;
      final steps = math.max(2, math.min(256, (len / (tolerance * 8)).ceil()));
      for (var s = 1; s <= steps; s++) {
        final t = s / steps, u = 1 - t;
        pts.add(
          p0 * (u * u * u) +
              p1 * (3 * u * u * t) +
              p2 * (3 * u * t * t) +
              p3 * (t * t * t),
        );
      }
    }
    return pts;
  }

  /// Signed area (positive = clockwise on a y-down canvas).
  static double signedArea(List<Offset> pts) {
    var a = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final p = pts[i], q = pts[(i + 1) % pts.length];
      a += p.dx * q.dy - q.dx * p.dy;
    }
    return a / 2;
  }

  /// Coverage (0..255) of [mask] over the [w]×[h] rect at ([left], [top]),
  /// with Photoshop's operations between subpaths (combine, subtract,
  /// intersect, exclude) and inversion.
  static Uint8List rasterize(
    PsdVectorMask mask,
    int left,
    int top,
    int w,
    int h,
  ) {
    final acc = Float32List(w * h);
    if (startsFull(mask)) acc.fillRange(0, acc.length, 1);
    var first = true;
    for (final sp in mask.paths) {
      final pts = flatten(sp);
      if (pts.length < 3) continue;
      final c = _coverage(pts, sp.nonZero, left, top, w, h);
      var op = sp.operation;
      if (op < 0) op = 1;
      if (first && op == 3) op = 1; // nothing to intersect with yet
      first = false;
      for (var i = 0; i < acc.length; i++) {
        final a = acc[i], b = c[i];
        acc[i] = switch (op) {
          2 => a * (1 - b),
          3 => a * b,
          0 => a + b - 2 * a * b,
          _ => a + b - a * b,
        };
      }
    }
    final out = Uint8List(w * h);
    for (var i = 0; i < out.length; i++) {
      var v = acc[i].clamp(0.0, 1.0);
      if (mask.invert) v = 1 - v;
      out[i] = (v * 255).round();
    }
    return out;
  }

  /// Photoshop starts from a full canvas when asked to, or when the first
  /// shape subtracts.
  static bool startsFull(PsdVectorMask mask) {
    if (mask.fillStartsWithAllPixels) return true;
    for (final p in mask.paths) {
      if (p.knots.isEmpty) continue;
      return p.operation == 2;
    }
    return false;
  }

  static const _sub = 4;

  static Float32List _coverage(
    List<Offset> pts,
    bool nonZero,
    int left,
    int top,
    int w,
    int h,
  ) {
    final cov = Float32List(w * h);
    final xs = <(double, int)>[];
    final n = pts.length;
    for (var row = 0; row < h; row++) {
      for (var s = 0; s < _sub; s++) {
        final y = top + row + (s + 0.5) / _sub;
        xs.clear();
        for (var i = 0; i < n; i++) {
          final p = pts[i], q = pts[(i + 1) % n];
          if ((p.dy <= y && q.dy > y) || (q.dy <= y && p.dy > y)) {
            final t = (y - p.dy) / (q.dy - p.dy);
            xs.add((p.dx + t * (q.dx - p.dx), q.dy > p.dy ? 1 : -1));
          }
        }
        if (xs.length < 2) continue;
        xs.sort((a, b) => a.$1.compareTo(b.$1));
        var wind = 0;
        for (var i = 0; i < xs.length - 1; i++) {
          wind += nonZero ? xs[i].$2 : 1;
          final inside = nonZero ? wind != 0 : wind.isOdd;
          if (!inside) continue;
          _span(cov, row * w, xs[i].$1 - left, xs[i + 1].$1 - left, w);
        }
      }
    }
    return cov;
  }

  static void _span(Float32List cov, int base, double x0, double x1, int w) {
    if (x1 <= 0 || x0 >= w || x1 <= x0) return;
    x0 = x0.clamp(0, w.toDouble());
    x1 = x1.clamp(0, w.toDouble());
    const k = 1 / _sub;
    final i0 = x0.floor(), i1 = x1.floor();
    if (i0 == i1) {
      if (i0 < w) cov[base + i0] += (x1 - x0) * k;
      return;
    }
    cov[base + i0] += (i0 + 1 - x0) * k;
    for (var i = i0 + 1; i < i1 && i < w; i++) {
      cov[base + i] += k;
    }
    if (i1 < w) cov[base + i1] += (x1 - i1) * k;
  }

  /// Bounds of all knots and handles (document pixels).
  static Rect bounds(PsdVectorMask mask) {
    var l = double.infinity, t = double.infinity;
    var r = -double.infinity, b = -double.infinity;
    for (final sp in mask.paths) {
      for (final k in sp.knots) {
        for (final p in [k.before, k.anchor, k.after]) {
          l = math.min(l, p.$1);
          t = math.min(t, p.$2);
          r = math.max(r, p.$1);
          b = math.max(b, p.$2);
        }
      }
    }
    if (l > r) return Rect.zero;
    return Rect.fromLTRB(l, t, r, b);
  }
}
