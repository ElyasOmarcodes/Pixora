import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/document/render/document_renderer.dart';
import 'package:pixora/document/render/text_layout.dart';

void main() {
  test('a text background can be pulled in to one word', () async {
    TextLayer t(double? top, double? bottom, double? left, double? right) =>
        TextLayer(
          LayerProps(
            id: 't',
            name: 't',
            transform: const LayerTransform(x: 200, y: 150),
          ),
          text: 'one two three\nfour FIVE six\nseven eight nine',
          fontFamily: 'Roboto',
          fontSize: 32,
          fontWeight: 0,
          fill: PixFill.color(const ui.Color(0xFF000000)),
          background: PixFill.color(const ui.Color(0xFFFF0000)),
          bgTop: top,
        ).copyWith(bgBottom: bottom, bgLeft: left, bgRight: right);
    final full = t(0.2, 0.2, 0.2, 0.2);
    final box = TextLayoutCache.instance.fill(full);
    final lineH = box.height / 3 / 32;
    final w = box.width / 32;
    // Middle line only, middle third only.
    final word = t(-lineH * 1.0, -lineH * 1.0, -w * 0.34, -w * 0.34);
    Future<ui.Image> render(TextLayer l) =>
        DocumentRenderer(AssetStore()).renderImage(
          PixDocument(
            name: 'd',
            width: 400,
            height: 300,
            background: PixFill.color(const ui.Color(0xFFFFFFFF)),
            layers: [l],
          ),
        );
    final img = await render(word);
    final data = (await img.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    ))!;
    bool red(int x, int y) {
      final i = (y * 400 + x) * 4;
      return data.getUint8(i) > 200 && data.getUint8(i + 1) < 80;
    }

    var reds = 0, minY = 999, maxY = -1;
    for (var y = 0; y < 300; y++) {
      for (var x = 0; x < 400; x++) {
        if (red(x, y)) {
          reds++;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    // Only a band about one line high, around the middle.
    expect(reds, greaterThan(100));
    expect(maxY - minY, lessThan(box.height / 3 + 4));
    expect(minY, greaterThan(150 - box.height / 2));
    final out = Platform.environment['OUT'];
    if (out != null) {
      for (final (n, l) in [('full', full), ('word', word)]) {
        final i = await render(l);
        final png = (await i.toByteData(format: ui.ImageByteFormat.png))!;
        File('$out/bg_$n.png').writeAsBytesSync(png.buffer.asUint8List());
      }
    }
  });
}
