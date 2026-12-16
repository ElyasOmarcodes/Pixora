import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show StrokeJoin;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_stroke.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/editor/editor_controller.dart';

Future<Uint8List> _render(
  LayerStroke stroke,
  Layer Function(LayerProps) of,
) async {
  final doc = PixDocument(
    name: 'j',
    width: 120,
    height: 120,
    layers: [
      of(
        LayerProps(
          name: 'l',
          transform: const LayerTransform(x: 60, y: 60),
          stroke: stroke,
        ),
      ),
    ],
  );
  final e = EditorController(document: doc, assets: AssetStore());
  var img = await e.renderer.renderImage(doc);
  img.dispose();
  await Future<void>.delayed(const Duration(milliseconds: 300));
  img = await e.renderer.renderImage(doc);
  final d = await img.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  img.dispose();
  return d!.buffer.asUint8List();
}

void main() {
  test('vector strokes follow the corner option', () async {
    ShapeLayer rect(LayerProps p) => ShapeLayer(
      p,
      shape: ShapeKind.rectangle,
      width: 60,
      height: 60,
      fill: PixFill.color(const ui.Color(0xFF2563EB)),
    );
    LayerStroke s(StrokeJoin j) => LayerStroke(
      size: 12,
      fill: PixFill.color(const ui.Color(0xFFDC2626)),
      join: j,
    );
    int alpha(Uint8List px, int x, int y) => px[(y * 120 + x) * 4 + 3];
    final round = await _render(s(StrokeJoin.round), rect);
    final miter = await _render(s(StrokeJoin.miter), rect);
    final bevel = await _render(s(StrokeJoin.bevel), rect);
    // Square 30..90, stroke to 18..102: the corner tip at (19, 19).
    expect(alpha(miter, 19, 19), greaterThan(200));
    expect(alpha(round, 19, 19), lessThan(30));
    expect(alpha(bevel, 19, 19), lessThan(30));
    expect(alpha(bevel, 25, 25), greaterThan(200));
    expect(alpha(round, 60, 20), greaterThan(200));
    expect(
      LayerStroke.fromJson(s(StrokeJoin.bevel).toJson()).join,
      StrokeJoin.bevel,
    );
  });
}
