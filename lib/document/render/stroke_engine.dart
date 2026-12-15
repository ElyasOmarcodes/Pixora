import 'dart:math' as math;
import 'dart:typed_data';

import 'mask_jobs.dart';
import 'pixel_ops.dart';

/// Photoshop's Stroke from a layer's pixels, computed like Photoshop does:
/// from the exact Euclidean distance to the shape's edge, so the band is
/// perfectly round and smooth at any width — and in the background, so
/// strokes on photos (or on layers with blur, warp…) never freeze the app.
abstract final class StrokeEngine {
  /// Coverage (0..1) of a band reaching [outside] layer units out of the
  /// shape and [inside] into it, at [res] pixels per layer unit.
  static MaskCompute job(double outside, double inside, double res) =>
      (rgba, w, h) => [
        toBytes(band(alphaOf(rgba), w, h, outside * res, inside * res)),
      ];

  /// The band for a shape [alpha] of [w] × [h] pixels; [outPx] / [inPx]
  /// in pixels. The shape's own anti-aliased edge is kept: the band takes
  /// exactly the coverage the shape leaves (outside) or has (inside), so
  /// they meet without a seam or a halo.
  static Float32List band(
    Float32List alpha,
    int w,
    int h,
    double outPx,
    double inPx,
  ) {
    final n = w * h;
    final inside = Uint8List(n);
    for (var i = 0; i < n; i++) {
      inside[i] = alpha[i] >= 0.5 ? 1 : 0;
    }
    final dOut = outPx > 0 ? edtSquared(inside, w, h, 1) : null;
    final dIn = inPx > 0 ? edtSquared(inside, w, h, 0) : null;
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      final a = alpha[i];
      var c = 0.0;
      if (dOut != null && a < 1) {
        // Distance outside, refined by the edge's partial coverage.
        final d = inside[i] == 1 ? 0.0 : math.sqrt(dOut[i]) - 0.5 + a;
        final k = outPx - d + 0.5;
        c += (k < 0 ? 0 : (k > 1 ? 1 : k)) * (1 - a);
      }
      if (dIn != null && a > 0) {
        final d = inside[i] == 0 ? 0.0 : math.sqrt(dIn[i]) - 0.5 + (1 - a);
        final k = inPx - d + 0.5;
        c += (k < 0 ? 0 : (k > 1 ? 1 : k)) * a;
      }
      out[i] = c > 1 ? 1 : c;
    }
    return out;
  }
}
