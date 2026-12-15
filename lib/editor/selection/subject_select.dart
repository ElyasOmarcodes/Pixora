import 'dart:math' as math;
import 'dart:typed_data';

/// Select Subject and Refine Edge — pure functions on byte buffers, so
/// they can run on a background isolate.
abstract final class SubjectSelect {
  /// Photoshop's Refine Edge, as a guided filter (He et al.): the mask
  /// [mask] (one byte per pixel of a [w] × [h] picture [rgba]) follows the
  /// picture's own edges within [radius] pixels — soft where the picture
  /// is soft (hair, fur), crisp where it is crisp — while flat areas keep
  /// their value. [eps] sets how strongly edges are trusted (smaller =
  /// tighter).
  static Uint8List refineEdges(
    Uint8List mask,
    Uint8List rgba,
    int w,
    int h, {
    int radius = 6,
    double eps = 0.004,
  }) {
    final n = w * h;
    final guide = Float32List(n), p = Float32List(n);
    for (var i = 0; i < n; i++) {
      final j = i * 4;
      guide[i] =
          (0.299 * rgba[j] + 0.587 * rgba[j + 1] + 0.114 * rgba[j + 2]) / 255;
      p[i] = mask[i] / 255;
    }
    final r = math.max(1, radius);
    final meanI = _box(guide, w, h, r), meanP = _box(p, w, h, r);
    final ii = Float32List(n), ip = Float32List(n);
    for (var i = 0; i < n; i++) {
      ii[i] = guide[i] * guide[i];
      ip[i] = guide[i] * p[i];
    }
    final corrI = _box(ii, w, h, r), corrIp = _box(ip, w, h, r);
    final a = Float32List(n), b = Float32List(n);
    for (var i = 0; i < n; i++) {
      final varI = corrI[i] - meanI[i] * meanI[i];
      final cov = corrIp[i] - meanI[i] * meanP[i];
      a[i] = cov / (varI + eps);
      b[i] = meanP[i] - a[i] * meanI[i];
    }
    final ma = _box(a, w, h, r), mb = _box(b, w, h, r);
    // Only the edge band changes: solid inside / outside stays exact.
    final near = _box(p, w, h, r * 2);
    final out = Uint8List(n);
    for (var i = 0; i < n; i++) {
      final m = near[i];
      if (m <= 0.002 || m >= 0.998) {
        out[i] = mask[i];
        continue;
      }
      final q = ma[i] * guide[i] + mb[i];
      out[i] = (q.clamp(0.0, 1.0) * 255).round();
    }
    return out;
  }

  /// Edge-aware smoothing of [p] in place: [steps] rounds in which each
  /// pixel moves towards its 4 neighbours, weighted by how alike their
  /// colours are (Lab ΔE) — guesses spread within a region, never across a
  /// colour edge.
  static void _diffuse(
    Float32List p,
    Float32List lab,
    int w,
    int h,
    int steps,
  ) {
    final n = w * h;
    final wr = Float32List(n), wd = Float32List(n); // right, down weights
    double weight(int i, int j) {
      final dl = lab[i * 3] - lab[j * 3], da = lab[i * 3 + 1] - lab[j * 3 + 1];
      final db = lab[i * 3 + 2] - lab[j * 3 + 2];
      return math.exp(-(dl * dl + da * da + db * db) / (2 * 10 * 10));
    }

    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = y * w + x;
        if (x + 1 < w) wr[i] = weight(i, i + 1);
        if (y + 1 < h) wd[i] = weight(i, i + w);
      }
    }
    final next = Float32List(n);
    for (var s = 0; s < steps; s++) {
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final i = y * w + x;
          var sum = p[i], tot = 1.0;
          if (x > 0) {
            sum += wr[i - 1] * p[i - 1];
            tot += wr[i - 1];
          }
          if (x + 1 < w) {
            sum += wr[i] * p[i + 1];
            tot += wr[i];
          }
          if (y > 0) {
            sum += wd[i - w] * p[i - w];
            tot += wd[i - w];
          }
          if (y + 1 < h) {
            sum += wd[i] * p[i + w];
            tot += wd[i];
          }
          next[i] = sum / tot;
        }
      }
      p.setAll(0, next);
    }
  }

  /// Mean over a (2r+1)² square, edges clamped (summed-area columns and
  /// rows, O(pixels) whatever the radius).
  static Float32List _box(Float32List src, int w, int h, int r) {
    final tmp = Float32List(w * h), out = Float32List(w * h);
    final row = Float64List(w + 1);
    for (var y = 0; y < h; y++) {
      final o = y * w;
      row[0] = 0;
      for (var x = 0; x < w; x++) {
        row[x + 1] = row[x] + src[o + x];
      }
      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - r), x1 = math.min(w, x + r + 1);
        tmp[o + x] = (row[x1] - row[x0]) / (x1 - x0);
      }
    }
    final col = Float64List(h + 1);
    for (var x = 0; x < w; x++) {
      col[0] = 0;
      for (var y = 0; y < h; y++) {
        col[y + 1] = col[y] + tmp[y * w + x];
      }
      for (var y = 0; y < h; y++) {
        final y0 = math.max(0, y - r), y1 = math.min(h, y + r + 1);
        out[y * w + x] = (col[y1] - col[y0]) / (y1 - y0);
      }
    }
    return out;
  }

  /// A Select Subject for when no on-device model is available: colour
  /// models of the background (sampled along the borders) and of the
  /// subject (refined from the centre outwards) decide each pixel; the
  /// result is smoothed, cut to its main parts and its holes filled.
  /// One confidence byte per pixel of the [w] × [h] picture [rgba].
  static Uint8List guessSubject(Uint8List rgba, int w, int h) {
    // Work small (fast), then scale the answer up.
    final k = math.min(1.0, 400 / math.max(w, h));
    final sw = math.max(8, (w * k).round()), sh = math.max(8, (h * k).round());
    final n = sw * sh;
    final lab = Float32List(n * 3);
    final opaque = Uint8List(n);
    for (var y = 0; y < sh; y++) {
      final yy = math.min(h - 1, (y / sh * h).floor());
      for (var x = 0; x < sw; x++) {
        final xx = math.min(w - 1, (x / sw * w).floor());
        final j = (yy * w + xx) * 4;
        final i = y * sw + x;
        final (l, a, b) = _lab(rgba[j], rgba[j + 1], rgba[j + 2]);
        lab[i * 3] = l;
        lab[i * 3 + 1] = a;
        lab[i * 3 + 2] = b;
        opaque[i] = rgba[j + 3] > 8 ? 1 : 0;
      }
    }
    // Transparent pictures (a cut-out on an empty canvas): the subject is
    // simply what is there.
    var transparent = 0;
    for (final o in opaque) {
      if (o == 0) transparent++;
    }
    final p = Float32List(n);
    if (transparent > n * 0.05) {
      for (var i = 0; i < n; i++) {
        p[i] = opaque[i].toDouble();
      }
    } else {
      // Background: k-means of the border band.
      final band = math.max(2, (math.min(sw, sh) * 0.04).round());
      // A subject (a person, a product) usually stands on the bottom edge:
      // the background is learnt from the top and sides, and bottom-edge
      // pixels join only when they look like it.
      final border = <int>[
        for (var y = 0; y < sh - band; y++)
          for (var x = 0; x < sw; x++)
            if (x < band || y < band || x >= sw - band) y * sw + x,
      ];
      var bg = _kmeans(lab, border, 6);
      final sideSpread = [for (final i in border) _nearest(lab, i, bg)]..sort();
      final near = sideSpread[(sideSpread.length * 0.9).floor()] * 1.5 + 2;
      for (var y = sh - band; y < sh; y++) {
        for (var x = 0; x < sw; x++) {
          final i = y * sw + x;
          if (_nearest(lab, i, bg) <= near) border.add(i);
        }
      }
      bg = _kmeans(lab, border, 6);
      // Centre prior for a first subject model.
      final cx = sw / 2, cy = sh / 2;
      final centre = <int>[];
      for (var y = 0; y < sh; y++) {
        for (var x = 0; x < sw; x++) {
          final dx = (x - cx) / (sw * 0.3), dy = (y - cy) / (sh * 0.3);
          // Background showing in the middle (around a head…) is no
          // part of the first subject model.
          if (dx * dx + dy * dy < 1 && _nearest(lab, y * sw + x, bg) > near) {
            centre.add(y * sw + x);
          }
        }
      }
      var fg = _kmeans(lab, centre, 6);
      final dBg = Float32List(n), dFg = Float32List(n);
      final r = math.max(3, (math.max(sw, sh) * 0.012).round());
      for (var iter = 0; iter < 6; iter++) {
        for (var i = 0; i < n; i++) {
          dBg[i] = _nearest(lab, i, bg);
          dFg[i] = _nearest(lab, i, fg);
        }
        // How far background pixels themselves are from the background
        // model: the yardstick for "clearly not background".
        final spread = [for (final i in border) dBg[i]]..sort();
        final typical = math.max(2.0, spread[(spread.length * 0.9).floor()]);
        for (var i = 0; i < n; i++) {
          final x = i % sw, y = i ~/ sw;
          final dx = (x - cx) / sw, dy = (y - cy) / sh;
          final prior = math.exp(-(dx * dx + dy * dy) * 3);
          final v = dBg[i] / (dBg[i] + dFg[i] + 1e-3);
          // Unlike any background colour = part of the subject, even in a
          // colour the subject model has not learnt yet (a shirt under a
          // face).
          final unlike = ((dBg[i] - typical * 1.5) / (typical * 2)).clamp(
            0.0,
            1.0,
          );
          p[i] = math.max(v * (0.6 + 0.4 * prior), unlike).clamp(0.0, 1.0);
        }
        // Neighbours agree (GrabCut's smoothness), along the picture's
        // own edges: an edge-aware smoothing of the guess.
        _diffuse(p, lab, sw, sh, r);
        // Both colour models are learnt again from the confident parts.
        final sure = <int>[], notSure = <int>[];
        for (var i = 0; i < n; i++) {
          if (p[i] > 0.7) {
            sure.add(i);
          } else if (p[i] < 0.25) {
            notSure.add(i);
          }
        }
        if (sure.length > 32) fg = _kmeans(lab, sure, 6);
        if (notSure.length > 32 && iter >= 1) {
          bg = _kmeans(lab, [...border, ...notSure], 8);
        }
      }
    }
    // Smooth, keep the main parts, fill holes.
    var s = _box(p, sw, sh, 1);
    s = _box(s, sw, sh, 1);
    final bin = Uint8List(n);
    for (var i = 0; i < n; i++) {
      bin[i] = s[i] >= 0.5 ? 1 : 0;
    }
    _keepMain(bin, sw, sh);
    _fillHoles(bin, sw, sh);
    final soft = _box(
      Float32List.fromList([for (final v in bin) v.toDouble()]),
      sw,
      sh,
      1,
    );
    // Up to the full size, bilinear.
    final out = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      final fy = (y + 0.5) / h * sh - 0.5;
      final y0 = fy.floor().clamp(0, sh - 1), y1 = (y0 + 1).clamp(0, sh - 1);
      final ty = (fy - y0).clamp(0.0, 1.0);
      for (var x = 0; x < w; x++) {
        final fx = (x + 0.5) / w * sw - 0.5;
        final x0 = fx.floor().clamp(0, sw - 1), x1 = (x0 + 1).clamp(0, sw - 1);
        final tx = (fx - x0).clamp(0.0, 1.0);
        final v =
            (soft[y0 * sw + x0] * (1 - tx) + soft[y0 * sw + x1] * tx) *
                (1 - ty) +
            (soft[y1 * sw + x0] * (1 - tx) + soft[y1 * sw + x1] * tx) * ty;
        out[y * w + x] = (v * 255).round().clamp(0, 255);
      }
    }
    return out;
  }

  static List<(double, double, double)> _kmeans(
    Float32List lab,
    List<int> idx,
    int k,
  ) {
    if (idx.isEmpty) return const [(50, 0, 0)];
    final rnd = math.Random(7);
    final c = [
      for (var i = 0; i < k; i++)
        () {
          final j = idx[rnd.nextInt(idx.length)] * 3;
          return (
            lab[j].toDouble(),
            lab[j + 1].toDouble(),
            lab[j + 2].toDouble(),
          );
        }(),
    ];
    // A sample keeps this fast on big sets.
    final step = math.max(1, idx.length ~/ 4000);
    for (var it = 0; it < 8; it++) {
      final sum = List.generate(k, (_) => [0.0, 0.0, 0.0, 0.0]);
      for (var t = 0; t < idx.length; t += step) {
        final j = idx[t] * 3;
        var best = 0, bd = double.infinity;
        for (var q = 0; q < k; q++) {
          final dl = lab[j] - c[q].$1, da = lab[j + 1] - c[q].$2;
          final db = lab[j + 2] - c[q].$3;
          final d = dl * dl + da * da + db * db;
          if (d < bd) {
            bd = d;
            best = q;
          }
        }
        final s = sum[best];
        s[0] += lab[j];
        s[1] += lab[j + 1];
        s[2] += lab[j + 2];
        s[3] += 1;
      }
      for (var q = 0; q < k; q++) {
        final s = sum[q];
        if (s[3] > 0) c[q] = (s[0] / s[3], s[1] / s[3], s[2] / s[3]);
      }
    }
    return c;
  }

  static double _nearest(
    Float32List lab,
    int i,
    List<(double, double, double)> c,
  ) {
    final j = i * 3;
    var bd = double.infinity;
    for (final q in c) {
      final dl = lab[j] - q.$1, da = lab[j + 1] - q.$2, db = lab[j + 2] - q.$3;
      final d = dl * dl + da * da + db * db;
      if (d < bd) bd = d;
    }
    return math.sqrt(bd);
  }

  /// Keeps the components that matter: the largest and any at least a
  /// third of its size.
  static void _keepMain(Uint8List bin, int w, int h) {
    final label = Int32List(w * h);
    final sizes = <int>[0];
    final stack = <int>[];
    for (var i = 0; i < bin.length; i++) {
      if (bin[i] == 0 || label[i] != 0) continue;
      final id = sizes.length;
      var size = 0;
      stack.add(i);
      label[i] = id;
      while (stack.isNotEmpty) {
        final c = stack.removeLast();
        size++;
        final x = c % w, y = c ~/ w;
        for (final (nx, ny) in [
          (x - 1, y),
          (x + 1, y),
          (x, y - 1),
          (x, y + 1),
        ]) {
          if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
          final q = ny * w + nx;
          if (bin[q] == 1 && label[q] == 0) {
            label[q] = id;
            stack.add(q);
          }
        }
      }
      sizes.add(size);
    }
    if (sizes.length <= 1) return;
    final biggest = sizes.reduce(math.max);
    for (var i = 0; i < bin.length; i++) {
      if (bin[i] == 1 && sizes[label[i]] < biggest / 3) bin[i] = 0;
    }
  }

  /// Fills enclosed background (holes inside the subject).
  static void _fillHoles(Uint8List bin, int w, int h) {
    final outside = Uint8List(w * h);
    final stack = <int>[];
    void seed(int i) {
      if (bin[i] == 0 && outside[i] == 0) {
        outside[i] = 1;
        stack.add(i);
      }
    }

    for (var x = 0; x < w; x++) {
      seed(x);
      seed((h - 1) * w + x);
    }
    for (var y = 0; y < h; y++) {
      seed(y * w);
      seed(y * w + w - 1);
    }
    while (stack.isNotEmpty) {
      final c = stack.removeLast();
      final x = c % w, y = c ~/ w;
      if (x > 0) seed(c - 1);
      if (x < w - 1) seed(c + 1);
      if (y > 0) seed(c - w);
      if (y < h - 1) seed(c + w);
    }
    for (var i = 0; i < bin.length; i++) {
      if (bin[i] == 0 && outside[i] == 0) bin[i] = 1;
    }
  }

  static (double, double, double) _lab(int r, int g, int b) {
    double lin(int v) {
      final c = v / 255;
      return c <= 0.04045
          ? c / 12.92
          : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
    }

    final lr = lin(r), lg = lin(g), lb = lin(b);
    double f(double t) =>
        t > 0.008856 ? math.pow(t, 1 / 3).toDouble() : 7.787 * t + 16 / 116;
    final x = f((0.4124 * lr + 0.3576 * lg + 0.1805 * lb) / 0.95047);
    final y = f(0.2126 * lr + 0.7152 * lg + 0.0722 * lb);
    final z = f((0.0193 * lr + 0.1192 * lg + 0.9505 * lb) / 1.08883);
    return (116 * y - 16, 500 * (x - y), 200 * (y - z));
  }
}
