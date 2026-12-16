import 'dart:typed_data';
import 'dart:ui' as ui;

import '../effects/adjust.dart';

/// The blend-mode shader (shaders/blend.frag): Photoshop's modes the GPU
/// compositor lacks, composited with Photoshop's formulas.
class BlendShader {
  BlendShader._();

  static ui.FragmentProgram? program;

  /// The Curves / Levels lookup shader (shaders/lut.frag).
  static ui.FragmentProgram? lutProgram;

  /// The signed arithmetic shader (shaders/arith.frag).
  static ui.FragmentProgram? arithProgram;

  /// The adjustments shader (shaders/adjust.frag).
  static ui.FragmentProgram? adjustProgram;

  /// Loads the shader once (at startup). Without it those modes fall back
  /// to the nearest built-in mode.
  static Future<void> load() async {
    if (program == null) {
      try {
        program = await ui.FragmentProgram.fromAsset('shaders/blend.frag');
      } catch (_) {
        program = null;
      }
    }
    if (lutProgram == null) {
      try {
        lutProgram = await ui.FragmentProgram.fromAsset('shaders/lut.frag');
      } catch (_) {
        lutProgram = null;
      }
    }
    if (adjustProgram == null) {
      try {
        adjustProgram = await ui.FragmentProgram.fromAsset(
          'shaders/adjust.frag',
        );
      } catch (_) {
        adjustProgram = null;
      }
    }
    if (arithProgram == null) {
      try {
        arithProgram = await ui.FragmentProgram.fromAsset('shaders/arith.frag');
      } catch (_) {
        arithProgram = null;
      }
    }
  }

  /// [src] with each channel mapped through [lut] (interleaved R, G, B
  /// tables of 256 entries); null when the shader is unavailable.
  static ui.Image? lookup(ui.Image src, Uint8List lut) {
    final prog = lutProgram;
    if (prog == null) return null;
    // The table as a 256 x 1 image, one opaque pixel per level.
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    final paint = ui.Paint()..isAntiAlias = false;
    for (var i = 0; i < 256; i++) {
      paint.color = ui.Color.fromARGB(
        255,
        lut[i * 3],
        lut[i * 3 + 1],
        lut[i * 3 + 2],
      );
      c.drawRect(ui.Rect.fromLTWH(i.toDouble(), 0, 1, 1), paint);
    }
    final table = rec.endRecording().toImageSync(256, 1);
    final w = src.width, h = src.height;
    final shader = prog.fragmentShader()
      ..setFloat(0, w.toDouble())
      ..setFloat(1, h.toDouble())
      ..setImageSampler(0, src)
      ..setImageSampler(1, table);
    final r2 = ui.PictureRecorder();
    ui.Canvas(r2).drawRect(
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint()..shader = shader,
    );
    final picture = r2.endRecording();
    final out = picture.toImageSync(w, h);
    picture.dispose();
    shader.dispose();
    table.dispose();
    return out;
  }

  static final Map<ColorOp, ui.Image> _tables = {};

  /// [src] through adjustment [op]; null when the shader is unavailable.
  static ui.Image? adjust(ui.Image src, ColorOp op) {
    final prog = adjustProgram;
    if (prog == null) return null;
    final table = _tables[op] ??= _tableOf(op);
    if (_tables.length > 24) {
      // Evicted tables are left to the garbage collector (a picture being
      // drawn may still hold them).
      _tables.remove(_tables.keys.first);
    }
    final w = src.width, h = src.height;
    final shader = prog.fragmentShader()
      ..setFloat(0, w.toDouble())
      ..setFloat(1, h.toDouble())
      ..setFloat(2, op.kind.index.toDouble())
      ..setFloat(3, op.size.toDouble())
      ..setImageSampler(0, src)
      ..setImageSampler(1, table);
    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawRect(
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint()..shader = shader,
    );
    final picture = rec.endRecording();
    final out = picture.toImageSync(w, h);
    picture.dispose();
    shader.dispose();
    return out;
  }

  static ui.Image _tableOf(ColorOp op) {
    final t = op.table;
    final cube = op.kind == ColorOpKind.cube;
    final n = op.size;
    final w = cube ? n * n : 256, h = cube ? n : 1;
    // One pixel per entry, as two triangles each, in a single draw.
    final count = w * h;
    final pos = Float32List(count * 12);
    final colors = Int32List(count * 6);
    var k = 0, q = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        // Cube: x = b·n + r, y = g; table order r fastest, then g, then b.
        final i = cube ? ((x ~/ n) * n * n + y * n + x % n) * 3 : x * 3;
        final argb = 0xFF000000 | (t[i] << 16) | (t[i + 1] << 8) | t[i + 2];
        final x0 = x.toDouble(), y0 = y.toDouble();
        final x1 = x0 + 1, y1 = y0 + 1;
        pos.setAll(k, [x0, y0, x1, y0, x1, y1, x0, y0, x1, y1, x0, y1]);
        k += 12;
        for (var v = 0; v < 6; v++) {
          colors[q++] = argb.toSigned(32);
        }
      }
    }
    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawVertices(
      ui.Vertices.raw(ui.VertexMode.triangles, pos, colors: colors),
      ui.BlendMode.dst,
      ui.Paint(),
    );
    final pic = rec.endRecording();
    final img = pic.toImageSync(w, h);
    pic.dispose();
    return img;
  }

  /// `base + k·(a − b)` on straight colour, with [alpha]'s transparency
  /// (all the same size); [grey] (0..1) stands in for a flat base. Null
  /// when the shader is unavailable.
  static ui.Image? arith({
    ui.Image? base,
    double? grey,
    required ui.Image a,
    required ui.Image b,
    required double k,
    required ui.Image alpha,
  }) {
    final prog = arithProgram;
    if (prog == null) return null;
    final w = a.width, h = a.height;
    final shader = prog.fragmentShader()
      ..setFloat(0, w.toDouble())
      ..setFloat(1, h.toDouble())
      ..setFloat(2, k)
      ..setFloat(3, grey ?? -1)
      ..setImageSampler(0, base ?? a)
      ..setImageSampler(1, a)
      ..setImageSampler(2, b)
      ..setImageSampler(3, alpha);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint()..shader = shader,
    );
    final picture = recorder.endRecording();
    final out = picture.toImageSync(w, h);
    picture.dispose();
    shader.dispose();
    return out;
  }

  /// [src] composited onto [dst] (same size) with blend [code].
  static ui.Image composite(ui.Image src, ui.Image dst, int code, int seed) {
    final w = dst.width, h = dst.height;
    final shader = program!.fragmentShader()
      ..setFloat(0, w.toDouble())
      ..setFloat(1, h.toDouble())
      ..setFloat(2, code.toDouble())
      ..setFloat(3, (seed % 997) / 997)
      ..setImageSampler(0, src)
      ..setImageSampler(1, dst);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint()..shader = shader,
    );
    final picture = recorder.endRecording();
    final out = picture.toImageSync(w, h);
    picture.dispose();
    shader.dispose();
    return out;
  }
}
