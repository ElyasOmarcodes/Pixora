import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color, Offset;

import '../model/effect.dart';
import '../model/fill.dart';
import 'tone.dart';

/// A colour transform as the GPU applies it (shaders/adjust.frag):
///
/// - [ColorOpKind.channels]: each channel through its own 256-entry table
///   ([table]: interleaved R, G, B);
/// - [ColorOpKind.luminance]: the pixel's luminance through one table to a
///   colour (Threshold, Gradient Map);
/// - [ColorOpKind.cube]: a [size]³ colour cube (interleaved R, G, B; red
///   fastest, then green, then blue), read with trilinear interpolation
///   (Hue/Saturation and other cross-channel adjustments).
enum ColorOpKind { channels, luminance, cube }

class ColorOp {
  const ColorOp._(this.kind, this.table, [this.size = 0]);

  factory ColorOp.channels(Uint8List table) =>
      ColorOp._(ColorOpKind.channels, table);
  factory ColorOp.luminance(Uint8List table) =>
      ColorOp._(ColorOpKind.luminance, table);
  factory ColorOp.cube(Uint8List table, int size) =>
      ColorOp._(ColorOpKind.cube, table, size);

  final ColorOpKind kind;
  final Uint8List table;
  final int size;

  /// One colour (0..255 each) through the op, on the CPU.
  (int, int, int) apply(int r, int g, int b) {
    switch (kind) {
      case ColorOpKind.channels:
        return (table[r * 3], table[g * 3 + 1], table[b * 3 + 2]);
      case ColorOpKind.luminance:
        final l = Adjust.luminanceIndex(r, g, b);
        return (table[l * 3], table[l * 3 + 1], table[l * 3 + 2]);
      case ColorOpKind.cube:
        final n = size - 1;
        final fr = r / 255 * n, fg = g / 255 * n, fb = b / 255 * n;
        final r0 = fr.floor().clamp(0, n), g0 = fg.floor().clamp(0, n);
        final b0 = fb.floor().clamp(0, n);
        final r1 = math.min(r0 + 1, n), g1 = math.min(g0 + 1, n);
        final b1 = math.min(b0 + 1, n);
        final tr = fr - r0, tg = fg - g0, tb = fb - b0;
        int at(int x, int y, int z, int c) =>
            table[((z * size + y) * size + x) * 3 + c];
        final out = List<int>.filled(3, 0);
        for (var c = 0; c < 3; c++) {
          double lerp(double a, double b2, double t) => a + (b2 - a) * t;
          final c00 = lerp(
            at(r0, g0, b0, c) + 0.0,
            at(r1, g0, b0, c) + 0.0,
            tr,
          );
          final c10 = lerp(
            at(r0, g1, b0, c) + 0.0,
            at(r1, g1, b0, c) + 0.0,
            tr,
          );
          final c01 = lerp(
            at(r0, g0, b1, c) + 0.0,
            at(r1, g0, b1, c) + 0.0,
            tr,
          );
          final c11 = lerp(
            at(r0, g1, b1, c) + 0.0,
            at(r1, g1, b1, c) + 0.0,
            tr,
          );
          out[c] = lerp(
            lerp(c00, c10, tg),
            lerp(c01, c11, tg),
            tb,
          ).round().clamp(0, 255);
        }
        return (out[0], out[1], out[2]);
    }
  }
}

/// Photoshop's adjustments (Image ▸ Adjustments and adjustment layers),
/// with the formulas Photoshop uses where they are known.
abstract final class Adjust {
  /// Effect types that are colour adjustments (usable as adjustment
  /// layers).
  static const types = [
    'brightnessContrast',
    'levels',
    'curves',
    'exposure',
    'hueSaturation',
    'invert',
    'posterize',
    'threshold',
    'gradientMap',
  ];

  /// Photoshop's luminance for Threshold (0.3 R + 0.59 G + 0.11 B).
  static int luminanceIndex(int r, int g, int b) =>
      (0.3 * r + 0.59 * g + 0.11 * b).round().clamp(0, 255);

  static final Map<String, ColorOp?> _cache = {};

  /// The op of adjustment effect [e], or null when it changes nothing.
  static ColorOp? of(LayerEffect e) {
    final key = '${e.type}|${e.params}';
    if (_cache.containsKey(key)) return _cache[key];
    final op = _build(e);
    if (_cache.length > 48) _cache.clear();
    return _cache[key] = op;
  }

  static ColorOp? _build(LayerEffect e) => switch (e.type) {
    'curves' => () {
      final c = ToneCurves.decode(e.string('curves'));
      return c.isIdentity ? null : ColorOp.channels(c.lut());
    }(),
    'levels' => () {
      final lv = ToneLevels.read(e.number);
      return lv.isIdentity ? null : ColorOp.channels(lv.lut());
    }(),
    'brightnessContrast' => brightnessContrast(
      e.number('brightness', 0),
      e.number('contrast', 0),
      legacy: e.number('legacy', 0) >= 1,
    ),
    'exposure' => exposure(
      e.number('exposure', 0),
      e.number('offset', 0),
      e.number('gamma', 1),
    ),
    'invert' => () {
      final a = e.number('amount', 1).clamp(0.0, 1.0);
      if (a <= 0) return null;
      return ColorOp.channels(
        _master([for (var i = 0; i < 256; i++) i + (255.0 - 2 * i) * a]),
      );
    }(),
    'posterize' => posterize(e.number('levels', 4).round()),
    'threshold' => threshold(e.number('level', 128).round()),
    'gradientMap' => gradientMap(e),
    'hueSaturation' => hueSaturation(HueSat.of(e)),
    _ => null,
  };

  static Uint8List _master(List<double> v) {
    final out = Uint8List(768);
    for (var i = 0; i < 256; i++) {
      final x = v[i].round().clamp(0, 255);
      out[i * 3] = out[i * 3 + 1] = out[i * 3 + 2] = x;
    }
    return out;
  }

  /// Brightness −150…150, contrast −50…100. Photoshop's current
  /// algorithm: a contrast spline and a brightness curve rotated 45°;
  /// [legacy]: the old straight line through mid-grey.
  static ColorOp? brightnessContrast(
    double brightness,
    double contrast, {
    bool legacy = false,
  }) {
    if (brightness == 0 && contrast == 0) return null;
    final t = [for (var i = 0; i < 256; i++) i / 255];
    if (legacy) {
      const pivot = 127 / 255;
      final shift = brightness / 255;
      return ColorOp.channels(
        _master([
          for (final x in t)
            255 *
                (contrast > 0
                        ? (x + shift - pivot) *
                                  (100 / math.max(100 - contrast, 1e-9)) +
                              pivot
                        : (x - pivot) * ((100 + contrast) / 100) +
                              pivot +
                              shift)
                    .clamp(0.0, 1.0),
        ]),
      );
    }
    final c = contrast / 100;
    final cs = ToneCurves.sample([
      const Offset(0, 0),
      Offset(63, 63 - c * 25),
      Offset(191, 191 + c * 25),
      const Offset(255, 255),
    ]);
    final b = brightness / 150, ab = b.abs();
    double pol(double a, double x, double r) => a * math.pow(x, r);
    final xs = List<double>.filled(256, 0), ys = List<double>.filled(256, 0);
    for (var i = 0; i < 256; i++) {
      final x = t[i];
      final h =
          0.5 *
          (ab * (pol(1.65, x, 0.35) + pol(-1, x, 10)) +
              (1 - ab) * (pol(1.96, x, 0.4) + pol(1, x, 4)) +
              pol(1, x, 1.25));
      final bs = b * x * (1 - x) * h;
      xs[i] = x - bs;
      ys[i] = cs[i] / 255 + bs;
    }
    return ColorOp.channels(
      _master([for (final x in t) 255 * _interp(x, xs, ys).clamp(0.0, 1.0)]),
    );
  }

  /// numpy.interp: [xs] increasing; flat beyond the ends.
  static double _interp(double x, List<double> xs, List<double> ys) {
    if (x <= xs.first) return ys.first;
    if (x >= xs.last) return ys.last;
    var lo = 0, hi = xs.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (xs[mid] <= x) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final d = xs[hi] - xs[lo];
    return d <= 0 ? ys[lo] : ys[lo] + (ys[hi] - ys[lo]) * (x - xs[lo]) / d;
  }

  /// Exposure (stops), offset and gamma correction, worked in linear light
  /// (sRGB taken as gamma 2.2, as Photoshop's profile does).
  static ColorOp? exposure(double stops, double offset, double gamma) {
    if (stops == 0 && offset == 0 && (gamma - 1).abs() < 1e-6) return null;
    final g = gamma.clamp(0.01, 9.99);
    final k = math.pow(2, stops);
    return ColorOp.channels(
      _master([
        for (var i = 0; i < 256; i++)
          255 *
              math
                  .pow(
                    math.pow(
                      (math.pow(i / 255, 2.2) * k + offset).clamp(0.0, 1.0),
                      1 / g,
                    ),
                    1 / 2.2,
                  )
                  .toDouble(),
      ]),
    );
  }

  /// Posterize to [levels] (2…255) levels per channel.
  static ColorOp posterize(int levels) {
    final n = levels.clamp(2, 255);
    return ColorOp.channels(
      _master([
        for (var i = 0; i < 256; i++)
          255 *
              math.min(
                1.0,
                (255 / 256 * (i / 255) * n).floorToDouble() / (n - 1),
              ),
      ]),
    );
  }

  /// Threshold: black below [level] (1…255), white from it.
  static ColorOp threshold(int level) {
    final thr = (level - 1 / 255) * 255 / 256;
    final out = Uint8List(768);
    for (var i = 0; i < 256; i++) {
      final v = i > thr ? 255 : 0;
      out[i * 3] = out[i * 3 + 1] = out[i * 3 + 2] = v;
    }
    return ColorOp.luminance(out);
  }

  /// Gradient Map: luminance (dark → light) along the gradient in the
  /// effect's 'fill' param (JSON).
  static ColorOp? gradientMap(LayerEffect e) {
    var f = gradientOf(e);
    if (e.number('reverse', 0) >= 1) f = f.reversed();
    final out = Uint8List(768);
    for (var i = 0; i < 256; i++) {
      final c = f.colorAt(i / 255);
      out[i * 3] = (c.r * 255).round();
      out[i * 3 + 1] = (c.g * 255).round();
      out[i * 3 + 2] = (c.b * 255).round();
    }
    return ColorOp.luminance(out);
  }

  /// The Gradient Map's gradient (not reversed); black → white by
  /// default, as in Photoshop.
  static PixFill gradientOf(LayerEffect e) {
    final raw = e.string('fill');
    if (raw != null && raw.isNotEmpty) {
      try {
        return PixFill.fromJson(jsonDecode(raw));
      } catch (_) {
        // The default below.
      }
    }
    return PixFill.linear(const [
      Color(0xFF000000),
      Color(0xFFFFFFFF),
    ], angle: 0);
  }

  /// Hue/Saturation as a colour cube.
  static ColorOp? hueSaturation(HueSat h) {
    if (h.isIdentity) return null;
    const n = 33;
    final out = Uint8List(n * n * n * 3);
    var o = 0;
    for (var b = 0; b < n; b++) {
      for (var g = 0; g < n; g++) {
        for (var r = 0; r < n; r++) {
          final (rr, gg, bb) = h.apply(r / (n - 1), g / (n - 1), b / (n - 1));
          out[o++] = (rr * 255).round().clamp(0, 255);
          out[o++] = (gg * 255).round().clamp(0, 255);
          out[o++] = (bb * 255).round().clamp(0, 255);
        }
      }
    }
    return ColorOp.cube(out, n);
  }
}

/// Photoshop's Hue/Saturation settings: master hue (−180…180), saturation
/// and lightness (−100…100); six colour ranges (four hue points in
/// degrees, then hue / saturation / lightness); or Colorize (hue 0…360,
/// saturation 0…100, lightness −100…100).
class HueSat {
  HueSat({
    this.hue = 0,
    this.saturation = 0,
    this.lightness = 0,
    this.ranges = const [],
    this.colorize = false,
    this.colorHue = 0,
    this.colorSaturation = 25,
    this.colorLightness = 0,
  });

  final double hue, saturation, lightness;
  final List<(List<double>, double, double, double)> ranges;
  final bool colorize;
  final double colorHue, colorSaturation, colorLightness;

  /// Photoshop's default colour ranges (reds, yellows, greens, cyans,
  /// blues, magentas).
  static const defaultRanges = [
    [315.0, 345.0, 15.0, 45.0],
    [15.0, 45.0, 75.0, 105.0],
    [75.0, 105.0, 135.0, 165.0],
    [135.0, 165.0, 195.0, 225.0],
    [195.0, 225.0, 255.0, 285.0],
    [255.0, 285.0, 315.0, 345.0],
  ];

  static const rangeNames = [
    'reds',
    'yellows',
    'greens',
    'cyans',
    'blues',
    'magentas',
  ];

  factory HueSat.of(LayerEffect e) {
    final ranges = <(List<double>, double, double, double)>[];
    for (var i = 0; i < 6; i++) {
      final k = rangeNames[i];
      final h = e.number('${k}Hue', 0), s = e.number('${k}Sat', 0);
      final l = e.number('${k}Light', 0);
      if (h == 0 && s == 0 && l == 0) continue;
      final pts = [
        for (var j = 0; j < 4; j++) e.number('${k}R$j', defaultRanges[i][j]),
      ];
      ranges.add((pts, h, s, l));
    }
    return HueSat(
      hue: e.number('hue', 0),
      saturation: e.number('saturation', 0),
      lightness: e.number('lightness', 0),
      ranges: ranges,
      colorize: e.number('colorize', 0) >= 1,
      colorHue: e.number('colorHue', 0),
      colorSaturation: e.number('colorSaturation', 25),
      colorLightness: e.number('colorLightness', 0),
    );
  }

  static List<String> rangeParams() => [
    for (final k in rangeNames) ...[
      '${k}Hue',
      '${k}Sat',
      '${k}Light',
      for (var j = 0; j < 4; j++) '${k}R$j',
    ],
  ];

  static double rangeDefault(String key) {
    for (var i = 0; i < 6; i++) {
      for (var j = 0; j < 4; j++) {
        if (key == '${rangeNames[i]}R$j') return defaultRanges[i][j];
      }
    }
    return 0;
  }

  bool get isIdentity => colorize
      ? false
      : hue == 0 && saturation == 0 && lightness == 0 && ranges.isEmpty;

  static double _light(double v, double l) => l > 0
      ? (v * (1 - l) + l).clamp(0.0, 1.0)
      : (l < 0 ? (v * (1 + l)).clamp(0.0, 1.0) : v);

  static double _sat(double v, double s) =>
      (s > 0 ? v / (1 - s + 1e-2) : v * (1 + s)).clamp(0.0, 1.0);

  static const _grid = <int>[
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -89,
    -76,
    -58,
    -35,
    -1,
    32,
    56,
    74,
    88,
    100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -99,
    -90,
    -79,
    -66,
    -48,
    -25,
    9,
    36,
    58,
    75,
    88,
    100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -99,
    -89,
    -80,
    -69,
    -56,
    -38,
    -15,
    17,
    41,
    59,
    76,
    88,
    100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -99,
    -90,
    -79,
    -70,
    -59,
    -46,
    -28,
    -5,
    22,
    44,
    61,
    76,
    89,
    100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -99,
    -89,
    -79,
    -70,
    -60,
    -49,
    -36,
    -18,
    5,
    28,
    47,
    62,
    77,
    89,
    100,
    -100,
    -100,
    -100,
    -100,
    -100,
    -99,
    -90,
    -79,
    -70,
    -60,
    -49,
    -39,
    -26,
    -8,
    13,
    33,
    49,
    64,
    77,
    89,
    100,
    -100,
    -100,
    -100,
    -100,
    -99,
    -90,
    -79,
    -70,
    -60,
    -50,
    -40,
    -29,
    -16,
    2,
    21,
    37,
    52,
    65,
    78,
    89,
    100,
    -100,
    -100,
    -100,
    -99,
    -89,
    -79,
    -70,
    -59,
    -50,
    -40,
    -30,
    -19,
    -6,
    11,
    26,
    41,
    54,
    66,
    78,
    89,
    100,
    -100,
    -100,
    -99,
    -90,
    -79,
    -70,
    -60,
    -50,
    -40,
    -30,
    -20,
    -9,
    4,
    19,
    31,
    44,
    56,
    67,
    79,
    89,
    100,
    -100,
    -99,
    -89,
    -79,
    -70,
    -60,
    -50,
    -40,
    -30,
    -19,
    -10,
    1,
    13,
    24,
    36,
    47,
    58,
    68,
    79,
    89,
    100,
    -100,
    -90,
    -80,
    -70,
    -60,
    -49,
    -40,
    -30,
    -20,
    -10,
    0,
    10,
    20,
    30,
    40,
    50,
    60,
    70,
    80,
    90,
    100,
    -89,
    -79,
    -69,
    -59,
    -49,
    -39,
    -29,
    -19,
    -9,
    1,
    10,
    17,
    26,
    35,
    43,
    52,
    61,
    70,
    80,
    90,
    100,
    -76,
    -66,
    -56,
    -46,
    -36,
    -26,
    -16,
    -6,
    4,
    13,
    20,
    26,
    33,
    39,
    47,
    55,
    63,
    71,
    81,
    90,
    100,
    -58,
    -48,
    -38,
    -28,
    -18,
    -8,
    2,
    11,
    19,
    24,
    30,
    35,
    39,
    46,
    52,
    59,
    65,
    73,
    81,
    90,
    100,
    -35,
    -25,
    -15,
    -5,
    5,
    13,
    21,
    26,
    31,
    36,
    40,
    43,
    47,
    52,
    57,
    62,
    68,
    74,
    82,
    90,
    100,
    -1,
    9,
    17,
    22,
    28,
    33,
    37,
    41,
    44,
    47,
    50,
    52,
    55,
    59,
    62,
    66,
    71,
    77,
    83,
    90,
    100,
    32,
    36,
    41,
    44,
    47,
    49,
    52,
    54,
    56,
    58,
    60,
    61,
    63,
    65,
    68,
    71,
    75,
    79,
    84,
    91,
    100,
    56,
    58,
    59,
    61,
    62,
    64,
    65,
    66,
    67,
    68,
    70,
    70,
    71,
    73,
    74,
    77,
    79,
    82,
    86,
    91,
    100,
    74,
    75,
    76,
    76,
    77,
    77,
    78,
    78,
    79,
    79,
    80,
    80,
    81,
    81,
    82,
    83,
    84,
    86,
    89,
    92,
    100,
    88,
    88,
    88,
    89,
    89,
    89,
    89,
    89,
    89,
    89,
    90,
    90,
    90,
    90,
    90,
    90,
    91,
    91,
    92,
    94,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
    100,
  ];

  /// The saturation surface Photoshop combines range saturations with.
  static double _gridAt(double x, double y) {
    final fx = ((x.clamp(-1.0, 1.0) + 1) * 10),
        fy = ((y.clamp(-1.0, 1.0) + 1) * 10);
    final x0 = fx.floor().clamp(0, 19), y0 = fy.floor().clamp(0, 19);
    final tx = fx - x0, ty = fy - y0;
    double g(int i, int j) => _grid[i * 21 + j] / 100;
    final a = g(x0, y0) + (g(x0 + 1, y0) - g(x0, y0)) * tx;
    final b = g(x0, y0 + 1) + (g(x0 + 1, y0 + 1) - g(x0, y0 + 1)) * tx;
    return a + (b - a) * ty;
  }

  static double _mask(double hue, List<double> r) {
    double m1(double v) => v - v.floorToDouble();
    final bl = r[0] / 360, tl = r[1] / 360, tr = r[2] / 360, br = r[3] / 360;
    final c = m1(hue - bl), left = m1(tl - bl), center = m1(tr - bl);
    final right = m1(br - bl);
    if (c >= left && c <= center) return 1;
    if (c >= 0 && c < left) return left > 1e-9 ? c / left : 0;
    if (c > center && c <= right) {
      return right - center > 1e-9 ? (right - c) / (right - center) : 0;
    }
    return 0;
  }

  /// One colour (0..1 each) through the adjustment.
  (double, double, double) apply(double r, double g, double b) {
    if (colorize) {
      var (_, _, l) = _rgb2hsl(r, g, b);
      l = _light(l, colorLightness / 100);
      return _hsl2rgb(m(colorHue / 360), colorSaturation / 100, l);
    }
    final ml = lightness / 100;
    r = _light(r, ml);
    g = _light(g, ml);
    b = _light(b, ml);
    var (h, s, l) = _rgb2hsl(r, g, b);
    var rh = 0.0, rs = 0.0, rl = 0.0;
    for (final (pts, hh, ss, ll) in ranges) {
      final mask = _mask(h, pts);
      final sv = ss / 100;
      rh += hh / 360 * mask;
      rl = (rl + ll / 100 * mask).clamp(-1.0, 1.0);
      final contribution = sv > 0
          ? sv * (1 - math.pow(1 - mask, 1.5 / (1 - math.pow(sv, 4) + 5e-2)))
          : sv * mask;
      rs = _gridAt(rs, contribution.toDouble());
    }
    // Range lightness in HSV.
    var (hv, sv, v) = _hsl2hsv(h, s, l);
    final v2 = (rl >= 0 ? v : v * (1 + rl * sv)).clamp(0.0, 1.0);
    final div = 1 / (sv + 1e-3);
    final sv2 =
        (rl >= 0 ? sv * (1 - rl) : 1 + (div - 1) / (rl.abs() - div + 1e-3))
            .clamp(0.0, 1.0);
    (h, s, l) = _hsv2hsl(hv, sv2, v2);
    h = m(h + rh + hue / 360);
    s = _sat(_sat(s, saturation / 100), rs);
    return _hsl2rgb(h, s, l);
  }

  static double m(double v) => v - v.floorToDouble();

  static (double, double, double) _rgb2hsl(double r, double g, double b) {
    final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
    final d = mx - mn, l = (mx + mn) / 2;
    if (d <= 1e-9) return (0, 0, l);
    final s = d / (1 - (2 * l - 1).abs());
    double h;
    if (mx == r) {
      h = ((g - b) / d) % 6;
    } else if (mx == g) {
      h = (b - r) / d + 2;
    } else {
      h = (r - g) / d + 4;
    }
    return (m(h / 6), s, l);
  }

  static (double, double, double) _hsl2rgb(double h, double s, double l) {
    final c = (1 - (2 * l - 1).abs()) * s;
    final hh = h * 6;
    final x = c * (1 - (hh % 2 - 1).abs());
    final (r, g, b) = hh < 1
        ? (c, x, 0.0)
        : hh < 2
        ? (x, c, 0.0)
        : hh < 3
        ? (0.0, c, x)
        : hh < 4
        ? (0.0, x, c)
        : hh < 5
        ? (x, 0.0, c)
        : (c, 0.0, x);
    final mm = l - c / 2;
    return (r + mm, g + mm, b + mm);
  }

  static (double, double, double) _hsl2hsv(double h, double s, double l) {
    final v = l + s * math.min(l, 1 - l);
    return (h, v > 1e-9 ? 2 * (1 - l / v) : 0, v);
  }

  static (double, double, double) _hsv2hsl(double h, double s, double v) {
    final l = v * (1 - s / 2);
    final d = math.min(l, 1 - l);
    return (h, d > 1e-9 ? (v - l) / d : 0, l);
  }
}
