import 'dart:math' as math;
import 'dart:typed_data';

import 'psd_bytes.dart';

/// Minimal ICC support for documents that aren't sRGB: matrix/TRC RGB
/// profiles (Adobe RGB, Display P3, ProPhoto...) and gray TRC profiles
/// (Dot Gain, Gray Gamma). Converts to sRGB, which is what Pixora works in.
class IccProfile {
  IccProfile._(this.colorSpace, this.description, this._tags, this._bytes);

  final String colorSpace;
  final String description;
  final Map<String, (int, int)> _tags;
  final Uint8List _bytes;

  static IccProfile? parse(Uint8List? bytes) {
    if (bytes == null || bytes.length < 132) return null;
    try {
      final r = PsdReader(bytes);
      r.offset = 16;
      final space = r.sig();
      r.offset = 128;
      final count = r.u32();
      final tags = <String, (int, int)>{};
      for (var i = 0; i < count && r.remaining >= 12; i++) {
        final sig = r.sig();
        final off = r.u32();
        final len = r.u32();
        if (off + len <= bytes.length) tags[sig] = (off, len);
      }
      final p = IccProfile._(space, '', tags, bytes);
      return IccProfile._(space, p._desc() ?? '', tags, bytes);
    } on Object {
      return null;
    }
  }

  bool get isSrgb {
    final d = description.toLowerCase();
    return d.contains('srgb') || d.contains('61966');
  }

  String? _desc() {
    final t = _tags['desc'];
    if (t == null) return null;
    final r = PsdReader(_bytes, t.$1, t.$1 + t.$2);
    final type = r.sig();
    r.skip(4);
    if (type == 'desc') {
      final n = r.u32();
      return String.fromCharCodes(r.take(math.max(0, n - 1)));
    }
    if (type == 'mluc') {
      final n = r.u32();
      r.u32();
      if (n == 0) return null;
      r.skip(4);
      final len = r.u32();
      final off = r.u32();
      final s = PsdReader(_bytes, t.$1 + off, t.$1 + off + len);
      return String.fromCharCodes([for (var i = 0; i < len ~/ 2; i++) s.u16()]);
    }
    return null;
  }

  double Function(double)? _curve(String tag) {
    final t = _tags[tag];
    if (t == null) return null;
    final c = PsdReader(_bytes, t.$1, t.$1 + t.$2);
    final type = c.sig();
    c.skip(4);
    if (type == 'curv') {
      final n = c.u32();
      if (n == 0) return (x) => x;
      if (n == 1) {
        final g = c.u16() / 256;
        return (x) => math.pow(x, g).toDouble();
      }
      final table = Float64List(n);
      for (var k = 0; k < n; k++) {
        table[k] = c.u16() / 65535;
      }
      return (x) {
        final p = x * (n - 1);
        final k = p.floor().clamp(0, n - 2);
        final f = p - k;
        return table[k] * (1 - f) + table[k + 1] * f;
      };
    }
    if (type == 'para') {
      final fn = c.u16();
      c.skip(2);
      final ps = [
        for (var k = 0; k < 7 && c.remaining >= 4; k++) c.fixed1616(),
      ];
      double p(int i) => i < ps.length ? ps[i] : 0;
      final g = p(0);
      return switch (fn) {
        1 => (
          x,
        ) => x >= -p(2) / p(1) ? math.pow(p(1) * x + p(2), g).toDouble() : 0.0,
        2 =>
          (x) => x >= -p(2) / p(1)
              ? math.pow(p(1) * x + p(2), g).toDouble() + p(3)
              : p(3),
        3 => (
          x,
        ) => x >= p(4) ? math.pow(p(1) * x + p(2), g).toDouble() : p(3) * x,
        4 =>
          (x) => x >= p(4)
              ? math.pow(p(1) * x + p(2), g).toDouble() + p(5)
              : p(3) * x + p(6),
        _ => (x) => math.pow(x, g).toDouble(),
      };
    }
    return null;
  }

  List<double>? _xyz(String tag) {
    final t = _tags[tag];
    if (t == null || t.$2 < 20) return null;
    final c = PsdReader(_bytes, t.$1 + 8, t.$1 + t.$2);
    return [c.fixed1616(), c.fixed1616(), c.fixed1616()];
  }

  static double _encode(double y) {
    final v = y.clamp(0.0, 1.0);
    return v <= 0.0031308 ? v * 12.92 : 1.055 * math.pow(v, 1 / 2.4) - 0.055;
  }

  /// Device gray → sRGB gray (256 entries), for GRAY profiles.
  Uint8List? grayTable() {
    if (colorSpace != 'GRAY') return null;
    final curve = _curve('kTRC');
    if (curve == null) return null;
    final out = Uint8List(256);
    for (var v = 0; v < 256; v++) {
      out[v] = (_encode(curve(v / 255)) * 255).round().clamp(0, 255);
    }
    return out;
  }

  /// A converter from device RGB to sRGB for matrix/TRC profiles, or null
  /// when the profile is sRGB already (or not a matrix profile).
  RgbConverter? rgbConverter() {
    if (colorSpace != 'RGB ' || isSrgb) return null;
    final rc = _curve('rTRC'), gc = _curve('gTRC'), bc = _curve('bTRC');
    final rx = _xyz('rXYZ'), gx = _xyz('gXYZ'), bx = _xyz('bXYZ');
    if (rc == null ||
        gc == null ||
        bc == null ||
        rx == null ||
        gx == null ||
        bx == null) {
      return null;
    }
    // Device linear → XYZ (D50): columns are the colorants.
    final m = [rx[0], gx[0], bx[0], rx[1], gx[1], bx[1], rx[2], gx[2], bx[2]];
    // XYZ (D50) → linear sRGB (Bradford-adapted).
    const s = [
      3.1338561,
      -1.6168667,
      -0.4906146,
      -0.9787684,
      1.9161415,
      0.0334540,
      0.0719453,
      -0.2289914,
      1.4052427,
    ];
    final k = List<double>.filled(9, 0);
    for (var i = 0; i < 3; i++) {
      for (var j = 0; j < 3; j++) {
        var v = 0.0;
        for (var t = 0; t < 3; t++) {
          v += s[i * 3 + t] * m[t * 3 + j];
        }
        k[i * 3 + j] = v;
      }
    }
    Float64List lut(double Function(double) f) {
      final o = Float64List(256);
      for (var i = 0; i < 256; i++) {
        o[i] = f(i / 255);
      }
      return o;
    }

    final enc = Uint8List(4097);
    for (var i = 0; i <= 4096; i++) {
      enc[i] = (_encode(i / 4096) * 255).round().clamp(0, 255);
    }
    return RgbConverter._(lut(rc), lut(gc), lut(bc), k, enc);
  }
}

class RgbConverter {
  RgbConverter._(this._r, this._g, this._b, this._m, this._enc);
  final Float64List _r, _g, _b;
  final List<double> _m;
  final Uint8List _enc;

  /// Converts RGBA pixels in place.
  void convert(Uint8List rgba) {
    final m = _m;
    for (var i = 0; i < rgba.length; i += 4) {
      final r = _r[rgba[i]], g = _g[rgba[i + 1]], b = _b[rgba[i + 2]];
      int e(double v) => _enc[(v.clamp(0.0, 1.0) * 4096).round()];
      rgba[i] = e(m[0] * r + m[1] * g + m[2] * b);
      rgba[i + 1] = e(m[3] * r + m[4] * g + m[5] * b);
      rgba[i + 2] = e(m[6] * r + m[7] * g + m[8] * b);
    }
  }
}
