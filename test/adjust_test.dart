import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/effects/adjust.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/editor/editor_controller.dart';
import 'package:pixora/document/model/effect.dart';
import 'package:pixora/document/render/blend_shader.dart';

Future<ui.Image> _image(Uint8List rgba, int w, int h) async {
  final buf = await ui.ImmutableBuffer.fromUint8List(rgba);
  final desc = ui.ImageDescriptor.raw(
    buf,
    width: w,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final codec = await desc.instantiateCodec();
  return (await codec.getNextFrame()).image;
}

Future<Uint8List> _render(PixDocument doc) async {
  final e = EditorController(document: doc, assets: AssetStore());
  final img = await e.renderer.renderImage(doc);
  final d = await img.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  img.dispose();
  return d!.buffer.asUint8List();
}

ShapeLayer _rect(int color, {bool clip = false, double x = 20}) => ShapeLayer(
  LayerProps(
    name: 'r',
    transform: LayerTransform(x: x, y: 20),
    clip: clip,
  ),
  shape: ShapeKind.rectangle,
  width: 20,
  height: 40,
  fill: PixFill.color(ui.Color(color)),
);

AdjustmentLayer _invert({bool clip = false, double opacity = 1}) =>
    AdjustmentLayer(
      LayerProps(
        name: 'inv',
        clip: clip,
        opacity: opacity,
        effects: [LayerEffect(type: 'invert')],
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('adjustment layers change what is beneath them', () async {
    await BlendShader.load();
    PixDocument doc(List<Layer> layers) => PixDocument(
      name: 'a',
      width: 40,
      height: 40,
      background: PixFill.color(const ui.Color(0xFFFFFFFF)),
      layers: layers,
    );
    // Red at the left half, the white background at the right.
    final full = await _render(doc([_rect(0xFFFF0000, x: 10), _invert()]));
    expect(full.sublist(0, 3), [0, 255, 255]); // red → cyan
    const right = (20 * 40 + 30) * 4;
    expect(full.sublist(right, right + 3), [0, 0, 0]); // white → black
    // Half opacity: half way.
    final half = await _render(
      doc([_rect(0xFFFF0000, x: 10), _invert(opacity: 0.5)]),
    );
    expect(half[0], inInclusiveRange(125, 130));
    expect(half[1], inInclusiveRange(125, 130));
    // Clipped: only the layer under it changes.
    final clip = await _render(
      doc([_rect(0xFFFF0000, x: 10), _invert(clip: true)]),
    );
    expect(clip.sublist(0, 3), [0, 255, 255]);
    expect(clip.sublist(right, right + 3), [255, 255, 255]);
  });

  test('adjustment layers survive JSON', () {
    final a = _invert(opacity: 0.4);
    final back = Layer.fromJson(a.toJson());
    expect(back, isA<AdjustmentLayer>());
    expect(back, a);
  });

  test('adjustments on the GPU match the CPU formulas', () async {
    await BlendShader.load();
    expect(BlendShader.adjustProgram, isNotNull);
    const w = 64, h = 64;
    final rnd = math.Random(7);
    final px = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      px[i * 4] = rnd.nextInt(256);
      px[i * 4 + 1] = rnd.nextInt(256);
      px[i * 4 + 2] = rnd.nextInt(256);
      px[i * 4 + 3] = 255;
    }
    final src = await _image(px, w, h);
    final effects = [
      LayerEffect(id: 'a', type: 'invert'),
      LayerEffect(id: 'b', type: 'posterize', params: const {'levels': 4}),
      LayerEffect(id: 'c', type: 'threshold', params: const {'level': 100}),
      LayerEffect(
        id: 'd',
        type: 'brightnessContrast',
        params: const {'brightness': 40, 'contrast': 30},
      ),
      LayerEffect(id: 'e', type: 'exposure', params: const {'exposure': 1.2}),
      LayerEffect(
        id: 'f',
        type: 'hueSaturation',
        params: const {'hue': 60, 'saturation': 30, 'lightness': -10},
      ),
      LayerEffect(id: 'g', type: 'gradientMap'),
    ];
    for (final e in effects) {
      final op = Adjust.of(e)!;
      final out = BlendShader.adjust(src, op)!;
      final data = (await out.toByteData())!.buffer.asUint8List();
      var worst = 0;
      for (var i = 0; i < w * h; i++) {
        final (r, g, b) = op.apply(px[i * 4], px[i * 4 + 1], px[i * 4 + 2]);
        worst = math.max(worst, (data[i * 4] - r).abs());
        worst = math.max(worst, (data[i * 4 + 1] - g).abs());
        worst = math.max(worst, (data[i * 4 + 2] - b).abs());
        expect(data[i * 4 + 3], 255);
      }
      // Threshold flips at its edge; one step of rounding elsewhere.
      expect(
        worst,
        lessThanOrEqualTo(e.type == 'hueSaturation' ? 3 : 2),
        reason: e.type,
      );
    }
  });

  test('Photoshop formulas: invert, posterize, threshold', () {
    final inv = Adjust.of(LayerEffect(id: 'a', type: 'invert'))!;
    expect(inv.apply(10, 128, 255), (245, 127, 0));
    final post = Adjust.of(
      LayerEffect(id: 'b', type: 'posterize', params: const {'levels': 2}),
    )!;
    expect(post.apply(100, 200, 127), (0, 255, 0));
    final thr = Adjust.of(
      LayerEffect(id: 'c', type: 'threshold', params: const {'level': 128}),
    )!;
    expect(thr.apply(200, 200, 200), (255, 255, 255));
    expect(thr.apply(20, 20, 20), (0, 0, 0));
  });
}
