import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../core/colors/print_profile.dart';

import '../../../app/theme/app_theme.dart';
import '../../../document/render/document_renderer.dart';
import '../../../document/render/text_layout.dart';
import '../../../editor/editor_controller.dart';
import '../../../core/units/units.dart';
import '../../../editor/tools/editor_tool.dart';
import '../../../editor/tools/grid_tool.dart';
import '../../../ui/widgets/checkerboard.dart';
import 'pasteboard.dart';
import '../../../document/model/artboard_ops.dart';
import '../../../document/model/layer.dart' show GroupLayer;

/// Lets the page drive the canvas viewport (fit, zoom presets) and read
/// the current zoom level.
class CanvasViewController extends ChangeNotifier {
  _CanvasViewState? _state;

  /// Current zoom (1 = 100 %, one canvas pixel per logical pixel).
  double get zoom => _state?._vp.scale ?? 1;

  void fit() => _state?._animateFit();

  /// Zooms to [scale] around the view centre (1 = 100 %).
  void zoomTo(double scale) => _state?._animateZoom(scale);

  void zoomBy(double factor) => zoomTo(zoom * factor);

  void _changed() => notifyListeners();
}

/// The interactive canvas: renders the document, owns the viewport
/// (pan/zoom) and forwards input to the active [EditorTool].
class CanvasView extends StatefulWidget {
  const CanvasView({
    super.key,
    required this.editor,
    required this.tool,
    required this.snap,
    this.showRulers = false,
    this.rulerLayer = true,
    this.rulerUnit = MeasureUnit.px,
    this.guideColor = const Color(0xFF00C2FF),
    this.controller,
    this.onTap,
    this.pasteboardColor,
    this.pasteboardPattern = PasteboardPattern.plain,
    this.pasteboardLayers = false,
    this.onPasteboardMenu,
  });

  /// The area around the canvas: colour (null: the theme's), pattern, and
  /// whether layers off the canvas stay visible there.
  final Color? pasteboardColor;
  final PasteboardPattern pasteboardPattern;
  final bool pasteboardLayers;

  /// A long press on the area around the canvas.
  final VoidCallback? onPasteboardMenu;

  /// Called after every single tap on the canvas (after the tool).
  final VoidCallback? onTap;

  final EditorController editor;
  final EditorTool tool;
  final SnapOptions snap;
  final bool showRulers;

  /// Marks the selected layers' span on the rulers, with their size.
  final bool rulerLayer;
  final MeasureUnit rulerUnit;
  final Color guideColor;
  final CanvasViewController? controller;

  @override
  State<CanvasView> createState() => _CanvasViewState();
}

class _CanvasViewState extends State<CanvasView>
    with SingleTickerProviderStateMixin {
  final CanvasViewport _vp = CanvasViewport();
  Size _size = Size.zero;
  Size _docSize = Size.zero;
  bool _userNavigated = false;

  bool _navigating = false;
  double _navStartScale = 1;
  Offset _navStartFocal = Offset.zero;
  Offset _navStartOffset = Offset.zero;

  Offset? _lastTapPos;
  DateTime _lastTapTime = DateTime(0);
  MouseCursor _cursor = MouseCursor.defer;

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: PixTokens.medium,
  )..addListener(_onAnim);
  double _animFromScale = 1, _animToScale = 1;
  Offset _animFromOffset = Offset.zero, _animToOffset = Offset.zero;

  final ValueNotifier<int> _overlayTick = ValueNotifier(0);

  late _DocumentPicture _picture = _DocumentPicture(widget.editor);

  /// Guides being dragged out of a ruler: (vertical?, doc position) —
  /// two at once from the rulers' corner.
  final ValueNotifier<List<(bool, double)>?> _pendingGuide = ValueNotifier(
    null,
  );

  @override
  void initState() {
    super.initState();
    widget.controller?._state = this;
    widget.editor.addListener(_onEditor);
  }

  /// Artboards grow and move the canvas: the view follows, keeping what
  /// is on screen where it is.
  void _onEditor() {
    final shift = widget.editor.takeOriginShift();
    final size = widget.editor.document.size;
    if (shift == Offset.zero && size == _docSize) return;
    setState(() {
      if (shift != Offset.zero) _vp.offset -= shift * _vp.scale;
    });
  }

  @override
  void didUpdateWidget(CanvasView old) {
    super.didUpdateWidget(old);
    if (old.editor != widget.editor) {
      old.editor.removeListener(_onEditor);
      widget.editor.addListener(_onEditor);
      _picture.dispose();
      _picture = _DocumentPicture(widget.editor);
    }
    if (old.controller != widget.controller) {
      old.controller?._state = null;
      widget.controller?._state = this;
    }
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    widget.controller?._changed();
  }

  @override
  void dispose() {
    if (widget.controller?._state == this) widget.controller?._state = null;
    widget.editor.removeListener(_onEditor);
    _pressTimer?.cancel();
    _pendingGuide.dispose();
    _picture.dispose();
    _anim.dispose();
    _overlayTick.dispose();
    super.dispose();
  }

  Offset? _pointerDown;

  /// A long press outside the canvas, timed by hand rather than with a
  /// gesture recognizer, so holding still on a layer before dragging it
  /// is never taken for one.
  Timer? _pressTimer;
  int _pointers = 0;
  double? _pressure;

  void _readPressure(PointerEvent e) {
    _pressure =
        e.kind == PointerDeviceKind.stylus && e.pressureMax > e.pressureMin
        ? ((e.pressure - e.pressureMin) / (e.pressureMax - e.pressureMin))
              .clamp(0.0, 1.0)
        : null;
  }

  void _pointerDownAt(PointerDownEvent e) {
    _readPressure(e);
    _pointerDown = e.localPosition;
    _pointers++;
    _pressTimer?.cancel();
    final doc = _vp.toDoc(e.localPosition);
    final outside = !widget.editor.document.bounds.contains(doc);
    if (_pointers == 1 && outside && widget.onPasteboardMenu != null) {
      final start = e.localPosition;
      _pressTimer = Timer(const Duration(milliseconds: 480), () {
        if (_pointers == 1 && _pointerDown == start) {
          widget.onPasteboardMenu!();
        }
      });
    }
  }

  void _pointerMove(PointerMoveEvent e) {
    _readPressure(e);
    if (_pressTimer != null &&
        (e.localPosition - (_pointerDown ?? e.localPosition)).distance > 10) {
      _pressTimer?.cancel();
      _pressTimer = null;
    }
  }

  void _pointerUp(PointerEvent e) {
    _pointers = math.max(0, _pointers - 1);
    _pressTimer?.cancel();
    _pressTimer = null;
  }

  ToolContext get _ctx {
    final pix = PixColors.of(context);
    return ToolContext(
      pointerDown: _pointerDown,
      editor: widget.editor,
      viewport: _vp,
      snap: widget.snap,
      style: ToolStyle(
        selection: pix.selection,
        guide: pix.guide,
        handleFill: Colors.white,
      ),
      requestRepaint: () => _overlayTick.value++,
      pressure: _pressure,
    );
  }

  (double, Offset) _fitFor(Size view, Size doc) {
    final margin = math.min(view.width, view.height) * 0.06 + 12;
    final s = math.min(
      (view.width - margin * 2) / doc.width,
      (view.height - margin * 2) / doc.height,
    );
    final scale = s.isFinite && s > 0 ? s : 1.0;
    final offset = Offset(
      (view.width - doc.width * scale) / 2,
      (view.height - doc.height * scale) / 2,
    );
    return (scale, offset);
  }

  void _fitNow() {
    final (s, o) = _fitFor(_size, _docSize);
    _vp
      ..scale = s
      ..offset = o;
  }

  void _animateFit([Rect? area]) {
    var (s, o) = _fitFor(_size, area?.size ?? _docSize);
    if (area != null) o -= area.topLeft * s;
    _animFromScale = _vp.scale;
    _animFromOffset = _vp.offset;
    _animToScale = s;
    _animToOffset = o;
    _userNavigated = false;
    _anim.forward(from: 0);
  }

  void _animateZoom(double scale) {
    final target = scale.clamp(0.02, 64.0);
    final center = Offset(_size.width / 2, _size.height / 2);
    final docPt = _vp.toDoc(center);
    _animFromScale = _vp.scale;
    _animFromOffset = _vp.offset;
    _animToScale = target;
    _animToOffset = center - docPt * target;
    _userNavigated = true;
    _anim.forward(from: 0);
  }

  void _onAnim() {
    final t = PixTokens.emphasized.transform(_anim.value);
    setState(() {
      _vp.scale = _animFromScale + (_animToScale - _animFromScale) * t;
      _vp.offset = Offset.lerp(_animFromOffset, _animToOffset, t)!;
    });
  }

  // ----------------------------------------------------------- input

  void _onTapUp(TapUpDetails d) {
    final now = DateTime.now();
    final isDouble =
        _lastTapPos != null &&
        now.difference(_lastTapTime).inMilliseconds < 320 &&
        (d.localPosition - _lastTapPos!).distance < 24;
    _lastTapTime = now;
    _lastTapPos = d.localPosition;
    final control = artboardControlAt(widget.editor, _vp, d.localPosition);
    if (control != null) {
      _lastTapPos = null;
      final (board, side) = control;
      if (side == null) {
        widget.editor.select(board.id);
        if (isDouble) _animateFit(board.artboard!.rect);
      } else {
        widget.editor.addArtboard(besideId: board.id, side: side);
      }
      return;
    }
    if (isDouble) {
      _lastTapPos = null;
      final at = _vp.toDoc(d.localPosition);
      final hit = widget.editor.layerAt(at, tolerance: 6 / _vp.scale);
      if (hit == null) {
        // On an artboard: fit that artboard; else the whole canvas.
        final board = widget.editor.artboardAt(at);
        board != null && _userNavigated
            ? _animateFit(board.artboard!.rect)
            : _animateFit();
      } else {
        widget.tool.onDoubleTap(_ctx, d.localPosition);
      }
      return;
    }
    widget.tool.onTap(_ctx, d.localPosition);
    widget.onTap?.call();
  }

  void _onScaleStart(ScaleStartDetails d) {
    _anim.stop();
    if (widget.tool.onScaleStart(_ctx, d)) {
      _navigating = false;
      return;
    }
    _navigating = true;
    _picture.holdDetail = true;
    _userNavigated = true;
    _navStartScale = _vp.scale;
    _navStartFocal = d.localFocalPoint;
    _navStartOffset = _vp.offset;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (!_navigating) {
      widget.tool.onScaleUpdate(_ctx, d);
      return;
    }
    setState(() {
      final newScale = (_navStartScale * d.scale).clamp(0.02, 64.0);
      // Keep the document point under the initial focal point under the
      // current focal point (pan + zoom in one go).
      final docPt = (_navStartFocal - _navStartOffset) / _navStartScale;
      _vp.scale = newScale;
      _vp.offset = d.localFocalPoint - docPt * newScale;
    });
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (_navigating) {
      _navigating = false;
      // Now at rest: the picture at the detail the zoom needs.
      setState(() => _picture.holdDetail = false);
      return;
    }
    widget.tool.onScaleEnd(_ctx, d);
  }

  void _onPointerSignal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(e, (event) {
        final s = event as PointerScrollEvent;
        _anim.stop();
        _userNavigated = true;
        setState(
          () => _vp.zoomAt(
            s.localPosition,
            math.pow(0.999, s.scrollDelta.dy).toDouble(),
          ),
        );
      });
    }
  }

  void _onHover(PointerHoverEvent e) {
    final c = widget.tool.cursorAt(_ctx, e.localPosition);
    if (c != _cursor) setState(() => _cursor = c);
  }

  // ---------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final pix = PixColors.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final docSize = widget.editor.document.size;
        if (size != _size || docSize != _docSize) {
          final first = _size == Size.zero;
          // Artboards resize the canvas as they move: no jump to fit then.
          final docChanged =
              docSize != _docSize &&
              !(_userNavigated && Artboards.any(widget.editor.document));
          _size = size;
          _docSize = docSize;
          if (first || docChanged || !_userNavigated) _fitNow();
        }
        final canvasWidget = ClipRect(
          child: ColoredBox(
            color: widget.pasteboardColor ?? pix.canvasBackdrop,
            child: Listener(
              onPointerSignal: _onPointerSignal,
              onPointerDown: _pointerDownAt,
              onPointerMove: _pointerMove,
              onPointerUp: _pointerUp,
              onPointerCancel: _pointerUp,
              child: MouseRegion(
                cursor: _cursor,
                onHover: _onHover,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: _onTapUp,
                  onScaleStart: _onScaleStart,
                  onScaleUpdate: _onScaleUpdate,
                  onScaleEnd: _onScaleEnd,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      size: size,
                      painter: _DocumentPainter(
                        editor: widget.editor,
                        picture: _picture,
                        scale: _vp.scale,
                        offset: _vp.offset,
                        checkerA: pix.checkerA,
                        checkerB: pix.checkerB,
                        shadow: pix.softShadow,
                        devicePixelRatio: MediaQuery.devicePixelRatioOf(
                          context,
                        ),
                        pasteboard:
                            widget.pasteboardColor ?? pix.canvasBackdrop,
                        pattern: widget.pasteboardPattern,
                        pasteboardLayers: widget.pasteboardLayers,
                      ),
                      foregroundPainter: _OverlayPainter(
                        editor: widget.editor,
                        tool: widget.tool,
                        ctx: _ctx,
                        pendingGuide: _pendingGuide,
                        tick: _overlayTick,
                        scale: _vp.scale,
                        offset: _vp.offset,
                        guideColor: widget.guideColor,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        if (!widget.showRulers) return canvasWidget;
        // Rebuilt with the document, so the layer marks follow edits.
        return ListenableBuilder(
          listenable: widget.editor,
          builder: (context, _) => Stack(
            children: [
              Positioned.fill(child: canvasWidget),
              Positioned(
                left: _Ruler.thickness,
                right: 0,
                top: 0,
                height: _Ruler.thickness,
                child: _ruler(horizontal: true),
              ),
              Positioned(
                left: 0,
                top: _Ruler.thickness,
                bottom: 0,
                width: _Ruler.thickness,
                child: _ruler(horizontal: false),
              ),
              Positioned(
                left: 0,
                top: 0,
                width: _Ruler.thickness,
                height: _Ruler.thickness,
                child: _rulerCorner(),
              ),
              if (widget.rulerLayer)
                Positioned(
                  left: _Ruler.thickness,
                  top: _Ruler.thickness,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _RulerSizeLabels(
                        span: _selectionSpan(),
                        unit: widget.rulerUnit,
                        dpi: widget.editor.document.dpi,
                        docSize: widget.editor.document.size,
                        scale: _vp.scale,
                        origin:
                            _vp.offset -
                            const Offset(_Ruler.thickness, _Ruler.thickness),
                        color: Theme.of(context).colorScheme.onSurface,
                        background: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHigh,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// The selected layers' box on the canvas (document px), if any.
  Rect? _selectionSpan() {
    final e = widget.editor;
    final doc = e.document;
    Rect? r;
    for (final id in e.topLevelSelection) {
      final l = doc.layerById(id);
      if (l == null) continue;
      final b = layerDocumentBounds(l);
      r = r == null ? b : r.expandToInclude(b);
    }
    return r;
  }

  /// Adds the guides being dragged; those dropped off the canvas are
  /// cancelled.
  void _dropGuides() {
    final guides = _pendingGuide.value;
    _pendingGuide.value = null;
    if (guides == null) return;
    final doc = widget.editor.document;
    final v = <double>[], h = <double>[];
    for (final (vertical, pos) in guides) {
      final limit = vertical ? doc.width : doc.height;
      if (pos < 0 || pos > limit) continue;
      (vertical ? v : h).add(pos.roundToDouble());
    }
    if (v.isEmpty && h.isEmpty) return;
    widget.editor.updateGuides(
      (x) => x.copyWith(
        vertical: [...x.vertical, ...v],
        horizontal: [...x.horizontal, ...h],
      ),
    );
  }

  /// The rulers' corner: dragging out of it places a vertical and a
  /// horizontal guide together, crossing at the finger (like Photoshop).
  Widget _rulerCorner() {
    void at(Offset local) {
      final d = _vp.toDoc(local);
      _pendingGuide.value = [(true, d.dx), (false, d.dy)];
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (d) => at(d.localPosition),
      onPanUpdate: (d) => at(d.localPosition),
      onPanEnd: (_) => _dropGuides(),
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        child: Icon(
          Icons.add_rounded,
          size: 14,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// A ruler strip. Dragging out of the top ruler creates a horizontal
  /// guide, out of the left ruler a vertical one (like Photoshop); drop it
  /// outside the canvas to cancel.
  Widget _ruler({required bool horizontal}) {
    double docPos(Offset local) {
      // Convert from ruler-local to canvas coordinates.
      final canvasPt = horizontal
          ? local + const Offset(_Ruler.thickness, 0)
          : local + const Offset(0, _Ruler.thickness);
      final d = _vp.toDoc(canvasPt);
      return horizontal ? d.dy : d.dx;
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (d) =>
          _pendingGuide.value = [(!horizontal, docPos(d.localPosition))],
      onPanUpdate: (d) =>
          _pendingGuide.value = [(!horizontal, docPos(d.localPosition))],
      onPanEnd: (_) => _dropGuides(),
      child: MouseRegion(
        cursor: horizontal
            ? SystemMouseCursors.resizeUpDown
            : SystemMouseCursors.resizeLeftRight,
        child: CustomPaint(
          painter: _Ruler(
            horizontal: horizontal,
            unit: widget.rulerUnit,
            dpi: widget.editor.document.dpi,
            reference: horizontal
                ? widget.editor.document.width
                : widget.editor.document.height,
            scale: _vp.scale,
            origin: horizontal
                ? _vp.offset.dx - _Ruler.thickness
                : _vp.offset.dy - _Ruler.thickness,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            background: Theme.of(context).colorScheme.surfaceContainerHigh,
            span: switch (widget.rulerLayer ? _selectionSpan() : null) {
              final Rect r =>
                horizontal ? (r.left, r.right) : (r.top, r.bottom),
              null => null,
            },
          ),
        ),
      ),
    );
  }
}

/// Ruler with tick marks in the chosen unit (px, cm, mm, in, pt, %).
class _Ruler extends CustomPainter {
  _Ruler({
    required this.horizontal,
    required this.unit,
    required this.dpi,
    required this.reference,
    required this.scale,
    required this.origin,
    required this.color,
    required this.background,
    this.span,
  });

  static const double thickness = 22;

  /// The selected layers' extent along this ruler (document px).
  final (double, double)? span;

  final bool horizontal;
  final MeasureUnit unit;
  final double dpi;

  /// Canvas size along this ruler (100 % for percent units).
  final double reference;
  final double scale;

  /// Screen position (along the ruler) of canvas coordinate 0.
  final double origin;
  final Color color;
  final Color background;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = background);
    final length = horizontal ? size.width : size.height;
    if (span case (final a, final b)) {
      // Where the selected layer lies, shaded (Photoshop-like).
      final p0 = a * scale + origin, p1 = b * scale + origin;
      canvas.drawRect(
        horizontal
            ? Rect.fromLTRB(p0, 0, p1, size.height)
            : Rect.fromLTRB(0, p0, size.width, p1),
        Paint()..color = color.withValues(alpha: 0.22),
      );
    }
    // Pick a step giving labels at least ~64 px apart.
    // Work in the ruler's unit: `k` document px per unit.
    final k = unit.pixelsPerUnit(dpi, reference: reference);
    final s = scale * k; // screen px per unit
    const steps = [
      0.01,
      0.02,
      0.05,
      0.1,
      0.2,
      0.25,
      0.5,
      1,
      2,
      5,
      10,
      20,
      25,
      50,
      100,
      200,
      250,
      500,
      1000,
      2000,
      5000,
      10000,
    ];
    final step = steps.firstWhere((x) => x * s >= 64, orElse: () => 20000);
    final minor = step / 5;
    final start = ((-origin) / s / minor).floor() * minor;
    final tick = Paint()
      ..color = color.withValues(alpha: 0.6)
      ..strokeWidth = 1;
    for (var i = 0; ; i++) {
      final v = start + i * minor;
      final pos = v * s + origin;
      if (pos > length) break;
      if (pos < 0) continue;
      final major = ((v / step) - (v / step).roundToDouble()).abs() < 1e-6;
      final len = major ? thickness * 0.55 : thickness * 0.25;
      if (horizontal) {
        canvas.drawLine(
          Offset(pos, thickness),
          Offset(pos, thickness - len),
          tick,
        );
      } else {
        canvas.drawLine(
          Offset(thickness, pos),
          Offset(thickness - len, pos),
          tick,
        );
      }
      if (major) {
        final tp = TextPainter(
          text: TextSpan(
            text: unit.format(v.abs() < 1e-9 ? 0 : v),
            style: TextStyle(fontSize: 9, color: color),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        if (horizontal) {
          tp.paint(canvas, Offset(pos + 2, 1));
        } else {
          canvas
            ..save()
            ..translate(1, pos + 2 + tp.width)
            ..rotate(-math.pi / 2);
          tp.paint(canvas, Offset.zero);
          canvas.restore();
        }
        tp.dispose();
      }
    }
    canvas.drawLine(
      horizontal ? Offset(0, size.height - 0.5) : Offset(size.width - 0.5, 0),
      horizontal
          ? Offset(size.width, size.height - 0.5)
          : Offset(size.width - 0.5, size.height),
      Paint()..color = color.withValues(alpha: 0.3),
    );
  }

  @override
  bool shouldRepaint(_Ruler old) =>
      old.scale != scale ||
      old.unit != unit ||
      old.dpi != dpi ||
      old.reference != reference ||
      old.origin != origin ||
      old.color != color ||
      old.background != background ||
      old.span != span;
}

/// The selected layers' width and height, written just inside the canvas
/// area next to each ruler, centred on the shaded span.
class _RulerSizeLabels extends CustomPainter {
  _RulerSizeLabels({
    required this.span,
    required this.unit,
    required this.dpi,
    required this.docSize,
    required this.scale,
    required this.origin,
    required this.color,
    required this.background,
  });

  final Rect? span;
  final MeasureUnit unit;
  final double dpi;
  final Size docSize;
  final double scale;
  final Offset origin;
  final Color color;
  final Color background;

  @override
  void paint(Canvas canvas, Size size) {
    final r = span;
    if (r == null) return;
    String fmt(double px, double reference) =>
        '${unit.format(unit.fromPx(px, dpi, reference: reference))} ${unit.suffix}';
    void label(String text, Offset at, {required bool vertical}) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      canvas.save();
      canvas.translate(at.dx, at.dy);
      if (vertical) canvas.rotate(-math.pi / 2);
      final box = Rect.fromLTWH(
        -tp.width / 2 - 4,
        0,
        tp.width + 8,
        tp.height + 2,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(4)),
        Paint()..color = background.withValues(alpha: 0.9),
      );
      tp.paint(canvas, Offset(-tp.width / 2, 1));
      canvas.restore();
      tp.dispose();
    }

    final cx = (r.left + r.right) / 2 * scale + origin.dx;
    final cy = (r.top + r.bottom) / 2 * scale + origin.dy;
    label(
      fmt(r.width, docSize.width),
      Offset(cx.clamp(30, size.width - 30), 2),
      vertical: false,
    );
    label(
      fmt(r.height, docSize.height),
      Offset(2, cy.clamp(30, size.height - 30)),
      vertical: true,
    );
  }

  @override
  bool shouldRepaint(_RulerSizeLabels old) =>
      old.span != span ||
      old.unit != unit ||
      old.scale != scale ||
      old.origin != origin ||
      old.color != color;
}

/// The document recorded once as a picture (document space), replayed
/// while panning and zooming: moving the view no longer re-runs the
/// renderer for every layer each frame (what made big projects crawl).
/// It is recorded again when the document or a render result changes
/// (the editor notifies) or the zoom crosses a detail level.
class _DocumentPicture {
  _DocumentPicture(this.editor) {
    editor.addListener(invalidate);
  }
  final EditorController editor;
  ui.Picture? _picture;
  double _detail = 0;
  int _gen = -1;
  bool _pasteboard = false;

  void invalidate() {
    _picture?.dispose();
    _picture = null;
    _dropProofed();
  }

  Object? _proofKey;
  ui.Image? _proofImage;

  ui.Image? proofed(Object key) => key == _proofKey ? _proofImage : null;

  void keepProofed(Object key, ui.Image image) {
    _dropProofed();
    _proofKey = key;
    _proofImage = image;
  }

  void _dropProofed() {
    _proofImage?.dispose();
    _proofImage = null;
    _proofKey = null;
  }

  /// Detail levels in steps of √2, so a zoom gesture re-records rarely
  /// and the picture never has less detail than the screen.
  static double detailFor(double pixelScale) {
    final steps = (math.log(math.max(pixelScale, 1e-3)) / math.ln2 * 2).ceil();
    return math.pow(2, steps / 2).toDouble();
  }

  /// Set during a pinch: keep the picture's detail until it ends.
  bool holdDetail = false;

  /// The part of the document the picture covers: what is on screen with
  /// a margin, snapped to a coarse grid (the whole page once it fits).
  Rect? _region;

  static Rect _regionFor(Rect visible, Rect page, bool pasteboard) {
    final g = math.max(64.0, visible.longestSide / 2);
    var r = Rect.fromLTRB(
      ((visible.left - g / 2) / g).floor() * g,
      ((visible.top - g / 2) / g).floor() * g,
      ((visible.right + g / 2) / g).ceil() * g,
      ((visible.bottom + g / 2) / g).ceil() * g,
    );
    if (!pasteboard) r = r.intersect(page);
    return r;
  }

  /// The document as a picture for [pixelScale], covering at least
  /// [visible] (document space). Only what can be seen is kept as layer
  /// bitmaps: zooming in no longer fills memory with off-screen pixels.
  ui.Picture pictureAt(
    double pixelScale, {
    bool pasteboard = false,
    required Rect visible,
  }) {
    final detail = detailFor(pixelScale);
    final hit = _picture;
    final doc = editor.document;
    final page = Offset.zero & Size(doc.width, doc.height);
    final need = pasteboard ? visible : visible.intersect(page);
    // Fonts that finish loading change text without an edit.
    final gen = TextLayoutCache.generation;
    final region = _region;
    final covered =
        region != null &&
        (need.isEmpty ||
            (region.contains(need.topLeft) &&
                region.contains(need.bottomRight)));
    if (hit != null &&
        gen == _gen &&
        pasteboard == _pasteboard &&
        covered &&
        // Mid-pinch the picture recorded before is scaled as it is: a new
        // detail level at every step re-rendered the layers while the
        // fingers moved (the zoom jumped and memory filled).
        (detail == _detail || holdDetail)) {
      return hit;
    }
    hit?.dispose();
    _gen = gen;
    _pasteboard = pasteboard;
    final next = _regionFor(visible, page, pasteboard);
    _region = next;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final renderer = editor.viewRenderer(
      detail,
      region: next,
      active: editor.selectedIds.toSet(),
    );
    renderer.paint(canvas, doc);
    if (pasteboard) renderer.paintPasteboard(canvas, doc);
    _detail = detail;
    return _picture = recorder.endRecording();
  }

  void dispose() {
    editor.removeListener(invalidate);
    invalidate();
  }
}

class _DocumentPainter extends CustomPainter {
  _DocumentPainter({
    required this.editor,
    required this.picture,
    required this.scale,
    required this.offset,
    required this.checkerA,
    required this.checkerB,
    required this.shadow,
    required this.devicePixelRatio,
    required this.pasteboard,
    required this.pattern,
    required this.pasteboardLayers,
  }) : super(repaint: Listenable.merge([editor, PrintProfile.loaded]));

  final double devicePixelRatio;
  final Color pasteboard;
  final PasteboardPattern pattern;
  final bool pasteboardLayers;

  final EditorController editor;
  final _DocumentPicture picture;
  final double scale;
  final Offset offset;
  final Color checkerA, checkerB, shadow;

  @override
  void paint(Canvas canvas, Size size) {
    final doc = editor.document;
    final view = Offset.zero & size;
    canvas.clipRect(view);
    final screenRect = Rect.fromLTWH(
      offset.dx,
      offset.dy,
      doc.width * scale,
      doc.height * scale,
    );
    paintPasteboardPattern(canvas, view, pattern, pasteboard, origin: offset);

    // Only the part near the screen: a blurred shadow the size of a
    // zoomed-in canvas is costly, and its far edges are off screen.
    void sheet(Rect r, bool transparent) {
      final shadowRect = r
          .shift(const Offset(0, 6))
          .intersect(view.inflate(80));
      if (!shadowRect.isEmpty) {
        canvas.drawRect(
          shadowRect,
          Paint()
            ..color = shadow
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
        );
      }
      if (transparent && !r.intersect(view).isEmpty) {
        paintCheckerboard(canvas, r, checkerA, checkerB, cell: 10);
      }
    }

    final boards = Artboards.of(doc);
    if (boards.isEmpty) {
      sheet(
        screenRect,
        doc.background == null || doc.background!.primary.a < 1,
      );
    } else {
      // Artboards: each a sheet of its own on the pasteboard.
      for (final b in boards) {
        if (!b.props.visible) continue;
        final a = b.artboard!;
        sheet(
          Rect.fromLTRB(
            offset.dx + a.rect.left * scale,
            offset.dy + a.rect.top * scale,
            offset.dx + a.rect.right * scale,
            offset.dy + a.rect.bottom * scale,
          ),
          a.color == null || a.color!.a < 1,
        );
      }
    }

    final pic = picture.pictureAt(
      scale * devicePixelRatio,
      pasteboard: pasteboardLayers,
      visible: Rect.fromLTWH(
        -offset.dx / scale,
        -offset.dy / scale,
        size.width / scale,
        size.height / scale,
      ),
    );
    // A print document shows its colours as they will print (Photoshop's
    // soft proof): the visible canvas through the paper's profile.
    final paper = PrintPaper.of(doc.print);
    final profile = paper == null ? null : PrintProfile.get(paper);
    final area = profile == null || pasteboardLayers
        ? null
        : screenRect.intersect(view);
    final filter = profile?.proofFilter;
    if (filter != null && area != null && !area.isEmpty) {
      // The GPU applies the proof as it composites: no copy of the screen.
      canvas
        ..saveLayer(area, Paint()..imageFilter = filter)
        ..translate(offset.dx, offset.dy)
        ..scale(scale)
        ..drawPicture(pic)
        ..restore();
      return;
    }
    if (profile != null && area != null && !area.isEmpty) {
      final dpr = devicePixelRatio;
      final w = (area.width * dpr).ceil(), h = (area.height * dpr).ceil();
      // Skia: the proofed screen kept until the view or picture changes
      // (a repaint for the overlay alone no longer copies the screen).
      final key = (identityHashCode(pic), area, offset, scale, dpr, profile);
      final kept = picture.proofed(key);
      if (kept != null) {
        canvas.drawImageRect(
          kept,
          Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
          Rect.fromLTWH(area.left, area.top, w / dpr, h / dpr),
          Paint()..filterQuality = FilterQuality.low,
        );
        return;
      }
      final rec = ui.PictureRecorder();
      Canvas(rec)
        ..scale(dpr)
        ..translate(-area.left, -area.top)
        ..translate(offset.dx, offset.dy)
        ..scale(scale)
        ..drawPicture(pic);
      final recorded = rec.endRecording();
      final img = recorded.toImageSync(w, h);
      recorded.dispose();
      final proofed = profile.proofImage(img);
      canvas.drawImageRect(
        proofed ?? img,
        Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Rect.fromLTWH(area.left, area.top, w / dpr, h / dpr),
        Paint()..filterQuality = FilterQuality.low,
      );
      if (proofed != null) {
        img.dispose();
        picture.keepProofed(key, proofed);
      } else {
        img.dispose();
      }
      return;
    }
    canvas
      ..save()
      ..translate(offset.dx, offset.dy)
      ..scale(scale)
      ..drawPicture(pic)
      ..restore();
  }

  @override
  bool shouldRepaint(_DocumentPainter old) =>
      old.scale != scale ||
      old.offset != offset ||
      old.editor != editor ||
      old.devicePixelRatio != devicePixelRatio ||
      old.checkerA != checkerA ||
      old.pasteboard != pasteboard ||
      old.pattern != pattern ||
      old.pasteboardLayers != pasteboardLayers;
}

class _OverlayPainter extends CustomPainter {
  _OverlayPainter({
    required this.editor,
    required this.tool,
    required this.ctx,
    required this.pendingGuide,
    required ValueNotifier<int> tick,
    required this.scale,
    required this.offset,
    required this.guideColor,
  }) : super(
         repaint: Listenable.merge([editor, tick, pendingGuide, tool.repaint]),
       );

  final Color guideColor;

  final EditorController editor;
  final EditorTool tool;
  final ToolContext ctx;
  final ValueNotifier<List<(bool, double)>?> pendingGuide;
  final double scale;
  final Offset offset;

  @override
  void paint(Canvas canvas, Size size) {
    final doc = editor.document;
    paintArtboardControls(canvas, editor, ctx.viewport, accent: guideColor);
    paintGuides(canvas, doc, ctx.viewport, guideColor: guideColor);
    for (final (vertical, pos)
        in pendingGuide.value ?? const <(bool, double)>[]) {
      final vp = ctx.viewport;
      final inside = vertical
          ? pos >= 0 && pos <= doc.width
          : pos >= 0 && pos <= doc.height;
      final p = Paint()
        ..color = inside ? guideColor : guideColor.withValues(alpha: 0.5)
        ..strokeWidth = 1.5;
      if (vertical) {
        final x = vp.toScreen(Offset(pos, 0)).dx;
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
      } else {
        final y = vp.toScreen(Offset(0, pos)).dy;
        canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
      }
    }
    tool.paintOverlay(canvas, size, ctx);
  }

  @override
  bool shouldRepaint(_OverlayPainter old) =>
      old.scale != scale ||
      old.offset != offset ||
      old.tool != tool ||
      old.guideColor != guideColor;
}

// ------------------------------------------------------------ artboards

const double _labelHeight = 22, _plusRadius = 13, _plusGap = 30;

TextPainter _labelText(String name, Color color) => TextPainter(
  text: TextSpan(
    text: name,
    style: TextStyle(
      color: color,
      fontSize: 12,
      fontWeight: FontWeight.w600,
      fontFamily: 'Vazirmatn',
    ),
  ),
  maxLines: 1,
  ellipsis: '…',
  textDirection: TextDirection.ltr,
);

/// Screen rects of every artboard's name label, and of the + buttons
/// around the one selected: (board, side; null for the label, rect).
List<(GroupLayer, ArtboardSide?, Rect)> artboardControls(
  EditorController editor,
  CanvasViewport vp,
) {
  final out = <(GroupLayer, ArtboardSide?, Rect)>[];
  final sel = editor.selectedIds;
  final boards = Artboards.of(editor.document);
  final screens = {
    for (final o in boards)
      o.id: Rect.fromPoints(
        vp.toScreen(o.artboard!.rect.topLeft),
        vp.toScreen(o.artboard!.rect.bottomRight),
      ),
  };
  for (final b in boards) {
    if (!b.props.visible) continue;
    final r = b.artboard!.rect;
    final tl = vp.toScreen(r.topLeft), br = vp.toScreen(r.bottomRight);
    final width = br.dx - tl.dx;
    final tp = _labelText(b.props.name, const Color(0xFF000000))
      ..layout(maxWidth: math.max(40, width));
    final label = Rect.fromLTWH(
      tl.dx,
      tl.dy - _labelHeight,
      tp.width + 8,
      _labelHeight,
    );
    tp.dispose();
    // Zoomed far out the gap between artboards is thinner than a label:
    // a name that would sit on another artboard is left out.
    final covers = screens.entries.any(
      (o) => o.key != b.id && o.value.overlaps(label.deflate(2)),
    );
    if (!covers || sel.contains(b.id)) out.add((b, null, label));
    if (sel.length == 1 && sel.single == b.id) {
      final cy = (tl.dy + br.dy) / 2, cx = (tl.dx + br.dx) / 2;
      Rect dot(double x, double y) =>
          Rect.fromCircle(center: Offset(x, y), radius: _plusRadius);
      // No + over another artboard: there is no room on that side.
      final others = [
        for (final o in boards)
          if (o.id != b.id) screens[o.id]!.inflate(_plusRadius),
      ];
      for (final (side, at) in [
        (ArtboardSide.right, Offset(br.dx + _plusGap, cy)),
        (ArtboardSide.left, Offset(tl.dx - _plusGap, cy)),
        (ArtboardSide.bottom, Offset(cx, br.dy + _plusGap)),
        (ArtboardSide.top, Offset(cx, tl.dy - _plusGap - 10)),
      ]) {
        if (others.any((o) => o.contains(at))) continue;
        out.add((b, side, dot(at.dx, at.dy)));
      }
    }
  }
  return out;
}

/// The artboard control (label or + button) under [screen].
(GroupLayer, ArtboardSide?)? artboardControlAt(
  EditorController editor,
  CanvasViewport vp,
  Offset screen,
) {
  for (final (b, side, r) in artboardControls(editor, vp).reversed) {
    if (r.inflate(side == null ? 2 : 6).contains(screen)) return (b, side);
  }
  return null;
}

void paintArtboardControls(
  Canvas canvas,
  EditorController editor,
  CanvasViewport vp, {
  required Color accent,
}) {
  final controls = artboardControls(editor, vp);
  if (controls.isEmpty) return;
  final sel = editor.selectedIds.toSet();
  final doc = editor.document;
  for (final (b, side, r) in controls) {
    final picked =
        sel.contains(b.id) ||
        sel.any((id) => doc.ancestorsOf(id).any((g) => g.id == b.id));
    if (side == null) {
      final tp = _labelText(
        b.props.name,
        picked ? accent : const Color(0xFF8A8F98),
      )..layout(maxWidth: math.max(40, r.width));
      tp.paint(canvas, Offset(r.left, r.bottom - tp.height - 4));
      tp.dispose();
      if (picked) {
        // The artboard's outline, like Photoshop's.
        final a = b.artboard!.rect;
        canvas.drawRect(
          Rect.fromPoints(vp.toScreen(a.topLeft), vp.toScreen(a.bottomRight)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = accent,
        );
      }
      continue;
    }
    canvas
      ..drawCircle(
        r.center,
        _plusRadius,
        Paint()..color = accent.withValues(alpha: 0.92),
      )
      ..drawLine(
        r.center - const Offset(5.5, 0),
        r.center + const Offset(5.5, 0),
        Paint()
          ..color = const Color(0xFFFFFFFF)
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      )
      ..drawLine(
        r.center - const Offset(0, 5.5),
        r.center + const Offset(0, 5.5),
        Paint()
          ..color = const Color(0xFFFFFFFF)
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
  }
}
