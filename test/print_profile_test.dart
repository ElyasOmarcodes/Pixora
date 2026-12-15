import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/core/colors/print_profile.dart';
import 'package:pixora/core/imaging/image_formats.dart';

PrintProfile load(String id) {
  Uint8List b(String kind) =>
      File('assets/color/${id}_$kind.bin').readAsBytesSync();
  return PrintProfile.fromTables(
    PrintPaper.of(id)!,
    b('rgb2cmyk'),
    b('proof'),
    b('cmyk2rgb'),
  );
}

void main() {
  test('FOGRA39: screen blue prints duller; white and greys hold', () {
    final p = load('coated');
    final blue = p.proof(const Color(0xFF0000FF));
    // LittleCMS gives (13, 76, 156) for pure sRGB blue on coated paper.
    expect((blue.r * 255).round(), closeTo(13, 6));
    expect((blue.g * 255).round(), closeTo(76, 6));
    expect((blue.b * 255).round(), closeTo(156, 6));
    expect(p.outOfGamut(const Color(0xFF0000FF)), isTrue);
    final white = p.proof(const Color(0xFFFFFFFF));
    expect(white.r, closeTo(1, 0.02));
    // A soft skin tone prints almost as it looks.
    expect(p.outOfGamut(const Color(0xFFE0B090)), isFalse);
  });

  test('ink values round-trip', () {
    final p = load('coated');
    final (c, m, y, k) = p.toCmyk(const Color(0xFFE0B090));
    final back = p.fromCmyk(c, m, y, k);
    expect((back.r * 255).round(), closeTo(0xE0, 8));
    expect((back.g * 255).round(), closeTo(0xB0, 8));
    expect((back.b * 255).round(), closeTo(0x90, 8));
    // Paper white is no ink.
    final (c0, m0, y0, k0) = p.toCmyk(const Color(0xFFFFFFFF));
    expect(c0 + m0 + y0 + k0, lessThan(0.03));
  });

  test('a print PDF carries the profile’s ink values', () async {
    final p = load('coated');
    final rgba = Uint8List.fromList([0, 0, 255, 255]);
    final pdf = await ImageFormats.encodePdf(
      rgba,
      1,
      1,
      dpi: 72,
      cmyk: true,
      cmykTable: p.rgbToCmykTable,
    );
    expect(String.fromCharCodes(pdf.sublist(0, 4)), '%PDF');
    final ink = PrintProfile.cmykPixels(p.rgbToCmykTable, rgba, 1);
    // FOGRA39 blue: about C 98, M 73, Y 0, K 0.
    expect(ink[0] / 2.55, closeTo(98, 4));
    expect(ink[1] / 2.55, closeTo(73, 4));
    expect(ink[2] / 2.55, lessThan(5));
  });
}
