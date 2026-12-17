import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Heights people gave sheets by dragging their handle, per sheet kind.
/// Kept across sessions so a sheet opens as tall as it was left.
abstract final class SheetHeights {
  static final _values = <String, double>{};
  static SharedPreferences? _prefs;
  static const _prefix = 'sheet.h.';

  static Future<void> load() async {
    try {
      final p = _prefs = await SharedPreferences.getInstance();
      for (final k in p.getKeys()) {
        if (!k.startsWith(_prefix)) continue;
        final v = p.getDouble(k);
        if (v != null) _values[k.substring(_prefix.length)] = v;
      }
    } catch (_) {}
  }

  static double? of(String id) => _values[id];

  static void set(String id, double? v) {
    if (v == null) {
      _values.remove(id);
      _prefs?.remove('$_prefix$id');
    } else {
      _values[id] = v;
      _prefs?.setDouble('$_prefix$id', v);
    }
  }
}

/// A modal bottom sheet whose height follows its handle: drag the top
/// handle to make the sheet taller or shorter; it stays where it is left and
/// its content scrolls inside. A quick swipe down still closes it.
Future<T?> showResizableSheet<T>({
  required BuildContext context,
  required String id,
  required WidgetBuilder builder,
  bool useSafeArea = false,
  Color? barrierColor,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  showDragHandle: false,
  useSafeArea: useSafeArea,
  barrierColor: barrierColor,
  builder: (sheet) => ResizableSheet(
    id: id,
    defaultMaxHeight: MediaQuery.sizeOf(sheet).height * 0.7,
    onClose: () => Navigator.maybePop(sheet),
    child: builder(sheet),
  ),
);

/// Handle + content with a height set by dragging the handle. [child] gets
/// a bounded height: it should scroll (a scroll view, or a flexible list).
class ResizableSheet extends StatefulWidget {
  const ResizableSheet({
    super.key,
    required this.id,
    required this.child,
    required this.defaultMaxHeight,
    this.onClose,
    this.trailing,
    this.tapCloses = false,
    this.minHeight = 72,
  });

  /// Which sheet kind this is; its height is remembered under this name.
  final String id;
  final Widget child;
  final double defaultMaxHeight;
  final double minHeight;

  /// Called on a fast swipe down (and a tap, with [tapCloses]).
  final VoidCallback? onClose;

  /// Shown at the end of the handle row (a close button, say).
  final Widget? trailing;
  final bool tapCloses;

  @override
  State<ResizableSheet> createState() => _ResizableSheetState();
}

class _ResizableSheetState extends State<ResizableSheet> {
  final _body = GlobalKey();
  double? _dragging;

  double _maxAllowed(BuildContext context) {
    final mq = MediaQuery.of(context);
    return math.max(widget.minHeight, mq.size.height * 0.88 - mq.padding.top);
  }

  void _start(DragStartDetails _) {
    final box = _body.currentContext?.findRenderObject() as RenderBox?;
    setState(() => _dragging = box?.hasSize == true ? box!.size.height : null);
  }

  void _update(DragUpdateDetails d) {
    final h = _dragging;
    if (h == null) return;
    // The sheet hangs from the bottom: dragging up makes it taller.
    setState(() => _dragging = h - d.delta.dy);
  }

  void _end(DragEndDetails d) {
    final h = _dragging;
    final v = d.primaryVelocity ?? 0;
    setState(() => _dragging = null);
    if (h == null) return;
    if (widget.onClose != null && (v > 1400 || h < widget.minHeight - 40)) {
      widget.onClose!();
      return;
    }
    SheetHeights.set(
      widget.id,
      h.clamp(widget.minHeight, _maxAllowed(context)).toDouble(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxH = _maxAllowed(context);
    final height = (_dragging ?? SheetHeights.of(widget.id))?.clamp(
      widget.minHeight,
      maxH,
    );
    final active = _dragging != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.tapCloses ? widget.onClose : null,
          onDoubleTap: () => setState(() => SheetHeights.set(widget.id, null)),
          onVerticalDragStart: _start,
          onVerticalDragUpdate: _update,
          onVerticalDragEnd: _end,
          child: SizedBox(
            width: double.infinity,
            height: 34,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: active ? 56 : 38,
                  height: active ? 5 : 4,
                  decoration: BoxDecoration(
                    color: active
                        ? scheme.primary
                        : scheme.onSurfaceVariant.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                if (widget.trailing != null)
                  PositionedDirectional(end: 8, child: widget.trailing!),
              ],
            ),
          ),
        ),
        ConstrainedBox(
          key: _body,
          constraints: BoxConstraints(
            maxHeight: height?.toDouble() ?? widget.defaultMaxHeight,
          ),
          child: widget.child,
        ),
      ],
    );
  }
}
