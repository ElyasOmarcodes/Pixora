import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/editor/selection/subject_select.dart';

void main() {
  test('fallback Select Subject finds the subject, Refine Edge keeps it', () {
    const w = 400, h = 300;
    final rgba = Uint8List(w * h * 4);
    final rnd = math.Random(1);
    bool inSubject(int x, int y) {
      final dx = (x - 210) / 90, dy = (y - 160) / 110;
      return dx * dx + dy * dy < 1;
    }

    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 4;
        final n = rnd.nextInt(30);
        if (inSubject(x, y)) {
          rgba[i] = 200 + n ~/ 2;
          rgba[i + 1] = 60 + n;
          rgba[i + 2] = 40;
        } else {
          // A green-to-blue background with texture.
          rgba[i] = 40 + n;
          rgba[i + 1] = 120 + (x * 80 ~/ w) + n;
          rgba[i + 2] = 90 + (y * 120 ~/ h);
        }
        rgba[i + 3] = 255;
      }
    }
    final guess = SubjectSelect.guessSubject(rgba, w, h);
    var right = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final sel = guess[y * w + x] >= 128;
        if (sel == inSubject(x, y)) right++;
      }
    }
    expect(right / (w * h), greaterThan(0.95));
    final refined = SubjectSelect.refineEdges(guess, rgba, w, h, radius: 4);
    // Solid centre and far corner unchanged.
    expect(refined[160 * w + 210], 255);
    expect(refined[5 * w + 5], 0);
    final out = Platform.environment['OUT'];
    if (out != null) {
      File('$out/subject_mask.pgm')
          .writeAsBytesSync([...'P5 $w $h 255\n'.codeUnits, ...refined]);
    }
  });
}
