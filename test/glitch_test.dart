import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/effects/effect_registry.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/document/render/document_renderer.dart';

void main() {
  test('glitch looks change the picture, quickly', () async {
    final out = Platform.environment['OUT'];
    for (final type in ['glitch', 'rgbSplit', 'vhsGlitch', 'dataMosh']) {
      final doc = PixDocument(
        name: 'g',
        width: 600,
        height: 400,
        background: PixFill.color(const ui.Color(0xFF101418)),
        layers: [
          ShapeLayer(
            LayerProps(
              id: 's',
              name: 's',
              transform: const LayerTransform(x: 300, y: 200),
              effects: [
                EffectRegistry.instance[type]!.create({'seed': 3}),
              ],
            ),
            shape: ShapeKind.rectangle,
            width: 420,
            height: 260,
            cornerRadius: 30,
            fill: PixFill.linear(const [
              ui.Color(0xFFFF3D7F),
              ui.Color(0xFF3DD9FF),
              ui.Color(0xFFFFE14D),
            ], angle: 0),
          ),
        ],
      );
      final plain = doc.copyWith(
        layers: [
          doc.layers.first.withProps(
            doc.layers.first.props.copyWith(effects: const []),
          ),
        ],
      );
      final r = DocumentRenderer(AssetStore());
      final sw = Stopwatch()..start();
      final img = await r.renderImage(doc);
      final ms = sw.elapsedMilliseconds;
      final a = (await img.toByteData())!.buffer.asUint8List();
      final b = (await (await r.renderImage(
        plain,
      )).toByteData())!.buffer.asUint8List();
      var diff = 0;
      for (var i = 0; i < a.length; i += 4) {
        if ((a[i] - b[i]).abs() > 40 || (a[i + 2] - b[i + 2]).abs() > 40) {
          diff++;
        }
      }
      expect(diff, greaterThan(500), reason: type);
      expect(ms, lessThan(3000), reason: type);
      if (out != null) {
        final png = (await img.toByteData(format: ui.ImageByteFormat.png))!;
        File('$out/glitch_$type.png')
            .writeAsBytesSync(png.buffer.asUint8List());
      }
    }
  });
}
