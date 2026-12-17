import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Printing presses' colour (CMYK), as Photoshop handles it: through an
/// ICC profile. Pixora ships tables made from the FOGRA characterisations
/// (FOGRA39 coated paper — Photoshop's "Coated FOGRA39" — and FOGRA29
/// uncoated) with LittleCMS: sRGB → CMYK (perceptual, black point
/// compensation), its soft proof back on screen (relative colorimetric),
/// and CMYK → sRGB for picking ink values.
enum PrintPaper {
  coated('coated'),
  uncoated('uncoated');

  const PrintPaper(this.id);
  final String id;

  static PrintPaper? of(String? id) {
    for (final p in values) {
      if (p.id == id) return p;
    }
    return null;
  }
}

class PrintProfile {
  PrintProfile._(this.paper, this._rgb2cmyk, this._proof, this._cmyk2rgb);

  /// Grid sizes of the RGB and CMYK tables.
  static const n = 33, m = 11;

  final PrintPaper paper;
  final Uint8List _rgb2cmyk; // n³ × CMYK, r fastest
  final Uint8List _proof; // n³ × RGB
  final Uint8List _cmyk2rgb; // m⁴ × RGB, c fastest

  ui.Image? _lutImage;

  /// The paper of the document being edited (null = a screen document):
  /// colour pickers then work in CMYK and warn about unprintable colours.
  static final ValueNotifier<PrintPaper?> activePaper = ValueNotifier(null);

  /// The active document's profile, when it is loaded.
  static PrintProfile? get active {
    final p = activePaper.value;
    return p == null ? null : get(p);
  }

  static final Map<PrintPaper, PrintProfile> _loaded = {};
  static final Map<PrintPaper, Future<PrintProfile?>> _loading = {};

  /// Bumped when a profile finishes loading (the canvas repaints).
  static final ValueNotifier<int> loaded = ValueNotifier(0);

  /// The profile if loaded; otherwise starts loading it and returns null.
  static PrintProfile? get(PrintPaper paper) {
    final hit = _loaded[paper];
    if (hit != null) return hit;
    load(paper).ignore();
    return null;
  }

  static Future<PrintProfile?> load(PrintPaper paper) =>
      _loading[paper] ??= () async {
        try {
          Future<Uint8List> bytes(String kind) async =>
              (await rootBundle.load('assets/color/${paper.id}_$kind.bin'))
                  .buffer
                  .asUint8List();
          final p = PrintProfile._(
            paper,
            await bytes('rgb2cmyk'),
            await bytes('proof'),
            await bytes('cmyk2rgb'),
          );
          p._lutImage = await p._makeLutImage();
          _loaded[paper] = p;
          loaded.value++;
          return p;
        } catch (e) {
          debugPrint('Pixora: print profile ${paper.id} failed: $e');
          return null;
        }
      }();

  /// For tests and isolates: a profile from its table bytes.
  @visibleForTesting
  static PrintProfile fromTables(
    PrintPaper paper,
    Uint8List rgb2cmyk,
    Uint8List proof,
    Uint8List cmyk2rgb,
  ) => PrintProfile._(paper, rgb2cmyk, proof, cmyk2rgb);

  /// The raw sRGB → CMYK table (for encoding print files off the UI).
  Uint8List get rgbToCmykTable => _rgb2cmyk;
  Uint8List get proofTable => _proof;

  Future<ui.Image> _makeLutImage() {
    // N² × N RGBA: x = r + N·g, y = b — the table's own order.
    final px = Uint8List(n * n * n * 4);
    for (var i = 0; i < n * n * n; i++) {
      px[i * 4] = _proof[i * 3];
      px[i * 4 + 1] = _proof[i * 3 + 1];
      px[i * 4 + 2] = _proof[i * 3 + 2];
      px[i * 4 + 3] = 255;
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      px,
      n * n,
      n,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return done.future;
  }

  // ------------------------------------------------------------ colours

  /// Trilinear lookup of [table] (n³ entries of [ch] bytes) at r, g, b.
  static List<double> _rgbLookup(
    Uint8List table,
    int ch,
    double r,
    double g,
    double b,
  ) {
    double clamp(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);
    final sr = clamp(r) * (n - 1),
        sg = clamp(g) * (n - 1),
        sb = clamp(b) * (n - 1);
    final r0 = sr.floor().clamp(0, n - 2), g0 = sg.floor().clamp(0, n - 2);
    final b0 = sb.floor().clamp(0, n - 2);
    final fr = sr - r0, fg = sg - g0, fb = sb - b0;
    final out = List<double>.filled(ch, 0);
    for (var c = 0; c < ch; c++) {
      double v(int dr, int dg, int db) =>
          table[(((b0 + db) * n + (g0 + dg)) * n + (r0 + dr)) * ch + c] / 255;
      final c00 = v(0, 0, 0) * (1 - fr) + v(1, 0, 0) * fr;
      final c10 = v(0, 1, 0) * (1 - fr) + v(1, 1, 0) * fr;
      final c01 = v(0, 0, 1) * (1 - fr) + v(1, 0, 1) * fr;
      final c11 = v(0, 1, 1) * (1 - fr) + v(1, 1, 1) * fr;
      out[c] =
          (c00 * (1 - fg) + c10 * fg) * (1 - fb) +
          (c01 * (1 - fg) + c11 * fg) * fb;
    }
    return out;
  }

  /// How [color] will look when printed (on screen).
  ui.Color proof(ui.Color color) {
    final v = _rgbLookup(_proof, 3, color.r, color.g, color.b);
    return ui.Color.from(alpha: color.a, red: v[0], green: v[1], blue: v[2]);
  }

  /// The ink amounts (0..1 C, M, Y, K) [color] prints with.
  (double, double, double, double) toCmyk(ui.Color color) {
    final v = _rgbLookup(_rgb2cmyk, 4, color.r, color.g, color.b);
    return (v[0], v[1], v[2], v[3]);
  }

  /// The colour ink amounts (0..1) print as (quadrilinear lookup).
  ui.Color fromCmyk(double c, double mg, double y, double k) {
    double clamp(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);
    final s = [
      clamp(c),
      clamp(mg),
      clamp(y),
      clamp(k),
    ].map((v) => v * (m - 1)).toList();
    final i0 = [for (final v in s) v.floor().clamp(0, m - 2)];
    final f = [for (var i = 0; i < 4; i++) s[i] - i0[i]];
    final out = [0.0, 0.0, 0.0];
    for (var corner = 0; corner < 16; corner++) {
      var w = 1.0;
      var idx = 0;
      for (var d = 3; d >= 0; d--) {
        final bit = (corner >> d) & 1;
        w *= bit == 1 ? f[d] : 1 - f[d];
        idx = idx * m + i0[d] + bit;
      }
      if (w == 0) continue;
      for (var ch = 0; ch < 3; ch++) {
        out[ch] += w * _cmyk2rgb[idx * 3 + ch] / 255;
      }
    }
    return ui.Color.from(alpha: 1, red: out[0], green: out[1], blue: out[2]);
  }

  /// Whether [color] can't be printed as it looks (Photoshop's gamut
  /// warning): its proof differs noticeably.
  bool outOfGamut(ui.Color color) {
    final p = proof(color);
    final dr = (p.r - color.r) * 255, dg = (p.g - color.g) * 255;
    final db = (p.b - color.b) * 255;
    return dr * dr + dg * dg + db * db > 18 * 18;
  }

  /// Share (0..1) of the visible pixels of [rgba] that the press can't
  /// print (Photoshop's gamut warning).
  double outOfGamutShare(Uint8List rgba, int count) {
    var seen = 0, out = 0;
    for (var i = 0; i < count; i++) {
      final j = i * 4;
      if (rgba[j + 3] < 128) continue;
      seen++;
      final r = rgba[j] / 255, g = rgba[j + 1] / 255, b = rgba[j + 2] / 255;
      final p = _rgbLookup(_proof, 3, r, g, b);
      final dr = (p[0] - r) * 255, dg = (p[1] - g) * 255, db = (p[2] - b) * 255;
      if (dr * dr + dg * dg + db * db > 18 * 18) out++;
    }
    return seen == 0 ? 0 : out / seen;
  }

  // ------------------------------------------------------------- images

  /// [src] as it will print (GPU), or null if the shader is unavailable.
  ui.Image? proofImage(ui.Image src) {
    final prog = _program;
    final lut = _lutImage;
    if (prog == null || lut == null) return null;
    final w = src.width, h = src.height;
    final shader = prog.fragmentShader()
      ..setFloat(0, w.toDouble())
      ..setFloat(1, h.toDouble())
      ..setFloat(2, n.toDouble())
      ..setImageSampler(0, src)
      ..setImageSampler(1, lut);
    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawRect(
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint()..shader = shader,
    );
    final pic = rec.endRecording();
    final out = pic.toImageSync(w, h);
    pic.dispose();
    shader.dispose();
    return out;
  }

  static ui.FragmentProgram? _program;
  static ui.FragmentProgram? _filterProgram;
  ui.ImageFilter? _filter;

  /// The soft proof as a GPU image filter for a layer of the canvas (no
  /// copy of the screen each frame); null where the engine can't (Skia).
  ui.ImageFilter? get proofFilter {
    if (_filter != null) return _filter;
    final prog = _filterProgram;
    final lut = _lutImage;
    if (prog == null ||
        lut == null ||
        !ui.ImageFilter.isShaderFilterSupported) {
      return null;
    }
    try {
      final shader = prog.fragmentShader()
        ..setFloat(2, n.toDouble())
        ..setImageSampler(1, lut);
      return _filter = ui.ImageFilter.shader(shader);
    } catch (e) {
      debugPrint('Pixora: soft-proof filter unavailable: $e');
      _filterProgram = null;
      return null;
    }
  }

  /// Loads the soft-proof shader (call once at startup).
  static Future<void> loadShader() async {
    try {
      _program = await ui.FragmentProgram.fromAsset('shaders/cmyk_proof.frag');
      if (ui.ImageFilter.isShaderFilterSupported) {
        _filterProgram = await ui.FragmentProgram.fromAsset(
          'shaders/cmyk_proof_filter.frag',
        );
      }
    } catch (e) {
      debugPrint('Pixora: soft-proof shader unavailable: $e');
    }
  }

  /// Straight RGBA pixels → interleaved CMYK bytes (for print files).
  static Uint8List cmykPixels(
    Uint8List table,
    Uint8List rgba,
    int count, {
    bool onWhite = true,
  }) {
    final out = Uint8List(count * 4);
    for (var i = 0; i < count; i++) {
      final a = rgba[i * 4 + 3] / 255;
      double ch(int v) => onWhite ? v / 255 * a + (1 - a) : v / 255;
      final v = _rgbLookup(
        table,
        4,
        ch(rgba[i * 4]),
        ch(rgba[i * 4 + 1]),
        ch(rgba[i * 4 + 2]),
      );
      for (var c = 0; c < 4; c++) {
        out[i * 4 + c] = (v[c] * 255).round().clamp(0, 255);
      }
    }
    return out;
  }

  /// Straight RGBA pixels proofed in place (exports of print documents).
  static void proofPixels(Uint8List table, Uint8List rgba, int count) {
    for (var i = 0; i < count; i++) {
      final j = i * 4;
      final v = _rgbLookup(
        table,
        3,
        rgba[j] / 255,
        rgba[j + 1] / 255,
        rgba[j + 2] / 255,
      );
      rgba[j] = (v[0] * 255).round().clamp(0, 255);
      rgba[j + 1] = (v[1] * 255).round().clamp(0, 255);
      rgba[j + 2] = (v[2] * 255).round().clamp(0, 255);
    }
  }
}
