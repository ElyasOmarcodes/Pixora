import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:image/image.dart' as img;

import '../../core/fonts/font_names.dart';
import '../../core/psd/psd_bytes.dart';
import '../../core/psd/psd_descriptor.dart';
import '../../core/psd/psd_model.dart';
import '../../core/psd/psd_reader.dart';
import '../../core/utils/ids.dart';
import '../model/blend.dart';
import '../model/artboard_ops.dart';
import '../model/document.dart';
import '../model/effect.dart';
import '../model/fill.dart';
import '../model/guides.dart';
import '../model/layer.dart';
import '../model/layer_look.dart';
import '../model/layer_transform.dart';
import '../model/mask.dart';
import '../model/patterns.dart';
import '../model/text_span_style.dart';
import '../model/warp.dart';
import 'psd_adjust.dart';
import 'psd_effects.dart';
import 'psd_mapping.dart';
import 'psd_vector.dart';

/// What happens to text layers.
enum PsdTextMode {
  /// Editable Pixora text (looks may shift when fonts differ).
  editable,

  /// Photoshop's rendered pixels (exact look, not editable).
  image,
}

class PsdImportOptions {
  const PsdImportOptions({
    this.name,
    this.textMode = PsdTextMode.editable,
    this.smartObjects = true,
    this.preserveLook = true,
    this.availableFonts,
    this.fontNames,
    this.cmyk,
    this.maxDepth = 3,
  });

  /// Document name (default: "PSD").
  final String? name;
  final PsdTextMode textMode;

  /// Embedded smart objects become editable Smart Object layers; off =
  /// their rendered pixels.
  final bool smartObjects;

  /// Items Pixora can't reproduce (text on a warp, smart filters, preset
  /// warps) keep Photoshop's rendered pixels instead of becoming editable
  /// but different-looking layers.
  final bool preserveLook;

  /// Font families the app can draw; used to report missing fonts and to
  /// match PostScript names. Null = don't check.
  final Set<String>? availableFonts;

  /// Every installed font by name key ([FontRegistry.snapshot]): PostScript,
  /// full, family and old file names → (family to use, weight or 0 to keep
  /// the text's, italic). Matched before [availableFonts].
  final Map<String, (String, int, bool)>? fontNames;

  /// CMYK → RGB (the app's print profile); naive when null.
  final CmykToRgb? cmyk;

  /// How deep nested PSB smart objects are imported as layers.
  final int maxDepth;
}

/// Kinds of things the import couldn't carry over exactly.
enum PsdNoteKind {
  adjustmentSkipped,
  fontMissing,
  textAsImage,
  textApprox,
  textWarp,
  textVertical,
  smartAsImage,
  smartMissing,
  smartFilters,
  smartWarp,
  styleUnsupported,
  passThrough,
  vectorApprox,
  fillApprox,
  colorConverted,
  depthReduced,
  maskApprox,

  /// Editable, showing Photoshop's pixels until edited.
  lookKept,
}

class PsdImportNote {
  const PsdImportNote(this.kind, this.layer, [this.detail = '']);
  final PsdNoteKind kind;
  final String layer;
  final String detail;

  @override
  String toString() => '$kind[$layer]${detail.isEmpty ? '' : ' $detail'}';
}

class PsdImportReport {
  PsdImportReport({
    required this.width,
    required this.height,
    required this.depth,
    required this.colorMode,
    required this.isPsb,
  });

  final int width, height, depth, colorMode;
  final bool isPsb;
  int layers = 0, texts = 0, smartObjects = 0, shapes = 0, groups = 0;
  final List<PsdImportNote> notes = [];

  /// PostScript name → family the text uses (missing ones only).
  final Map<String, String> missingFonts = {};

  /// Everything else the reader noted.
  final List<String> warnings = [];

  void note(PsdNoteKind kind, String layer, [String detail = '']) {
    // One note per (kind, layer, detail).
    for (final n in notes) {
      if (n.kind == kind && n.layer == layer && n.detail == detail) return;
    }
    notes.add(PsdImportNote(kind, layer, detail));
  }
}

class PsdImportResult {
  PsdImportResult(this.document, this.assets, this.report);
  final PixDocument document;
  final Map<String, Uint8List> assets;
  final PsdImportReport report;
}

/// Turns a PSD/PSB file into a Pixora document. Pure Dart: safe to run in
/// a background isolate (`compute(importPsdInIsolate, …)`).
PsdImportResult importPsd(
  Uint8List bytes, [
  PsdImportOptions options = const PsdImportOptions(),
]) {
  final psd = readPsd(bytes, PsdReadOptions(cmyk: options.cmyk));
  final report = PsdImportReport(
    width: psd.width,
    height: psd.height,
    depth: psd.depth,
    colorMode: psd.colorMode,
    isPsb: psd.isPsb,
  )..warnings.addAll(psd.warnings);
  final assets = <String, Uint8List>{};
  final doc = _PsdImporter(
    options,
    report,
    assets,
  ).document(psd, options.name ?? 'PSD', 0);
  return PsdImportResult(doc, assets, report);
}

/// [compute] entry point: `(bytes, options)`.
PsdImportResult importPsdInIsolate((Uint8List, PsdImportOptions) a) =>
    importPsd(a.$1, a.$2);

class _PsdImporter {
  _PsdImporter(this.o, this.report, this.assets);

  final PsdImportOptions o;
  final PsdImportReport report;
  final Map<String, Uint8List> assets;

  /// Smart-object contents shared by linked instances, per PSD file.
  final Map<String, (String, PixDocument, String?)> _contents = {};

  PsdFile? _current;
  PsdFile get _psd => _current!;
  int _depth = 0;

  PixDocument document(PsdFile psd, String name, int depth) {
    final outerPsd = _current;
    final outerDepth = _depth;
    _current = psd;
    _depth = depth;
    try {
      if (depth == 0) {
        if (psd.colorMode != PsdColorMode.rgb) {
          report.note(
            PsdNoteKind.colorConverted,
            '',
            PsdColorMode.name(psd.colorMode),
          );
        }
        if (psd.depth > 8) {
          report.note(PsdNoteKind.depthReduced, '', '${psd.depth}');
        }
      }
      var layers = _layers(psd.layers.reversed.toList());
      if (layers.isEmpty && psd.composite != null) {
        layers = [
          _raster('Background', psd.composite!, 0, 0, psd.width, psd.height),
        ];
      }
      final boards = depth == 0 && layers.any(Artboards.isBoard);
      final doc = PixDocument(
        name: name,
        width: psd.width.toDouble(),
        height: psd.height.toDouble(),
        dpi: psd.dpi.roundToDouble().clamp(1, 10000),
        layers: layers,
        lightAngle: psd.globalAngle,
        lightAltitude: psd.globalAltitude,
        guides: CanvasGuides(
          vertical: [
            for (final (v, p) in psd.guides)
              if (v) p,
          ],
          horizontal: [
            for (final (v, p) in psd.guides)
              if (!v) p,
          ],
        ),
        print: depth == 0 && psd.colorMode == PsdColorMode.cmyk
            ? 'coated'
            : null,
      );
      return boards ? Artboards.fit(doc) : doc;
    } finally {
      _current = outerPsd;
      _depth = outerDepth;
    }
  }

  /// [list] bottom → top.
  List<Layer> _layers(List<PsdLayer> list) {
    final out = <Layer>[];
    for (final l in list) {
      try {
        final layer = _layer(l);
        if (layer != null) out.add(layer);
      } on Object catch (e) {
        report.warnings.add('${l.name}: $e');
      }
    }
    return out;
  }

  /// Photoshop's artboard (`artb` / `artd` / `abdd` block): its rect in
  /// document space and background.
  Artboard? _artboard(PsdLayer l) {
    if (_depth > 0) return null;
    final raw = l.info['artb'] ?? l.info['artd'] ?? l.info['abdd'];
    if (raw == null) return null;
    try {
      final d = readVersionedDescriptor(PsdReader(raw));
      final r = d.obj('artboardRect');
      if (r == null) return null;
      final left = r.number('Left') ?? 0, top = r.number('Top ') ?? 0;
      final right = r.number('Rght') ?? 0, bottom = r.number('Btom') ?? 0;
      if (right <= left || bottom <= top) return null;
      final type = d.integer('artboardBackgroundType') ?? 1;
      final color = switch (type) {
        2 => const Color(0xFF000000),
        3 => null,
        4 => PsdMapping.color(d.obj('Clr ')) ?? const Color(0xFFFFFFFF),
        _ => const Color(0xFFFFFFFF),
      };
      return Artboard(
        rect: Rect.fromLTRB(left, top, right, bottom),
        color: color,
      );
    } on Object catch (e) {
      report.warnings.add('${l.name}: artboard $e');
      return null;
    }
  }

  Layer? _layer(PsdLayer l) {
    report.layers++;
    switch (l.kind) {
      case PsdLayerKind.group:
        report.groups++;
        final children = _layers(l.children.reversed.toList());
        final pass = (l.sectionBlendKey ?? l.blendKey) == 'pass';
        // Pass Through is drawn as Photoshop does, except in a faded or
        // masked group (there the group is composited on its own).
        if (pass &&
            _hasBlend(l.children) &&
            (l.opacity < 255 || l.mask != null || l.vectorMask != null)) {
          report.note(PsdNoteKind.passThrough, l.name);
        }
        final board = _artboard(l);
        final g = GroupLayer(
          _props(l, const LayerTransform()),
          children: children,
          expanded: l.section == PsdSection.openFolder,
          // An artboard is a picture of its own here (clipped to it).
          passThrough: pass && board == null,
          artboard: board,
        );
        return _withMask(g, l, _groupBounds(l));
      case PsdLayerKind.adjustment:
        final fx = PsdAdjust.read(l.adjustmentKey ?? '', l.info);
        if (fx == null) {
          report.note(
            PsdNoteKind.adjustmentSkipped,
            l.name,
            l.adjustmentKey ?? '',
          );
          return null;
        }
        final a = AdjustmentLayer(
          _props(l, const LayerTransform()).copyWith(effects: [fx]),
        );
        return _withMask(
          a,
          l,
          Rect.fromLTWH(0, 0, _psd.width.toDouble(), _psd.height.toDouble()),
        );
      case PsdLayerKind.text:
        report.texts++;
        return _text(l);
      case PsdLayerKind.smartObject:
        report.smartObjects++;
        return _smart(l);
      case PsdLayerKind.shape:
        report.shapes++;
        return _shape(l);
      case PsdLayerKind.fill:
        return _fillLayer(l);
      case PsdLayerKind.pixel:
        return _pixels(l);
    }
  }

  bool _hasBlend(List<PsdLayer> list) => list.any(
    (c) =>
        PsdMapping.blendOfKey(c.effectiveBlendKey) != PixBlendMode.normal ||
        _hasBlend(c.children),
  );

  Rect _groupBounds(PsdLayer g) {
    Rect? r;
    void walk(List<PsdLayer> list) {
      for (final c in list) {
        if (c.isGroup) {
          walk(c.children);
        } else if (c.width > 0 && c.height > 0) {
          final b = Rect.fromLTRB(
            c.left.toDouble(),
            c.top.toDouble(),
            c.right.toDouble(),
            c.bottom.toDouble(),
          );
          r = r == null ? b : r!.expandToInclude(b);
        }
      }
    }

    walk(g.children);
    return r ?? Rect.zero;
  }

  Rect _rect(PsdLayer l) => Rect.fromLTRB(
    l.left.toDouble(),
    l.top.toDouble(),
    l.right.toDouble(),
    l.bottom.toDouble(),
  );

  // -------------------------------------------------------------------
  // Shared properties

  LayerProps _props(PsdLayer l, LayerTransform t) {
    final styles = l.effects == null
        ? null
        : PsdStyles.read(
            l.effects!,
            globalAngle: _psd.globalAngle,
            globalAltitude: _psd.globalAltitude,
            cmyk: o.cmyk,
            pattern: (d) => _pattern(d, l, Offset(l.left + 0.0, l.top + 0.0)),
          );
    for (final u in styles?.unsupported ?? const <String>[]) {
      report.note(PsdNoteKind.styleUnsupported, l.name, u);
    }
    return LayerProps(
      name: l.name.isEmpty ? 'Layer' : l.name,
      visible: !l.hidden,
      locked: (l.locks & 0x80000000) != 0,
      opacity: l.opacity / 255,
      fillOpacity: l.fillOpacity / 255,
      blendMode: PsdMapping.blendOfKey(l.effectiveBlendKey),
      transform: t,
      clip: l.clipping,
      blendInterior: l.blendInterior,
      effects: styles?.effects ?? const [],
      stroke: styles?.stroke,
    );
  }

  String _png(Uint8List rgba, int w, int h) {
    final image = img.Image.fromBytes(
      width: w,
      height: h,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      numChannels: 4,
    );
    final id = newId('as');
    assets[id] = img.encodePng(image, level: 4);
    return id;
  }

  RasterLayer _raster(
    String name,
    Uint8List rgba,
    int left,
    int top,
    int w,
    int h, [
    LayerProps? props,
  ]) {
    final t = LayerTransform(x: left + w / 2, y: top + h / 2);
    return RasterLayer(
      props?.copyWith(transform: t) ?? LayerProps(name: name, transform: t),
      assetId: _png(rgba, w, h),
      width: w.toDouble(),
      height: h.toDouble(),
    );
  }

  Layer? _pixels(PsdLayer l) {
    final rgba = l.rgba;
    if (rgba == null || l.width == 0 || l.height == 0) {
      // An empty layer: keep it (users may paint on it later) only when
      // it's a placeholder with a name worth keeping — skip otherwise.
      return null;
    }
    final layer = _raster(
      l.name,
      rgba,
      l.left,
      l.top,
      l.width,
      l.height,
      _props(l, const LayerTransform()),
    );
    return _withMask(layer, l, _rect(l));
  }

  // -------------------------------------------------------------------
  // Masks

  /// Adds [l]'s raster and vector masks to [layer] as one bitmap mask over
  /// [area] (document pixels; nothing of the layer shows outside it).
  T _withMask<T extends Layer>(
    T layer,
    PsdLayer l,
    Rect area, {
    bool vector = true,
  }) {
    final m = l.mask;
    final vm = vector ? l.vectorMask : null;
    final hasRaster = m != null && (m.data != null || m.defaultColor == 0);
    final hasVector = vm != null && vm.paths.isNotEmpty;
    if (!hasRaster && !hasVector) return layer;
    final rasterOn = hasRaster && !m.disabled;
    final vectorOn = hasVector && !vm.disabled;
    // A disabled mask is kept (so it can be switched back on) only when
    // it's the only one.
    final useRaster = hasRaster && (rasterOn || !vectorOn);
    final useVector = hasVector && (vectorOn || !rasterOn);

    var bounds = area;
    bounds = bounds.intersect(
      Rect.fromLTWH(
        0,
        0,
        _psd.width.toDouble(),
        _psd.height.toDouble(),
      ).inflate(math.max(_psd.width, _psd.height).toDouble()),
    );
    final left = bounds.left.floor(), top = bounds.top.floor();
    final w = math.max(1, bounds.right.ceil() - left);
    final h = math.max(1, bounds.bottom.ceil() - top);
    if (w * h > 64 * 1024 * 1024) return layer;
    final cov = Uint8List(w * h)..fillRange(0, w * h, 255);
    if (useRaster) {
      final data = m.data;
      for (var y = 0; y < h; y++) {
        final my = top + y - m.top;
        for (var x = 0; x < w; x++) {
          final mx = left + x - m.left;
          final inside =
              data != null &&
              mx >= 0 &&
              my >= 0 &&
              mx < m.width &&
              my < m.height;
          cov[y * w + x] = inside ? data[my * m.width + mx] : m.defaultColor;
        }
      }
    }
    if (useVector) {
      final v = PsdVector.rasterize(vm, left, top, w, h);
      for (var i = 0; i < cov.length; i++) {
        cov[i] = cov[i] * v[i] ~/ 255;
      }
    }
    // Hide-stroke alpha = how much is hidden.
    final rgba = Uint8List(w * h * 4);
    var any = false;
    for (var i = 0; i < cov.length; i++) {
      final hide = 255 - cov[i];
      if (hide != 0) any = true;
      rgba[i * 4 + 3] = hide;
    }
    final props = layer.props;
    if (!any) return layer;

    final t = props.transform;
    final identity =
        t.rotation == 0 && t.scaleX == 1 && t.scaleY == 1 && !t.hasTilt;
    String assetId;
    Offset p0, p1;
    if (identity || layer is GroupLayer) {
      assetId = _png(rgba, w, h);
      p0 = Offset(left - t.x, top - t.y);
      p1 = p0 + Offset(w.toDouble(), h.toDouble());
      if (layer is GroupLayer) {
        p0 = Offset(left.toDouble(), top.toDouble());
        p1 = p0 + Offset(w.toDouble(), h.toDouble());
      }
    } else {
      // Resample into the layer's local (unrotated, unscaled) space.
      final corners = [
        t.toLocal(Offset(left.toDouble(), top.toDouble())),
        t.toLocal(Offset((left + w).toDouble(), top.toDouble())),
        t.toLocal(Offset((left + w).toDouble(), (top + h).toDouble())),
        t.toLocal(Offset(left.toDouble(), (top + h).toDouble())),
      ];
      var r = Rect.fromPoints(corners[0], corners[2]);
      for (final c in corners) {
        r = r.expandToInclude(Rect.fromCenter(center: c, width: 0, height: 0));
      }
      final lw = math.max(1, math.min(4096, r.width.ceil()));
      final lh = math.max(1, math.min(4096, r.height.ceil()));
      final out = Uint8List(lw * lh * 4);
      final sx = r.width / lw, sy = r.height / lh;
      for (var y = 0; y < lh; y++) {
        for (var x = 0; x < lw; x++) {
          final d = t.toDocument(
            Offset(r.left + (x + 0.5) * sx, r.top + (y + 0.5) * sy),
          );
          final dx = (d.dx - left).floor(), dy = (d.dy - top).floor();
          final hide = dx < 0 || dy < 0 || dx >= w || dy >= h
              ? 255
              : rgba[(dy * w + dx) * 4 + 3];
          out[(y * lw + x) * 4 + 3] = hide;
        }
      }
      assetId = _png(out, lw, lh);
      p0 = r.topLeft;
      p1 = r.bottomRight;
      report.note(PsdNoteKind.maskApprox, l.name);
    }
    final stroke = MaskStroke(
      mode: MaskMode.hide,
      points: [p0, p1],
      shape: MaskShape.image,
      assetId: assetId,
    );
    final newProps = props.copyWith(
      mask: [stroke],
      maskEnabled: rasterOn || vectorOn,
      maskDensity: useRaster ? (m.density ?? 1).clamp(0.0, 1.0) : 1,
      maskFeather: useRaster ? (m.feather ?? 0).clamp(0.0, 1000.0) : 0,
    );
    return layer.withProps(newProps) as T;
  }

  // -------------------------------------------------------------------
  // Text

  Layer? _text(PsdLayer l) {
    final t = l.text!;
    final hasPixels = l.rgba != null && l.width > 0 && l.height > 0;
    final asImage = o.textMode == PsdTextMode.image;
    // What the app draws differently keeps Photoshop's pixels as the
    // text's look — still editable text, drawn by the app once edited.
    var keepLook = false;
    if (!asImage && t.warpStyle != 'warpNone') {
      report.note(PsdNoteKind.textWarp, l.name);
      keepLook = true;
    }
    if (!asImage && t.orientation == 2) {
      report.note(PsdNoteKind.textVertical, l.name);
      keepLook = true;
    }
    _fontMissing = false;
    if (asImage) {
      if (!hasPixels) return null;
      report.note(PsdNoteKind.textAsImage, l.name);
      return _pixels(l);
    }

    final m = t.transform;
    final xx = m.isNotEmpty ? m[0] : 1.0, xy = m.length > 1 ? m[1] : 0.0;
    final yx = m.length > 2 ? m[2] : 0.0, yy = m.length > 3 ? m[3] : 1.0;
    final tx = m.length > 4 ? m[4] : 0.0, ty = m.length > 5 ? m[5] : 0.0;
    final sx = math.sqrt(xx * xx + xy * xy);
    final sy = math.sqrt(yx * yx + yy * yy);
    final rotation = math.atan2(xy, xx);
    final flip = xx * yy - xy * yx < 0;

    // The dominant (longest) style run sets the layer's style.
    final runs = t.styles.isEmpty ? [PsdStyleRun(t.text.length)] : t.styles;
    var main = runs.first;
    for (final r in runs) {
      if (r.length > main.length) main = r;
    }
    final ps = main.font ?? (t.fonts.isNotEmpty ? t.fonts.first : 'Vazirmatn');
    final font = _font(ps, l.name);
    final size = (main.size ?? 12) * (sy == 0 ? 1 : sy);
    final color = main.color == null
        ? const Color(0xFF000000)
        : Color(main.color!);
    final weight = main.fauxBold ? math.max(700, font.weight) : font.weight;

    // Other runs → coloured / font spans.
    final spans = <TextSpanStyle>[];
    var pos = 0;
    final sizes = <double>{};
    for (final r in runs) {
      final start = pos, end = math.min(t.text.length, pos + r.length);
      pos += r.length;
      if (end <= start) continue;
      if (r.size != null) sizes.add(r.size!);
      final f = r.font == null || r.font == ps ? null : _font(r.font!, l.name);
      final c = r.color == null || r.color == main.color
          ? null
          : Color(r.color!);
      if (f == null && c == null) continue;
      spans.add(
        TextSpanStyle(start: start, end: end, fontFamily: f?.family, color: c),
      );
    }
    if (sizes.length > 1) {
      report.note(PsdNoteKind.textApprox, l.name, 'sizes');
      keepLook = true;
    }
    // A font that isn't installed: Photoshop's letters until it is.
    if (_fontMissing) keepLook = true;

    final rtl = RegExp(r'[֐-ࣿיִ-﷿ﹰ-﻿]').hasMatch(t.text);
    final j = t.paragraphs.isEmpty ? 0 : t.paragraphs.first.justification;
    final align = switch (j) {
      1 => rtl ? PixTextAlign.start : PixTextAlign.end,
      2 => PixTextAlign.center,
      3 => rtl ? PixTextAlign.justifyEnd : PixTextAlign.justify,
      4 => rtl ? PixTextAlign.justify : PixTextAlign.justifyEnd,
      5 => PixTextAlign.justifyCenter,
      6 => PixTextAlign.justifyAll,
      _ => rtl ? PixTextAlign.end : PixTextAlign.start,
    };

    // Position: the centre of what Photoshop drew; a text box gives the
    // horizontal centre and the wrapping width.
    double? boxWidth;
    var cx = (l.left + l.right) / 2, cy = (l.top + l.bottom) / 2;
    final box = t.box;
    if (box != null && box.length == 4) {
      boxWidth = (box[2] - box[0]) * (sy == 0 ? 1 : sy);
      final bx = (box[0] + box[2]) / 2, by = (box[1] + box[3]) / 2;
      final dx = xx * bx + yx * by + tx, dy = xy * bx + yy * by + ty;
      if (rotation.abs() < 1e-3 && hasPixels) {
        cx = dx;
      } else {
        cx = dx;
        cy = dy;
      }
    } else if (!hasPixels) {
      cx = tx;
      cy = ty;
    }
    // Photoshop's text frame (line boxes, not ink): its centre is where
    // the layout is centred, whatever the glyphs reach.
    final frame = t.textDescriptor.obj('bounds');
    final fl = frame?.number('Left'), ft = frame?.number('Top ');
    final fr = frame?.number('Rght'), fb = frame?.number('Btom');
    // (A paragraph's frame is usually its whole box, which says nothing
    // about where the lines end; only a tighter one is used.)
    if (fl != null &&
        ft != null &&
        fr != null &&
        fb != null &&
        fb > ft &&
        (box == null || fb - ft < box[3] - box[1] - 0.5)) {
      final bx = box != null ? (box[0] + box[2]) / 2 : (fl + fr) / 2;
      final by = (ft + fb) / 2;
      cx = xx * bx + yx * by + tx;
      cy = xy * bx + yy * by + ty;
    }
    final leading = main.autoLeading || main.leading == null
        ? 1.2
        : (main.leading! / (main.size ?? 12)).clamp(0.5, 5.0);

    final layer = TextLayer(
      _props(
        l,
        LayerTransform(
          x: cx,
          y: cy,
          rotation: rotation,
          scaleX: (sy == 0 ? 1 : sx / sy) * (flip ? -1 : 1),
        ),
      ),
      text: t.text,
      fontFamily: font.family,
      fontSize: size.clamp(1, 5000).toDouble(),
      fontWeight: weight,
      italic: font.italic || main.fauxItalic,
      fill: PixFill.color(color),
      align: align,
      letterSpacing: main.tracking / 1000 * size,
      lineHeight: leading.toDouble(),
      underline: main.underline,
      strike: main.strike,
      boxWidth: boxWidth,
      spans: spans,
    );
    final out = _withMask(layer, l, _rect(l).inflate(size));
    return keepLook && hasPixels ? _withLook(out, l) : out;
  }

  /// [layer] with [l]'s stored pixels as its look (see [LayerLook]), when
  /// keeping Photoshop's look was asked for.
  T _withLook<T extends Layer>(T layer, PsdLayer l) {
    final rgba = l.rgba;
    if (!o.preserveLook || rgba == null || l.width == 0 || l.height == 0) {
      return layer;
    }
    if (layer.props.transform.hasTilt) return layer;
    report.note(PsdNoteKind.lookKept, l.name);
    final look = LayerLook(
      assetId: _png(rgba, l.width, l.height),
      rect: Rect.fromLTWH(
        l.left.toDouble(),
        l.top.toDouble(),
        l.width.toDouble(),
        l.height.toDouble(),
      ),
      at: layer.props.transform,
      signature: LayerLook.signatureOf(layer),
      raw: {'TySh': ?l.info['TySh']},
    );
    return layer.withProps(layer.props.copyWith(look: look)) as T;
  }

  /// Set by [_font] when a font isn't installed.
  bool _fontMissing = false;

  ({String family, int weight, bool italic}) _font(String ps, String layer) {
    final f = PsdMapping.parseFontName(ps);
    // The font's own names first, as Photoshop matches: the PostScript
    // name exactly, then the family the name spells.
    final names = o.fontNames;
    if (names != null) {
      final hit =
          names[FontRegistry.key(ps)] ?? names[FontRegistry.key(f.family)];
      if (hit != null) {
        final (family, weight, italic) = hit;
        return weight > 0
            ? (family: family, weight: weight, italic: italic || f.italic)
            : (family: family, weight: f.weight, italic: f.italic);
      }
    }
    final avail = o.availableFonts;
    if (avail == null) return f;
    final match = PsdMapping.matchFont(f.family, ps, avail);
    if (match != null) {
      return (family: match, weight: f.weight, italic: f.italic);
    }
    report.missingFonts[ps] = f.family;
    _fontMissing = true;
    report.note(PsdNoteKind.fontMissing, layer, ps);
    return f;
  }

  // -------------------------------------------------------------------
  // Patterns

  final Map<String, String> _patternAssets = {};

  /// The pattern of a Pattern Overlay / fill / stroke descriptor [d] as an
  /// image pattern fill painted in a box whose top-left is [box] (document
  /// space), or null when the file lacks its pixels. Photoshop starts the
  /// tiles at the layer's reference point when linked to the layer (else
  /// the document origin), moved by the phase.
  PixFill? _pattern(PsdDescriptor d, PsdLayer l, Offset box) {
    final ref = d.obj('Ptrn');
    final id = ref?.text('Idnt')?.replaceAll('\u0000', '');
    final p = id == null ? null : _psd.patterns[id];
    if (p == null) return null;
    final asset = _patternAssets[id!] ??= _png(p.rgba, p.width, p.height);
    final scale = ((d.number('Scl ') ?? 100) / 100).clamp(0.02, 50.0);
    var ax = 0.0, ay = 0.0;
    if (d.boolean('Algn') ?? true) {
      final fxrp = l.info['fxrp'];
      if (fxrp != null && fxrp.length >= 16) {
        final r = PsdReader(fxrp);
        ax = r.f64();
        ay = r.f64();
      }
    }
    final phase = d.obj('phase');
    ax += phase?.number('Hrzn') ?? 0;
    ay += phase?.number('Vrtc') ?? 0;
    double wrap(double v) => v - v.floorToDouble();
    return PixFill.pattern(
      Patterns.forAsset(asset),
      scale: scale,
      angle: -(d.number('Angl') ?? 0),
      center: Offset(
        wrap((ax - box.dx) / (p.width * scale)),
        wrap((ay - box.dy) / (p.height * scale)),
      ),
    );
  }

  // -------------------------------------------------------------------
  // Shapes and fill layers

  PixFill? _fillOf(PsdLayer l) {
    final f = l.fill;
    if (f == null) return null;
    final (key, d) = f;
    switch (key) {
      case 'SoCo':
        return PixFill.color(
          PsdMapping.color(d.obj('Clr '), cmyk: o.cmyk) ??
              const Color(0xFF000000),
        );
      case 'GdFl':
        return PsdMapping.gradient(d, cmyk: o.cmyk);
      case 'PtFl':
        // Fill layers fill the canvas; shapes their path's box.
        final box = l.vectorMask == null
            ? Offset.zero
            : PsdVector.bounds(l.vectorMask!).topLeft;
        if (_pattern(d, l, box) case final p?) return p;
    }
    report.note(PsdNoteKind.fillApprox, l.name, key);
    return null;
  }

  Layer? _fillLayer(PsdLayer l) {
    final fill = _fillOf(l);
    if (fill == null) return _pixels(l);
    final w = _psd.width.toDouble(), h = _psd.height.toDouble();
    final layer = ShapeLayer(
      _props(l, LayerTransform(x: w / 2, y: h / 2)),
      shape: ShapeKind.rectangle,
      width: w,
      height: h,
      fill: fill,
    );
    return _withMask(layer, l, Rect.fromLTWH(0, 0, w, h));
  }

  Layer? _shape(PsdLayer l) {
    final vm = l.vectorMask!;
    final fill = _fillOf(l);
    final simple =
        !vm.invert &&
        !PsdVector.startsFull(vm) &&
        vm.paths.isNotEmpty &&
        _fillRuleExact(vm);
    if (!simple) {
      report.note(PsdNoteKind.vectorApprox, l.name);
      return _rasterShape(l, fill);
    }
    const evenOdd = false;
    final b = PsdVector.bounds(vm);
    final c = b.center;
    final contours = <PathContour>[];
    for (final sp in vm.paths) {
      if (sp.knots.isEmpty) continue;
      Offset p((double, double) v) => Offset(v.$1, v.$2) - c;
      var nodes = [
        for (final k in sp.knots)
          PathNode(
            p(k.anchor),
            inHandle: k.before == k.anchor ? null : p(k.before),
            outHandle: k.after == k.anchor ? null : p(k.after),
            type: k.linked && k.before != k.anchor && k.after != k.anchor
                ? PathNodeType.smooth
                : PathNodeType.corner,
          ),
      ];
      if (!evenOdd) {
        // Combine = clockwise, subtract = counter-clockwise, so non-zero
        // filling adds and cuts like Photoshop.
        final area = PsdVector.signedArea(PsdVector.flatten(sp));
        final wantCw = sp.operation != 2;
        if ((area > 0) != wantCw) {
          nodes = [
            for (final n in nodes.reversed)
              PathNode(
                n.point,
                inHandle: n.outHandle,
                outHandle: n.inHandle,
                type: n.type,
              ),
          ];
        }
      }
      contours.add(PathContour(nodes: nodes, closed: sp.closed));
    }

    // Stroke (vstk).
    final st = l.vectorStroke;
    var strokeWidth = 0.0;
    var strokeColor = const Color(0xFF000000);
    var align = StrokeAlign.center;
    var cap = StrokeCap.butt;
    var join = StrokeJoin.miter;
    var showFill = true;
    if (st != null) {
      showFill = st.boolean('fillEnabled') ?? true;
      if (st.boolean('strokeEnabled') ?? false) {
        final u = st.unit('strokeStyleLineWidth');
        var wv = st.number('strokeStyleLineWidth') ?? 1;
        if (u?.unit == '#Pnt') wv = wv * _psd.dpi / 72;
        strokeWidth = wv;
        final content = st.obj('strokeStyleContent');
        final sc = content == null
            ? null
            : PsdMapping.color(content.obj('Clr '), cmyk: o.cmyk) ??
                  PsdMapping.gradient(content, cmyk: o.cmyk)?.primary;
        final op = ((st.number('strokeStyleOpacity') ?? 100) / 100).clamp(
          0.0,
          1.0,
        );
        strokeColor = (sc ?? strokeColor).withValues(alpha: op);
        align = switch (st.enumValue('strokeStyleLineAlignment')) {
          'strokeStyleAlignInside' => StrokeAlign.inside,
          'strokeStyleAlignOutside' => StrokeAlign.outside,
          _ => StrokeAlign.center,
        };
        cap = switch (st.enumValue('strokeStyleLineCapType')) {
          'strokeStyleRoundCap' => StrokeCap.round,
          'strokeStyleSquareCap' => StrokeCap.square,
          _ => StrokeCap.butt,
        };
        join = switch (st.enumValue('strokeStyleLineJoinType')) {
          'strokeStyleRoundJoin' => StrokeJoin.round,
          'strokeStyleBevelJoin' => StrokeJoin.bevel,
          _ => StrokeJoin.miter,
        };
        if (st.list('strokeStyleLineDashSet')?.isNotEmpty ?? false) {
          report.note(PsdNoteKind.vectorApprox, l.name, 'dash');
        }
      }
    }
    final layer = PathLayer(
      _props(l, LayerTransform(x: c.dx, y: c.dy)),
      contours: contours,
      fill: showFill ? fill : null,
      strokeWidth: strokeWidth,
      strokeColor: strokeColor,
      align: align,
      cap: cap,
      join: join,
      evenOdd: evenOdd,
    );
    return _withMask(layer, l, b.inflate(strokeWidth + 2), vector: false);
  }

  /// Whether a non-zero fill with oriented contours draws exactly what
  /// Photoshop's path operations do: only added shapes, or one shape with
  /// separate holes cut out of it.
  static bool _fillRuleExact(PsdVectorMask vm) {
    final paths = [
      for (final p in vm.paths)
        if (p.knots.isNotEmpty) p,
    ];
    if (paths.every((p) => p.operation == 1 || p.operation == -1)) return true;
    if (paths.first.operation == 2) return false;
    final rest = paths.skip(1).toList();
    if (!rest.every((p) => p.operation == 2)) return false;
    final boxes = [
      for (final p in rest) PsdVector.bounds(PsdVectorMask()..paths.add(p)),
    ];
    final outer = PsdVector.bounds(PsdVectorMask()..paths.add(paths.first));
    for (var i = 0; i < boxes.length; i++) {
      if (!outer.inflate(0.5).contains(boxes[i].topLeft) ||
          !outer.inflate(0.5).contains(boxes[i].bottomRight)) {
        return false;
      }
      for (var j = i + 1; j < boxes.length; j++) {
        if (boxes[i].overlaps(boxes[j])) return false;
      }
    }
    return true;
  }

  Layer? _rasterShape(PsdLayer l, PixFill? fill) {
    final vm = l.vectorMask!;
    final b = PsdVector.bounds(vm).intersect(
      Rect.fromLTWH(0, 0, _psd.width.toDouble(), _psd.height.toDouble()),
    );
    if (b.isEmpty) return null;
    final left = b.left.floor(), top = b.top.floor();
    final w = b.right.ceil() - left, h = b.bottom.ceil() - top;
    final cov = PsdVector.rasterize(vm, left, top, w, h);
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = y * w + x;
        final c = fill == null
            ? const Color(0xFF000000)
            : fill.colorAt(
                fill.kind == FillKind.solid
                    ? 0
                    : (x / math.max(1, w - 1)).clamp(0.0, 1.0),
              );
        rgba[i * 4] = (c.r * 255).round();
        rgba[i * 4 + 1] = (c.g * 255).round();
        rgba[i * 4 + 2] = (c.b * 255).round();
        rgba[i * 4 + 3] = (cov[i] * c.a).round();
      }
    }
    final layer = _raster(
      l.name,
      rgba,
      left,
      top,
      w,
      h,
      _props(l, const LayerTransform()),
    );
    return _withMask(layer, l, b, vector: false);
  }

  // -------------------------------------------------------------------
  // Smart objects

  Layer? _smart(PsdLayer l) {
    final p = l.placed!;
    final hasPixels = l.rgba != null && l.width > 0 && l.height > 0;
    if (!o.smartObjects) {
      report.note(PsdNoteKind.smartAsImage, l.name);
      return _pixels(l);
    }
    final presetWarp =
        p.hasWarp &&
        _customMesh(p) == null &&
        p.descriptor?.obj('warp')?.enumValue('warpStyle') != 'warpCustom';
    if (p.hasFilters) report.note(PsdNoteKind.smartFilters, l.name);
    if (presetWarp) report.note(PsdNoteKind.smartWarp, l.name);
    // Smart filters / a preset warp: the smart object stays editable and
    // shows Photoshop's result until its contents change (a mesh warp
    // the app redraws itself would warp that result twice: pixels then).
    final keepLook = (p.hasFilters || presetWarp) && o.preserveLook;

    final content = _content(l, p);
    if (content == null) {
      report.note(PsdNoteKind.smartMissing, l.name);
      return hasPixels ? _pixels(l) : null;
    }
    final (contentId, doc, source) = content;
    final w = doc.width, h = doc.height;

    // Placement: the four corners Photoshop maps the content onto.
    final na = p.descriptor?.list('nonAffineTransform');
    final q = (na != null && na.length == 8)
        ? [for (final v in na) v.number ?? 0.0]
        : p.corners;
    final c = [
      for (var i = 0; i < 4; i++) Offset(q[i * 2], q[i * 2 + 1]),
    ]; // TL, TR, BR, BL
    final mesh = _customMesh(p);
    final u = c[1] - c[0], v = c[3] - c[0];
    final parallelogram = (c[0] + c[2] - c[1] - c[3]).distance < 0.5;
    final cross = u.dx * v.dy - u.dy * v.dx;
    final skew = u.distance == 0 || v.distance == 0
        ? 0.0
        : ((u.dx * v.dx + u.dy * v.dy) / (u.distance * v.distance)).abs();

    LayerTransform t;
    final effects = <LayerEffect>[];
    if (parallelogram && skew < 0.01 && mesh == null) {
      final center = (c[0] + c[2]) / 2;
      t = LayerTransform(
        x: center.dx,
        y: center.dy,
        rotation: math.atan2(u.dy, u.dx),
        scaleX: u.distance / w,
        scaleY: v.distance / h * (cross < 0 ? -1 : 1),
      );
    } else {
      // Perspective / distort / warp: the box around the corners, and a
      // Pixora warp that moves the box corners onto Photoshop's.
      var box = Rect.fromPoints(c[0], c[2]);
      for (final pt in c) {
        box = box.expandToInclude(
          Rect.fromCenter(center: pt, width: 0, height: 0),
        );
      }
      if (box.width < 1 || box.height < 1) box = box.inflate(1);
      t = LayerTransform(
        x: box.center.dx,
        y: box.center.dy,
        scaleX: box.width / w,
        scaleY: box.height / h,
      );
      final corners = [
        for (final pt in c)
          Offset(
            (pt.dx - box.left) / box.width,
            (pt.dy - box.top) / box.height,
          ),
      ];
      final geometry = WarpGeometry(
        corners,
        mesh ??
            [
              for (var i = 0; i < 4; i++)
                for (var j = 0; j < 4; j++) Offset(j / 3, i / 3),
            ],
      );
      effects.add(
        LayerEffect(
          type: 'warp',
          params: {'mode': mesh != null ? 2 : 0, ...geometry.toParams()},
        ),
      );
    }

    final props = _props(l, t);
    final layer = SmartObjectLayer(
      props.copyWith(effects: [...effects, ...props.effects]),
      contentId: contentId,
      content: doc,
      sourceAssetId: source,
      sourceName: _psd.linkedFiles[p.id]?.name,
    );
    final out = _withMask(layer, l, _rect(l));
    if (!keepLook || !hasPixels) return out;
    if (effects.isNotEmpty) {
      // Distorted as well: the app's warp would bend Photoshop's result
      // a second time.
      report.note(PsdNoteKind.smartAsImage, l.name);
      return _pixels(l);
    }
    return _withLook(out, l);
  }

  /// A custom warp's 4×4 Bézier mesh, normalised to its bounds.
  List<Offset>? _customMesh(PsdPlaced p) {
    final warp = p.descriptor?.obj('warp');
    if (warp == null || warp.enumValue('warpStyle') != 'warpCustom') {
      return null;
    }
    final raw = warp.obj('customEnvelopeWarp')?.raw('meshPoints');
    final pts = raw == null ? null : readObjectArray(raw);
    final hs = pts?['Hrzn'], vs = pts?['Vrtc'];
    final b = warp.obj('bounds');
    if (hs == null || vs == null || hs.length != 16 || vs.length != 16) {
      return null;
    }
    final l = b?.number('Left') ?? 0;
    final t = b?.number('Top ') ?? 0;
    final r = b?.number('Rght') ?? (p.width ?? 1);
    final bt = b?.number('Btom') ?? (p.height ?? 1);
    final bw = (r - l).abs() < 1e-6 ? 1.0 : r - l;
    final bh = (bt - t).abs() < 1e-6 ? 1.0 : bt - t;
    final mesh = [
      for (var i = 0; i < 16; i++) Offset((hs[i] - l) / bw, (vs[i] - t) / bh),
    ];
    // An untouched custom warp is no warp at all.
    for (var i = 0; i < 16; i++) {
      final g = Offset((i % 4) / 3, (i ~/ 4) / 3);
      if ((mesh[i] - g).distance > 1e-4) return mesh;
    }
    return null;
  }

  /// The content document of [p] (shared by its linked instances):
  /// `(contentId, doc, sourceAssetId)`.
  (String, PixDocument, String?)? _content(PsdLayer l, PsdPlaced p) {
    final key = '${identityHashCode(_psd)}/${p.id}';
    final known = _contents[key];
    if (known != null) return known;
    final file = _psd.linkedFiles[p.id];
    final data = file?.data;
    if (file == null || data == null || data.length < 8) return null;
    final name = file.name.isEmpty ? l.name : file.name;
    PixDocument? doc;
    String? source;
    final isPsd =
        data[0] == 0x38 &&
        data[1] == 0x42 &&
        data[2] == 0x50 &&
        data[3] == 0x53;
    if (isPsd) {
      if (_depth + 1 > o.maxDepth) return null;
      final inner = readPsd(data, PsdReadOptions(cmyk: o.cmyk));
      report.warnings.addAll(inner.warnings);
      doc = document(inner, name, _depth + 1);
      source = newId('as');
      assets[source] = data;
    } else {
      final kind = _imageKind(data);
      Uint8List? display;
      int? w, h;
      if (kind != null) {
        display = data;
        final info = img.findDecoderForData(data)?.startDecode(data);
        w = info?.width;
        h = info?.height;
      } else {
        final decoded = img.decodeImage(data);
        if (decoded != null) {
          display = img.encodePng(decoded, level: 4);
          w = decoded.width;
          h = decoded.height;
        }
      }
      if (display == null || w == null || h == null || w == 0 || h == 0) {
        return null;
      }
      final id = newId('as');
      assets[id] = display;
      if (!identical(display, data)) {
        source = newId('as');
        assets[source] = data;
      }
      doc = PixDocument(
        name: name,
        width: w.toDouble(),
        height: h.toDouble(),
        layers: [
          RasterLayer(
            LayerProps(
              name: name,
              transform: LayerTransform(x: w / 2, y: h / 2),
            ),
            assetId: id,
            width: w.toDouble(),
            height: h.toDouble(),
          ),
        ],
      );
    }
    final entry = (newId('so'), doc, source);
    _contents[key] = entry;
    return entry;
  }

  /// Formats Flutter decodes itself (kept as they are).
  static String? _imageKind(Uint8List d) {
    if (d.length < 12) return null;
    if (d[0] == 0x89 && d[1] == 0x50 && d[2] == 0x4E && d[3] == 0x47) {
      return 'png';
    }
    if (d[0] == 0xFF && d[1] == 0xD8) return 'jpg';
    if (d[0] == 0x47 && d[1] == 0x49 && d[2] == 0x46) return 'gif';
    if (d[0] == 0x52 && d[1] == 0x49 && d[8] == 0x57 && d[9] == 0x45) {
      return 'webp';
    }
    return null;
  }
}
