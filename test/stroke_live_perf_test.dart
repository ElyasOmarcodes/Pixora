import 'dart:io';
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

/// A stroked photo whose blur changes every frame (a slider being
/// dragged): the stroke must not be rebuilt at full cost each frame.
void main() {
  test('stroke + blur while editing stays light', () async {
    // A 1600×1200 "photo" with a transparent cut-out shape.
    const w = 1600, h = 1200;
    final px = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final dx = x - w / 2, dy = y - h / 2;
        final inside = dx * dx / (700 * 700) + dy * dy / (500 * 500) < 1;
        final i = (y * w + x) * 4;
        px[i] = (x * 255 ~/ w);
        px[i + 1] = (y * 255 ~/ h);
        px[i + 2] = 120;
        px[i + 3] = inside ? 255 : 0;
      }
    }
    final buf = await ui.ImmutableBuffer.fromUint8List(px);
    final desc = ui.ImageDescriptor.raw(
      buf,
      width: w,
      height: h,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final frameImg =
        (await (await desc.instantiateCodec()).getNextFrame()).image;
    final png = (await frameImg.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    final store = AssetStore()..addAll({'photo': png});
    await store.decode('photo');
    final cache = LayerRasterCache();
    final r = DocumentRenderer(store, cache: cache, pixelScale: 0.5);
    Layer layer(double blur) => RasterLayer(
      LayerProps(
        id: 'p',
        name: 'p',
        transform: const LayerTransform(x: 1000, y: 800),
        stroke: LayerStroke(
          size: 40,
          fill: PixFill.color(const ui.Color(0xFFFFFFFF)),
        ),
        effects: [
          EffectRegistry.instance['blur']!.create({'amount': blur}),
        ],
      ),
      assetId: 'photo',
      width: w.toDouble(),
      height: h.toDouble(),
    );
    Future<int> frame(double blur) async {
      final doc = PixDocument(
        name: 'd',
        width: 2000,
        height: 1600,
        layers: [layer(blur)],
      );
      final sw = Stopwatch()..start();
      final rec = ui.PictureRecorder();
      r.paint(ui.Canvas(rec), doc);
      final img = rec.endRecording().toImageSync(1000, 800);
      await img.toByteData();
      return sw.elapsedMilliseconds;
    }

    final times = <int>[];
    for (var i = 0; i < 10; i++) {
      times.add(await frame(2.0 + i));
    }
    final out = const String.fromEnvironment('OUT');
    if (out.isNotEmpty) {
      final doc = PixDocument(
        name: 'd',
        width: 2000,
        height: 1600,
        background: PixFill.color(const ui.Color(0xFF203040)),
        layers: [layer(0)],
      );
      final img = await DocumentRenderer(store).renderImage(doc);
      final png = (await img.toByteData(format: ui.ImageByteFormat.png))!;
      await File('$out/stroke_full.png').writeAsBytes(png.buffer.asUint8List());
    }
    final sorted = [...times]..sort();
    // The band is computed in the background and reused: frames while
    // the blur changes cost a fraction of the first (it rebuilt the whole
    // band, ~0.5 s, every frame before).
    expect(sorted[5], lessThan(times.first * 0.6));
  }, timeout: const Timeout(Duration(minutes: 5)));
}
