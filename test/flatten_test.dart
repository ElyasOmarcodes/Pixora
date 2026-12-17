import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/effect.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/document/model/blend.dart';
import 'package:pixora/document/render/layer_cache.dart';
import 'package:pixora/document/render/document_renderer.dart';

ShapeLayer _box(
  String id,
  int color, {
  double x = 60,
  double y = 60,
  PixBlendMode blend = PixBlendMode.normal,
  List<LayerEffect> effects = const [],
  bool clip = false,
}) => ShapeLayer(
  LayerProps(
    id: id,
    name: id,
    blendMode: blend,
    clip: clip,
    effects: effects,
    transform: LayerTransform(x: x, y: y),
  ),
  shape: ShapeKind.rectangle,
  width: 50,
  height: 40,
  fill: PixFill.color(ui.Color(color)),
);

Future<List<int>> _render(DocumentRenderer r, PixDocument doc) async {
  final rec = ui.PictureRecorder();
  r.paint(Canvas(rec), doc);
  final img = await rec.endRecording().toImage(
    doc.width.round(),
    doc.height.round(),
  );
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  test('idle layers drawn from flattened images look the same', () async {
    final doc = PixDocument(
      name: 'f',
      width: 120,
      height: 120,
      background: PixFill.color(const ui.Color(0xFFF0E0C0)),
      layers: [
        _box('a', 0xFF2050C0, x: 40, y: 40),
        _box('b', 0xFFE04020, blend: PixBlendMode.multiply),
        _box(
          'c',
          0xFF20A060,
          x: 75,
          y: 70,
          effects: [
            LayerEffect(
              type: 'shadow',
              params: const {'dx': 4.0, 'dy': 6.0, 'blur': 5.0},
            ),
          ],
        ),
        _box('d', 0x80FFFFFF, x: 78, y: 74, clip: true),
        GroupLayer(
          LayerProps(id: 'g', name: 'g'),
          children: [_box('e', 0xFF9020C0, x: 30, y: 90)],
        ),
        _box('f', 0xFF000000, x: 95, y: 20, blend: PixBlendMode.screen),
      ],
    );
    final assets = AssetStore();
    final page = Offset.zero & const Size(120, 120);
    // The canvas as before: expensive layers from their own bitmaps.
    final plain = DocumentRenderer(assets, cache: LayerRasterCache());
    await _render(plain, doc);
    final expected = await _render(plain, doc);
    for (final active in <Set<String>>[
      {},
      {'a'},
      {'c'},
      {'d'},
      {'e'},
      {'f'},
    ]) {
      final r = DocumentRenderer(
        assets,
        cache: LayerRasterCache(),
        region: page,
        active: active,
      );
      // Twice: building the images, then drawing them.
      await _render(r, doc);
      final got = await _render(r, doc);
      var worst = 0;
      for (var i = 0; i < got.length; i++) {
        final d = (got[i] - expected[i]).abs();
        if (d > worst) worst = d;
      }
      expect(worst, lessThan(6), reason: 'editing $active');
    }
  });
}
