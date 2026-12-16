import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/model/blend.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/editor/editor_controller.dart';

Future<Uint8List> _render(PixDocument doc) async {
  final e = EditorController(document: doc, assets: AssetStore());
  final img = await e.renderer.renderImage(doc);
  final d = await img.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  img.dispose();
  return d!.buffer.asUint8List();
}

ShapeLayer _rect(String name, int color, {PixBlendMode? blend}) => ShapeLayer(
  LayerProps(
    name: name,
    transform: const LayerTransform(x: 20, y: 20),
    blendMode: blend ?? PixBlendMode.normal,
  ),
  shape: ShapeKind.rectangle,
  width: 40,
  height: 40,
  fill: PixFill.color(ui.Color(color)),
);

PixDocument _doc(bool pass) => PixDocument(
  name: 'p',
  width: 40,
  height: 40,
  layers: [
    _rect('red', 0xFFFF0000),
    GroupLayer(
      LayerProps(name: 'g'),
      passThrough: pass,
      children: [_rect('gray', 0xFF808080, blend: PixBlendMode.multiply)],
    ),
  ],
);

void main() {
  test('pass-through groups let their blend modes reach below', () async {
    final pass = await _render(_doc(true));
    final iso = await _render(_doc(false));
    // Multiply gray over red: a darker red. Isolated: the gray multiplies
    // over nothing inside the group, so it lands as plain gray.
    expect(pass[0], inInclusiveRange(120, 135));
    expect(pass[1], lessThan(5));
    expect(iso[0], inInclusiveRange(120, 135));
    expect(iso[1], inInclusiveRange(120, 135));
  });

  test('pass-through survives JSON', () {
    final g = GroupLayer(LayerProps(name: 'g'), passThrough: true);
    final back = Layer.fromJson(g.toJson()) as GroupLayer;
    expect(back.passThrough, isTrue);
    expect(back, g);
  });
}
