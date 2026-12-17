import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute;

import '../../core/psd/psd_descriptor.dart';
import '../../core/psd/psd_encoder.dart';
import '../model/blend.dart';
import '../model/document.dart';
import '../model/effect.dart';
import '../model/fill.dart';
import '../model/layer.dart';
import '../model/layer_transform.dart';
import '../model/warp.dart';
import '../render/document_renderer.dart';
import '../render/text_layout.dart';
import 'psd_adjust.dart';
import 'psd_effects.dart';
import 'psd_mapping.dart';

/// What the PSD export had to flatten into pixels.
class PsdExportReport {
  /// Layer names whose Pixora-only effects were baked into their pixels.
  final List<String> bakedEffects = [];

  /// Text layers exported as pixels (curved text, effects that change the
  /// glyphs).
  final List<String> textAsPixels = [];

  /// Fonts written by name that Photoshop may not have.
  final Set<String> fonts = {};
}

/// Writes a [PixDocument] as a layered PSD: groups, masks, blend modes,
/// editable text, smart objects (with their contents), shape layers and
/// layer styles; what Photoshop can't express is rendered into pixels.
class PsdExporter {
  PsdExporter(this.renderer);

  final DocumentRenderer renderer;
  final report = PsdExportReport();
  final _random = math.Random();

  /// Linked-file ids by smart-object content id.
  final Map<String, String> _linked = {};
  late PsdOutDocument _out;
  late PixDocument _doc;

  Future<Uint8List> export(
    PixDocument doc, {
    void Function(double)? progress,
  }) async {
    final out = await _build(doc, progress: progress);
    return compute(_encode, (out, null));
  }

  Future<PsdOutDocument> _build(
    PixDocument doc, {
    void Function(double)? progress,
  }) async {
    // Nested contents get their own document and their own embedded
    // files, as in Photoshop.
    final outerOut = _hasOut ? _out : null;
    final outerDoc = _hasOut ? _doc : null;
    final outerLinked = Map.of(_linked);
    _linked.clear();
    final out =
        PsdOutDocument(width: doc.width.round(), height: doc.height.round())
          ..dpi = doc.dpi
          ..globalAngle = doc.lightAngle
          ..globalAltitude = doc.lightAltitude;
    for (final v in doc.guides.vertical) {
      out.guides.add((true, v));
    }
    for (final h in doc.guides.horizontal) {
      out.guides.add((false, h));
    }
    _out = out;
    _doc = doc;
    _hasOut = true;
    try {
      final total = _count(doc.layers);
      var done = 0;
      Future<List<PsdOutLayer>> convert(List<Layer> bottomFirst) async {
        final list = <PsdOutLayer>[];
        for (final l in bottomFirst) {
          final o = await _layer(l, convert);
          if (o != null) list.add(o);
          done++;
          progress?.call(done / math.max(1, total) * 0.9);
        }
        return list.reversed.toList();
      }

      // A background fill becomes the bottom layer.
      final bg = doc.background;
      final layers = [
        if (bg != null)
          ShapeLayer(
            LayerProps(
              name: 'Background',
              transform: LayerTransform(x: doc.width / 2, y: doc.height / 2),
            ),
            shape: ShapeKind.rectangle,
            width: doc.width,
            height: doc.height,
            fill: bg,
          ),
        ...doc.layers,
      ];
      out.layers.addAll(await convert(layers));
      final image = await renderer.renderImage(doc);
      final data = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      image.dispose();
      out.composite = data!.buffer.asUint8List();
      return out;
    } finally {
      _linked
        ..clear()
        ..addAll(outerLinked);
      if (outerOut != null) {
        _out = outerOut;
        _doc = outerDoc!;
      } else {
        _hasOut = false;
      }
    }
  }

  bool _hasOut = false;

  static int _count(List<Layer> layers) => layers.fold(
    0,
    (n, l) => n + 1 + (l is GroupLayer ? _count(l.children) : 0),
  );

  ui.Rect get _docRect =>
      ui.Rect.fromLTWH(0, 0, _doc.width.toDouble(), _doc.height.toDouble());

  String _uuid() {
    String hex(int n) =>
        [for (var i = 0; i < n; i++) _random.nextInt(16).toRadixString(16)]
            .join();
    return '${hex(8)}-${hex(4)}-4${hex(3)}-a${hex(3)}-${hex(12)}';
  }

  // -------------------------------------------------------------------

  Future<PsdOutLayer?> _layer(
    Layer l,
    Future<List<PsdOutLayer>> Function(List<Layer>) convert,
  ) async {
    final p = l.props;
    final o = PsdOutLayer(p.name)
      ..blendKey = PsdMapping.keyOfBlend(p.blendMode)
      ..opacity = (p.opacity * 255).round()
      ..fillOpacity = (p.fillOpacity * 255).round()
      ..clipping = p.clip
      ..hidden = !p.visible
      ..locked = p.locked
      ..blendInterior = p.blendInterior;

    if (l is AdjustmentLayer) {
      // One adjustment per Photoshop layer: the first one.
      final fx = p.effects.where((e) => e.enabled).firstOrNull;
      final blocks = fx == null
          ? const <(String, Uint8List)>[]
          : PsdAdjust.write(fx);
      if (blocks.isEmpty) return null;
      o.blocks.addAll(blocks);
      o.mask = await _mask(l);
      return o;
    }

    // Styles Photoshop has; the rest is baked into the pixels.
    final mapped = [
      for (final e in p.effects)
        if (PsdStyles.canWrite(e)) e,
    ];
    var baked = [
      for (final e in p.effects)
        if (!PsdStyles.canWrite(e)) e,
    ];
    // A sharp- or cut-cornered stroke has no Photoshop style: baked.
    final strokeOut = p.stroke == null || PsdStyles.canWriteStroke(p.stroke!);
    final styles = PsdStyles.write(
      mapped,
      strokeOut ? p.stroke : null,
      globalAngle: _doc.lightAngle,
      globalAltitude: _doc.lightAltitude,
    );

    if (l is GroupLayer) {
      if (l.passThrough) o.blendKey = 'pass';
      if (l.artboard case final a?) o.blocks.add(('artb', _artboard(a)));
      o
        ..children = await convert(l.children)
        ..open = l.expanded;
      if (styles != null) o.blocks.add(('lfx2', PsdBlocks.effects(styles)));
      o.mask = await _mask(l);
      return o;
    }

    // Type-specific data.
    switch (l) {
      case TextLayer t:
        // Photoshop shows the stored pixels until the text is edited, so
        // baked Pixora-only effects keep their look on open.
        final asText = t.curve == 0 && !baked.any((e) => e.type == 'warp');
        // Untouched since it was opened: Photoshop's own text block, so
        // nothing of it is lost (warps, vertical text, every style run).
        final raw = p.look?.rawFor(t, 'TySh');
        if (raw != null) {
          o.blocks.add(('TySh', raw));
        } else if (asText) {
          o.blocks.add(('TySh', _text(t)));
        } else {
          report.textAsPixels.add(p.name);
        }
      case SmartObjectLayer s:
        final warp = baked.where((e) => e.type == 'warp').firstOrNull;
        o.blocks.addAll(await _smart(s, warp));
        if (warp != null) {
          baked = [
            for (final e in baked)
              if (e != warp) e,
          ];
        }
      case PathLayer path:
        final blocks = _shape(path);
        if (blocks != null) o.blocks.addAll(blocks);
      default:
        break;
    }
    if (baked.isNotEmpty || !strokeOut) report.bakedEffects.add(p.name);
    if (styles != null) o.blocks.add(('lfx2', PsdBlocks.effects(styles)));

    // Pixels: the layer alone, without what the PSD stores separately.
    final plain = l.withProps(
      p.copyWith(
        visible: true,
        opacity: 1,
        fillOpacity: 1,
        blendMode: PixBlendMode.normal,
        clip: false,
        mask: const [],
        effects: baked,
        clearStroke: strokeOut,
      ),
    );
    final px = await renderer.rasterizeRgba([plain], clip: _docRect);
    if (px != null) {
      final (rgba, rect) = px;
      _trimInto(o, rgba, rect);
    }
    o.mask = await _mask(l);
    return o;
  }

  /// Stores [rgba] over [rect] in [o], cropped to what isn't transparent.
  static void _trimInto(PsdOutLayer o, Uint8List rgba, ui.Rect rect) {
    final w = rect.width.round(), h = rect.height.round();
    var minX = w, minY = h, maxX = -1, maxY = -1;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (rgba[(y * w + x) * 4 + 3] != 0) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX < 0) return;
    final cw = maxX - minX + 1, ch = maxY - minY + 1;
    final out = Uint8List(cw * ch * 4);
    for (var y = 0; y < ch; y++) {
      final src = ((y + minY) * w + minX) * 4;
      out.setRange(y * cw * 4, (y + 1) * cw * 4, rgba, src);
    }
    o
      ..left = rect.left.round() + minX
      ..top = rect.top.round() + minY
      ..width = cw
      ..height = ch
      ..rgba = out;
  }

  // -------------------------------------------------------------------
  // Masks

  /// The layer's mask drawn in document space: a white probe with the
  /// layer's transform and mask, rendered over black.
  Future<PsdOutMask?> _mask(Layer l) async {
    final p = l.props;
    if (!p.hasMaskLayer) return null;
    final t = p.transform;
    var mx = 0.0, my = 0.0;
    for (final c in [
      _docRect.topLeft,
      _docRect.topRight,
      _docRect.bottomLeft,
      _docRect.bottomRight,
    ]) {
      final q = t.toLocal(c);
      mx = math.max(mx, q.dx.abs());
      my = math.max(my, q.dy.abs());
    }
    final probe = ShapeLayer(
      LayerProps(
        name: 'mask',
        transform: t,
        mask: p.mask,
        maskDensity: p.maskDensity,
        maskFeather: p.maskFeather,
      ),
      shape: ShapeKind.rectangle,
      width: mx * 2 + 8,
      height: my * 2 + 8,
      fill: PixFill.color(const ui.Color(0xFFFFFFFF)),
    );
    final probeDoc = PixDocument(
      name: 'mask',
      width: _doc.width,
      height: _doc.height,
      background: PixFill.color(const ui.Color(0xFF000000)),
      layers: [probe],
    );
    final image = await renderer.renderImage(probeDoc);
    final data = (await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    ))!.buffer.asUint8List();
    image.dispose();
    final w = image.width, h = image.height;
    var minX = w, minY = h, maxX = -1, maxY = -1;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (data[(y * w + x) * 4] != 255) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX < 0) return null; // reveals everything
    final cw = maxX - minX + 1, ch = maxY - minY + 1;
    final grey = Uint8List(cw * ch);
    for (var y = 0; y < ch; y++) {
      for (var x = 0; x < cw; x++) {
        grey[y * cw + x] = data[((y + minY) * w + x + minX) * 4];
      }
    }
    return PsdOutMask(
      left: minX,
      top: minY,
      width: cw,
      height: ch,
      data: grey,
      disabled: !p.maskEnabled,
    );
  }

  // -------------------------------------------------------------------
  // Text

  static bool _rtl(String s) => RegExp(r'[֐-ࣿיִ-﷿ﹰ-﻿]').hasMatch(s);

  /// Photoshop's artboard block: rect and background.
  static Uint8List _artboard(Artboard a) {
    final r = a.rect;
    final c = a.color;
    final type = c == null
        ? 3
        : c.toARGB32() == 0xFFFFFFFF
        ? 1
        : c.toARGB32() == 0xFF000000
        ? 2
        : 4;
    return PsdBlocks.descriptor(
      PsdDescriptor('artboard', {
        'artboardRect': PsdItem.obj(
          PsdDescriptor('classFloatRect', {
            'Top ': PsdItem.doub(r.top),
            'Left': PsdItem.doub(r.left),
            'Btom': PsdItem.doub(r.bottom),
            'Rght': PsdItem.doub(r.right),
          }),
        ),
        'guideIndeces': PsdItem.list(const []),
        'artboardPresetName': PsdItem.text(''),
        'Clr ': PsdItem.obj(
          PsdMapping.colorDescriptor(c ?? const Color(0xFFFFFFFF)),
        ),
        'artboardBackgroundType': PsdItem.long(type),
      }),
    );
  }

  Uint8List _text(TextLayer t) {
    final text = t.displayText;
    final rtl = _rtl(text);
    final size = t.fontSize;
    ({String name, bool fauxBold, bool fauxItalic}) ps(String family) {
      final f = PsdMapping.psFont(family, t.fontWeight, t.italic);
      report.fonts.add(f.name);
      return f;
    }

    // Runs: split where a span starts or ends.
    final cuts = <int>{0, text.length};
    for (final s in t.spans) {
      cuts
        ..add(s.start.clamp(0, text.length))
        ..add(s.end.clamp(0, text.length));
    }
    final points = cuts.toList()..sort();
    final runs = <PsdTextRun>[];
    for (var i = 0; i + 1 < points.length; i++) {
      final a = points[i], b = points[i + 1];
      if (b <= a) continue;
      String family = t.fontFamily;
      var color = t.fill.primary;
      for (final s in t.spans) {
        if (s.start <= a && s.end >= b) {
          family = s.fontFamily ?? family;
          color = s.color ?? color;
        }
      }
      final font = ps(family);
      runs.add(
        PsdTextRun(
          length: b - a,
          font: font.name,
          fauxBold: font.fauxBold,
          fauxItalic: font.fauxItalic,
          size: size,
          color: color.toARGB32(),
          tracking: t.letterSpacing / size * 1000,
          leading: t.lineHeight * size,
          underline: t.underline,
          strike: t.strike,
        ),
      );
    }
    if (runs.isEmpty) {
      final font = ps(t.fontFamily);
      runs.add(
        PsdTextRun(
          length: 1,
          font: font.name,
          fauxBold: font.fauxBold,
          fauxItalic: font.fauxItalic,
          size: size,
          color: t.fill.primary.toARGB32(),
        ),
      );
    }
    final j = switch (t.align) {
      PixTextAlign.start => rtl ? 1 : 0,
      PixTextAlign.end => rtl ? 0 : 1,
      PixTextAlign.center => 2,
      PixTextAlign.justify => rtl ? 4 : 3,
      PixTextAlign.justifyEnd => rtl ? 3 : 4,
      PixTextAlign.justifyCenter => 5,
      PixTextAlign.justifyAll => 6,
    };
    // The text block Pixora lays out, centred on the layer origin.
    final fill = TextLayoutCache.instance.fill(t);
    final fw = fill.width, fh = fill.height;
    final lines = fill.computeLineMetrics();
    final List<double>? boxBounds;
    var anchor = ui.Offset.zero;
    if (t.boxWidth != null) {
      // Paragraph text: same width; extra room below so other font
      // metrics don't push the last line out of the box.
      final bw = t.boxWidth!;
      boxBounds = [-bw / 2, -fh / 2, bw / 2, fh / 2 + size * 2];
    } else {
      // Point text grows from the first baseline at its alignment edge.
      boxBounds = null;
      final right = j == 1 || j == 4;
      final x = j == 2 || j == 5 ? 0.0 : (right ? fw / 2 : -fw / 2);
      final base = lines.isEmpty ? size * 0.8 : lines.first.baseline;
      anchor = ui.Offset(x, -fh / 2 + base);
    }
    final engine = PsdBlocks.engineData(
      text: text,
      runs: runs,
      justification: j,
      boxBounds: boxBounds,
      rtl: rtl,
    );
    final tr = t.props.transform;
    final c = math.cos(tr.rotation), s = math.sin(tr.rotation);
    final origin = tr.toDocument(anchor);
    // The text block relative to the origin (Photoshop's `bounds`).
    final l = -fw / 2 - anchor.dx, tp = -fh / 2 - anchor.dy;
    PsdDescriptor rect(double l, double t, double r, double b) =>
        PsdDescriptor('bounds', {
          'Left': PsdItem.unit('#Pnt', l),
          'Top ': PsdItem.unit('#Pnt', t),
          'Rght': PsdItem.unit('#Pnt', r),
          'Btom': PsdItem.unit('#Pnt', b),
        });
    final desc = PsdDescriptor('TxLr', {
      'Txt ': PsdItem.text(text.replaceAll('\n', '\r')),
      'textGridding': PsdItem.enumv('textGridding', 'None'),
      'Ornt': PsdItem.enumv('Ornt', 'Hrzn'),
      'AntA': PsdItem.enumv('Annt', 'antiAliasSharp'),
      'bounds': PsdItem.obj(rect(l, tp, l + fw, tp + fh)),
      'boundingBox': PsdItem.obj(rect(l, tp, l + fw, tp + fh)),
      'TextIndex': PsdItem.long(0),
      'EngineData': PsdItem.raw(engine),
    });
    return PsdBlocks.text(
      transform: [
        c * tr.scaleX,
        s * tr.scaleX,
        -s * tr.scaleY,
        c * tr.scaleY,
        origin.dx,
        origin.dy,
      ],
      textDescriptor: desc,
      bounds: [l, tp, l + fw, tp + fh],
    );
  }

  // -------------------------------------------------------------------
  // Smart objects

  Future<List<(String, Uint8List)>> _smart(
    SmartObjectLayer s,
    LayerEffect? warpEffect,
  ) async {
    final id = await _linkedFile(s);
    final w = s.content.width, h = s.content.height;
    final t = s.props.transform;
    ui.Offset at(double u, double v) =>
        t.toDocument(ui.Offset(-w / 2 + u * w, -h / 2 + v * h));
    var quad = [at(0, 0), at(1, 0), at(1, 1), at(0, 1)];
    PsdDescriptor? warp;
    if (warpEffect != null) {
      final g = WarpGeometry.of(warpEffect);
      quad = [for (final c in g.corners) at(c.dx, c.dy)];
      if (g.hasMesh) {
        warp = PsdBlocks.warpCustom(
          [0, 0, w, h],
          [for (final m in g.mesh) (m.dx * w, m.dy * h)],
        );
      }
    }
    final corners = [
      for (final q in quad) ...[q.dx, q.dy],
    ];
    return [
      (
        'PlLd',
        PsdBlocks.placedLegacy(id: id, corners: corners, width: w, height: h),
      ),
      (
        'SoLd',
        PsdBlocks.placed(
          id: id,
          placedId: _uuid(),
          corners: corners,
          width: w,
          height: h,
          dpi: s.content.dpi,
          warp: warp,
        ),
      ),
    ];
  }

  Future<String> _linkedFile(SmartObjectLayer s) async {
    final known = _linked[s.contentId];
    if (known != null) return known;
    final id = _uuid();
    _linked[s.contentId] = id;
    final src = s.sourceAssetId == null
        ? _plainImage(s.content)
        : renderer.assets.bytesOf(s.sourceAssetId!);
    Uint8List data;
    String type;
    var name = s.sourceName ?? s.content.name;
    if (src != null && src.length > 8) {
      data = src;
      type = _fileType(src);
    } else {
      // The contents as their own layered document.
      final out = await _build(s.content);
      final psb = out.width > 30000 || out.height > 30000;
      data = await compute(_encode, (out, psb));
      type = psb ? '8BPB' : '8BPS';
      final dot = name.lastIndexOf('.');
      if (dot > 0) name = name.substring(0, dot);
      name = '$name.${psb ? 'psb' : 'psd'}';
    }
    _out.linkedFiles.add(
      PsdOutLinkedFile(id: id, name: name, fileType: type, data: data),
    );
    return id;
  }

  /// The image file of contents that are just that image, untouched
  /// (a placed PNG or JPEG), so it is embedded as itself.
  Uint8List? _plainImage(PixDocument c) {
    if (c.layers.length != 1 || c.background != null) return null;
    final l = c.layers.single;
    if (l is! RasterLayer || l.crop != null) return null;
    final p = l.props, t = p.transform;
    final plain =
        p.visible &&
        p.opacity == 1 &&
        p.fillOpacity == 1 &&
        p.blendMode == PixBlendMode.normal &&
        p.effects.isEmpty &&
        p.stroke == null &&
        !p.hasMaskLayer &&
        t.rotation == 0 &&
        t.scaleX == 1 &&
        t.scaleY == 1 &&
        (t.x - c.width / 2).abs() < 1e-6 &&
        (t.y - c.height / 2).abs() < 1e-6 &&
        l.width == c.width &&
        l.height == c.height;
    if (!plain) return null;
    final bytes = renderer.assets.bytesOf(l.assetId);
    if (bytes == null || bytes.length < 8) return null;
    final type = _fileType(bytes);
    return type == 'png ' || type == 'JPEG' ? bytes : null;
  }

  static String _fileType(Uint8List d) {
    if (d[0] == 0x89 && d[1] == 0x50) return 'png ';
    if (d[0] == 0xFF && d[1] == 0xD8) return 'JPEG';
    if (d[0] == 0x47 && d[1] == 0x49) return 'GIFf';
    if (d[0] == 0x38 && d[1] == 0x42 && d[2] == 0x50 && d[3] == 0x53) {
      return d[5] == 2 ? '8BPB' : '8BPS';
    }
    return '    ';
  }

  // -------------------------------------------------------------------
  // Shapes

  /// A path with a plain fill and stroke as a Photoshop shape layer
  /// (`SoCo` + `vmsk` + `vstk`); null when it needs pixels.
  List<(String, Uint8List)>? _shape(PathLayer l) {
    final t = l.props.transform;
    final fill = l.fill;
    if (t.hasTilt ||
        (fill != null && fill.kind != FillKind.solid) ||
        l.startHead != ArrowHead.none ||
        l.endHead != ArrowHead.none ||
        l.profile != WidthProfile.uniform ||
        l.dash != DashStyle.solid ||
        l.contours.isEmpty) {
      return null;
    }
    // Contour orientation decides holes in Pixora (non-zero); Photoshop
    // combines shapes whatever their direction.
    double area(PathContour c) {
      var a = 0.0;
      final n = c.nodes;
      for (var i = 0; i < n.length; i++) {
        final p = n[i].point, q = n[(i + 1) % n.length].point;
        a += p.dx * q.dy - q.dx * p.dy;
      }
      return a;
    }

    final closed = [
      for (final c in l.contours)
        if (c.closed) c,
    ];
    if (!l.evenOdd && closed.map((c) => area(c) > 0).toSet().length > 1) {
      return null;
    }
    final subpaths =
        <
          (
            bool,
            int,
            List<((double, double), (double, double), (double, double))>,
          )
        >[];
    var first = true;
    for (final c in l.contours) {
      if (c.nodes.isEmpty) continue;
      (double, double) d(ui.Offset local) {
        final q = t.toDocument(local);
        return (q.dx, q.dy);
      }

      subpaths.add((
        c.closed,
        first ? 1 : (l.evenOdd ? 0 : 1),
        [
          for (final n in c.nodes)
            (d(n.inHandle ?? n.point), d(n.point), d(n.outHandle ?? n.point)),
        ],
      ));
      first = false;
    }
    final scale = math.sqrt((t.scaleX * t.scaleY).abs());
    final blocks = <(String, Uint8List)>[
      (
        'SoCo',
        PsdBlocks.descriptor(
          PsdDescriptor('null', {
            'Clr ': PsdItem.obj(
              PsdMapping.colorDescriptor(
                fill?.primary ?? const ui.Color(0xFF000000),
              ),
            ),
          }),
        ),
      ),
      (
        'vmsk',
        PsdBlocks.vectorMask(
          subpaths,
          width: _doc.width.round(),
          height: _doc.height.round(),
        ),
      ),
      (
        'vstk',
        PsdBlocks.descriptor(
          PsdDescriptor('strokeStyle', {
            'strokeStyleVersion': PsdItem.long(2),
            'strokeEnabled': PsdItem.boolean(l.strokeWidth > 0),
            'fillEnabled': PsdItem.boolean(fill != null),
            'strokeStyleLineWidth': PsdItem.unit('#Pxl', l.strokeWidth * scale),
            'strokeStyleLineDashOffset': PsdItem.unit('#Pnt', 0),
            'strokeStyleMiterLimit': PsdItem.doub(l.miterLimit),
            'strokeStyleLineCapType': PsdItem.enumv(
              'strokeStyleLineCapType',
              switch (l.cap) {
                ui.StrokeCap.round => 'strokeStyleRoundCap',
                ui.StrokeCap.square => 'strokeStyleSquareCap',
                _ => 'strokeStyleButtCap',
              },
            ),
            'strokeStyleLineJoinType': PsdItem.enumv(
              'strokeStyleLineJoinType',
              switch (l.join) {
                ui.StrokeJoin.round => 'strokeStyleRoundJoin',
                ui.StrokeJoin.bevel => 'strokeStyleBevelJoin',
                _ => 'strokeStyleMiterJoin',
              },
            ),
            'strokeStyleLineAlignment': PsdItem.enumv(
              'strokeStyleLineAlignment',
              switch (l.align) {
                StrokeAlign.inside => 'strokeStyleAlignInside',
                StrokeAlign.outside => 'strokeStyleAlignOutside',
                StrokeAlign.center => 'strokeStyleAlignCenter',
              },
            ),
            'strokeStyleScaleLock': PsdItem.boolean(false),
            'strokeStyleStrokeAdjust': PsdItem.boolean(false),
            'strokeStyleLineDashSet': PsdItem.list(const []),
            'strokeStyleBlendMode': PsdItem.enumv('BlnM', 'Nrml'),
            'strokeStyleOpacity': PsdItem.unit('#Prc', l.strokeColor.a * 100),
            'strokeStyleContent': PsdItem.obj(
              PsdDescriptor('solidColorLayer', {
                'Clr ': PsdItem.obj(
                  PsdMapping.colorDescriptor(
                    l.strokeColor.withValues(alpha: 1),
                  ),
                ),
              }),
            ),
            'strokeStyleResolution': PsdItem.doub(_doc.dpi),
          }),
        ),
      ),
    ];
    return blocks;
  }
}

/// Encodes off the UI thread (on the web, where there are no isolates, in
/// place).
Uint8List _encode((PsdOutDocument, bool?) job) =>
    encodePsd(job.$1, psb: job.$2);
