import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../assets/asset_store.dart';
import '../effects/effect_registry.dart';
import '../model/blend.dart';
import '../model/document.dart';
import '../model/effect.dart';
import '../model/fill.dart';
import '../model/layer.dart';
import '../model/layer_look.dart';
import '../model/layer_stroke.dart';
import 'bevel_engine.dart';
import 'blend_shader.dart';
import 'mask_jobs.dart';
import '../effects/adjust.dart';
import '../model/patterns.dart';
import '../model/layer_transform.dart';
import '../model/mask.dart';
import 'brush_paint.dart';
import 'color_matrix.dart';
import 'filter_engine.dart';
import 'glow_engine.dart';
import 'extrude_engine.dart';
import 'layer_cache.dart';
import 'shape_paths.dart';
import 'stroke_engine.dart';
import 'text_layout.dart';
import 'vector_paths.dart';

/// Size of a layer's local box (before its transform is applied).
Size layerLocalSize(Layer layer) => layerLocalRect(layer).size;

/// The layer's box in its local space. Leaf layers are centred on their
/// origin; a group's box is the union of its children (its transform is
/// always identity, so local space == document space).
Rect layerLocalRect(Layer layer) {
  final look = liveLook(layer);
  final own = _ownLocalRect(layer);
  return look == null ? own : own.expandToInclude(look.localRect);
}

/// [layer]'s kept look (see [LayerLook]) while it still shows the layer.
LayerLook? liveLook(Layer layer) {
  final look = layer.props.look;
  if (look == null) return null;
  if (layer is! TextLayer && layer is! SmartObjectLayer) return null;
  return look.fits(layer) ? look : null;
}

Rect _ownLocalRect(Layer layer) {
  Rect centred(double w, double h) =>
      Rect.fromCenter(center: Offset.zero, width: w, height: h);
  return switch (layer) {
    RasterLayer l => centred(l.width, l.height),
    TextLayer l => () {
      final s = TextLayoutCache.instance.sizeOf(l);
      return centred(s.width, s.height);
    }(),
    ShapeLayer l => centred(l.width, l.height),
    IconLayer l => centred(l.width, l.height),
    PathLayer l => pathLayerRect(l),
    DrawingLayer l => drawingRect(l),
    GroupLayer g => g.artboard?.rect ?? unionBounds(g.children),
    SmartObjectLayer l => centred(l.width, l.height),
    // Covers the canvas; drawn by the layer list (see paintLayers).
    AdjustmentLayer _ => Rect.zero,
  };
}

/// Asset ids used by [layer] and, for groups, its descendants.
Set<String> assetsOf(Layer layer) => {
  ...layer.props.maskAssets,
  ...layer.fillAssets,
  ...switch (layer) {
    RasterLayer l => {l.assetId, ?l.sourceAssetId},
    GroupLayer g => {for (final c in g.children) ...assetsOf(c)},
    SmartObjectLayer l => l.content.renderAssets,
    _ => const <String>{},
  },
};

/// Looks up a decoded asset image (null while it is still decoding).
typedef MaskImageLookup = ui.Image? Function(String assetId);

/// Union of the document-space bounds of [layers] (Rect.zero if empty).
Rect unionBounds(Iterable<Layer> layers) {
  Rect? r;
  for (final l in layers) {
    if (l is GroupLayer && l.children.isEmpty) continue;
    final b = layerDocumentBounds(l);
    r = r == null ? b : r.expandToInclude(b);
  }
  return r ?? Rect.zero;
}

/// Four corners of the layer's box in document space (TL, TR, BR, BL).
List<Offset> layerCorners(Layer layer) {
  final r = layerLocalRect(layer);
  final t = layer.props.transform;
  return [
    t.toDocument(r.topLeft),
    t.toDocument(r.topRight),
    t.toDocument(r.bottomRight),
    t.toDocument(r.bottomLeft),
  ];
}

/// Axis-aligned bounds of the transformed layer in document space.
Rect layerDocumentBounds(Layer layer) {
  final c = layerCorners(layer);
  var l = c[0].dx, t = c[0].dy, r = l, b = t;
  for (final p in c.skip(1)) {
    l = math.min(l, p.dx);
    r = math.max(r, p.dx);
    t = math.min(t, p.dy);
    b = math.max(b, p.dy);
  }
  return Rect.fromLTRB(l, t, r, b);
}

bool hitTestLayer(Layer layer, Offset docPoint, {double tolerance = 0}) {
  if (layer is GroupLayer) {
    // Nothing of an artboard shows outside it.
    if (layer.artboard case final a?) {
      if (!a.rect.inflate(tolerance).contains(docPoint)) return false;
    }
    return layer.children.any(
      (c) => c.props.visible && hitTestLayer(c, docPoint, tolerance: tolerance),
    );
  }
  final local = layer.props.transform.toLocal(docPoint);
  final t = layer.props.transform;
  final tol =
      tolerance / math.max(0.0001, math.min(t.scaleX.abs(), t.scaleY.abs()));
  return layerLocalRect(layer).inflate(tol).contains(local);
}

/// Paints documents. The one renderer used for the on-screen canvas,
/// thumbnails and export, so what you see is exactly what you get.
class DocumentRenderer {
  const DocumentRenderer(
    this.assets, {
    this.effects,
    this.cache,
    this.pixelScale = 1,
    this.live = false,
    this.region,
    this.active,
  });

  /// The layers being edited (the selection) when painting the on-screen
  /// canvas with [cache] and [region]: everything else is drawn from
  /// flattened images — the layers under them as one image, the ones
  /// above as another — as Photoshop, Procreate and Krita do, so a frame
  /// costs the same with ten layers or five hundred.
  final Set<String>? active;

  /// The part of the document (document space) the picture being drawn
  /// can show: cached bitmaps cover only this much of each layer. A
  /// zoomed-in canvas, or a shape reaching far past the page, no longer
  /// keeps bitmaps of pixels nobody sees — that filled the memory budget,
  /// and the layers left out were re-rendered every frame.
  final Rect? region;

  /// Drawing for the on-screen canvas (also when rendering its cached
  /// bitmaps): slow filters may show their last result while a layer
  /// changes every frame.
  final bool live;

  /// Frees the memory kept for speed: filter results, background style
  /// results and [cache]'s bitmaps. Called when Android warns that memory
  /// is short, so the app (its toolbar icons too) keeps drawing.
  static void trimMemory([LayerRasterCache? cache]) {
    cache?.clear();
    for (final (img, _) in _runs.values) {
      img.dispose();
    }
    _runs.clear();
    for (final img in _blendCache.values) {
      img.dispose();
    }
    _blendCache.clear();
    _ShapeSource.trim();
    MaskJobCache.instance.trim();
  }

  bool get _live => live || cache != null;

  /// When set, expensive layers are drawn from cached bitmaps (on-screen
  /// canvas). Export and thumbnails render without it, at full quality.
  final LayerRasterCache? cache;

  /// Output pixels per document pixel (zoom × device pixel ratio on screen,
  /// the export scale otherwise). Sets the resolution of cached bitmaps
  /// and of pre-rendered effect silhouettes.
  final double pixelScale;

  final AssetStore assets;
  final EffectRegistry? effects;

  EffectRegistry get _fx => effects ?? EffectRegistry.instance;

  /// The document background as a canvas-sized rectangle layer carrying
  /// the background effects (so they render — and cache — exactly like
  /// layer effects). Reused while nothing about the background changes.
  static ShapeLayer backgroundLayerOf(PixDocument doc) {
    final last = _bgLayer;
    if (last != null &&
        last.width == doc.width &&
        last.height == doc.height &&
        last.fill == doc.background &&
        listEquals(last.props.effects, doc.backgroundEffects)) {
      return last;
    }
    return _bgLayer = ShapeLayer(
      LayerProps(
        id: backgroundLayerId,
        name: 'Background',
        transform: LayerTransform(x: doc.width / 2, y: doc.height / 2),
        effects: doc.backgroundEffects,
      ),
      shape: ShapeKind.rectangle,
      width: doc.width,
      height: doc.height,
      fill: doc.background ?? PixFill.white,
    );
  }

  static const backgroundLayerId = '__background__';

  /// The gradient / pattern of a Color Fill effect (its `fill` param, a
  /// JSON fill), or null when it fills with its plain colour.
  static PixFill? colorFillOverlay(LayerEffect e) {
    final raw = e.string('fill');
    if (raw == null || raw.isEmpty) return null;
    final hit = _overlayFills[raw];
    if (hit != null) return hit.kind == FillKind.solid ? null : hit;
    PixFill f;
    try {
      f = PixFill.fromJson(jsonDecode(raw));
    } catch (_) {
      f = PixFill.white;
    }
    if (_overlayFills.length > 64) _overlayFills.clear();
    _overlayFills[raw] = f;
    return f.kind == FillKind.solid ? null : f;
  }

  static final Map<String, PixFill> _overlayFills = {};

  /// A Color Fill's blend mode (Photoshop's Color / Gradient / Pattern
  /// Overlay mode); normal unless set.
  static PixBlendMode colorFillBlend(LayerEffect e) =>
      PixBlendMode.values[e
          .number('blend', 0)
          .round()
          .clamp(0, PixBlendMode.values.length - 1)];

  static bool _isOverlay(LayerEffect e) =>
      colorFillOverlay(e) != null ||
      (e.number('mode', 0).round() == 0 &&
          colorFillBlend(e) != PixBlendMode.normal);
  static ShapeLayer? _bgLayer;

  void paintBackground(Canvas canvas, PixDocument doc) {
    final bg = doc.background;
    if (bg == null) return;
    if (!doc.backgroundEffects.any((e) => e.enabled)) {
      canvas.drawRect(doc.bounds, bg.applyTo(Paint(), doc.bounds));
      return;
    }
    paintLayer(canvas, backgroundLayerOf(doc));
  }

  static void paintArtboardBackground(Canvas canvas, Artboard a) {
    if (a.color case final c?) canvas.drawRect(a.rect, Paint()..color = c);
  }

  /// Paints [doc] in document coordinates (0,0)-(width,height).
  void paint(Canvas canvas, PixDocument doc, {Set<String> hidden = const {}}) {
    cache?.beginFrame();
    final bounds = doc.bounds;
    canvas
      ..save()
      ..clipRect(bounds)
      // Isolate the document so blend modes never mix with the UI behind.
      ..saveLayer(bounds, Paint());
    if (!_paintFlattened(canvas, doc, hidden)) {
      paintLayers(
        canvas,
        doc.layers,
        hidden: hidden,
        under: (c) => paintBackground(c, doc),
        // What the background looks like, for reusing shader-blended results.
        underKey: _backgroundKey(doc),
        area: bounds,
      );
    }
    canvas
      ..restore()
      ..restore();
  }

  /// What the background looks like, as a value: every edit copies the
  /// document and with it the list of background effects, so the list
  /// itself never matched — results made for the background were redone
  /// for every frame of a drag.
  static Object _backgroundKey(PixDocument doc) => (
    doc.background,
    Object.hashAll(doc.backgroundEffects),
    doc.width,
    doc.height,
  );

  /// Flattened images of runs of layers that are not being edited (see
  /// [active]), most recent last.
  static final LinkedHashMap<_RunKey, (ui.Image, Rect)> _runs = LinkedHashMap();

  /// Counts layers drawn from a result still being computed (a style, a
  /// stroke, an image not decoded yet): a run drawn with one is not kept.
  static int _inexact = 0;

  /// [paint] with idle layers from flattened images. False when it does
  /// not apply (not the canvas, or shader blend modes that need what lies
  /// beneath at paint time).
  bool _paintFlattened(Canvas canvas, PixDocument doc, Set<String> hidden) {
    final region = this.region, active = this.active;
    if (cache == null || region == null || active == null) return false;
    final area = region.intersect(doc.bounds);
    if (area.isEmpty) return true;
    return _flattenList(
      canvas,
      doc.layers,
      area,
      hidden,
      (hidden.toList()..sort()).join('|'),
      active,
      under: (c) => paintBackground(c, doc),
      underKey: _backgroundKey(doc),
      underArea: doc.bounds,
      slot: '',
    );
  }

  /// [_paintFlattened] for one list of siblings over [under] (the
  /// document's background, or an artboard's). False, having drawn
  /// nothing, when it does not apply.
  bool _flattenList(
    Canvas canvas,
    List<Layer> layers,
    Rect area,
    Set<String> hidden,
    String hiddenKey,
    Set<String> active, {
    required void Function(Canvas c) under,
    required Object underKey,
    required Rect underArea,
    required String slot,
  }) {
    bool shown(Layer l) => l.props.visible && !hidden.contains(l.id);
    final list = _passThrough(layers, shown);
    bool backdrop(List<Layer> u) => u.any(
      (l) =>
          shown(l) &&
          l.props.opacity > 0 &&
          (l is AdjustmentLayer || !l.props.clip) &&
          _needsBackdrop(l),
    );
    // Units: a layer and the layers clipped to it.
    final units = <List<Layer>>[];
    var i = 0;
    while (i < list.length) {
      var j = i + 1;
      while (j < list.length && list[j].props.clip) {
        j++;
      }
      units.add(list.sublist(i, j));
      i = j;
    }
    bool isActive(List<Layer> u) => u.any((l) => _holdsAny(l, active));
    var first = units.indexWhere(isActive);
    if (first < 0) first = units.length;
    // A shader blend or adjustment above a layer being edited needs that
    // layer beneath it at paint time: not flattened.
    if (units.skip(first).any(backdrop)) return false;
    // Under the first layer being edited, with the background: exact for
    // every blend mode, since it is what those layers blend with.
    _drawRun(
      canvas,
      [for (final u in units.take(first)) ...u],
      area,
      hidden,
      hiddenKey,
      under: under,
      underKey: underKey,
      underArea: underArea,
      slot: '$slot/__under__',
    );
    var k = first;
    while (k < units.length) {
      final u = units[k];
      if (isActive(u) && u.length == 1 && _openArtboard(u.single, shown)) {
        // A layer being edited inside an artboard: the artboard's other
        // layers still come from flattened images.
        final g = u.single as GroupLayer;
        final a = g.artboard!;
        final inner = area.intersect(a.rect);
        if (!inner.isEmpty) {
          canvas
            ..save()
            ..clipRect(a.rect)
            ..saveLayer(a.rect, Paint());
          void bg(Canvas c) => paintArtboardBackground(c, a);
          final done = _flattenList(
            canvas,
            g.children,
            inner,
            hidden,
            hiddenKey,
            active,
            under: bg,
            underKey: a,
            underArea: a.rect,
            slot: g.id,
          );
          if (!done) {
            paintLayers(
              canvas,
              g.children,
              hidden: hidden,
              under: bg,
              underKey: a,
              area: a.rect,
            );
          }
          canvas
            ..restore()
            ..restore();
        }
        k++;
        continue;
      }
      if (isActive(u) || !_associative(u)) {
        paintLayers(canvas, u, hidden: hidden);
        k++;
        continue;
      }
      // Above it: normal layers flatten onto transparency the same as
      // onto the canvas, so a run of them is one image too.
      var m = k;
      while (m < units.length &&
          !isActive(units[m]) &&
          _associative(units[m])) {
        m++;
      }
      final run = [for (final u in units.sublist(k, m)) ...u];
      _drawRun(
        canvas,
        run,
        area,
        hidden,
        hiddenKey,
        slot: '$slot/${run.first.id}',
      );
      k = m;
    }
    return true;
  }

  /// An artboard painted as a plain clipped picture of its layers (no
  /// opacity, mask or styles of its own), so it can be opened up.
  static bool _openArtboard(Layer l, bool Function(Layer) shown) {
    if (l is! GroupLayer || l.artboard == null || !shown(l)) return false;
    final p = l.props;
    if (p.opacity < 1 || p.fillOpacity < 1 || p.hasMask) return false;
    if (p.blendMode != PixBlendMode.normal) return false;
    if (p.effects.any((e) => e.enabled)) return false;
    return !(p.stroke?.visible ?? false);
  }

  static bool _holdsAny(Layer l, Set<String> ids) {
    if (ids.contains(l.id)) return true;
    if (l is GroupLayer) {
      for (final c in l.children) {
        if (_holdsAny(c, ids)) return true;
      }
    }
    return false;
  }

  /// Whether [unit] composites with plain source-over everywhere (its own
  /// blend mode and every style's), so flattening it apart from what lies
  /// beneath changes nothing.
  static bool _associative(List<Layer> unit) {
    final l = unit.first;
    if (l is AdjustmentLayer) return false;
    if (l.props.blendMode != PixBlendMode.normal) return false;
    for (final e in l.props.effects) {
      if (!e.enabled || e.type == 'colorFill') continue;
      if (e.number('blend', 0).round() != 0) return false;
    }
    final st = l.props.stroke;
    if (st != null && st.visible && st.blend != PixBlendMode.normal) {
      return false;
    }
    return true;
  }

  /// Draws [layers] (whole units), with the background when asked, from
  /// a flattened image of [area] — made now if missing. A run that keeps
  /// changing, or holds a result still computing, is painted directly.
  void _drawRun(
    Canvas canvas,
    List<Layer> layers,
    Rect area0,
    Set<String> hidden,
    String hiddenKey, {
    void Function(Canvas c)? under,
    Object? underKey,
    Rect? underArea,
    required String slot,
  }) {
    if (layers.isEmpty && under == null) return;
    void draw(Canvas c) {
      if (under == null) {
        paintLayers(c, layers, hidden: hidden);
      } else if (layers.isEmpty) {
        under(c);
      } else {
        // Shader blends and adjustments in it see the background too.
        paintLayers(
          c,
          layers,
          hidden: hidden,
          under: under,
          underKey: underKey,
          area: underArea,
        );
      }
    }

    final key = _RunKey(
      layers,
      under == null ? null : underKey,
      pixelScale,
      area0,
      TextLayoutCache.generation,
      assets.revision,
      hiddenKey,
    );
    final hit = _runs.remove(key);
    if (hit != null) {
      _runs[key] = hit;
      _drawRunImage(canvas, hit.$1, hit.$2);
      return;
    }
    if (cache!.isHot(('run', slot), key)) {
      draw(canvas);
      return;
    }
    var s = pixelScale;
    final px = area0.width * area0.height * s * s;
    if (px > _maxRunPixels) s *= math.sqrt(_maxRunPixels / px);
    // On whole pixels of the image: a fraction of a pixel stretched the
    // image and softened every edge.
    final area = Rect.fromLTRB(
      (area0.left * s).floorToDouble() / s,
      (area0.top * s).floorToDouble() / s,
      (area0.right * s).ceilToDouble() / s,
      (area0.bottom * s).ceilToDouble() / s,
    );
    final w = math.max(1, (area.width * s).round());
    final h = math.max(1, (area.height * s).round());
    final inexact = _inexact, stale = _ShapeSource.staleServed;
    // Recorded in document space, so it can also be drawn as it is.
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)..clipRect(area);
    _flattening = true;
    try {
      draw(c);
    } finally {
      _flattening = false;
    }
    final pic = rec.endRecording();
    if (_inexact != inexact || _ShapeSource.staleServed != stale) {
      // Still catching up: draw it as it is now, keep nothing.
      canvas.drawPicture(pic);
      pic.dispose();
      return;
    }
    final raster = ui.PictureRecorder();
    Canvas(raster)
      ..scale(w / area.width, h / area.height)
      ..translate(-area.left, -area.top)
      ..drawPicture(pic);
    final framed = raster.endRecording();
    final img = framed.toImageSync(w, h);
    framed.dispose();
    pic.dispose();
    _runs[key] = (img, area);
    // Pictures already holding an image keep it alive when disposed.
    var total = 0;
    for (final (i, _) in _runs.values) {
      total += i.width * i.height;
    }
    while (_runs.length > 1 &&
        (_runs.length > _maxRuns || total > _maxRunsPixels)) {
      final (old, _) = _runs.remove(_runs.keys.first)!;
      total -= old.width * old.height;
      old.dispose();
    }
    _drawRunImage(canvas, img, area);
  }

  static const _maxRuns = 4;
  static const _maxRunsPixels = 28 * 1024 * 1024;

  /// Painting a run into its flattened image: the layer bitmaps it uses
  /// are not needed once the image exists, so they don't hold memory the
  /// layers drawn live need.
  static bool _flattening = false;

  static final Expando<Rect> _fullBounds = Expando();
  static const double _maxRunPixels = 12e6;

  static void _drawRunImage(Canvas canvas, ui.Image img, Rect area) {
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      area,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  /// Paints a smart object's content centred on the origin, clipped to its
  /// canvas — in a nested renderer whose resolution follows the object's
  /// scale, so text and effects inside stay sharp when it is enlarged.
  void paintSmartContent(Canvas canvas, SmartObjectLayer l) {
    final c = l.content;
    final t = l.props.transform;
    final inner = DocumentRenderer(
      assets,
      effects: effects,
      pixelScale: pixelScale * math.max(t.scaleX.abs(), t.scaleY.abs()),
      live: _live,
    );
    canvas
      ..save()
      ..translate(-c.width / 2, -c.height / 2);
    inner.paint(canvas, c);
    canvas.restore();
  }

  /// The parts of [doc]'s layers that lie outside the canvas, faded by
  /// [opacity] — the pasteboard of InDesign: kept for later, never
  /// exported (exports only ever paint the canvas).
  void paintPasteboard(Canvas canvas, PixDocument doc, {double opacity = 0.6}) {
    Rect? area;
    for (final l in doc.layers) {
      if (!l.props.visible) continue;
      final b = layerDocumentBounds(l).inflate(_effectSpill([l]) + 4);
      area = area == null ? b : area.expandToInclude(b);
    }
    if (area == null ||
        doc.bounds.contains(area.topLeft) &&
            doc.bounds.contains(area.bottomRight)) {
      return;
    }
    canvas
      ..save()
      ..clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(area)
          ..addRect(doc.bounds),
      )
      ..saveLayer(
        area,
        Paint()..color = Color.fromRGBO(0, 0, 0, opacity.clamp(0.0, 1.0)),
      );
    paintLayers(canvas, doc.layers, area: area);
    canvas
      ..restore()
      ..restore();
  }

  /// [paint], but letting the app draw frames between top-level layers:
  /// a big export no longer freezes the progress indicator.
  Future<void> paintAsync(Canvas canvas, PixDocument doc) async {
    final bounds = doc.bounds;
    canvas
      ..save()
      ..clipRect(bounds)
      ..saveLayer(bounds, Paint());
    if (doc.layers.any(_needsBackdropDeep)) {
      // Shader blend modes need the whole backdrop at once.
      paintLayers(
        canvas,
        doc.layers,
        under: (c) => paintBackground(c, doc),
        area: bounds,
      );
      canvas
        ..restore()
        ..restore();
      return;
    }
    paintBackground(canvas, doc);
    // One clip group (a base and the layers clipped to it) at a time.
    final list = doc.layers;
    var i = 0;
    while (i < list.length) {
      var j = i + 1;
      while (j < list.length && list[j].props.clip) {
        j++;
      }
      paintLayers(canvas, list.sublist(i, j));
      i = j;
      await Future<void>.delayed(Duration.zero);
    }
    canvas
      ..restore()
      ..restore();
  }

  /// Paints a bottom→top list of sibling layers, resolving clipping masks:
  /// consecutive layers with `clip` are clipped to the layer below them.
  void paintLayers(
    Canvas canvas,
    List<Layer> list, {
    Set<String> hidden = const {},
    void Function(Canvas canvas)? under,
    Rect? area,
    Object? underKey,
  }) {
    bool shown(Layer l) => l.props.visible && !hidden.contains(l.id);
    list = _passThrough(list, shown);
    if (list.any(
      (l) =>
          shown(l) &&
          l.props.opacity > 0 &&
          (l is AdjustmentLayer || !l.props.clip) &&
          _needsBackdrop(l),
    )) {
      _paintLayersBlended(canvas, list, hidden, under, area, underKey);
      return;
    }
    under?.call(canvas);
    var i = 0;
    while (i < list.length) {
      final base = list[i];
      var j = i + 1;
      final clipped = <Layer>[];
      while (j < list.length && list[j].props.clip) {
        if (shown(list[j])) clipped.add(list[j]);
        j++;
      }
      // Like Photoshop, hiding the base hides everything clipped to it.
      if (shown(base)) {
        if (clipped.isEmpty) {
          paintLayer(canvas, base, hidden: hidden);
        } else if (base is GroupLayer && _flatPass(base, shown)) {
          // A Pass Through group with layers clipped to it: its layers
          // still blend onto the canvas; the clipped ones are cut to the
          // group's own shape.
          paintLayers(canvas, base.children, hidden: hidden);
          final rec = ui.PictureRecorder();
          paintLayer(Canvas(rec), base, hidden: hidden, asClipBase: true);
          final shape = rec.endRecording();
          for (final c in clipped) {
            // Normal ones keep the alpha already there (srcATop).
            final mode = c.props.blendMode == PixBlendMode.normal
                ? BlendMode.srcATop
                : c.props.blendMode.engine;
            canvas.saveLayer(null, Paint()..blendMode = mode);
            paintLayer(canvas, c, hidden: hidden, asClipBase: true);
            canvas
              ..saveLayer(null, Paint()..blendMode = BlendMode.dstIn)
              ..drawPicture(shape)
              ..restore()
              ..restore();
          }
          shape.dispose();
        } else {
          canvas.saveLayer(
            null,
            Paint()..blendMode = base.props.blendMode.engine,
          );
          if (clipped.every((c) => c.props.blendMode == PixBlendMode.normal)) {
            paintLayer(canvas, base, hidden: hidden, asClipBase: true);
            canvas.saveLayer(null, Paint()..blendMode = BlendMode.srcATop);
            for (final c in clipped) {
              paintLayer(canvas, c, hidden: hidden);
            }
            canvas.restore();
          } else {
            // A clipped Multiply, Color Dodge… blends with the base's
            // colours, as in Photoshop, and leaves the base's alpha as it
            // is: the clipped layers blend over the base made opaque, then
            // the result takes the base's alpha back.
            final rec = ui.PictureRecorder();
            paintLayer(Canvas(rec), base, hidden: hidden, asClipBase: true);
            final shape = rec.endRecording();
            canvas
              ..saveLayer(null, Paint()..colorFilter = _opaque)
              ..drawPicture(shape)
              ..restore();
            for (final c in clipped) {
              canvas.saveLayer(
                null,
                Paint()..blendMode = c.props.blendMode.engine,
              );
              paintLayer(canvas, c, hidden: hidden, asClipBase: true);
              canvas.restore();
            }
            canvas
              ..saveLayer(null, Paint()..blendMode = BlendMode.dstIn)
              ..drawPicture(shape)
              ..restore();
            shape.dispose();
          }
          canvas.restore();
        }
      }
      i = j;
    }
  }

  /// [list] with its Pass Through groups opened up: their layers blend
  /// straight onto what lies beneath, as in Photoshop. A group that needs
  /// to be a picture of its own first (opacity, mask, styles, or layers
  /// clipped to it) stays one.
  /// Every pixel at full alpha, its colour kept.
  static const _opaque = ColorFilter.matrix([
    1, 0, 0, 0, 0, //
    0, 1, 0, 0, 0, //
    0, 0, 1, 0, 0, //
    0, 0, 0, 0, 255,
  ]);

  /// Whether [l] is painted from a raster of what lies beneath it: shader
  /// blend modes, and adjustment layers.
  static bool _needsBackdrop(Layer l) => l is AdjustmentLayer
      ? BlendShader.adjustProgram != null
      : BlendShader.program != null && l.props.blendMode.shaderCode != null;

  /// [_needsBackdrop], also for layers in Pass Through groups (they reach
  /// the layers beneath the group).
  static bool _needsBackdropDeep(Layer l) =>
      _needsBackdrop(l) ||
      l is GroupLayer && l.passThrough && l.children.any(_needsBackdropDeep);

  /// [img] through [layer]'s adjustments (null: none changes anything).
  static ui.Image? _adjusted(ui.Image img, AdjustmentLayer layer) {
    ui.Image? out;
    for (final e in layer.props.effects) {
      if (!e.enabled) continue;
      final op = Adjust.of(e);
      if (op == null) continue;
      final next = BlendShader.adjust(out ?? img, op);
      if (next == null) continue;
      out?.dispose();
      out = next;
    }
    return out;
  }

  /// Draws, over [area], [current] mixed toward [adjusted] by [layer]'s
  /// opacity × fill and mask (Photoshop's adjustment layer): exact for
  /// any alpha, as current·(1 − k) + adjusted·k.
  void _mixAdjusted(
    Canvas c,
    AdjustmentLayer layer,
    Rect area,
    ui.Image current,
    void Function(Canvas c) adjusted,
  ) {
    final p = layer.props;
    final k = (p.opacity * p.fillOpacity).clamp(0.0, 1.0);
    final src = Rect.fromLTWH(
      0,
      0,
      current.width.toDouble(),
      current.height.toDouble(),
    );
    final img = Paint()..filterQuality = FilterQuality.medium;
    if (k >= 1 && !p.hasMask) {
      adjusted(c);
      return;
    }
    void weight(BlendMode mode) {
      c.saveLayer(area, Paint()..blendMode = mode);
      c.drawRect(area, Paint()..color = Color.fromRGBO(255, 255, 255, k));
      if (p.hasMask) _applyMask(c, layer, area);
      c.restore();
    }

    c.saveLayer(area, Paint());
    c.saveLayer(area, Paint());
    c.drawImageRect(current, src, area, img);
    weight(BlendMode.dstOut);
    c.restore();
    c.saveLayer(area, Paint()..blendMode = BlendMode.plus);
    adjusted(c);
    weight(BlendMode.dstIn);
    c.restore();
    c.restore();
  }

  /// A Pass Through group whose layers can blend straight onto the canvas.
  static bool _flatPass(Layer l, bool Function(Layer) shown) {
    if (l is! GroupLayer || !l.passThrough || !shown(l)) return false;
    final p = l.props;
    if (p.clip || p.opacity < 1 || p.fillOpacity < 1 || p.hasMask) {
      return false;
    }
    if (p.effects.any((e) => e.enabled)) return false;
    if (p.stroke?.visible ?? false) return false;
    final kids = l.children;
    return kids.isNotEmpty && !kids.first.props.clip;
  }

  static List<Layer> _passThrough(
    List<Layer> list,
    bool Function(Layer) shown,
  ) {
    bool opens(int i) =>
        _flatPass(list[i], shown) &&
        !(i + 1 < list.length && list[i + 1].props.clip);

    var any = false;
    for (var i = 0; i < list.length && !any; i++) {
      any = opens(i);
    }
    if (!any) return list;
    return [
      for (var i = 0; i < list.length; i++)
        if (opens(i))
          ..._passThrough((list[i] as GroupLayer).children, shown)
        else
          list[i],
    ];
  }

  /// [paintLayers] for lists with shader blend modes (Dissolve, Linear
  /// Burn, Vivid Light, … and Photoshop's exact Soft Light): what lies
  /// beneath is rasterized, and each such layer (with anything clipped to
  /// it) is composited onto it by the blend shader.
  void _paintLayersBlended(
    Canvas canvas,
    List<Layer> list,
    Set<String> hidden,
    void Function(Canvas canvas)? under,
    Rect? area, [
    Object? underKey,
  ]) {
    bool shown(Layer l) => l.props.visible && !hidden.contains(l.id);
    // The area the backdrop covers: the given one (the document), or the
    // layers' own bounds (inside groups), within the canvas clip.
    var r = area;
    if (r == null) {
      for (final l in list) {
        if (!shown(l) || l is AdjustmentLayer) continue;
        final b = layerDocumentBounds(l).inflate(64);
        r = r == null ? b : r.expandToInclude(b);
      }
    }
    if (r == null) return;
    final clip = canvas.getLocalClipBounds();
    if (clip.isFinite) r = r.intersect(clip);
    if (r.isEmpty) return;
    final m = canvas.getTransform();
    final ts = math.sqrt(m[0] * m[0] + m[1] * m[1]);
    var res = math.max(pixelScale, ts).clamp(0.05, 8.0);
    res = math.min(res, 4096 / math.max(r.width, r.height));
    final w = math.max(1, (r.width * res).ceil());
    final h = math.max(1, (r.height * res).ceil());
    final area0 = r;

    ui.Image raster(void Function(Canvas c) draw) {
      final rec = ui.PictureRecorder();
      final c = Canvas(rec)
        ..scale(w / area0.width, h / area0.height)
        ..translate(-area0.left, -area0.top);
      draw(c);
      final pic = rec.endRecording();
      final img = pic.toImageSync(w, h);
      pic.dispose();
      return img;
    }

    // Everything painted so far, as one picture. Units are painted into it
    // only once known to be needed: a reused blend result already holds
    // everything beneath it (painting it anyway cost seconds per frame on
    // big projects).
    var acc = ui.PictureRecorder();
    var accCanvas = Canvas(acc);
    var underPending = under != null;
    final pending = <List<Layer>>[];
    void flush() {
      if (underPending) under!(accCanvas);
      underPending = false;
      for (final u in pending) {
        paintLayers(accCanvas, u, hidden: hidden);
      }
      pending.clear();
    }

    var i = 0;
    while (i < list.length) {
      final base = list[i];
      var j = i + 1;
      while (j < list.length && list[j].props.clip) {
        j++;
      }
      final unit = list.sublist(i, j);
      final adjusting = BlendShader.adjustProgram != null;
      final adjustBase =
          adjusting && base is AdjustmentLayer && !base.props.clip;
      final clippedAdjust =
          adjusting &&
          unit
              .skip(1)
              .any(
                (x) => x is AdjustmentLayer && shown(x) && x.props.opacity > 0,
              );
      final code = BlendShader.program == null
          ? null
          : base.props.blendMode.shaderCode;
      if (!shown(base) ||
          base.props.opacity <= 0 ||
          (code == null && !adjustBase && !clippedAdjust)) {
        pending.add(unit);
      } else {
        // On screen, reuse the blended result while nothing under it (or
        // the unit itself) changed: editing layers above a Linear Light
        // layer used to re-read and re-blend the whole backdrop per frame.
        final key = cache != null && (under == null || underKey != null)
            ? _BlendKey(
                list.sublist(0, j),
                hidden,
                // Pictures drawn before an image or font was ready are
                // stale once it is: a Soft Light layer stayed invisible
                // until something else changed.
                (underKey, assets.revision, TextLayoutCache.generation),
                area0,
                w,
                h,
              )
            : null;
        final reuse = key == null ? null : _blendCache[key];
        if (reuse != null) {
          pending.clear();
          underPending = false;
          acc.endRecording().dispose();
          acc = ui.PictureRecorder();
          accCanvas = Canvas(acc)
            ..drawImageRect(
              reuse,
              Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
              area0,
              Paint()..filterQuality = FilterQuality.medium,
            );
          i = j;
          continue;
        }
        flush();
        final below = acc.endRecording();
        final dst = raster((c) => c.drawPicture(below));
        final full = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
        final imgPaint = Paint()..filterQuality = FilterQuality.medium;
        // [adj] blended onto [cur] in [mode], keeping [cur]'s alpha.
        void blended(Canvas c, ui.Image cur, ui.Image adj, PixBlendMode mode) {
          if (mode == PixBlendMode.normal) {
            c.drawImageRect(adj, full, area0, imgPaint);
            return;
          }
          c
            ..saveLayer(area0, Paint())
            ..drawImageRect(cur, full, area0, imgPaint)
            ..saveLayer(area0, Paint()..blendMode = mode.engine)
            ..drawImageRect(adj, full, area0, imgPaint)
            ..restore()
            ..saveLayer(area0, Paint()..blendMode = BlendMode.dstIn)
            ..drawImageRect(cur, full, area0, imgPaint)
            ..restore()
            ..restore();
        }

        // [cur] through adjustment layer [a]: a new image.
        ui.Image adjust(ui.Image cur, AdjustmentLayer a) {
          final adj = _adjusted(cur, a);
          if (adj == null) {
            return raster((c) => c.drawImageRect(cur, full, area0, imgPaint));
          }
          final out = raster(
            (c) => _mixAdjusted(
              c,
              a,
              area0,
              cur,
              (c) => blended(c, cur, adj, a.props.blendMode),
            ),
          );
          adj.dispose();
          return out;
        }

        final clipped = [
          for (final x in unit.skip(1))
            if (shown(x)) x,
        ];
        final ui.Image out;
        if (adjustBase) {
          // An adjustment layer: what lies beneath, adjusted; layers
          // clipped to it show through its mask, within what is beneath.
          var cur = adjust(dst, base);
          final pending = <Layer>[];
          void flush() {
            if (pending.isEmpty) return;
            final prev = cur;
            final layers = List.of(pending);
            pending.clear();
            cur = raster((c) {
              c.drawImageRect(prev, full, area0, imgPaint);
              c.saveLayer(area0, Paint());
              for (final x in layers) {
                paintLayer(c, x, hidden: hidden);
              }
              if (base.props.hasMask) _applyMask(c, base, area0);
              // An adjustment layer's shape is what lies beneath it.
              c
                ..saveLayer(area0, Paint()..blendMode = BlendMode.dstIn)
                ..drawImageRect(dst, full, area0, imgPaint)
                ..restore()
                ..restore();
            });
            prev.dispose();
          }

          for (final x in clipped) {
            if (x is AdjustmentLayer) {
              // Adjustments clipped to it follow it, in order.
              flush();
              final prev = cur;
              cur = adjust(prev, x);
              prev.dispose();
            } else {
              pending.add(x);
            }
          }
          flush();
          out = cur;
        } else {
          // The unit on its own, in Normal mode; adjustment layers clipped
          // to it change the base (and the layers clipped below them).
          var src = raster(
            (c) => paintLayer(c, base, hidden: hidden, asClipBase: true),
          );
          final pending = <Layer>[];
          void flush() {
            if (pending.isEmpty) return;
            final prev = src;
            final layers = List.of(pending);
            pending.clear();
            src = raster((c) {
              c
                ..saveLayer(null, Paint())
                ..drawImageRect(prev, full, area0, imgPaint)
                ..saveLayer(null, Paint()..blendMode = BlendMode.srcATop);
              for (final x in layers) {
                paintLayer(c, x, hidden: hidden);
              }
              c
                ..restore()
                ..restore();
            });
            prev.dispose();
          }

          for (final x in clipped) {
            if (adjusting && x is AdjustmentLayer) {
              flush();
              final prev = src;
              src = adjust(prev, x);
              prev.dispose();
            } else {
              pending.add(x);
            }
          }
          flush();
          if (code != null) {
            out = BlendShader.composite(src, dst, code, base.id.hashCode);
          } else {
            out = raster((c) {
              c
                ..drawImageRect(dst, full, area0, imgPaint)
                ..drawImageRect(
                  src,
                  full,
                  area0,
                  Paint()
                    ..filterQuality = FilterQuality.medium
                    ..blendMode = base.props.blendMode.engine,
                );
            });
          }
          src.dispose();
        }
        dst.dispose();
        below.dispose();
        if (key != null) {
          _blendCache.remove(key)?.dispose();
          _blendCache[key] = out;
          // Disposing only drops this handle: pictures already holding the
          // image keep it alive until they are drawn. Leaving big images to
          // the garbage collector filled the GPU memory while dragging.
          while (_blendCache.length > 3) {
            _blendCache.remove(_blendCache.keys.first)?.dispose();
          }
        }
        acc = ui.PictureRecorder();
        accCanvas = Canvas(acc)
          ..drawImageRect(
            out,
            Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
            area0,
            Paint()..filterQuality = FilterQuality.medium,
          );
      }
      i = j;
    }
    flush();
    final picture = acc.endRecording();
    canvas.drawPicture(picture);
  }

  /// The layer last found changing every frame, and whether the layer
  /// being painted is drawn in draft quality.
  static String? _hotLayer;
  static bool _draft = false;

  /// Recent shader-blended results (see [_paintLayersBlended]).
  static final LinkedHashMap<_BlendKey, ui.Image> _blendCache = LinkedHashMap();

  /// Paints one layer (and, for groups, its subtree). With [asClipBase] the
  /// layer's blend mode is skipped because the enclosing clip group applies
  /// it to the combined result.
  ///
  /// Like Photoshop, each layer style is composited onto the layers beneath
  /// with its own blend mode (a Multiply shadow darkens what is under it),
  /// in order: shadows, outer glows, 3D, the layer itself (with its inner
  /// effects, in the layer's blend mode), stroke, bevel.
  void paintLayer(
    Canvas canvas,
    Layer layer, {
    Set<String> hidden = const {},
    bool asClipBase = false,
  }) {
    final props = layer.props;
    if (props.opacity <= 0) return;
    // Adjustment layers change what is beneath them (paintLayers).
    if (layer is AdjustmentLayer) return;
    final blend = asClipBase ? BlendMode.srcOver : props.blendMode.engine;

    if (cache != null && layer is! GroupLayer && _isExpensive(layer)) {
      final hit = _cachedBitmap(layer, blend);
      if (hit != null) {
        final t = props.transform;
        final dst = hit.rect.shift(Offset(t.x, t.y));
        for (final part in hit.parts) {
          final img = part.image;
          canvas.drawImageRect(
            img,
            Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
            dst,
            Paint()
              ..color = Color.fromRGBO(
                0,
                0,
                0,
                (props.opacity * part.alpha).clamp(0.0, 1.0),
              )
              ..blendMode = part.mode
              ..filterQuality = FilterQuality.medium
              ..isAntiAlias = true,
          );
        }
        return;
      }
    }

    // A layer changing every frame (a 3D slider, a turn) is drawn in draft
    // quality until it rests, as Photoshop does while dragging.
    final draft = cache != null && _hotLayer == layer.id;
    _draft = draft;
    final plan = _plan(layer, hidden);
    canvas.save();
    props.transform.applyTo(canvas);
    plan.paint(canvas, blend: blend, opacity: props.opacity);
    _draft = false;
    canvas.restore();
    plan.dispose();
  }

  static double _groundOf(Layer layer, Rect local) {
    if (layer is TextLayer && layer.curve == 0) {
      final p = TextLayoutCache.instance.fill(layer);
      final lines = p.computeLineMetrics();
      if (lines.isNotEmpty) return -p.height / 2 + lines.last.baseline;
    }
    return local.bottom;
  }

  /// Flattens what follows towards the line y = [bottom] (a floor shadow).
  static void _squash(Canvas canvas, double squash, double bottom) {
    if (squash <= 0) return;
    canvas
      ..translate(0, bottom)
      ..scale(1, 1 - squash)
      ..translate(0, -bottom);
  }

  /// Everything [layer] draws, as parts in layer space (see [paintLayer]).
  /// Dispose the plan once its parts are painted.
  _LayerPlan _plan(Layer layer, Set<String> hidden) {
    final props = layer.props;
    List<double>? matrix;
    final overlays = <(LayerEffect, PixFill)>[];
    var blur = 0.0;
    final shadows = <ShadowSpec>[];
    final inners = <ShadowSpec>[];
    final bevels = <BevelParams>[];
    final extrudes = <(LayerEffect, ExtrudeSpec)>[];
    final satins = <SatinSpec>[];
    final glows = <(LayerEffect, GlowParams)>[];
    // Shadows with Spread / Choke: masks from the glow engine.
    final spreadShadows = <(LayerEffect, ShadowSpec)>[];
    final local = layerLocalRect(layer);
    // Once any Color Fill paints as an overlay (a gradient, a pattern or
    // a blend mode), every Color Fill does, so they stack in order.
    // So do they when Fill opacity or the layer's blend mode must leave
    // them out (Photoshop fades and blends a layer's paint without them).
    final strict =
        !props.blendInterior &&
        (props.fillOpacity < 1 || props.blendMode != PixBlendMode.normal);
    final overlayFills = props.effects.any(
      (e) => e.enabled && e.type == 'colorFill' && (strict || _isOverlay(e)),
    );
    for (final e in props.effects) {
      if (!e.enabled) continue;
      if (e.type == 'glow' || e.type == 'innerGlow') {
        final g = GlowParams.of(e);
        if (g.size > 0 && g.opacity > 0) glows.add((e, g));
        continue;
      }
      if (e.type == 'bevel') {
        bevels.add(BevelParams.of(e));
        continue;
      }
      if (e.type == 'satin') {
        satins.add(SatinSpec.of(e));
        continue;
      }
      final def = _fx[e.type];
      if (def == null || def.filter != null) continue;
      if ((e.type == 'shadow' || e.type == 'innerShadow') &&
          e.number('spread', 0) > 0) {
        final spec = (def.shadow ?? def.inner)?.call(e);
        if (spec != null) spreadShadows.add((e, spec));
        continue;
      }
      if (e.type == 'colorFill' && overlayFills) {
        overlays.add((
          e,
          colorFillOverlay(e) ??
              PixFill.color(e.color('color', const Color(0xFFFF4D6D))),
        ));
        continue;
      }
      final m = def.colorMatrix?.call(e);
      if (m != null) {
        matrix = matrix == null ? m : ColorMatrix.concat(matrix, m);
      }
      blur += def.blurSigma?.call(e) ?? 0;
      if (def.shadow?.call(e) case final s?) shadows.add(s);
      if (def.inner?.call(e) case final s?) inners.add(s);
      if (def.extrude?.call(e) case final x?) extrudes.add((e, x));
    }
    if (matrix != null && ColorMatrix.isIdentity(matrix)) matrix = null;

    final isGroup = layer is GroupLayer;
    final t = props.transform;
    final ms = _minScale(t);
    final src = _ShapeSource.of(this, layer, hidden);
    var margin = blur * 3 + src.reach;
    for (final s in shadows) {
      margin = math.max(margin, s.blur * 3 + s.offset.distance / ms);
    }
    for (final b in bevels) {
      margin = math.max(margin, b.reach + 2);
    }
    for (final (_, x) in extrudes) {
      margin = math.max(margin, _extrudeReach(x, local, ms) + 4);
    }
    for (final s in satins) {
      margin = math.max(margin, s.size * 1.5 + s.distance / ms);
    }
    for (final (_, g) in glows) {
      margin = math.max(margin, g.reach + 2);
    }
    for (final (_, sp) in spreadShadows) {
      margin = math.max(margin, sp.blur * 1.5 + sp.offset.distance / ms + 4);
    }
    final stroke = !isGroup && (props.stroke?.visible ?? false)
        ? props.stroke
        : null;
    // Outer effects start from the stroke's edge.
    if (stroke != null) margin += stroke.outside + 2;
    // Children of a group may carry their own effects, so a group's layer
    // is left unbounded rather than risk clipping them.
    final Rect? layerBounds = isGroup ? null : local.inflate(margin + 2);

    // Photoshop's "Layer Mask Hides Effects": styles come from the whole
    // layer and the mask is applied to the finished result.
    final maskAfter = props.maskHidesEffects && props.hasMask;

    // The layer's shape (filtered content with its mask) — what effects
    // derive from.
    void shape(Canvas c) => maskAfter
        ? src.draw(c)
        : _paintMasked(c, layer, hidden, layerBounds, content: src.draw);

    // Effects redraw the shape many times; stamp one pre-rendered bitmap
    // of it instead (the visible content itself stays vector).
    final passes =
        shadows.length +
        inners.length +
        satins.length * 4 +
        glows.length * 2 +
        spreadShadows.length * 2 +
        bevels.length * 4 +
        extrudes.length * 2 +
        (stroke == null ? 0 : 8);
    final stamp = !isGroup && passes >= 2
        ? _Stamp.of(layer, shape, pixelScale, extra: src.reach)
        : null;
    void effectShape(Canvas c) => stamp == null ? shape(c) : stamp.draw(c);

    // The stroke band, coloured, rendered once: exact vector outlines for
    // shapes, icons and flat text; otherwise grown from the layer's pixels.
    final band = stroke == null || stamp == null
        ? null
        : _soften(
            _bandFor(layer, stroke, stamp, local, src, shape, pixelScale),
            stroke,
            stamp,
          );

    // Outer effects (shadows, glows) follow the layer and its stroke.
    void outerShape(Canvas c) {
      effectShape(c);
      band?.draw(c);
    }

    // Styles computed in the background (bevels, precise glows…).
    final jobs =
        bevels.isEmpty &&
            spreadShadows.isEmpty &&
            glows.every((g) => g.$2.fast) &&
            extrudes.every((x) => !x.$2.lit)
        ? const <_StyleJob>[]
        : _styleJobs(layer, pixelScale, shape, band);
    final area = layerBounds ?? local.inflate(4000);
    MaskResult? jobFor(LayerEffect e) {
      for (final j in jobs) {
        if (j.effectId == e.id) return j.result;
      }
      return null;
    }

    // Effect offsets are in document space; undo rotation/scale so they
    // always fall the same way.
    Offset toLocal(Offset o) {
      final c = math.cos(-t.rotation), sn = math.sin(-t.rotation);
      return Offset(
        (o.dx * c - o.dy * sn) / (t.scaleX == 0 ? 1 : t.scaleX),
        (o.dx * sn + o.dy * c) / (t.scaleY == 0 ? 1 : t.scaleY),
      );
    }

    // Where a floor shadow meets the ground: the baseline of text (its box
    // also holds the descenders' room), else the layer's bottom edge.
    final ground =
        shadows.any((s) => s.squash > 0) ||
            spreadShadows.any((s) => s.$2.squash > 0)
        ? _groundOf(layer, local)
        : local.bottom;

    final parts = <_Part>[];
    void part(BlendMode mode, void Function(Canvas c) draw, [double a = 1]) =>
        parts.add(_Part(mode, a, draw));

    // Drop shadows.
    for (final s in shadows) {
      final lo = toLocal(s.offset);
      part(s.blend.engine, (canvas) {
        canvas.saveLayer(
          layerBounds,
          Paint()
            ..colorFilter = ColorFilter.mode(s.color, BlendMode.srcIn)
            ..imageFilter = s.blur > 0
                ? ui.ImageFilter.blur(
                    sigmaX: s.blur / 2,
                    sigmaY: s.blur / 2,
                    tileMode: TileMode.decal,
                  )
                : null,
        );
        canvas.translate(lo.dx, lo.dy);
        _squash(canvas, s.squash, ground);
        outerShape(canvas);
        canvas.restore();
      });
    }

    void spreadShadow(
      Canvas canvas,
      LayerEffect e,
      ShadowSpec sp, {
      required bool inner,
    }) {
      final r = jobFor(e);
      if (r == null) return;
      final m = r.masks[0];
      final o = toLocal(sp.offset);
      final paint = Paint()
        ..filterQuality = FilterQuality.medium
        ..colorFilter = ColorFilter.mode(sp.color, BlendMode.srcIn);
      final from = Rect.fromLTWH(0, 0, m.width.toDouble(), m.height.toDouble());
      if (!inner) {
        canvas.save();
        _squash(canvas, sp.squash, ground);
        canvas
          ..drawImageRect(m, from, r.rect.shift(o), paint)
          ..restore();
        return;
      }
      canvas
        ..saveLayer(area, Paint()..blendMode = sp.blend.engine)
        ..drawImageRect(m, from, r.rect.shift(o), paint)
        ..saveLayer(area, Paint()..blendMode = BlendMode.dstIn);
      shape(canvas);
      canvas
        ..restore()
        ..restore();
    }

    for (final (e, sp) in spreadShadows) {
      if (e.type == 'shadow') {
        part(sp.blend.engine, (c) => spreadShadow(c, e, sp, inner: false));
      }
    }

    void glow(Canvas canvas, LayerEffect e, GlowParams g, {BlendMode? mode}) {
      if (g.fast) {
        _paintGlow(
          canvas,
          g,
          area,
          g.inner ? effectShape : outerShape,
          mode: mode,
        );
        return;
      }
      final r = jobFor(e);
      if (r != null) _paintGlowMask(canvas, r, g, mode: mode);
    }

    // Outer glows above drop shadows (Photoshop's order).
    for (final (e, g) in glows) {
      if (!g.inner) {
        part(g.blend.engine, (c) => glow(c, e, g, mode: BlendMode.srcOver));
      }
    }

    // 3D extrusions. Rotated in 3D, a solid facing away from the viewer
    // shows its back: then the extrusion covers the layer instead.
    // The solid is the whole outline — the layer and its stroke — as in
    // Photoshop; extruding the bare shape left a thick outside stroke
    // covering most of the depth.
    final extrudeStamp = extrudes.isEmpty
        ? null
        : band != null
        ? _Stamp.of(
            layer,
            outerShape,
            pixelScale,
            extra: src.reach + stroke!.outside,
          )
        : (stamp ?? _Stamp.of(layer, shape, pixelScale, extra: src.reach));
    final solid = t.hasTilt;
    final facing = !solid || t.axes.$3[2] >= 0;
    final lateParts = <_Part>[];
    for (final (e, x) in extrudes) {
      final p = _Part(
        BlendMode.srcOver,
        1,
        (c) => _paintExtrude(
          c,
          x,
          layer,
          layerBounds,
          toLocal,
          extrudeStamp!,
          normals: jobFor(e),
          content: band != null ? outerShape : shape,
        ),
      );
      facing ? parts.add(p) : lateParts.add(p);
    }

    final hasInner =
        inners.isNotEmpty ||
        spreadShadows.any((x) => x.$1.type == 'innerShadow') ||
        satins.isNotEmpty ||
        glows.any((g) => g.$2.inner);
    // Fill opacity fades the layer's own pixels only. With "Blend interior
    // effects as group" the inner effects fade with them; otherwise they
    // keep full strength, clipped to the unfaded shape (Photoshop).
    final fill = props.fillOpacity.clamp(0.0, 1.0);
    final faded = fill < 1;
    final interiorFades = faded && props.blendInterior;

    void plainContent(Canvas canvas) {
      if (matrix != null || blur > 0) {
        canvas.saveLayer(
          layerBounds,
          Paint()
            ..colorFilter = matrix == null ? null : ColorFilter.matrix(matrix)
            ..imageFilter = blur > 0
                ? ui.ImageFilter.blur(
                    sigmaX: blur,
                    sigmaY: blur,
                    tileMode: TileMode.decal,
                  )
                : null,
        );
        shape(canvas);
        canvas.restore();
      } else {
        shape(canvas);
      }
    }

    BlendMode overlayMode(LayerEffect e) =>
        switch (e.number('mode', 0).round()) {
          1 => BlendMode.color,
          2 => BlendMode.multiply,
          _ => colorFillBlend(e).engine,
        };
    Paint overlayPaint(LayerEffect e, PixFill f) {
      final paint = f.applyTo(Paint(), local);
      final amount = e.number('amount', 1).clamp(0.0, 1.0);
      return paint
        ..color = paint.color.withValues(alpha: paint.color.a * amount);
    }

    // Photoshop's Color / Gradient / Pattern Overlay. With the layer in a
    // blend mode (and Blend Interior Effects off) they blend with what lies
    // under the layer, not with the layer itself: their own parts below.
    final separateOverlays =
        overlays.isNotEmpty &&
        props.blendMode != PixBlendMode.normal &&
        !props.blendInterior;
    final bodyOverlays = separateOverlays
        ? const <(LayerEffect, PixFill)>[]
        : overlays;

    void content(Canvas canvas) {
      if (bodyOverlays.isNotEmpty) {
        // The fill laid over the pixels in its mode, then cut back to the
        // layer's own alpha.
        canvas.saveLayer(layerBounds, Paint());
        plainContent(canvas);
        for (final (e, f) in bodyOverlays) {
          final mode = overlayMode(e);
          canvas.drawRect(
            local,
            overlayPaint(
              e,
              f,
            )..blendMode = mode == BlendMode.srcOver ? BlendMode.srcATop : mode,
          );
        }
        canvas.saveLayer(layerBounds, Paint()..blendMode = BlendMode.dstIn);
        plainContent(canvas);
        canvas
          ..restore()
          ..restore();
        return;
      }
      plainContent(canvas);
    }

    /// The overlays over the layer's own region, at full strength: over
    /// paint faded by Fill opacity, or alone as their own parts.
    void overlaysOver(Canvas canvas, List<(LayerEffect, PixFill)> list) {
      for (final (e, f) in list) {
        canvas.saveLayer(layerBounds, Paint()..blendMode = overlayMode(e));
        plainContent(canvas);
        canvas.drawRect(local, overlayPaint(e, f)..blendMode = BlendMode.srcIn);
        canvas.restore();
      }
    }

    void innerEffects(Canvas canvas, {required bool clipToShape}) {
      // Satin sits beneath inner glows and shadows (Photoshop's order).
      for (final s in satins) {
        _paintSatin(canvas, s, area, toLocal(s.offset), effectShape);
      }
      // Then inner glows, then inner shadows.
      for (final (e, g) in glows) {
        if (g.inner) glow(canvas, e, g);
      }
      for (final s in inners) {
        _paintInner(
          canvas,
          toLocal(s.offset),
          s.blur,
          s.color,
          area,
          shape,
          clipToShape: clipToShape,
          mode: s.blend.engine,
        );
      }
      for (final (e, sp) in spreadShadows) {
        if (e.type == 'innerShadow') {
          spreadShadow(canvas, e, sp, inner: true);
        }
      }
    }

    // The layer itself with its interior effects, in the layer's mode.
    final fadePaint = Paint()..color = Color.fromRGBO(0, 0, 0, fill);
    parts.add(
      _Part(BlendMode.srcOver, 1, body: true, (canvas) {
        if (!faded || interiorFades) {
          // Content and inner effects together (faded as one when needed).
          if (faded) canvas.saveLayer(layerBounds, fadePaint);
          if (hasInner) canvas.saveLayer(layerBounds, Paint());
          content(canvas);
          if (hasInner) {
            innerEffects(canvas, clipToShape: false);
            canvas.restore();
          }
          if (faded) canvas.restore();
        } else {
          // Fill opacity fades the layer's own paint, not its overlays.
          canvas.saveLayer(layerBounds, fadePaint);
          plainContent(canvas);
          canvas.restore();
          overlaysOver(canvas, bodyOverlays);
          if (hasInner) {
            canvas.saveLayer(layerBounds, Paint());
            innerEffects(canvas, clipToShape: true);
            canvas.restore();
          }
        }
      }),
    );

    if (separateOverlays) {
      for (final (e, f) in overlays) {
        part(overlayMode(e), (c) {
          c.saveLayer(layerBounds, Paint());
          plainContent(c);
          c.drawRect(local, overlayPaint(e, f)..blendMode = BlendMode.srcIn);
          c.restore();
        });
      }
    }

    // A 3D-rotated extrusion lights its front face too.
    if (solid && facing) {
      for (final (_, x) in extrudes) {
        if (!x.lit) continue;
        final l = _lightVector(x);
        final az = t.axes.$3;
        final f =
            x.ambient +
            x.intensity *
                math.max(0.0, az[0] * l[0] + az[1] * l[1] + az[2] * l[2]);
        if (f >= 0.995) continue;
        final g = (f.clamp(0.0, 1.0) * 255).round();
        part(BlendMode.multiply, (c) {
          c.saveLayer(
            layerBounds,
            Paint()
              ..colorFilter = ColorFilter.mode(
                Color.fromARGB(255, g, g, g),
                BlendMode.srcIn,
              ),
          );
          effectShape(c);
          c.restore();
        });
      }
    }

    // Stroke on top, with its own opacity and blend mode; Fill opacity
    // does not fade it.
    if (band != null) {
      part(
        stroke!.blend.engine,
        (c) => band.draw(
          c,
          Offset.zero,
          Paint()..filterQuality = FilterQuality.medium,
        ),
        stroke.opacity.clamp(0.0, 1.0),
      );
    }

    // Bevel & Emboss on top: shadow and highlight layers from the bevel
    // engine, each with its own blend mode (computed in the background;
    // the canvas repaints when they are ready).
    for (final job in jobs) {
      final r = job.result;
      final q = job.bevel;
      if (r == null || q == null) continue;
      final hl = r.masks[0], sh = r.masks[1];
      final from = Rect.fromLTWH(
        0,
        0,
        sh.width.toDouble(),
        sh.height.toDouble(),
      );
      void mask(Canvas c, ui.Image img, Color color, double opacity) =>
          c.drawImageRect(
            img,
            from,
            r.rect,
            Paint()
              ..filterQuality = FilterQuality.medium
              ..colorFilter = ColorFilter.mode(
                color.withValues(alpha: color.a * opacity),
                BlendMode.srcIn,
              ),
          );
      part(q.shadowMode.engine, (c) => mask(c, sh, q.shadow, q.shadowOpacity));
      part(
        q.highlightMode.engine,
        (c) => mask(c, hl, q.highlight, q.highlightOpacity),
      );
    }

    parts.addAll(lateParts);
    return _LayerPlan(
      parts,
      layerBounds,
      isolate: isGroup || maskAfter,
      applyMask: maskAfter ? (c) => _applyMask(c, layer, layerBounds) : null,
      onDispose: () {
        band?.dispose();
        if (!identical(extrudeStamp, stamp)) extrudeStamp?.dispose();
        stamp?.dispose();
        src.dispose();
      },
    );
  }

  /// The layer styles of [layer] computed in the background — bevels and
  /// glows the GPU cannot draw exactly — with their cache keys and the
  /// best result at hand: the exact one, else a quick low-resolution
  /// preview, else the last result for the same effect (so a style never
  /// vanishes while a slider moves). Missing work is started from the
  /// layer's shape (plus its stroke for outer glows; the stroke alone for
  /// Stroke Emboss) rendered at the job's resolution; with [now] (export)
  /// it runs at once, at full resolution only.
  List<_StyleJob> _styleJobs(
    Layer layer,
    double pixelScale,
    void Function(Canvas) shape,
    _Stamp? band, {
    bool start = true,
    bool now = false,
  }) {
    final jobs = <_StyleJob>[];
    final local = layerLocalRect(layer);
    final strokeOut = layer.props.stroke?.visible ?? false
        ? layer.props.stroke!.outside
        : 0.0;
    for (final e in layer.props.effects) {
      if (!e.enabled) continue;
      if (e.type == 'bevel') {
        final p = BevelParams.of(e);
        if (p.size <= 0) continue;
        final emboss = p.kind == BevelKind.strokeEmboss;
        if (emboss && band == null && start) continue;
        final box = (emboss && band != null ? band.rect : local).inflate(
          p.reach + 4,
        );
        // Texture heights ride along in the red channel.
        final tile = p.texture == null
            ? null
            : Patterns.tile(
                p.texture!,
                fg: const Color(0xFFFFFFFF),
                bg: const Color(0xFF000000),
              );
        final job = _job(
          layer: layer,
          effect: e,
          box: box,
          capBox: local.inflate(p.reach + strokeOut + 4),
          pixelScale: pixelScale,
          shapeKey: _bevelShape(layer, emboss),
          computeKey: p.computeKey,
          draw: (c) {
            if (emboss) {
              band!.draw(c);
            } else {
              shape(c);
            }
            if (tile != null) {
              final k = p.textureScale;
              c.drawRect(
                box,
                Paint()
                  ..blendMode = BlendMode.srcATop
                  ..shader = ImageShader(
                    tile,
                    TileMode.repeated,
                    TileMode.repeated,
                    Float64List.fromList([
                      k, 0, 0, 0, //
                      0, k, 0, 0, //
                      0, 0, 1, 0, //
                      0, 0, 0, 1, //
                    ]),
                  ),
              );
            }
          },
          compute: (r) => BevelEngine.job(p, r),
          start: start,
          now: now,
        );
        if (job != null) jobs.add(job..bevel = p);
      } else if ((e.type == 'shadow' || e.type == 'innerShadow') &&
          e.number('spread', 0) > 0) {
        final inner = e.type == 'innerShadow';
        final p = GlowParams.shadow(
          inner: inner,
          blur: e.number('blur', inner ? 10 : 16).clamp(0.0, 1000.0),
          spread: e.number('spread', 0).clamp(0, 100) / 100,
        );
        final base = !inner && band != null
            ? band.rect.expandToInclude(local)
            : local;
        // Inner shadows move the mask, so it covers the move as well.
        final dist = inner ? e.number('distance', 8).abs() : 0.0;
        final job = _job(
          layer: layer,
          effect: e,
          box: base.inflate(p.size + dist + 4),
          capBox: local.inflate(p.size + dist + (inner ? 0 : strokeOut) + 4),
          pixelScale: pixelScale,
          shapeKey: _bevelShape(layer, !inner),
          computeKey: p.computeKey,
          draw: (c) {
            shape(c);
            if (!inner) band?.draw(c);
          },
          compute: (r) => GlowEngine.job(p, r),
          start: start,
          now: now,
        );
        if (job != null) jobs.add(job);
      } else if (e.type == 'extrude' && ExtrudeSpec.of(e).lit) {
        // Side normals: smooth, so a modest resolution is plenty. The
        // stroke is part of the solid (see the extrusion's stamp).
        final box = local.inflate(4 + (band == null ? 0 : strokeOut));
        final job = _job(
          layer: layer,
          effect: e,
          box: box,
          capBox: box,
          pixelScale: math.min(
            pixelScale,
            512 /
                math.max(1, box.longestSide) /
                math.max(
                  0.01,
                  math.max(
                    layer.props.transform.scaleX.abs(),
                    layer.props.transform.scaleY.abs(),
                  ),
                ),
          ),
          shapeKey: _bevelShape(layer, band != null),
          computeKey: 'normals',
          draw: (c) {
            shape(c);
            band?.draw(c);
          },
          compute: (_) => ExtrudeEngine.normals(),
          start: start,
          now: now,
        );
        if (job != null) jobs.add(job);
      } else if (e.type == 'glow' || e.type == 'innerGlow') {
        final p = GlowParams.of(e);
        if (p.fast || p.size <= 0) continue;
        final outer = !p.inner;
        final base = outer && band != null
            ? band.rect.expandToInclude(local)
            : local;
        final job = _job(
          layer: layer,
          effect: e,
          box: base.inflate(p.reach + 4),
          capBox: local.inflate(p.reach + (outer ? strokeOut : 0) + 4),
          pixelScale: pixelScale,
          shapeKey: _bevelShape(layer, outer),
          computeKey: p.computeKey,
          draw: (c) {
            shape(c);
            if (outer) band?.draw(c);
          },
          compute: (r) => GlowEngine.job(p, r),
          start: start,
          now: now,
        );
        if (job != null) jobs.add(job..glow = p);
      }
    }
    return jobs;
  }

  /// One background style job (see [_styleJobs]).
  _StyleJob? _job({
    required Layer layer,
    required LayerEffect effect,
    required Rect box,
    required Rect capBox,
    required double pixelScale,
    required Object shapeKey,
    required Object computeKey,
    required void Function(Canvas c) draw,
    required MaskCompute Function(double res) compute,
    required bool start,
    required bool now,
    double maxSide = 1536,
  }) {
    if (box.isEmpty || !box.isFinite) return null;
    final t = layer.props.transform;
    // Resolution in quarter-octave buckets (at most ~19% above what the
    // screen needs, so work stays close to the minimum); capped for speed
    // by a box that does not depend on the stroke band being at hand, so
    // every caller agrees on the key.
    final want = (pixelScale * math.max(t.scaleX.abs(), t.scaleY.abs())).clamp(
      1 / 16,
      8.0,
    );
    var res = math
        .pow(2, (math.log(want) / math.ln2 * 4).ceil() / 4)
        .toDouble();
    final longest = math.max(capBox.width, capBox.height);
    res = math.min(res, maxSide / longest);
    final key = (effect.type, shapeKey, computeKey, res);
    final cache = MaskJobCache.instance;
    final slot = (effect.type, layer.id, effect.id);

    ui.Image alphaAt(double r) {
      final w = math.max(1, (box.width * r).ceil());
      final h = math.max(1, (box.height * r).ceil());
      final recorder = ui.PictureRecorder();
      final c = Canvas(recorder)
        ..scale(w / box.width, h / box.height)
        ..translate(-box.left, -box.top)
        ..saveLayer(box, Paint());
      draw(c);
      c.restore();
      final pic = recorder.endRecording();
      final img = pic.toImageSync(w, h);
      pic.dispose();
      return img;
    }

    var result = cache.lookup(key);
    final exact = result != null;
    if (result == null) {
      final pixels = box.width * box.height * res * res;
      if (now || pixels <= _livePixels) {
        // Small enough to compute at full resolution on every change:
        // the last result stays sharp on screen until the next lands.
        if (start && !cache.isPending(key)) {
          cache.request(
            key,
            slot,
            alphaAt(res),
            box,
            compute(res),
            lane: now ? MaskLane.now : MaskLane.preview,
          );
        }
        result = now ? null : cache.latest(slot);
      } else {
        // Big: a quick version at a reduced (but not blurry) resolution
        // follows sliders live; full resolution once they rest.
        final pres = res * math.sqrt(_livePixels / pixels);
        final pkey = (effect.type, shapeKey, computeKey, pres);
        final quick = cache.lookup(pkey);
        if (start) {
          if (quick == null && !cache.isPending(pkey)) {
            cache.request(
              pkey,
              slot,
              alphaAt(pres),
              box,
              compute(pres),
              lane: MaskLane.preview,
            );
          }
          if (!cache.isPending(key)) {
            cache.request(
              key,
              slot,
              alphaAt(res),
              box,
              compute(res),
              lane: MaskLane.full,
            );
          }
        }
        result = quick ?? cache.latest(slot);
      }
    }
    // A previous result (other size or settings) shows while the new one
    // computes: fitted to the current box, so a resized layer's bevel or
    // glow stays on the layer instead of where the old box was.
    if (result != null && !exact && result.rect != box) {
      result = MaskResult(result.masks, box);
    }
    return _StyleJob(key, result, exact: exact, effectId: effect.id);
  }

  /// Background styles up to this many pixels recompute at full
  /// resolution live; bigger ones show a reduced version while editing.
  static const _livePixels = 640000.0;

  /// What a bevel's shape depends on: the layer without its placement and
  /// its other effects.
  Layer _bevelShape(Layer l, bool withStroke) {
    final filters = [
      for (final e in l.props.effects)
        if (e.enabled && _fx[e.type]?.filter != null) e,
    ];
    final t = l.props.transform;
    return l.withProps(
      l.props.copyWith(
        // Pixel filters work in document pixels (a blur of 20 px stays 20 px
        // when the layer is scaled), so their shape depends on the scale,
        // rotation and skew — only the position never matters.
        transform: filters.isEmpty
            ? const LayerTransform()
            : t.copyWith(x: 0, y: 0),
        opacity: 1,
        blendMode: PixBlendMode.normal,
        clip: false,
        // Pixel filters change the shape; styles do not.
        effects: filters,
        fillOpacity: 1,
        clearStroke: !withStroke,
      ),
    );
  }

  /// Computes every background style (bevels, precise glows…) [layers]
  /// need at [pixelScale] (export awaits this so nothing is missing).
  Future<void> prepareStyles(Iterable<Layer> layers, double pixelScale) async {
    final leaves = <Layer>[];
    final smart = <SmartObjectLayer>[];
    void walk(Iterable<Layer> list) {
      for (final l in list) {
        l is GroupLayer ? walk(l.children) : leaves.add(l);
        if (l is SmartObjectLayer) smart.add(l);
      }
    }

    walk(layers);
    // Styles inside smart objects render at the object's own scale.
    for (final so in smart) {
      final t = so.props.transform;
      final k = pixelScale * math.max(t.scaleX.abs(), t.scaleY.abs());
      await DocumentRenderer(
        assets,
        effects: effects,
        pixelScale: k,
      ).prepareStyles(so.content.layers, k);
    }
    // Strokes first: other styles (Stroke Emboss…) start from their band.
    final strokes = <Future<void>>[];
    for (final l in leaves) {
      final s = l.props.stroke;
      if (s == null || !s.visible || s.bursts) continue;
      final src = _ShapeSource.of(this, l, const {});
      final maskAfter = l.props.maskHidesEffects && l.props.hasMask;
      void shape(Canvas c) => maskAfter
          ? src.draw(c)
          : _paintMasked(c, l, const {}, null, content: src.draw);
      if (src.reach > 0 || !_hasVectorOutline(l)) {
        final job = _strokeJob(l, s, shape, pixelScale, now: true);
        if (job != null) strokes.add(MaskJobCache.instance.wait(job.key));
      }
      src.dispose();
    }
    await Future.wait(strokes);

    final waits = <Future<void>>[];
    for (final l in leaves) {
      if (!l.props.effects.any((e) => e.enabled && _isSlowStyle(e))) {
        continue;
      }
      final src = _ShapeSource.of(this, l, const {});
      final maskAfter = l.props.maskHidesEffects && l.props.hasMask;
      void shape(Canvas c) => maskAfter
          ? src.draw(c)
          : _paintMasked(c, l, const {}, null, content: src.draw);
      final stroke = l.props.stroke?.visible ?? false ? l.props.stroke : null;
      final stamp = stroke != null
          ? _Stamp.of(l, shape, pixelScale, extra: src.reach)
          : null;
      final band = stamp == null
          ? null
          : _soften(
              _bandFor(
                l,
                stroke!,
                stamp,
                layerLocalRect(l),
                src,
                shape,
                pixelScale,
                now: true,
              ),
              stroke,
              stamp,
            );
      for (final job in _styleJobs(l, pixelScale, shape, band, now: true)) {
        waits.add(MaskJobCache.instance.wait(job.key));
      }
      band?.dispose();
      stamp?.dispose();
      src.dispose();
    }
    await Future.wait(waits);
  }

  /// The stroke as a coloured band: exact vector outlines for shapes,
  /// icons and flat text; otherwise from the distance to the layer's
  /// pixels, computed in the background (a quick, light version shows
  /// meanwhile — rebuilding a full-size band every frame froze the app
  /// on photos and on layers with blur or warp).
  _Stamp _bandFor(
    Layer layer,
    LayerStroke stroke,
    _Stamp stamp,
    Rect local,
    _ShapeSource src,
    void Function(Canvas) shape,
    double pixelScale, {
    bool now = false,
  }) {
    if (src.reach <= 0) {
      final vector = _vectorBand(layer, stroke, stamp, local);
      if (vector != null) return vector;
    }
    if (stroke.bursts) return stamp.strokeBand(stroke, local);
    final job = _strokeJob(layer, stroke, shape, pixelScale, now: now);
    final r = job?.result;
    if (r == null) return stamp.strokeBand(stroke, local, quick: true);
    final mask = r.masks.first;
    final res = mask.width / r.rect.width;
    return _Stamp._make(r.rect, res, (c) {
      c
        ..saveLayer(r.rect, Paint())
        ..drawImageRect(
          mask,
          Rect.fromLTWH(0, 0, mask.width.toDouble(), mask.height.toDouble()),
          r.rect,
          Paint()..filterQuality = FilterQuality.medium,
        )
        ..drawRect(
          r.rect,
          stroke.fill.applyTo(Paint(), local.inflate(stroke.outside))
            ..blendMode = BlendMode.srcIn,
        )
        ..restore();
    });
  }

  static final _strokeEffect = LayerEffect(id: '__stroke__', type: 'stroke');

  /// The band with feathered edges for a stroke's Hardness below 100 %:
  /// one GPU blur of the finished band (light, whatever the shape). An
  /// inside stroke stays within the shape.
  static _Stamp _soften(_Stamp band, LayerStroke s, _Stamp shape) {
    final soft = (1 - s.hardness).clamp(0.0, 1.0);
    if (soft <= 0 || s.size <= 0) return band;
    final sigma = soft * s.size * 0.4;
    final res = band.image.width / band.rect.width;
    if (sigma * res < 0.3) return band;
    final rect = s.position == StrokePosition.inside
        ? band.rect
        : band.rect.inflate(sigma * 3);
    final out = _Stamp._make(rect, res, (c) {
      c.saveLayer(rect, Paint());
      band.draw(
        c,
        Offset.zero,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: TileMode.decal,
          ),
      );
      if (s.position == StrokePosition.inside) {
        shape.draw(c, Offset.zero, Paint()..blendMode = BlendMode.dstIn);
      }
      c.restore();
    });
    band.dispose();
    return out;
  }

  /// The background job computing [layer]'s stroke band (see [_bandFor]).
  _StyleJob? _strokeJob(
    Layer layer,
    LayerStroke stroke,
    void Function(Canvas) shape,
    double pixelScale, {
    bool now = false,
    bool start = true,
  }) {
    final local = layerLocalRect(layer);
    final box = local.inflate(stroke.outside + _reachOf(this, layer) + 4);
    return _job(
      layer: layer,
      effect: _strokeEffect,
      box: box,
      capBox: box,
      pixelScale: pixelScale,
      shapeKey: _bevelShape(layer, false),
      computeKey: ('stroke', stroke.outside, stroke.inside),
      draw: shape,
      compute: (res) => StrokeEngine.job(stroke.outside, stroke.inside, res),
      start: start,
      now: now,
      maxSide: 3072,
    );
  }

  /// How far [layer]'s pixel filters (blur, warp…) spread its pixels.
  static double _reachOf(DocumentRenderer r, Layer layer) {
    final filters = _ShapeSource._filters(r, layer, layerLocalRect(layer));
    if (filters.isEmpty) return 0;
    final space = _ShapeSource._space(layer);
    var reach = 0.0;
    for (final f in filters) {
      reach += f.filter.reachIn(space);
    }
    return reach;
  }

  /// Whether [l]'s stroke is drawn from its vector outline, so it can
  /// have sharp (miter) or cut (bevel) corners; strokes found from pixels
  /// (photos, masked or filtered layers) are round, as in Photoshop.
  bool strokeHasCorners(Layer l) =>
      _hasVectorOutline(l) && _reachOf(this, l) <= 0;

  /// Whether [_vectorBand] can draw [l]'s stroke from its outline.
  static bool _hasVectorOutline(Layer l) =>
      !l.props.hasMask &&
      liveLook(l) == null &&
      switch (l) {
        ShapeLayer() || IconLayer() => true,
        TextLayer t => t.background == null && t.curve.abs() < 0.5,
        // A filled path without a line of its own (Photoshop's vector
        // shapes): the stroke follows the path, never its pixels — the
        // pixel route rebuilt a zoomed-in band every frame.
        PathLayer p => p.fill != null && p.strokeWidth <= 0,
        _ => false,
      };

  /// Whether [e] may need background work.
  static bool _isSlowStyle(LayerEffect e) =>
      e.type == 'bevel' ||
      (e.type == 'extrude' && ExtrudeSpec.of(e).lit) ||
      ((e.type == 'shadow' || e.type == 'innerShadow') &&
          e.number('spread', 0) > 0) ||
      ((e.type == 'glow' || e.type == 'innerGlow') && !GlowParams.of(e).fast);

  /// Photoshop's stroke from the layer's vector outline: the outline drawn
  /// twice as wide as the stroke (once for centre), clipped outside or
  /// inside the shape, then coloured. Null when the layer has no plain
  /// outline (images, curved or boxed text, masked layers).
  _Stamp? _vectorBand(
    Layer layer,
    LayerStroke s,
    _Stamp shapeStamp,
    Rect local,
  ) {
    if (!_hasVectorOutline(layer)) return null;
    final width = s.position == StrokePosition.center ? s.size : s.size * 2;
    void Function(Canvas c)? outline;
    switch (layer) {
      case ShapeLayer l:
        final path = buildShapePath(l);
        outline = (c) => c.drawPath(path, _outlinePaint(width, s.join));
      case IconLayer l:
        final path = iconPath(l);
        outline = (c) => c.drawPath(path, _outlinePaint(width, s.join));
      case PathLayer l:
        final path = pathLayerPath(l);
        outline = (c) => c.drawPath(path, _outlinePaint(width, s.join));
      case TextLayer l when l.background == null && l.curve.abs() < 0.5:
        final entry = TextLayoutCache.instance.entry(l);
        outline = (c) => entry.paintOutline(c, width, join: s.join);
      default:
        return null;
    }
    final box = shapeStamp.rect.inflate(s.outside + 2);
    return _Stamp._make(box, shapeStamp._res, (c) {
      c.saveLayer(box, Paint());
      if (s.bursts) {
        // Shape Burst: nested outlines, widest first, each in the
        // gradient's colour at its distance across the band.
        final n = (s.size * shapeStamp._res).clamp(2.0, 48.0).round();
        final inward = s.position == StrokePosition.inside;
        for (var k = n; k >= 1; k--) {
          final f = k / n;
          final w = width * f;
          final p = _outlinePaint(w, s.join)
            ..color = s.fill.colorAt(inward ? 1 - f : f);
          switch (layer) {
            case ShapeLayer l:
              c.drawPath(buildShapePath(l), p);
            case IconLayer l:
              c.drawPath(iconPath(l), p);
            case PathLayer l:
              c.drawPath(pathLayerPath(l), p);
            case TextLayer l:
              TextLayoutCache.instance
                  .entry(l)
                  .paintOutline(c, w, color: p.color, join: s.join);
            default:
              break;
          }
        }
      } else {
        outline!(c);
      }
      switch (s.position) {
        case StrokePosition.outside:
          shapeStamp.draw(
            c,
            Offset.zero,
            Paint()..blendMode = BlendMode.dstOut,
          );
        case StrokePosition.inside:
          shapeStamp.draw(c, Offset.zero, Paint()..blendMode = BlendMode.dstIn);
        case StrokePosition.center:
          break;
      }
      if (!s.bursts) {
        c.drawRect(
          box,
          s.fill.applyTo(Paint(), local.inflate(s.outside))
            ..blendMode = BlendMode.srcIn,
        );
      }
      c.restore();
    });
  }

  static Paint _outlinePaint(double width, StrokeJoin join) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeJoin = join
    ..strokeMiterLimit = LayerStroke.miterLimit
    ..isAntiAlias = true
    ..color = const Color(0xFFFFFFFF);

  /// Whether a layer is worth caching as a bitmap.
  bool _isExpensive(Layer layer) {
    final p = layer.props;
    if (p.hasMask) return true;
    if (p.stroke?.visible ?? false) return true;
    if (layer is TextLayer && layer.curve.abs() >= 0.5) return true;
    // A whole document: draw it once per resolution, not every frame.
    if (layer is SmartObjectLayer) return true;
    for (final e in p.effects) {
      if (!e.enabled) continue;
      if (e.type == 'satin' ||
          e.type == 'bevel' ||
          e.type == 'glow' ||
          e.type == 'innerGlow') {
        return true;
      }
      final d = _fx[e.type];
      if (d == null) continue;
      if (d.filter != null) return true;
      if (d.shadow != null ||
          d.inner != null ||
          d.bevel != null ||
          d.extrude != null ||
          (d.blurSigma?.call(e) ?? 0) > 0) {
        return true;
      }
    }
    return false;
  }

  /// The part of [full] (a layer's bitmap area, positioned at the origin)
  /// worth a bitmap: what [region] shows of it, on a coarse grid so moving
  /// the layer a little keeps the same bitmap. Null: all of it; empty: none.
  Rect? _cropOf(Rect full, LayerTransform t) {
    final r = region;
    if (r == null) return null;
    final view = r.shift(Offset(-t.x, -t.y));
    final inside = full.intersect(view);
    if (inside.isEmpty) return Rect.zero;
    // Nearly all of it in view: keep it whole (stable while dragging).
    if (inside.width * inside.height >= full.width * full.height * 0.8) {
      return null;
    }
    final g = math.max(16.0, r.longestSide / 4);
    final snapped = Rect.fromLTRB(
      (inside.left / g).floor() * g,
      (inside.top / g).floor() * g,
      (inside.right / g).ceil() * g,
      (inside.bottom / g).ceil() * g,
    ).intersect(full);
    return snapped.width * snapped.height >= full.width * full.height * 0.8
        ? null
        : snapped;
  }

  /// Renders [layer] (at the document origin, full opacity) into bitmaps
  /// at the current resolution — one per differently blended part, so
  /// each still blends with the layers beneath — or returns the cached
  /// ones. [blend] is the mode of the layer itself.
  CachedLayer? _cachedBitmap(Layer layer, BlendMode blend) {
    if (layer is RasterLayer && assets.imageOf(layer.assetId) == null) {
      _inexact++;
      return null; // not decoded yet — don't cache the placeholder
    }
    if (layer is SmartObjectLayer) {
      for (final id in layer.content.renderAssets) {
        if (assets.imageOf(id) == null) {
          _inexact++;
          return null;
        }
      }
    }
    for (final id in [...layer.props.maskAssets, ...layer.fillAssets]) {
      if (assets.imageOf(id) == null) {
        _inexact++;
        return null;
      }
    }

    final p = layer.props;
    final base = layer.withProps(
      p.copyWith(
        transform: p.transform.copyWith(x: 0, y: 0),
        opacity: 1,
        blendMode: PixBlendMode.normal,
        clip: false,
      ),
    );
    // Resolution in steps of √2 (the canvas picture's own detail steps):
    // power-of-two steps kept up to four times the pixels the screen
    // needs, which filled the memory budget on big projects.
    final want = pixelScale.clamp(1 / 64, 16.0);
    final bucket = math
        .pow(2, (math.log(want) / math.ln2 * 2 - 1e-9).ceil() / 2)
        .toDouble();
    // Measured once per layer state: for a smart object or a long path
    // it took longer than drawing the cached bitmap.
    Rect bounds() =>
        _fullBounds[layer] ??= layerDocumentBounds(base)
            .inflate(_effectSpill([base]) + 4);
    final full0 = region == null ? null : bounds();
    final crop0 = full0 == null || full0.isEmpty || !full0.isFinite
        ? null
        : _cropOf(full0, layer.props.transform);
    final key = (base, bucket, TextLayoutCache.generation, blend.index, crop0);
    final hit = cache!.lookup(key, pin: !_flattening);
    if (hit != null) return hit;
    // Changing every frame (a slider, a rotate gesture): a bitmap would be
    // stale by the next frame, so paint directly instead.
    if (cache!.isHot((layer.id, bucket), key)) {
      _hotLayer = layer.id;
      return null;
    }
    if (_hotLayer == layer.id) _hotLayer = null;

    final full = full0 ?? bounds();
    if (full.isEmpty || !full.isFinite) return null;
    final crop = crop0;
    if (crop != null && crop.isEmpty) {
      return CachedLayer(const [], full, bucket);
    }
    final rect = crop ?? full;
    final longest = math.max(rect.width, rect.height);
    // At most 4096 px long and 6 M pixels (24 MB) per layer, so a zoomed-in
    // design never exhausts graphics memory.
    final s = math.min(
      bucket,
      math.min(4096 / longest, math.sqrt(6e6 / (rect.width * rect.height))),
    );
    // A style still computing: paint directly until it is ready.
    if (layer.props.effects.any((e) => e.enabled && _isSlowStyle(e))) {
      final jobs = _styleJobs(base, s, (_) {}, null, start: false);
      if (jobs.any((j) => !j.exact)) {
        _inexact++;
        return null;
      }
    }
    // Likewise a stroke band still computing.
    final st = base.props.stroke;
    if (st != null &&
        st.visible &&
        !st.bursts &&
        (!_hasVectorOutline(base) || _reachOf(this, base) > 0)) {
      final job = _strokeJob(base, st, (_) {}, s, start: false);
      if (job != null && !job.exact) {
        _inexact++;
        return null;
      }
    }
    // Zoomed in past the bitmap's size limit: curved text with nothing
    // else costly is drawn directly — it keeps its own sharp bitmap of the
    // part in view — rather than from a blurry, stepped enlargement.
    if (s < bucket * 0.99 &&
        layer is TextLayer &&
        !_isExpensive(layer.copyWith(curve: 0))) {
      return null;
    }
    // The rest of the picture already fills the memory budget: a coarser
    // bitmap if that is still close, else paint directly this frame (no
    // bitmap at all beats evicting one the same picture needs).
    var s0 = s;
    final need = (rect.width * s0).ceil() * (rect.height * s0).ceil();
    if (!cache!.admit(need)) {
      final fit = s0 * math.sqrt(cache!.free / need) * 0.95;
      // Styles and strokes are computed for one resolution: never coarser.
      final jobs =
          (st != null && st.visible) ||
          layer.props.effects.any((e) => e.enabled && _isSlowStyle(e));
      if (jobs || fit < s0 * 0.5) return null;
      s0 = fit;
    }
    final w = math.max(1, (rect.width * s0).ceil());
    final h = math.max(1, (rect.height * s0).ceil());
    final r = DocumentRenderer(
      assets,
      effects: effects,
      pixelScale: s0,
      live: true,
    );
    final staleBefore = _ShapeSource.staleServed;
    final plan = r._plan(base, const {});
    ui.Image render(void Function(Canvas c) draw) {
      final recorder = ui.PictureRecorder();
      final c = Canvas(recorder)
        ..scale(w / rect.width, h / rect.height)
        ..translate(-rect.left, -rect.top)
        ..clipRect(rect);
      base.props.transform.applyTo(c);
      draw(c);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(w, h);
      picture.dispose();
      return image;
    }

    final images = <CachedPart>[];
    if (plan.isolate) {
      images.add(
        CachedPart(
          render((c) => plan.paint(c, blend: BlendMode.srcOver, opacity: 1)),
          blend,
          1,
        ),
      );
    } else {
      // Consecutive plain parts share one bitmap.
      var i = 0;
      final parts = plan.parts;
      while (i < parts.length) {
        final mode = parts[i].body ? blend : parts[i].mode;
        final a = parts[i].alpha;
        var j = i + 1;
        if (mode == BlendMode.srcOver && a >= 1) {
          while (j < parts.length &&
              (parts[j].body ? blend : parts[j].mode) == BlendMode.srcOver &&
              parts[j].alpha >= 1) {
            j++;
          }
        }
        final run = parts.sublist(i, j);
        images.add(
          CachedPart(
            render((c) {
              for (final q in run) {
                q.draw(c);
              }
            }),
            mode,
            a,
          ),
        );
        i = j;
      }
    }
    plan.dispose();
    final entry = CachedLayer(images, rect, s0);
    // Built from a filter result kept from earlier settings (still
    // catching up): good for this frame only, never cached — or the old
    // look (a stroke apart from its text) would stay after the filter
    // caught up.
    if (_ShapeSource.staleServed != staleBefore) {
      for (final part in images) {
        part.image.dispose();
      }
      return null; // painted directly this frame
    }
    cache!.put(key, entry, pin: !_flattening);
    return entry;
  }

  /// Inner shadow / glow: a blurred, offset inverse of the shape drawn only
  /// where the shape already has pixels.
  void _paintInner(
    Canvas canvas,
    Offset localOffset,
    double blurPx,
    Color color,
    Rect area,
    void Function(Canvas) shape, {
    bool clipToShape = false,
    BlendMode mode = BlendMode.srcOver,
  }) {
    // Over existing content: srcATop keeps it inside the painted pixels.
    // Alone (fill opacity) or with a blend mode: clip to the shape, then
    // composite with the mode.
    final clip = clipToShape || mode != BlendMode.srcOver;
    canvas.saveLayer(
      area,
      Paint()..blendMode = clip ? mode : BlendMode.srcATop,
    );
    canvas.saveLayer(
      area,
      Paint()
        ..imageFilter = blurPx > 0
            ? ui.ImageFilter.blur(
                sigmaX: blurPx / 2,
                sigmaY: blurPx / 2,
                tileMode: TileMode.decal,
              )
            : null,
    );
    canvas.drawRect(area.inflate(blurPx * 2), Paint()..color = color);
    canvas
      ..save()
      ..translate(localOffset.dx, localOffset.dy);
    canvas.saveLayer(null, Paint()..blendMode = BlendMode.dstOut);
    shape(canvas);
    canvas
      ..restore()
      ..restore()
      ..restore();
    if (clip) {
      canvas.saveLayer(area, Paint()..blendMode = BlendMode.dstIn);
      shape(canvas);
      canvas.restore();
    }
    canvas.restore();
  }

  /// The light's direction (x right, y down, z towards the viewer).
  static List<double> _lightVector(ExtrudeSpec x) {
    final th = x.lightAngle * math.pi / 180, al = x.altitude * math.pi / 180;
    return [
      math.cos(al) * math.cos(th),
      -math.cos(al) * math.sin(th),
      math.sin(al),
    ];
  }

  static List<double> _mul3(List<double> a, List<double> b) => [
    for (var r = 0; r < 3; r++)
      for (var c = 0; c < 3; c++)
        a[r * 3] * b[c] + a[r * 3 + 1] * b[3 + c] + a[r * 3 + 2] * b[6 + c],
  ];

  static List<double> _invert3(List<double> h) {
    final a = h[0], b = h[1], c = h[2];
    final d = h[3], e = h[4], f = h[5];
    final g = h[6], hh = h[7], i = h[8];
    final det =
        a * (e * i - f * hh) - b * (d * i - f * g) + c * (d * hh - e * g);
    final k = det.abs() < 1e-12 ? 0.0 : 1 / det;
    return [
      (e * i - f * hh) * k, (c * hh - b * i) * k, (b * f - c * e) * k, //
      (f * g - d * i) * k, (a * i - c * g) * k, (c * d - a * f) * k, //
      (d * hh - e * g) * k, (b * g - a * hh) * k, (a * e - b * d) * k, //
    ];
  }

  /// How far a 3D extrusion reaches past the layer box (layer units).
  static double _extrudeReach(ExtrudeSpec x, Rect local, double ms) {
    final half = local.longestSide / 2;
    var r = x.depth / ms;
    if (x.backScale > 1) r += (x.backScale - 1) * half;
    if (x.twist != 0) r += half * 0.5;
    return r;
  }

  /// Photoshop-style 3D extrusion. The sides are made once per paint as a
  /// "lit stamp": the shape's normal map turned into light (ambient +
  /// diffuse from the light's direction, plus gloss) by a colour matrix,
  /// times the side colour or the layer's own pixels, cut to the shape.
  /// That stamp is then laid down back to front along the depth — about
  /// one copy per output pixel, each moved, scaled (taper) and turned
  /// (twist) and darkened towards the back — so every visible side pixel
  /// shows the light of the edge that made it.
  void _paintExtrude(
    Canvas canvas,
    ExtrudeSpec x,
    Layer layer,
    Rect? bounds,
    Offset Function(Offset) toLocal,
    _Stamp stamp, {
    MaskResult? normals,
    required void Function(Canvas) content,
  }) {
    if (x.depth <= 0) return;
    final r = stamp.rect;
    final al = x.altitude * math.pi / 180;
    final t = layer.props.transform;
    final solid = t.hasTilt;
    // The light in the layer's own axes (sides face along local x / y).
    final lw = _lightVector(x);
    final (ax, ay, az) = t.axes;
    final lx = solid ? ax[0] * lw[0] + ax[1] * lw[1] + ax[2] * lw[2] : lw[0];
    final ly = solid ? ay[0] * lw[0] + ay[1] * lw[1] + ay[2] * lw[2] : lw[1];
    Color grey(double v) {
      final g = (v.clamp(0.0, 1.0) * 255).round();
      return Color.fromARGB(255, g, g, g);
    }

    // Draft (while the layer changes every frame): half the resolution
    // and half the copies — about an eighth of the drawing.
    final draft = _draft;
    final lit = _Stamp._make(r, stamp._res * (draft ? 0.5 : 1), (c) {
      c.saveLayer(r, Paint());
      // Light. Until the normals are ready, sides get an even light.
      c.drawRect(
        r,
        Paint()
          ..color = grey(
            x.lit && normals == null
                ? x.ambient + x.intensity * math.cos(al) * 0.3
                : x.ambient,
          ),
      );
      final nm = normals?.masks.first;
      if (x.lit && nm != null) {
        final from = Rect.fromLTWH(
          0,
          0,
          nm.width.toDouble(),
          nm.height.toDouble(),
        );
        // dot(n, l) with n = 2·(R, G)/255 − 1.
        List<double> light(double k, double bias) {
          final row = [2 * k * lx, 2 * k * ly, 0.0, 0.0, bias];
          return [...row, ...row, ...row, 0, 0, 0, 0, 255];
        }

        // Ambient everywhere, plus diffuse light on the sides that face
        // it (negative light clamps to zero: Lambert's max(0, n·l)).
        c.drawImageRect(
          nm,
          from,
          normals!.rect,
          Paint()
            ..filterQuality = FilterQuality.medium
            ..blendMode = BlendMode.plus
            ..colorFilter = ColorFilter.matrix(
              light(x.intensity, -255 * x.intensity * (lx + ly)),
            ),
        );
        if (x.gloss > 0) {
          // Shine where a side faces the light squarely.
          final k = x.gloss * 4;
          c.drawImageRect(
            nm,
            from,
            normals.rect,
            Paint()
              ..filterQuality = FilterQuality.medium
              ..blendMode = BlendMode.plus
              ..colorFilter = ColorFilter.matrix(
                light(k, 255 * k * (-(lx + ly) - 0.6)),
              ),
          );
        }
      }
      // Material: a colour, or the layer's own pixels.
      if (x.layerMaterial) {
        // The layer's colours, opaque right to the anti-aliased rim (a
        // faint rim would stack into streaks along the sides).
        // (Blend and colour filter in separate layers: Impeller drops a
        // colour filter paired with Multiply.)
        c
          ..saveLayer(r, Paint()..blendMode = BlendMode.multiply)
          ..saveLayer(
            r,
            Paint()
              ..colorFilter = const ColorFilter.matrix([
                1, 0, 0, 0, 0, //
                0, 1, 0, 0, 0, //
                0, 0, 1, 0, 0, //
                0, 0, 0, 0, 255, //
              ]),
          );
        content(c);
        c
          ..restore()
          ..restore();
      } else if (x.materialFill case final f?) {
        // A gradient / pattern laid over the layer, cut to its shape.
        c.drawRect(
          r,
          f.applyTo(Paint(), layerLocalRect(layer))
            ..blendMode = BlendMode.multiply,
        );
      }
      // (A colour material is applied per copy by the vertex colours, so
      // it can change along the depth.)
      stamp.draw(c, Offset.zero, Paint()..blendMode = BlendMode.dstIn);
      c.restore();
    });

    final center = layerLocalRect(layer).center;
    final half = layerLocalRect(layer).longestSide / 2;
    final outPx = pixelScale * math.max(t.scaleX.abs(), t.scaleY.abs());
    void taperTwist(double u) {
      if (x.backScale != 1 || x.twist != 0) {
        canvas
          ..translate(center.dx, center.dy)
          ..rotate(x.twist * math.pi / 180 * u)
          ..scale(1 + (x.backScale - 1) * u)
          ..translate(-center.dx, -center.dy);
      }
    }

    final shapeTravel =
        (x.backScale - 1).abs() * half * outPx +
        (x.twist * math.pi / 180).abs() * half * outPx;

    // All copies in one draw: each is a textured grid (two triangles for
    // flat moves; a finer grid under perspective) of the lit sides, darkened
    // by its vertex colour. Hundreds of separate filtered image draws — on
    // phones each colour filter costs its own pass — made 3D heavy.
    final tex = Size(lit.image.width.toDouble(), lit.image.height.toDouble());
    final positions = <double>[], uvs = <double>[], colours = <int>[];
    void copy(Offset Function(Offset) at, double u, int grid) {
      final f = (1 - x.shade * u).clamp(0.0, 1.0);
      final m = x.colorAt(u);
      int ch(double v) => (v * f * 255).round().clamp(0, 255);
      final colour = 0xFF000000 | (ch(m.r) << 16) | (ch(m.g) << 8) | ch(m.b);
      Offset corner(int i, int j) =>
          Offset(r.left + r.width * i / grid, r.top + r.height * j / grid);
      for (var j = 0; j < grid; j++) {
        for (var i = 0; i < grid; i++) {
          final a = corner(i, j), b = corner(i + 1, j);
          final c = corner(i + 1, j + 1), d = corner(i, j + 1);
          for (final q in [a, b, c, a, c, d]) {
            final pt = at(q);
            positions
              ..add(pt.dx)
              ..add(pt.dy);
            uvs
              ..add((q.dx - r.left) / r.width * tex.width)
              ..add((q.dy - r.top) / r.height * tex.height);
            colours.add(colour);
          }
        }
      }
    }

    // Taper and twist about the centre, at fraction [u] of the depth.
    Offset tt(Offset p, double u) {
      if (x.backScale == 1 && x.twist == 0) return p;
      final k = 1 + (x.backScale - 1) * u;
      final a = x.twist * math.pi / 180 * u;
      final v = (p - center) * k;
      return center +
          Offset(
            v.dx * math.cos(a) - v.dy * math.sin(a),
            v.dx * math.sin(a) + v.dy * math.cos(a),
          );
    }

    void flush() {
      if (positions.isEmpty) return;
      canvas.drawVertices(
        ui.Vertices.raw(
          ui.VertexMode.triangles,
          Float32List.fromList(positions),
          textureCoordinates: Float32List.fromList(uvs),
          colors: Int32List.fromList(colours),
        ),
        BlendMode.modulate,
        Paint()
          ..shader = ImageShader(
            lit.image,
            TileMode.decal,
            TileMode.decal,
            Float64List.fromList([
              1, 0, 0, 0, //
              0, 1, 0, 0, //
              0, 0, 1, 0, //
              0, 0, 0, 1, //
            ]),
            filterQuality: FilterQuality.medium,
          ),
      );
      positions.clear();
      uvs.clear();
      colours.clear();
    }

    if (solid) {
      // A real solid: each slice sits at its depth behind the layer, in
      // the layer's 3D rotation and perspective, drawn far to near.
      final base = t.homographyAt(0);
      final inv = _invert3(base);
      final side = math.sqrt(az[0] * az[0] + az[1] * az[1]);
      // About one slice per output pixel of side (seamless, as each
      // slice is antialiased), capped: hundreds of full-layer draws per
      // frame made 3D + bevel heavy.
      final steps =
          ((x.depth * pixelScale * math.max(side, 0.04) + shapeTravel) *
                  (draft ? 0.55 : 1.1))
              .ceil()
              .clamp(2, draft ? 110 : 220);
      final facing = az[2] >= 0;
      void slice(int i) {
        final u = i / steps;
        final m = _mul3(inv, t.homographyAt(-x.depth * u));
        copy(
          (p) {
            final q = tt(p, u);
            final w = m[6] * q.dx + m[7] * q.dy + m[8];
            final k = w.abs() < 1e-9 ? 1e9 : 1 / w;
            return Offset(
              (m[0] * q.dx + m[1] * q.dy + m[2]) * k,
              (m[3] * q.dx + m[4] * q.dy + m[5]) * k,
            );
          },
          u,
          6,
        );
      }

      // Far to near.
      if (facing) {
        for (var i = steps; i >= 1; i--) {
          slice(i);
        }
      } else {
        for (var i = 1; i <= steps; i++) {
          slice(i);
        }
      }
      flush();
      if (!facing) {
        // The back face, lit as a flat face pointing away.
        final g =
            (x.ambient +
                    x.intensity *
                        math.max(
                          0.0,
                          -(az[0] * lw[0] + az[1] * lw[1] + az[2] * lw[2]),
                        ))
                .clamp(0.0, 1.0) *
            (1 - x.shade);
        final m = _mul3(inv, t.homographyAt(-x.depth));
        canvas
          ..save()
          ..transform(
            Float64List.fromList([
              m[0], m[3], 0, m[6], //
              m[1], m[4], 0, m[7], //
              0, 0, 1, 0, //
              m[2], m[5], 0, m[8], //
            ]),
          );
        taperTwist(1);
        canvas.saveLayer(null, Paint());
        if (x.layerMaterial) {
          content(canvas);
        } else if (x.materialFill case final f?) {
          stamp.draw(canvas, Offset.zero);
          canvas.drawRect(
            r,
            f.applyTo(Paint(), layerLocalRect(layer))
              ..blendMode = BlendMode.srcIn,
          );
        } else {
          stamp.draw(
            canvas,
            Offset.zero,
            Paint()
              ..colorFilter = ColorFilter.mode(x.colorAt(1), BlendMode.srcIn),
          );
        }
        final gv = (g * 255).round();
        canvas
          ..drawRect(
            r.inflate(r.longestSide),
            Paint()
              ..color = Color.fromARGB(255, gv, gv, gv)
              ..blendMode = BlendMode.modulate,
          )
          ..restore()
          ..restore();
      }
      lit.dispose();
      return;
    }

    final dir = Offset(math.cos(x.angle), math.sin(x.angle));
    // About one copy per output pixel of travel (depth, taper, twist).
    final travel = x.depth * pixelScale + shapeTravel;
    final steps = (travel * (draft ? 0.5 : 1)).ceil().clamp(1, 1024);
    for (var i = steps; i >= 1; i--) {
      final u = i / steps;
      final o = toLocal(dir * (x.depth * u));
      copy((p) => tt(p, u) + o, u, 1);
    }
    flush();
    lit.dispose();
  }

  /// Content with the layer mask applied (vector strokes, white = visible).
  /// [content] draws the (filtered) pixels; the plain content by default.
  void _paintMasked(
    Canvas canvas,
    Layer layer,
    Set<String> hidden,
    Rect? bounds, {
    void Function(Canvas c)? content,
  }) {
    void draw() => content == null
        ? _paintContent(canvas, layer, hidden)
        : content(canvas);
    if (!layer.props.hasMask) {
      draw();
      return;
    }
    canvas.saveLayer(bounds, Paint());
    draw();
    _applyMask(canvas, layer, bounds);
    canvas.restore();
  }

  /// Multiplies what is in the current layer by [layer]'s mask (with its
  /// density and feather).
  void _applyMask(Canvas canvas, Layer layer, Rect? bounds) {
    final props = layer.props;
    final maskPaint = Paint()..blendMode = BlendMode.dstIn;
    // Density: alpha' = d·alpha + (1 − d) — a weaker mask.
    final d = props.maskDensity;
    if (d < 1) {
      maskPaint.colorFilter = ColorFilter.matrix([
        1, 0, 0, 0, 0, //
        0, 1, 0, 0, 0, //
        0, 0, 1, 0, 0, //
        0, 0, 0, d, (1 - d) * 255, //
      ]);
    }
    final f = props.maskFeather;
    if (f > 0) {
      maskPaint.imageFilter = ui.ImageFilter.blur(
        sigmaX: f / 2,
        sigmaY: f / 2,
        tileMode: TileMode.decal,
      );
    }
    // A feathered mask spills outside the layer box while blurring.
    canvas.saveLayer(f > 0 ? null : bounds, maskPaint);
    final area =
        (bounds ?? layerLocalRect(layer).inflate(_effectSpill([layer]) + 64))
            .inflate(f * 3 + 2);
    final img = _maskImage(layer, area);
    if (img != null) {
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        area,
        Paint()..filterQuality = FilterQuality.medium,
      );
    } else {
      paintMask(canvas, props.mask, area, images: assets.imageOf);
    }
    canvas.restore();
  }

  /// The layer's mask rendered once as an image and reused: masks made of
  /// many soft brush strokes are slow to redraw, and the mask rarely
  /// changes while everything else about a layer does.
  ui.Image? _maskImage(Layer layer, Rect area) {
    final props = layer.props;
    for (final id in props.maskAssets) {
      if (assets.imageOf(id) == null) return null;
    }
    if (area.isEmpty || !area.isFinite) return null;
    final t = props.transform;
    final want = math.max(
      1e-3,
      pixelScale * math.max(t.scaleX.abs(), t.scaleY.abs()),
    );
    var res = math.pow(2, (math.log(want) / math.ln2).ceil()).toDouble();
    final cap = cache != null ? 2048.0 : 4096.0;
    res = math.min(res, cap / area.longestSide);
    final key = (_Identity(props.mask), area, res);
    final hit = _maskImages.remove(key);
    if (hit != null) {
      _maskImages[key] = hit;
      return hit;
    }
    final w = math.max(1, (area.width * res).ceil());
    final h = math.max(1, (area.height * res).ceil());
    // Masks change by strokes added (or the last one growing, while
    // painting): start from the image of the earlier strokes.
    ui.Image render(ui.Image? from, Iterable<MaskStroke> strokes) {
      final recorder = ui.PictureRecorder();
      final c = Canvas(recorder)
        ..scale(w / area.width, h / area.height)
        ..translate(-area.left, -area.top);
      if (from == null) {
        c.drawRect(area, Paint()..color = const Color(0xFFFFFFFF));
      } else {
        c.drawImageRect(
          from,
          Rect.fromLTWH(0, 0, from.width.toDouble(), from.height.toDouble()),
          area,
          Paint()..blendMode = BlendMode.src,
        );
      }
      for (final st in strokes) {
        paintMaskStroke(c, st, area, assets.imageOf);
      }
      final pic = recorder.endRecording();
      final out = pic.toImageSync(w, h);
      pic.dispose();
      return out;
    }

    final strokes = props.mask;
    final n = strokes.length;
    var done = 0;
    ui.Image? from;
    final base = _maskBases[layer.id];
    if (base != null &&
        base.area == area &&
        base.res == res &&
        base.strokes.length <= n) {
      var same = true;
      for (var i = 0; i < base.strokes.length; i++) {
        if (!identical(base.strokes[i], strokes[i])) {
          same = false;
          break;
        }
      }
      if (same) {
        done = base.strokes.length;
        from = base.image;
      }
    }
    if (n - 1 > done) {
      from = render(from, strokes.sublist(done, n - 1));
      done = n - 1;
      _maskBases[layer.id] = _MaskBase(
        strokes.sublist(0, n - 1),
        area,
        res,
        from,
      );
      if (_maskBases.length > 8) _maskBases.remove(_maskBases.keys.first);
    }
    final img = render(from, strokes.sublist(done));
    _maskImages[key] = img;
    // Evicted images are left to the garbage collector (a picture being
    // painted may still use them).
    while (_maskImages.length > 12) {
      _maskImages.remove(_maskImages.keys.first);
    }
    return img;
  }

  static final LinkedHashMap<Object, ui.Image> _maskImages = LinkedHashMap();
  static final LinkedHashMap<String, _MaskBase> _maskBases = LinkedHashMap();

  /// Outer / Inner Glow on the GPU: the (inverted, for inner) shape
  /// blurred over the glow size, its alpha scaled by 1 / Range (the
  /// linear contour; flipped for a Center source), coloured, clipped to
  /// the shape for inner glows and composited with the glow's mode.
  void _paintGlow(
    Canvas canvas,
    GlowParams g,
    Rect area,
    void Function(Canvas) shape, {
    BlendMode? mode,
  }) {
    final c = g.color;
    final k = 1 / g.range;
    final sigma = g.sigma;
    final center = g.inner && g.center;
    canvas
      ..saveLayer(
        area,
        Paint()
          ..blendMode = mode ?? g.blend.engine
          ..color = Color.fromRGBO(0, 0, 0, (g.opacity * c.a).clamp(0.0, 1.0)),
      )
      ..saveLayer(
        area,
        Paint()
          ..colorFilter = ColorFilter.matrix([
            0, 0, 0, 0, c.r * 255, //
            0, 0, 0, 0, c.g * 255, //
            0, 0, 0, 0, c.b * 255, //
            0, 0, 0, center ? -k : k, center ? 255 : 0, //
          ]),
      )
      ..saveLayer(
        area,
        Paint()
          ..imageFilter = sigma > 0.05
              ? ui.ImageFilter.blur(
                  sigmaX: sigma,
                  sigmaY: sigma,
                  tileMode: TileMode.decal,
                )
              : null,
      );
    if (g.inner) {
      canvas
        ..drawRect(
          area.inflate(sigma * 3 + 2),
          Paint()..color = const Color(0xFFFFFFFF),
        )
        ..saveLayer(null, Paint()..blendMode = BlendMode.dstOut);
      shape(canvas);
      canvas.restore();
    } else {
      shape(canvas);
    }
    canvas
      ..restore()
      ..restore();
    if (g.inner) {
      canvas.saveLayer(area, Paint()..blendMode = BlendMode.dstIn);
      shape(canvas);
      canvas.restore();
    }
    canvas.restore();
  }

  /// A glow computed in the background: its coverage mask, coloured (or
  /// with its gradient colours), composited with the glow's mode.
  void _paintGlowMask(
    Canvas canvas,
    MaskResult r,
    GlowParams g, {
    BlendMode? mode,
  }) {
    final m = r.masks[0];
    final src = Rect.fromLTWH(0, 0, m.width.toDouble(), m.height.toDouble());
    if (r.masks.length > 1) {
      canvas
        ..saveLayer(
          r.rect,
          Paint()
            ..blendMode = mode ?? g.blend.engine
            ..color = Color.fromRGBO(0, 0, 0, g.opacity),
        )
        ..drawImageRect(
          r.masks[1],
          src,
          r.rect,
          Paint()..filterQuality = FilterQuality.medium,
        )
        ..drawImageRect(
          m,
          src,
          r.rect,
          Paint()
            ..filterQuality = FilterQuality.medium
            ..blendMode = BlendMode.dstIn,
        )
        ..restore();
      return;
    }
    final c = g.color;
    canvas.drawImageRect(
      m,
      src,
      r.rect,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..blendMode = mode ?? g.blend.engine
        ..colorFilter = ColorFilter.mode(
          c.withValues(alpha: (c.a * g.opacity).clamp(0.0, 1.0)),
          BlendMode.srcIn,
        ),
    );
  }

  static const _invertRgb = ColorFilter.matrix([
    -1, 0, 0, 0, 255, //
    0, -1, 0, 0, 255, //
    0, 0, -1, 0, 255, //
    0, 0, 0, 1, 0, //
  ]);

  /// Photoshop's Satin: |A − B| of two blurred copies of the shape moved
  /// ±[offset] (as exact grey arithmetic: `A − B = 1 − ((1 − A) + B)`),
  /// optionally inverted, coloured, clipped to the shape and composited
  /// with the satin's blend mode.
  void _paintSatin(
    Canvas canvas,
    SatinSpec s,
    Rect area,
    Offset offset,
    void Function(Canvas) shape,
  ) {
    final blur = s.size > 0
        ? ui.ImageFilter.blur(
            sigmaX: s.size / 2,
            sigmaY: s.size / 2,
            tileMode: TileMode.decal,
          )
        : null;
    void copy(Offset o, Color color, BlendMode mode) {
      canvas
        ..saveLayer(
          area,
          Paint()
            ..blendMode = mode
            ..colorFilter = ColorFilter.mode(color, BlendMode.srcIn)
            ..imageFilter = blur,
        )
        ..translate(o.dx, o.dy);
      shape(canvas);
      canvas.restore();
    }

    const black = Color(0xFF000000), white = Color(0xFFFFFFFF);
    void minus(Offset a, Offset b, BlendMode mode) {
      canvas.saveLayer(
        area,
        Paint()
          ..colorFilter = _invertRgb
          ..blendMode = mode,
      );
      canvas.drawRect(area, Paint()..color = white);
      copy(a, black, BlendMode.srcOver);
      copy(b, white, BlendMode.plus);
      canvas.restore();
    }

    final c = s.color, op = s.opacity;
    final r = c.r * 255, g = c.g * 255, b = c.b * 255;
    final a = c.a * op;
    canvas.saveLayer(area, Paint()..blendMode = s.blend.engine);
    canvas.saveLayer(
      area,
      Paint()
        ..colorFilter = ColorFilter.matrix([
          0, 0, 0, 0, r, //
          0, 0, 0, 0, g, //
          0, 0, 0, 0, b, //
          if (s.invert) ...[-a, 0, 0, 0, a * 255] else ...[a, 0, 0, 0, 0],
        ]),
    );
    canvas.drawRect(area, Paint()..color = black);
    minus(offset, -offset, BlendMode.srcOver); // A − B
    minus(-offset, offset, BlendMode.plus); // + (B − A)
    canvas.restore();
    canvas.saveLayer(area, Paint()..blendMode = BlendMode.dstIn);
    shape(canvas);
    canvas
      ..restore()
      ..restore();
  }

  /// Draws a mask as alpha (opaque = visible) over [area]: starts white
  /// (reveal all) and applies every stroke in order.
  static void paintMask(
    Canvas canvas,
    List<MaskStroke> mask,
    Rect area, {
    MaskImageLookup? images,
  }) {
    canvas.drawRect(area, Paint()..color = const Color(0xFFFFFFFF));
    for (final s in mask) {
      paintMaskStroke(canvas, s, area, images);
    }
  }

  /// Draws one mask stroke inside a mask layer. Photoshop semantics: the
  /// stroke replaces the mask with its grey [MaskStroke.value] by its
  /// coverage × opacity — `new = old·(1 − c) + grey·c` — done as an erase
  /// (dstOut) followed by an additive (plus) pass over the same shape.
  static void paintMaskStroke(
    Canvas canvas,
    MaskStroke s, [
    Rect? area,
    MaskImageLookup? images,
  ]) {
    final whole = area ?? const Rect.fromLTWH(-1e5, -1e5, 2e5, 2e5);
    final v = s.value.clamp(0.0, 1.0), a = s.opacity.clamp(0.0, 1.0);
    if (a <= 0) return;

    // Bitmap coverage (selections turned into masks).
    if (s.shape == MaskShape.image) {
      final id = s.assetId;
      final img = id == null ? null : images?.call(id);
      if (img == null || s.points.length < 2) return;
      final src = Rect.fromLTWH(
        0,
        0,
        img.width.toDouble(),
        img.height.toDouble(),
      );
      final dst = Rect.fromPoints(s.points[0], s.points[1]);
      canvas.drawImageRect(
        img,
        src,
        dst,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..blendMode = BlendMode.dstOut
          ..color = Color.fromRGBO(0, 0, 0, a),
      );
      if (v * a > 0) {
        canvas.drawImageRect(
          img,
          src,
          dst,
          Paint()
            ..filterQuality = FilterQuality.medium
            ..blendMode = BlendMode.plus
            ..colorFilter = ColorFilter.mode(
              Color.fromRGBO(255, 255, 255, v * a),
              BlendMode.srcIn,
            ),
        );
      }
      return;
    }

    // Whole-mask fill and gradients.
    if (s.shape == MaskShape.fill ||
        s.shape == MaskShape.linear ||
        s.shape == MaskShape.radial) {
      canvas.drawRect(
        whole,
        Paint()
          ..blendMode = BlendMode.dstOut
          ..color = Color.fromRGBO(255, 255, 255, a),
      );
      final add = Paint()..blendMode = BlendMode.plus;
      if (s.shape == MaskShape.fill || s.points.length < 2) {
        if (v * a <= 0) return;
        add.color = Color.fromRGBO(255, 255, 255, v * a);
      } else {
        final c0 = Color.fromRGBO(255, 255, 255, v * a);
        final c1 = Color.fromRGBO(255, 255, 255, (1 - v) * a);
        final p0 = s.points[0], p1 = s.points[1];
        add.shader = s.shape == MaskShape.linear
            ? ui.Gradient.linear(p0, p1, [c0, c1])
            : ui.Gradient.radial(p0, math.max(0.5, (p1 - p0).distance), [
                c0,
                c1,
              ]);
      }
      canvas.drawRect(whole, add);
      return;
    }

    if (s.points.isEmpty && s.contour == null) return;
    void draw(Paint paint) {
      paint.isAntiAlias = true;
      if (s.softness > 0) {
        paint.maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          math.max(0.5, s.width * s.softness * 0.35),
        );
      }
      _drawMaskGeometry(canvas, s, paint);
    }

    // Pure black/white at full strength: one pass is enough.
    if (v == 0) {
      draw(
        Paint()
          ..blendMode = BlendMode.dstOut
          ..color = Color.fromRGBO(255, 255, 255, a),
      );
      return;
    }
    if (v == 1 && a == 1) {
      draw(Paint()..color = const Color(0xFFFFFFFF));
      return;
    }
    // Grey or partial opacity: erase by the coverage, then add the grey
    // (both straight onto the mask, so they blend with what is there).
    draw(
      Paint()
        ..blendMode = BlendMode.dstOut
        ..color = Color.fromRGBO(255, 255, 255, a),
    );
    draw(
      Paint()
        ..blendMode = BlendMode.plus
        ..color = Color.fromRGBO(255, 255, 255, v * a),
    );
  }

  static void _drawMaskGeometry(Canvas canvas, MaskStroke s, Paint paint) {
    if (s.contour != null) {
      final c = s.contour!;
      if (c.nodes.length < 2) return;
      canvas.drawPath(contourPath(c.copyWith(closed: true)), paint);
      return;
    }
    if (s.shape == MaskShape.area) {
      if (s.points.length < 3) return;
      canvas.drawPath(Path()..addPolygon(s.points, true), paint);
      return;
    }
    if (s.points.length == 1) {
      canvas.drawCircle(s.points.first, s.width / 2, paint);
      return;
    }
    final path = Path()..moveTo(s.points.first.dx, s.points.first.dy);
    for (final p in s.points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      path,
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = s.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  double _minScale(LayerTransform t) =>
      math.max(0.0001, math.min(t.scaleX.abs(), t.scaleY.abs()));

  void _paintContent(Canvas canvas, Layer layer, Set<String> hidden) {
    // Photoshop's own pixels for what the app can't draw the same, until
    // the layer is edited.
    final look = liveLook(layer);
    if (look != null) {
      final img = assets.imageOf(look.assetId);
      if (img != null) {
        canvas.save();
        look.applyInverse(canvas);
        canvas.drawImageRect(
          img,
          Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
          look.rect,
          Paint()
            ..filterQuality = FilterQuality.medium
            ..isAntiAlias = true,
        );
        canvas.restore();
        return;
      }
    }
    switch (layer) {
      case GroupLayer g:
        if (g.artboard case final a?) {
          canvas
            ..save()
            ..clipRect(a.rect);
          paintArtboardBackground(canvas, a);
          paintLayers(canvas, g.children, hidden: hidden);
          canvas.restore();
        } else {
          paintLayers(canvas, g.children, hidden: hidden);
        }
      case SmartObjectLayer l:
        paintSmartContent(canvas, l);
      case AdjustmentLayer _:
        // Applied to what is below it by paintLayers.
        break;
      case RasterLayer l:
        final img = assets.imageOf(l.assetId);
        final dst = Rect.fromCenter(
          center: Offset.zero,
          width: l.width,
          height: l.height,
        );
        if (img == null) {
          canvas.drawRect(dst, Paint()..color = const Color(0x22888888));
          return;
        }
        canvas.drawImageRect(
          img,
          Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
          dst,
          Paint()
            ..filterQuality = FilterQuality.medium
            ..isAntiAlias = true,
        );
      case TextLayer l:
        final t = l.props.transform;
        TextLayoutCache.instance.paint(
          canvas,
          l,
          pixelScale * math.max(t.scaleX.abs(), t.scaleY.abs()),
        );
      case IconLayer l:
        final path = iconPath(l);
        final b = path.getBounds();
        canvas.drawPath(path, l.fill.applyTo(Paint()..isAntiAlias = true, b));
        if (l.strokeWidth > 0) {
          canvas.drawPath(
            path,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = l.strokeWidth
              ..strokeJoin = StrokeJoin.round
              ..color = l.strokeColor
              ..isAntiAlias = true,
          );
        }
      case PathLayer l:
        paintPathLayer(canvas, l);
      case DrawingLayer l:
        paintDrawing(canvas, l);
      case ShapeLayer l:
        final path = buildShapePath(l);
        final bounds = path.getBounds();
        canvas.drawPath(
          path,
          l.fill.applyTo(Paint()..isAntiAlias = true, bounds),
        );
        if (l.strokeWidth > 0) {
          canvas.drawPath(
            path,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = l.strokeWidth
              ..strokeJoin = StrokeJoin.round
              ..color = l.strokeColor
              ..isAntiAlias = true,
          );
        }
    }
  }

  /// Renders [doc] to an image at [scale] (1 = document pixels), optionally
  /// capped so the longest side is at most [maxSide]. A [matte] color is
  /// painted underneath (needed for formats without alpha, like JPEG).
  Future<ui.Image> renderImage(
    PixDocument doc, {
    double scale = 1,
    double? maxSide,
    Color? matte,
    int? width,
    int? height,
  }) async {
    await assets.decodeAll(doc.renderAssets);
    final longest = math.max(doc.width, doc.height);
    var s = scale;
    if (maxSide != null) s = math.min(s, maxSide / longest);
    final w = width ?? math.max(1, (doc.width * s).round());
    final h = height ?? math.max(1, (doc.height * s).round());
    await prepareStyles(doc.layers, math.max(w / doc.width, h / doc.height));
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    if (matte != null) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Paint()..color = matte,
      );
    }
    canvas.scale(w / doc.width, h / doc.height);
    await DocumentRenderer(
      assets,
      effects: effects,
      pixelScale: math.max(w / doc.width, h / doc.height),
    ).paintAsync(canvas, doc);
    final picture = recorder.endRecording();
    final image = await picture.toImage(w, h);
    picture.dispose();
    return image;
  }

  Future<Uint8List> renderPng(PixDocument doc, {double? maxSide}) async {
    final img = await renderImage(doc, maxSide: maxSide);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return data!.buffer.asUint8List();
  }

  /// Renders [layers] (bottom → top, as siblings) into a bitmap covering
  /// their combined bounds including effect spill. Used by merge, flatten
  /// and rasterize. Returns the PNG bytes and where it sits in the document.
  /// What [layers] cover once painted: their bounds grown by shadows,
  /// glows and strokes, in whole pixels.
  Rect visualBounds(List<Layer> layers) {
    final visible = [
      for (final l in layers)
        if (l.props.visible) l,
    ];
    if (visible.isEmpty) return Rect.zero;
    final b = unionBounds(visible).inflate(_effectSpill(visible));
    return Rect.fromLTRB(
      b.left.floorToDouble(),
      b.top.floorToDouble(),
      b.right.ceilToDouble(),
      b.bottom.ceilToDouble(),
    );
  }

  Future<(Uint8List png, Rect bounds)?> rasterize(
    List<Layer> layers, {
    double maxSide = 8192,
  }) async {
    final visible = [
      for (final l in layers)
        if (l.props.visible) l,
    ];
    if (visible.isEmpty) return null;
    await assets.decodeAll({for (final l in visible) ...assetsOf(l)});
    var bounds = unionBounds(visible).inflate(_effectSpill(visible));
    await prepareStyles(
      visible,
      math.min(
        1.0,
        maxSide / math.max(1, math.max(bounds.width, bounds.height)),
      ),
    );
    if (bounds.isEmpty) return null;
    bounds = Rect.fromLTRB(
      bounds.left.floorToDouble(),
      bounds.top.floorToDouble(),
      bounds.right.ceilToDouble(),
      bounds.bottom.ceilToDouble(),
    );
    final scale = math.min(
      1.0,
      maxSide / math.max(bounds.width, bounds.height),
    );
    final w = math.max(1, (bounds.width * scale).round());
    final h = math.max(1, (bounds.height * scale).round());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(scale)
      ..translate(-bounds.left, -bounds.top);
    paintLayers(canvas, visible);
    final picture = recorder.endRecording();
    final image = await picture.toImage(w, h);
    picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return (data!.buffer.asUint8List(), bounds);
  }

  /// [layers] painted at 1:1 as straight RGBA over their visual bounds,
  /// limited to [clip] (document pixels); null when nothing shows. Used by
  /// the PSD export.
  Future<(Uint8List, Rect)?> rasterizeRgba(
    List<Layer> layers, {
    required Rect clip,
  }) async {
    final visible = [
      for (final l in layers)
        if (l.props.visible) l,
    ];
    if (visible.isEmpty) return null;
    await assets.decodeAll({for (final l in visible) ...assetsOf(l)});
    var bounds = unionBounds(visible).inflate(_effectSpill(visible));
    bounds = bounds.intersect(clip);
    if (bounds.width < 1 || bounds.height < 1) return null;
    bounds = Rect.fromLTRB(
      bounds.left.floorToDouble(),
      bounds.top.floorToDouble(),
      bounds.right.ceilToDouble(),
      bounds.bottom.ceilToDouble(),
    );
    await prepareStyles(visible, 1);
    final w = bounds.width.round(), h = bounds.height.round();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..translate(-bounds.left, -bounds.top);
    paintLayers(canvas, visible);
    final picture = recorder.endRecording();
    final image = await picture.toImage(w, h);
    picture.dispose();
    final data = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    image.dispose();
    return (data!.buffer.asUint8List(), bounds);
  }

  /// How far effects (blur, shadows, glow) can paint outside layer bounds.
  double _effectSpill(Iterable<Layer> layers) {
    var spill = 0.0;
    for (final l in layers) {
      var own = 0.0;
      for (final e in l.props.effects) {
        if (!e.enabled) continue;
        final def = _fx[e.type];
        if (def == null) continue;
        own = math.max(own, (def.blurSigma?.call(e) ?? 0) * 3);
        final s = def.shadow?.call(e);
        if (s != null) own = math.max(own, s.blur * 1.5 + s.offset.distance);
        if (def.extrude?.call(e) case final x?) {
          own = math.max(own, _extrudeReach(x, layerLocalRect(l), 1) + 2);
        }
        if (e.type == 'bevel') own = math.max(own, BevelParams.of(e).reach);
        if (e.type == 'glow') own = math.max(own, GlowParams.of(e).reach);
        if (e.type == 'satin') {
          final st = SatinSpec.of(e);
          own = math.max(own, st.size * 1.5 + st.distance);
        }
      }
      // Pixel filters spread the layer's pixels (in layer units).
      final filterReach = _ShapeSource.reachOf(this, l);
      if (filterReach > 0) {
        final t = l.props.transform;
        own += filterReach * math.max(t.scaleX.abs(), t.scaleY.abs());
      }
      // Shadows and glows start from the stroke's edge.
      final st = l.props.stroke;
      if (st != null && st.visible) {
        final t = l.props.transform;
        own += st.outside * math.max(t.scaleX.abs(), t.scaleY.abs()) + 2;
      }
      spill = math.max(spill, own);
      if (l is GroupLayer) spill = math.max(spill, _effectSpill(l.children));
    }
    return spill;
  }
}

class _StyleJob {
  _StyleJob(
    this.key,
    this.result, {
    required this.exact,
    required this.effectId,
  });
  final Object key;
  final String effectId;
  final MaskResult? result;
  BevelParams? bevel;
  GlowParams? glow;

  /// Whether [result] is for exactly these settings at full resolution
  /// (not a preview or a previous result).
  final bool exact;
}

/// A layer's shape (content + mask) rendered once into a bitmap in its
/// local space, then drawn ("stamped") as often as effects need it.
class _Stamp {
  _Stamp._(this.image, this.rect);

  static _Stamp of(
    Layer layer,
    void Function(Canvas) shape,
    double pixelScale, {
    double extra = 0,
  }) {
    final t = layer.props.transform;
    final local = layerLocalRect(layer).inflate(4 + extra);
    final layerScale = math.max(t.scaleX.abs(), t.scaleY.abs());
    var rs = pixelScale * layerScale;
    rs = math.min(rs, 4096 / math.max(local.width, local.height));
    rs = math.max(rs, 0.05);
    final w = math.max(1, (local.width * rs).ceil());
    final h = math.max(1, (local.height * rs).ceil());
    final recorder = ui.PictureRecorder();
    final c = Canvas(recorder)
      ..scale(w / local.width, h / local.height)
      ..translate(-local.left, -local.top);
    shape(c);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(w, h);
    picture.dispose();
    return _Stamp._(image, local);
  }

  final ui.Image image;
  final Rect rect;
  static final Paint _paint = Paint()..filterQuality = FilterQuality.medium;

  void draw(Canvas canvas, [Offset offset = Offset.zero, Paint? paint]) {
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      rect.shift(offset),
      paint ?? _paint,
    );
  }

  /// Pixels per local unit.
  double get _res => image.width / rect.width;

  /// A new stamp of [w]×[h] over [box], drawn by [paint].
  static _Stamp _make(Rect box, double res, void Function(Canvas c) paint) {
    final w = math.max(1, (box.width * res).ceil());
    final h = math.max(1, (box.height * res).ceil());
    final recorder = ui.PictureRecorder();
    final c = Canvas(recorder)
      ..scale(w / box.width, h / box.height)
      ..translate(-box.left, -box.top);
    paint(c);
    final picture = recorder.endRecording();
    final out = picture.toImageSync(w, h);
    picture.dispose();
    return _Stamp._(out, box);
  }

  /// Offsets covering a disk of radius [r] (local units): rings about
  /// every 3 output pixels, up to 48 points each — morphology by stamping.
  static List<Offset> _disk(double r, double res) {
    if (r <= 0) return const [];
    final rings = (r * res / 3).ceil().clamp(1, 6);
    final out = <Offset>[];
    for (var k = 1; k <= rings; k++) {
      final rr = r * k / rings;
      final n = (2 * math.pi * rr * res / 2.5).ceil().clamp(8, 48);
      for (var i = 0; i < n; i++) {
        out.add(Offset.fromDirection(2 * math.pi * i / n, rr));
      }
    }
    return out;
  }

  /// Photoshop's Stroke style from this shape: grow it by the outside
  /// width, take away the shape shrunk by the inside width, and colour
  /// the band with the stroke's fill (laid out over [layerBox] grown by
  /// the outside width).
  _Stamp strokeBand(LayerStroke s, Rect layerBox, {bool quick = false}) {
    // Quick: a light stand-in while the exact band computes.
    final res = quick ? math.min(_res, 0.6 * _res) : _res;
    final outR = s.outside, inR = s.inside;
    final box = rect.inflate(outR + 2);
    // Grown and shrunk shapes as true morphology — the maximum (or
    // minimum) of the alpha under a disk, like Photoshop. Stamping the
    // layer over itself summed faint pixels (soft shadows inside a photo)
    // into solid ones, more so at higher resolutions, so the export's
    // stroke differed from the one on screen.
    final gray = _make(box, res, (c) {
      c.drawRect(box, Paint()..color = const Color(0xFF000000));
      draw(c, Offset.zero, Paint()..colorFilter = _alphaToGray);
    });
    if (s.bursts) {
      final band = _burstBand(gray, s, box);
      gray.dispose();
      return band;
    }
    final grown = _morph(gray, outR, grow: true);
    final shrunk = inR > 0 ? _morph(gray, inR, grow: false) : null;
    gray.dispose();
    final band = _make(box, res, (c) {
      c.saveLayer(box, Paint());
      grown.draw(c);
      // Minus the shrunk shape.
      if (shrunk != null) {
        shrunk.draw(c, Offset.zero, Paint()..blendMode = BlendMode.dstOut);
      } else {
        draw(c, Offset.zero, Paint()..blendMode = BlendMode.dstOut);
      }
      // Colour it.
      c.drawRect(
        box,
        s.fill.applyTo(Paint(), layerBox.inflate(outR))
          ..blendMode = BlendMode.srcIn,
      );
      c.restore();
    });
    grown.dispose();
    shrunk?.dispose();
    return band;
  }

  /// A Shape Burst band: rings grown (outside) or shrunk (inside) by
  /// steps across the band, each in the gradient's colour there, widest
  /// first — the band's colour follows the distance from the edge.
  _Stamp _burstBand(_Stamp gray, LayerStroke s, Rect box) {
    final res = _res;
    final n = (s.size * res / 2).clamp(2.0, 12.0).round();
    final rings = <(_Stamp, Color)>[];
    for (var k = n; k >= 1; k--) {
      final f = k / n;
      if (s.outside > 0) {
        rings.add((_morph(gray, s.outside * f, grow: true), s.fill.colorAt(f)));
      } else {
        // Inside: the shape minus a shrunk copy, deeper rings first.
        final shrunk = _morph(gray, s.inside * f, grow: false);
        final ring = _make(box, res, (c) {
          c.saveLayer(box, Paint());
          draw(c);
          shrunk.draw(c, Offset.zero, Paint()..blendMode = BlendMode.dstOut);
          c.restore();
        });
        shrunk.dispose();
        rings.add((ring, s.fill.colorAt(1 - f)));
      }
    }
    final band = _make(box, res, (c) {
      c.saveLayer(box, Paint());
      for (final (ring, color) in rings) {
        ring.draw(
          c,
          Offset.zero,
          Paint()..colorFilter = ColorFilter.mode(color, BlendMode.srcIn),
        );
      }
      if (s.outside > 0) {
        if (s.inside > 0) {
          final shrunk = _morph(gray, s.inside, grow: false);
          shrunk.draw(c, Offset.zero, Paint()..blendMode = BlendMode.dstOut);
          shrunk.dispose();
        } else {
          draw(c, Offset.zero, Paint()..blendMode = BlendMode.dstOut);
        }
      }
      c.restore();
    });
    for (final (ring, _) in rings) {
      ring.dispose();
    }
    return band;
  }

  /// [gray] (an opaque grey image of an alpha: grey = alpha) grown
  /// ([grow]) or shrunk by [r] (local units), back as alpha: the max /
  /// min of the alpha under a disk, stamped with Lighten / Darken on
  /// opaque greys so values never add up. Each pass is a plain draw —
  /// Impeller dropped colour filters on Lighten / Darken draws, which
  /// emptied the shrunk shape and filled inside strokes solid.
  static _Stamp _morph(_Stamp gray, double r, {required bool grow}) {
    final box = gray.rect, res = gray._res;
    final spread = _make(box, res, (c) {
      gray.draw(c, Offset.zero, Paint());
      final p = Paint()
        ..blendMode = grow ? BlendMode.lighten : BlendMode.darken;
      for (final o in _disk(r, res)) {
        gray.draw(c, o, p);
      }
    });
    final out = _make(
      box,
      res,
      (c) => spread.draw(c, Offset.zero, Paint()..colorFilter = _grayToAlpha),
    );
    spread.dispose();
    return out;
  }

  static const _alphaToGray = ColorFilter.matrix([
    0, 0, 0, 1, 0, //
    0, 0, 0, 1, 0, //
    0, 0, 0, 1, 0, //
    0, 0, 0, 0, 255, //
  ]);
  static const _grayToAlpha = ColorFilter.matrix([
    0, 0, 0, 0, 255, //
    0, 0, 0, 0, 255, //
    0, 0, 0, 0, 255, //
    1, 0, 0, 0, 0, //
  ]);

  void dispose() => image.dispose();
}

/// A layer's own pixels as effects see them: the content, run through the
/// layer's pixel filters (blur, noise…) when it has any. Filtered content
/// is rendered once, at the output resolution, and drawn from a bitmap.
class _ShapeSource {
  _ShapeSource._(
    this._r,
    this._layer,
    this._hidden,
    this._filtered,
    this.reach, {
    this.owned = true,
  });

  /// Whether [dispose] frees the filtered pixels (not when cached).
  final bool owned;

  static _ShapeSource of(DocumentRenderer r, Layer layer, Set<String> hidden) {
    final local = layerLocalRect(layer);
    final filters = _filters(r, layer, local);
    if (filters.isEmpty) return _ShapeSource._(r, layer, hidden, null, 0);
    final space = _space(layer);
    var reach = 0.0;
    for (final f in filters) {
      reach += f.filter.reachIn(space);
    }
    final box = local.inflate(reach + 2);
    if (box.isEmpty || !box.isFinite) {
      return _ShapeSource._(r, layer, hidden, null, 0);
    }
    final t = layer.props.transform;
    final want = r.pixelScale * math.max(t.scaleX.abs(), t.scaleY.abs());
    // Power-of-two resolution buckets, so moving, turning and small
    // scale changes reuse the filtered pixels; capped for speed (lower
    // on screen than for export).
    var rs = math.pow(2, (math.log(math.max(want, 1e-3)) / math.ln2).ceil());
    final cap = r.cache != null ? 2048.0 : 4096.0;
    rs = math.min(rs, cap / math.max(box.width, box.height));
    rs = math.max(rs, 0.05);
    final cacheable = layer is! GroupLayer && hidden.isEmpty;
    final key = cacheable
        ? (
            layer.withProps(
              layer.props.copyWith(
                transform: const LayerTransform(),
                opacity: 1,
                blendMode: PixBlendMode.normal,
                clip: false,
                mask: const [],
                clearStroke: true,
                fillOpacity: 1,
                effects: [
                  for (final e in layer.props.effects)
                    if (e.enabled && r._fx[e.type]?.filter != null) e,
                ],
              ),
            ),
            rs,
            space,
            TextLayoutCache.generation,
          )
        : null;
    final hit = key == null ? null : _filteredCache.remove(key);
    if (hit != null) {
      _filteredCache[key!] = hit;
      return _ShapeSource._(r, layer, hidden, hit, reach + 2, owned: false);
    }
    // On screen, while the layer changes every frame (turning, scaling,
    // dragging a filter slider), filtering anew on each frame made the
    // editor crawl. Show the last result instead — it turns and scales
    // with the layer — and filter again once the change rests; costly
    // filters under a slider refresh at a pace they can keep.
    final now = DateTime.now();
    final recent = key == null ? null : _recent[layer.id];
    if (key != null && r._live && recent != null) {
      final sameContent = recent.content == key.$1;
      // Busy = the settings changed recently. Repaints with the same
      // settings (other background work landing) must not count, or the
      // stale result is kept forever and never catches up.
      if (recent.lastKey != key) {
        recent
          ..lastKey = key
          ..requested = now;
      }
      final busy = now.difference(recent.requested) < _busyWindow;
      final pace = Duration(milliseconds: math.max(120, recent.costMs * 3));
      if (busy &&
          (sameContent ||
              (recent.costMs > 30 && now.difference(recent.computed) < pace))) {
        _settle(layer.id);
        staleServed++;
        return _ShapeSource._(
          r,
          layer,
          hidden,
          recent.stamp,
          recent.reach,
          owned: false,
        );
      }
    }
    final watch = Stopwatch()..start();
    // The unfiltered pixels are kept too: while a filter's settings change
    // (a Levels or Curves slider), only the filter runs again. (On screen
    // only: exports are big and one-off.)
    final plainKey = key == null || !r._live
        ? null
        : (
            layer.withProps(
              key.$1.props.copyWith(
                effects: [
                  for (final e in layer.props.effects)
                    if (e.enabled && r._fx[e.type]?.filter == null) e,
                ],
              ),
            ),
            rs,
            box,
            TextLayoutCache.generation,
          );
    final kept = plainKey == null ? null : _plainCache[layer.id];
    final _Stamp plain;
    if (kept != null && kept.$1 == plainKey) {
      plain = kept.$2;
    } else {
      plain = _Stamp._make(
        box,
        rs.toDouble(),
        (c) => r._paintContent(c, layer, hidden),
      );
      if (plainKey != null) {
        // Replaced images are left to the garbage collector (a filter may
        // still be reading one).
        _plainCache.remove(layer.id);
        _plainCache[layer.id] = (plainKey, plain);
        while (_plainCache.length > 3) {
          _plainCache.remove(_plainCache.keys.first);
        }
      }
    }
    final out = FilterEngine.apply(
      plain.image,
      box,
      filters,
      space: space,
      // Photos blur with solid edges, as in Photoshop.
      solid: layer is RasterLayer ? local : null,
    );
    if (plainKey == null) plain.dispose();
    final stamp = _Stamp._(out, box);
    if (key != null) {
      _recent[layer.id] = _RecentFilter(
        key.$1,
        stamp,
        reach + 2,
        watch.elapsedMilliseconds,
        now,
      )..lastKey = key;
      while (_recent.length > 8) {
        _recent.remove(_recent.keys.first);
      }
      _filteredCache[key] = stamp;
      // Evicted images are left to the garbage collector: a plan being
      // painted may still hold them.
      while (_filteredCache.length > 4) {
        _filteredCache.remove(_filteredCache.keys.first);
      }
      return _ShapeSource._(r, layer, hidden, stamp, reach + 2, owned: false);
    }
    return _ShapeSource._(r, layer, hidden, stamp, reach + 2);
  }

  /// Recently filtered layer pixels (filters are the slow part).
  static final LinkedHashMap<Object, _Stamp> _filteredCache = LinkedHashMap();

  /// A few layers' unfiltered pixels, by layer id.
  static final LinkedHashMap<String, (Object, _Stamp)> _plainCache =
      LinkedHashMap();

  /// Each layer's latest filtered pixels, whatever its placement.
  static final LinkedHashMap<String, _RecentFilter> _recent = LinkedHashMap();

  /// Requests closer together than this mean the layer is being changed.
  static const _busyWindow = Duration(milliseconds: 450);

  /// Counts filter results served from earlier settings (see the layer
  /// cache, which must not keep a bitmap made from one).
  static int staleServed = 0;

  /// Lets go of the kept filter results (the system is short of memory).
  static void trim() {
    _filteredCache.clear();
    _plainCache.clear();
    _recent.clear();
  }

  static final Map<String, Timer> _settleTimers = {};

  /// Repaints once [id] has stopped changing, so its filters catch up.
  static void _settle(String id) {
    _settleTimers[id]?.cancel();
    _settleTimers[id] = Timer(
      _busyWindow + const Duration(milliseconds: 40),
      () {
        _settleTimers.remove(id);
        MaskJobCache.instance.refresh();
      },
    );
  }

  static List<FilterStep> _filters(DocumentRenderer r, Layer layer, Rect box) =>
      [
        // Warps first (Photoshop bends the layer, then filters it).
        for (final e in [
          ...layer.props.effects.where((e) => e.type == 'warp'),
          ...layer.props.effects.where((e) => e.type != 'warp'),
        ])
          if (e.enabled)
            if (r._fx[e.type]?.filter?.call(e, box) case final f?)
              FilterStep(
                f,
                mode: PixBlendMode
                    .values[e
                        .number('blend', 0)
                        .round()
                        .clamp(0, PixBlendMode.values.length - 1)]
                    .engine,
                opacity: e.number('opacity', 1),
              ),
      ];

  /// Document pixels → [layer]'s units, for filter distances (rounded,
  /// so tiny transform changes reuse the filtered pixels).
  static FilterSpace _space(Layer layer) {
    final t = layer.props.transform;
    double q(double v) => (v * 1000).roundToDouble() / 1000;
    return FilterSpace.inverseOf(q(t.rotation), q(t.scaleX), q(t.scaleY));
  }

  /// How far [layer]'s filters spread its pixels (layer units).
  static double reachOf(DocumentRenderer r, Layer layer) {
    final space = _space(layer);
    var reach = 0.0;
    for (final f in _filters(r, layer, layerLocalRect(layer))) {
      reach += f.filter.reachIn(space);
    }
    return reach == 0 ? 0 : reach + 2;
  }

  final DocumentRenderer _r;
  final Layer _layer;
  final Set<String> _hidden;
  final _Stamp? _filtered;

  /// Extra room the filtered pixels need around the layer box.
  final double reach;

  void draw(Canvas c) {
    final f = _filtered;
    f == null ? _r._paintContent(c, _layer, _hidden) : f.draw(c);
  }

  void dispose() {
    if (owned) _filtered?.dispose();
  }
}

/// One piece of a layer, composited on its own with [mode] and [alpha];
/// the [body] (the layer itself) uses the layer's blend mode.
class _Part {
  _Part(this.mode, this.alpha, this.draw, {this.body = false});
  final BlendMode mode;
  final double alpha;
  final bool body;
  final void Function(Canvas c) draw;
}

/// What a layer draws, ready to paint (see `DocumentRenderer._plan`).
class _LayerPlan {
  _LayerPlan(
    this.parts,
    this.bounds, {
    required this.isolate,
    required this.applyMask,
    required this.onDispose,
  });

  final List<_Part> parts;
  final Rect? bounds;

  /// Painted as one group (groups; Layer Mask Hides Effects).
  final bool isolate;
  final void Function(Canvas c)? applyMask;
  final VoidCallback onDispose;

  void paint(
    Canvas canvas, {
    required BlendMode blend,
    required double opacity,
  }) {
    if (isolate) {
      canvas.saveLayer(
        bounds,
        Paint()
          ..color = Color.fromRGBO(0, 0, 0, opacity.clamp(0.0, 1.0))
          ..blendMode = blend,
      );
      for (final p in parts) {
        _draw(canvas, p, p.body ? BlendMode.srcOver : p.mode, p.alpha);
      }
      applyMask?.call(canvas);
      canvas.restore();
      return;
    }
    // Consecutive plain parts (the layer and its stroke, say) take the
    // layer's opacity together, as one — like Photoshop, and exactly as
    // the canvas's cached bitmaps do. Fading each on its own let a stroke
    // show through the content it overlaps, so exports differed from the
    // screen.
    var i = 0;
    while (i < parts.length) {
      final p = parts[i];
      final mode = p.body ? blend : p.mode;
      var j = i + 1;
      if (mode == BlendMode.srcOver && p.alpha >= 1) {
        while (j < parts.length &&
            (parts[j].body ? blend : parts[j].mode) == BlendMode.srcOver &&
            parts[j].alpha >= 1) {
          j++;
        }
      }
      if (j - i == 1) {
        _draw(canvas, p, mode, p.alpha * opacity);
      } else {
        final fade = opacity < 1;
        if (fade) {
          canvas.saveLayer(
            bounds,
            Paint()..color = Color.fromRGBO(0, 0, 0, opacity.clamp(0.0, 1.0)),
          );
        }
        for (var k = i; k < j; k++) {
          parts[k].draw(canvas);
        }
        if (fade) canvas.restore();
      }
      i = j;
    }
  }

  void _draw(Canvas c, _Part p, BlendMode mode, double alpha) {
    if (mode == BlendMode.srcOver && alpha >= 1) {
      p.draw(c);
      return;
    }
    c.saveLayer(
      bounds,
      Paint()
        ..blendMode = mode
        ..color = Color.fromRGBO(0, 0, 0, alpha.clamp(0.0, 1.0)),
    );
    p.draw(c);
    c.restore();
  }

  void dispose() => onDispose();
}

/// Compares by identity (for caching by an immutable object).
class _Identity {
  const _Identity(this.value);
  final Object value;
  @override
  bool operator ==(Object other) =>
      other is _Identity && identical(other.value, value);
  @override
  int get hashCode => identityHashCode(value);
}

/// A mask's earlier strokes, already rendered (see `_maskImage`).
class _MaskBase {
  _MaskBase(this.strokes, this.area, this.res, this.image);
  final List<MaskStroke> strokes;
  final Rect area;
  final double res;
  final ui.Image image;
}

/// A layer's most recent filtered pixels and what they cost.
class _RecentFilter {
  _RecentFilter(
    this.content,
    this.stamp,
    this.reach,
    this.costMs,
    this.computed,
  ) : requested = computed;
  final Object content;
  final _Stamp stamp;
  final double reach;
  final int costMs;
  final DateTime computed;

  /// When the settings last changed, and to what.
  DateTime requested;
  Object? lastKey;
}

/// Identifies a shader-blended result: the same layer objects (compared
/// by identity — layers are immutable), background and area.
class _BlendKey {
  _BlendKey(this.layers, this.hidden, this.under, this.area, this.w, this.h);
  final List<Layer> layers;
  final Set<String> hidden;
  final Object? under;
  final Rect area;
  final int w, h;

  @override
  bool operator ==(Object other) {
    if (other is! _BlendKey ||
        other.w != w ||
        other.h != h ||
        other.area != area ||
        other.under != under ||
        other.layers.length != layers.length ||
        !setEquals(other.hidden, hidden)) {
      return false;
    }
    for (var i = 0; i < layers.length; i++) {
      if (!identical(other.layers[i], layers[i])) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    w,
    h,
    area,
    under,
    Object.hashAll(layers.map(identityHashCode)),
  );
}

/// What a flattened run image shows (see DocumentRenderer._drawRun).
class _RunKey {
  _RunKey(
    this.layers,
    this.under,
    this.scale,
    this.area,
    this.gen,
    this.revision,
    this.hidden,
  );
  final List<Layer> layers;
  final Object? under;
  final double scale;
  final Rect area;
  final int gen, revision;
  final String hidden;

  @override
  late final int hashCode = Object.hash(
    Object.hashAll(layers),
    under,
    scale,
    area,
    gen,
    revision,
    hidden,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _RunKey &&
          other.hashCode == hashCode &&
          other.scale == scale &&
          other.area == area &&
          other.gen == gen &&
          other.revision == revision &&
          other.hidden == hidden &&
          other.under == under &&
          listEquals(other.layers, layers);
}
