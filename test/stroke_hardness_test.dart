import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_stroke.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/document/render/document_renderer.dart';

void main() {
  test('stroke hardness feathers the outer edge', () async {
    Future<List<int>> row(double hardness) async {
      final doc = PixDocument(
        name: 'd',
        width: 400,
        height: 400,
        background: PixFill.color(const ui.Color(0xFFFFFFFF)),
        layers: [
          ShapeLayer(
            LayerProps(
              id: 's',
              name: 's',
              transform: const LayerTransform(x: 200, y: 200),
              stroke: LayerStroke(
                size: 30,
                hardness: hardness,
                fill: PixFill.color(const ui.Color(0xFF000000)),
              ),
            ),
            shape: ShapeKind.rectangle,
            width: 200,
            height: 200,
            fill: PixFill.color(const ui.Color(0xFFFF0000)),
          ),
        ],
      );
      final img = await DocumentRenderer(AssetStore()).renderImage(doc);
      final b = (await img.toByteData())!.buffer.asUint8List();
      // Green channel across y = 200, from the shape's edge outward.
      return [for (var x = 300; x < 345; x++) b[(200 * 400 + x) * 4 + 1]];
    }

    final hard = await row(1), soft = await row(0.2);
    int partial(List<int> r) => r.where((v) => v > 20 && v < 235).length;
    expect(partial(hard), lessThan(4)); // crisp: black then white
    expect(partial(soft), greaterThan(10)); // a smooth ramp
    expect(
      LayerStroke.fromJson(
        LayerStroke(
          size: 3,
          hardness: 0.4,
          fill: PixFill.color(const ui.Color(0xFF000000)),
        ).toJson(),
      ).hardness,
      0.4,
    );
  });
}
