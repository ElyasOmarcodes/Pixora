import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/effects/effect_registry.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_stroke.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/document/render/document_renderer.dart';
import 'package:pixora/document/render/layer_cache.dart';

/// A dispersed, stroked text resized live: once the background work has
/// settled, the stroke must hug the new outline (no gap from the old size).
void main() {
  test('stroke follows a resized dispersed text', () async {
    final disp = EffectRegistry.instance['dispersion']!.create({});
    Layer text(double size) => TextLayer(
      LayerProps(
        id: 't',
        name: 't',
        transform: LayerTransform(
          x: 540,
          y: 540,
          scaleX: size / 160,
          scaleY: size / 160,
        ),
        stroke: const bool.fromEnvironment('NOSTROKE')
            ? null
            : LayerStroke(
                size: 10,
                fill: PixFill.color(const ui.Color(0xFF0090C0)),
              ),
        effects: [disp],
      ),
      text: 'SALE',
      fontSize: 160,
      fill: PixFill.color(const ui.Color(0xFF111111)),
    );
    PixDocument doc(double size) => PixDocument(
      name: 'd',
      width: 1080,
      height: 1080,
      background: PixFill.color(const ui.Color(0xFFFFFFFF)),
      layers: [text(size)],
    );
    final store = AssetStore();
    final live = DocumentRenderer(
      store,
      cache: const bool.fromEnvironment('NOCACHE') ? null : LayerRasterCache(),
      pixelScale: 0.5,
    );
    Future<Uint8List> frame(DocumentRenderer r, PixDocument d) async {
      final rec = ui.PictureRecorder();
      final c = ui.Canvas(rec)..scale(0.5);
      r.paint(c, d);
      final img = rec.endRecording().toImageSync(540, 540);
      final b = await img.toByteData();
      return b!.buffer.asUint8List();
    }

    Future<void> settle(DocumentRenderer r, PixDocument d) async {
      for (var i = 0; i < 12; i++) {
        await frame(r, d);
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }

    if (!const bool.fromEnvironment('SAME')) {
      await settle(live, doc(160));
      for (var s = 160.0; s <= 240; s += 10) {
        await frame(live, doc(s));
      }
    }
    await settle(live, doc(240));
    final got = await frame(live, doc(240));

    final fresh = DocumentRenderer(
      store,
      cache: LayerRasterCache(),
      pixelScale: 0.5,
    );
    await settle(fresh, doc(240));
    final want = await frame(fresh, doc(240));
    var diff = 0;
    for (var i = 0; i < got.length; i += 4) {
      final d =
          (got[i] - want[i]).abs() +
          (got[i + 1] - want[i + 1]).abs() +
          (got[i + 2] - want[i + 2]).abs();
      if (d > 60) diff++;
    }
    expect(diff, lessThan(200), reason: '$diff pixels differ');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
