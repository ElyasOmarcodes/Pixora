import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/editor/selection/subject_select.dart';

/// Accuracy of the fallback Select Subject on synthetic pictures.
double accuracy(bool Function(int x, int y) inSubject, {int seed = 1}) {
  const w = 400, h = 300;
  final rgba = Uint8List(w * h * 4);
  final rnd = math.Random(seed);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final n = rnd.nextInt(30);
      if (inSubject(x, y)) {
        // A shirt-like subject: two tones, darker lower half.
        final low = y > 200;
        rgba[i] = (low ? 60 : 210) + n ~/ 2;
        rgba[i + 1] = (low ? 70 : 150) + n ~/ 2;
        rgba[i + 2] = (low ? 140 : 110);
      } else {
        rgba[i] = 180 + n ~/ 3 - (y * 40 ~/ h);
        rgba[i + 1] = 185 + n ~/ 3;
        rgba[i + 2] = 175 + (x * 40 ~/ w);
      }
      rgba[i + 3] = 255;
    }
  }
  final g = SubjectSelect.guessSubject(rgba, w, h);
  final out = Platform.environment['OUT'];
  if (out != null) {
    File('$out/portrait_mask.pgm')
        .writeAsBytesSync([...'P5 $w $h 255\n'.codeUnits, ...g]);
    File('$out/portrait.ppm').writeAsBytesSync([
      ...'P6 $w $h 255\n'.codeUnits,
      for (var i = 0; i < w * h; i++) ...[
        rgba[i * 4],
        rgba[i * 4 + 1],
        rgba[i * 4 + 2],
      ],
    ]);
  }
  var right = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if ((g[y * w + x] >= 128) == inSubject(x, y)) right++;
    }
  }
  return right / (w * h);
}

void main() {
  test('a portrait standing on the bottom edge', () {
    // Head and shoulders: a circle and a body reaching the bottom.
    bool person(int x, int y) {
      final hx = (x - 200) / 55, hy = (y - 90) / 65;
      if (hx * hx + hy * hy < 1) return true;
      final bx = (x - 200) / 130, by = (y - 300) / 140;
      return bx * bx + by * by < 1;
    }

    final a = accuracy(person);
    // ignore: avoid_print
    print('portrait accuracy ${(a * 100).toStringAsFixed(1)}%');
    expect(a, greaterThan(0.93));
  });
}
