import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/document/render/document_renderer.dart';
import 'package:pixora/editor/editor_controller.dart';
import 'package:pixora/projects/pixora_format.dart';

ShapeLayer _rect(
  String name,
  double x,
  double y,
  Color c, {
  double w = 40,
  double h = 30,
  double rot = 0,
}) => ShapeLayer(
  LayerProps(
    name: name,
    transform: LayerTransform(x: x, y: y, rotation: rot),
  ),
  shape: ShapeKind.rectangle,
  width: w,
  height: h,
  fill: PixFill.color(c),
);

SmartObjectLayer _so(
  String contentId,
  PixDocument content, {
  double x = 100,
  double y = 100,
  double scale = 1,
}) => SmartObjectLayer(
  LayerProps(
    name: 'SO',
    transform: LayerTransform(x: x, y: y, scaleX: scale, scaleY: scale),
  ),
  contentId: contentId,
  content: content,
);

Future<Uint8List> _pixels(PixDocument doc, EditorController e) async {
  final img = await e.renderer.renderImage(doc);
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  final inner = PixDocument(
    name: 'inner',
    width: 80,
    height: 60,
    layers: [_rect('red', 20, 15, const Color(0xFFFF0000))],
  );

  test('instances share one serialised content', () {
    final doc = PixDocument(
      name: 'doc',
      width: 300,
      height: 300,
      layers: [_so('soA', inner), _so('soA', inner, x: 200)],
    );
    final json = doc.toJson();
    final list = json['smartObjects'] as List;
    expect(list, hasLength(1));
    final back = PixDocument.fromJson(
      jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
    );
    final layers = back.layers.cast<SmartObjectLayer>();
    expect(layers, hasLength(2));
    expect(layers[0].content.layers.single.props.name, 'red');
    // Both instances resolve to the very same content object.
    expect(identical(layers[0].content, layers[1].content), isTrue);
    expect(back.smartInstanceCount('soA'), 2);
  });

  test('nested smart objects survive the .pixora XML round trip', () {
    final outerContent = PixDocument(
      name: 'outer',
      width: 200,
      height: 200,
      layers: [_so('soInner', inner, x: 60, y: 60)],
    );
    final doc = PixDocument(
      name: 'doc',
      width: 400,
      height: 400,
      layers: [_so('soOuter', outerContent)],
    );
    final xml = PixoraFormat.documentToXml(doc);
    final (back, _) = PixoraFormat.documentFromXml(xml);
    final outer = back.layers.single as SmartObjectLayer;
    final nested = outer.content.layers.single as SmartObjectLayer;
    expect(nested.contentId, 'soInner');
    expect(nested.content.width, 80);
    expect(nested.content.layers.single.props.name, 'red');
    expect(back.smartContents.keys, containsAll(['soOuter', 'soInner']));
  });

  test('replacing content updates every instance, nested ones too', () {
    final holder = PixDocument(
      name: 'doc',
      width: 100,
      height: 100,
      layers: [_so('soA', inner, x: 50, y: 50)],
    );
    final doc = PixDocument(
      name: 'doc',
      width: 300,
      height: 300,
      layers: [_so('soA', inner), _so('soB', holder, x: 200)],
    );
    final green = inner.copyWith(
      layers: [_rect('green', 20, 15, const Color(0xFF00FF00))],
    );
    final next = doc.replaceSmartContent('soA', green);
    expect(
      (next.layers[0] as SmartObjectLayer).content.layers.single.props.name,
      'green',
    );
    final nestedA =
        (next.layers[1] as SmartObjectLayer).content.layers.single
            as SmartObjectLayer;
    expect(nestedA.content.layers.single.props.name, 'green');
    expect(next.smartInstanceCount('soA'), 2);
  });

  test('a single layer on its own inlines its content', () {
    final so = _so('soA', inner);
    final json = so.toJson();
    expect(json['doc'], isA<Map<String, dynamic>>());
    final back = Layer.fromJson(
      jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
    ) as SmartObjectLayer;
    expect(back.content.layers.single.props.name, 'red');
  });

  testWidgets('convert to smart object and back keeps the pixels', (t) async {
    await t.runAsync(() async {
      final e = EditorController(
        document: PixDocument(
          name: 'doc',
          width: 200,
          height: 160,
          background: PixFill.white,
          layers: [
            _rect('a', 60, 50, const Color(0xFFFF0000)),
            _rect('b', 120, 100, const Color(0xFF0000FF), rot: 0.5),
          ],
        ),
      );
      final before = await _pixels(e.document, e);
      e.selectMany([for (final l in e.document.layers) l.id]);
      final so = e.convertToSmartObject()!;
      expect(e.document.layers.single, isA<SmartObjectLayer>());
      expect(so.content.layers, hasLength(2));
      final asSmart = await _pixels(e.document, e);
      expect(_diff(before, asSmart), lessThan(2));

      // Scaling the object and back is lossless (content untouched).
      e.updateProps(
        so.id,
        (p) => p.copyWith(
          transform: p.transform.copyWith(scaleX: 0.1, scaleY: 0.1),
        ),
      );
      e.resetSmartObjectSize(so.id);
      expect(await _pixels(e.document, e), asSmart);

      final group = e.smartObjectToLayers(so.id)!;
      expect(group.children, hasLength(2));
      final unpacked = await _pixels(e.document, e);
      expect(_diff(before, unpacked), lessThan(2));
      e.dispose();
    });
  });

  testWidgets('linked duplicate vs. new via copy', (t) async {
    final e = EditorController(
      document: PixDocument(
        name: 'doc',
        width: 300,
        height: 300,
        layers: [_so('soA', inner)],
      ),
    );
    final id = e.document.layers.single.id;
    final dup = e.duplicateLayer(id)! as SmartObjectLayer;
    expect(dup.contentId, 'soA');
    final copy = e.newSmartObjectViaCopy(id)!;
    expect(copy.contentId, isNot('soA'));
    e.setSmartContent(
      'soA',
      inner.copyWith(layers: [_rect('green', 20, 15, const Color(0xFF00FF00))]),
    );
    final names = [
      for (final l in e.document.layers.cast<SmartObjectLayer>())
        l.content.layers.single.props.name,
    ];
    expect(names.where((n) => n == 'green'), hasLength(2));
    expect(names.where((n) => n == 'red'), hasLength(1));
    e.dispose();
  });

  test('local rect is the content size', () {
    final so = _so('soA', inner, scale: 2);
    expect(layerLocalRect(so).size, const Size(80, 60));
    expect(layerDocumentBounds(so).size, const Size(160, 120));
  });
}

/// Mean absolute difference per channel.
double _diff(Uint8List a, Uint8List b) {
  var s = 0;
  for (var i = 0; i < a.length; i++) {
    s += (a[i] - b[i]).abs();
  }
  return s / a.length;
}
