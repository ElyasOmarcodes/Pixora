import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../model/layer.dart';

/// One bitmap of a cached layer, composited with [mode] at [alpha]
/// (times the layer's opacity).
class CachedPart {
  CachedPart(this.image, this.mode, this.alpha);
  final ui.Image image;
  final ui.BlendMode mode;
  final double alpha;
}

/// A layer rendered once into bitmaps (one per differently blended part):
/// [rect] is where they sit in document space relative to the layer's
/// position.
class CachedLayer {
  CachedLayer(this.parts, this.rect, this.pixelScale);
  final List<CachedPart> parts;
  final ui.Rect rect;
  final double pixelScale;

  int get pixels {
    var n = 0;
    for (final p in parts) {
      n += p.image.width * p.image.height;
    }
    return n;
  }

  void dispose() {
    for (final p in parts) {
      p.image.dispose();
    }
  }
}

/// Keeps rendered bitmaps of expensive layers (layer styles, 3D, curved
/// text, masks) so the canvas redraws them as a single image instead of
/// recomputing every effect each frame. Moving a layer keeps its bitmap;
/// only a change to its content, effects, rotation, scale or the zoom
/// level renders it again.
class LayerRasterCache {
  /// 24 M pixels (96 MB): phones share graphics memory with the rest of
  /// the app — a bigger budget at high zoom starved even the text of the
  /// toolbar (its glyphs vanished).
  LayerRasterCache({this.maxPixels = 24 * 1024 * 1024});

  /// Memory budget in pixels (4 bytes each).
  final int maxPixels;

  final LinkedHashMap<(Layer, double, int, int, ui.Rect?), CachedLayer>
  _entries = LinkedHashMap();
  final Map<(Layer, double, int, int, ui.Rect?), int> _used = {};
  int _pixels = 0;
  int _frame = 0;

  /// Starts painting a new picture of the document: what it uses now (and
  /// used for the last one) is the working set, never evicted to make room
  /// for more of the same picture — that re-rendered every big layer each
  /// frame, filled graphics memory and closed the app on large projects.
  void beginFrame() => _frame++;

  bool _pinned((Layer, double, int, int, ui.Rect?) k) =>
      (_used[k] ?? -9) >= _frame - 1;

  /// Makes room for a bitmap of [pixels], dropping only bitmaps not in the
  /// working set, and tells whether it now fits.
  bool admit(int pixels) {
    if (_pixels + pixels <= maxPixels) return true;
    for (final k in _entries.keys.toList()) {
      if (_pixels + pixels <= maxPixels) break;
      if (_pinned(k)) continue;
      _used.remove(k);
      _drop(_entries.remove(k)!);
    }
    return _pixels + pixels <= maxPixels;
  }

  /// Pixels still free for new bitmaps after [admit] made what room it can.
  int get free => math.max(0, maxPixels - _pixels);

  final Map<Object, (Object, int)> _misses = {};

  /// Records a miss of [key] for [slot] (a layer at a resolution) and
  /// tells whether the slot keeps changing: missed with another key within
  /// the last few frames.
  bool isHot(Object slot, Object key) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _misses[slot];
    _misses[slot] = (key, now);
    if (_misses.length > 256) _misses.remove(_misses.keys.first);
    return last != null && last.$1 != key && now - last.$2 < 350;
  }

  /// The bitmap for [key], if kept. With [pin] it joins the working set
  /// (see [beginFrame]); without, it stays free to make room.
  CachedLayer? lookup(
    (Layer, double, int, int, ui.Rect?) key, {
    bool pin = true,
  }) {
    final hit = _entries.remove(key);
    if (hit != null) {
      _entries[key] = hit;
      if (pin) _used[key] = _frame;
    }
    return hit;
  }

  void put(
    (Layer, double, int, int, ui.Rect?) key,
    CachedLayer entry, {
    bool pin = true,
  }) {
    final old = _entries.remove(key);
    if (old != null) _drop(old);
    _entries[key] = entry;
    if (pin) _used[key] = _frame;
    _pixels += entry.pixels;
    while (_pixels > maxPixels && _entries.length > 1) {
      final k = _entries.keys.first;
      _used.remove(k);
      _drop(_entries.remove(k)!);
    }
  }

  void _drop(CachedLayer e) {
    _pixels -= e.pixels;
    e.dispose();
  }

  void clear() {
    _misses.clear();
    for (final e in _entries.values) {
      e.dispose();
    }
    _entries.clear();
    _used.clear();
    _pixels = 0;
  }

  int get length => _entries.length;
}
