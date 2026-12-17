import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/model/blend.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_geometry.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/document/render/document_renderer.dart';
import 'package:pixora/document/render/layer_cache.dart';

ShapeLayer _box(
  String id,
  int color, {
  double x = 60,
  double y = 60,
  PixBlendMode blend = PixBlendMode.normal,
}) => ShapeLayer(
  LayerProps(
    id: id,
    name: id,
    blendMode: blend,
    transform: LayerTransform(x: x, y: y),
  ),
  shape: ShapeKind.rectangle,
  width: 50,
  height: 40,
  fill: PixFill.color(ui.Color(color)),
);

GroupLayer _board(String id, Rect r, int color, List<Layer> kids) => GroupLayer(
  LayerProps(id: id, name: id),
  artboard: Artboard(rect: r, color: ui.Color(color)),
  children: kids,
);

PixDocument _doc() => PixDocument(
  name: 'a',
  width: 200,
  height: 100,
  layers: [
    _board('A', const Rect.fromLTWH(0, 0, 90, 100), 0xFFFFFFFF, [
      // Half of it hangs out of the artboard: cut at x = 90.
      _box('a1', 0xFF2050C0, x: 90, y: 50),
      _box('a2', 0xFFE04020, x: 30, y: 30, blend: PixBlendMode.multiply),
    ]),
    _board('B', const Rect.fromLTWH(110, 0, 90, 100), 0xFF102030, [
      _box('b1', 0xFF20A060, x: 150, y: 60),
    ]),
  ],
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

int _px(List<int> rgba, int w, int x, int y) {
  final i = (y * w + x) * 4;
  return rgba[i + 3] << 24 | rgba[i] << 16 | rgba[i + 1] << 8 | rgba[i + 2];
}

void main() {
  test('artboards clip their layers and paint their background', () async {
    final doc = _doc();
    final got = await _render(DocumentRenderer(AssetStore()), doc);
    expect(_px(got, 200, 5, 95), 0xFFFFFFFF); // A's background
    expect(_px(got, 200, 80, 50), 0xFF2050C0); // a1 inside A
    expect(_px(got, 200, 100, 50) >>> 24, 0); // a1 cut: gap between boards
    expect(_px(got, 200, 112, 5), 0xFF102030); // B's background
  });

  test('flattened canvas matches, editing inside an artboard', () async {
    final doc = _doc();
    final assets = AssetStore();
    final plain = DocumentRenderer(assets, cache: LayerRasterCache());
    await _render(plain, doc);
    final expected = await _render(plain, doc);
    for (final active in <Set<String>>[
      {},
      {'A'},
      {'a1'},
      {'a2'},
      {'b1'},
    ]) {
      final r = DocumentRenderer(
        assets,
        cache: LayerRasterCache(),
        region: doc.bounds,
        active: active,
      );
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

  test('moving an artboard moves its rect and layers; json round-trip', () {
    final b = _doc().layers.first as GroupLayer;
    final moved = applySimilarity(
      b,
      const Similarity(translate: Offset(10, 5)),
    ) as GroupLayer;
    expect(moved.artboard!.rect, const Rect.fromLTWH(10, 5, 90, 100));
    expect(moved.children.first.props.transform.x, 100);
    final back = Layer.fromJson(moved.toJson()) as GroupLayer;
    expect(back.artboard, moved.artboard);
    expect(layerLocalRect(back), moved.artboard!.rect);
  });
}
