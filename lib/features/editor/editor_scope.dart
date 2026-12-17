import 'package:flutter/widgets.dart';

import '../../editor/editor_controller.dart';
import '../../editor/selection/selection_controller.dart';
import '../../editor/tools/draw_tool.dart';
import '../../editor/tools/mask_tool.dart';
import '../../editor/tools/pen_tool.dart';
import '../../editor/tools/warp_tool.dart';

/// Which contextual tool panel is open.
enum ToolPanel {
  addShape,
  addImage,
  background,

  /// Blur, noise, vignette … on the canvas background.
  backgroundEffects,
  fill,
  stroke,
  shadow,
  adjust,
  filters,
  opacity,
  arrange,
  shapeStyle,
  grid,
  snap,
  rulers,
  move,
  position,
  size,
  rotate,
  mask,
  textStyle,
  curve,
  textBackground,
  spacing,
  pen,
  brush,
  line,
  iconStyle,
  glow,
  bevel,
  extrude,
  colorFill,
  selection,

  /// The opacity panel opened on its Fill tab.
  fillOpacity,

  /// A pixel filter (blur, noise…) on the layer: [EditorUiState.effectId].
  effect,
  satin,

  /// Distort / Perspective / Warp handles on the canvas.
  warp,

  /// The selected artboard's size, background and artboard commands.
  artboard,
}

/// What pointer input on the canvas does.
enum ToolMode {
  /// Select, move, resize and rotate layers.
  move,

  /// Pan and zoom only (layers can't be picked).
  hand,

  /// Edit grid lines and guides (layers can't be picked).
  grid,

  /// Paint the selected layer's mask.
  mask,

  /// Draw / edit bezier paths.
  pen,

  /// Freehand brush on a drawing layer.
  draw,

  /// Pixel selections (Select menu).
  select,

  /// Distort / Perspective / Warp handles.
  warp,
}

/// Editor UI state that is not part of the document (and therefore not
/// undoable): open panel, active tool mode, layer list visibility.
class EditorUiState extends ChangeNotifier {
  ToolPanel? _panel;
  bool _showLayers = false;
  ToolMode _mode = ToolMode.move;

  /// Mask brush settings (shared by the mask panel and canvas tool).
  final MaskBrush maskBrush = MaskBrush();

  /// Pen editing state (vector paths and bezier masks).
  final PenState penState = PenState();

  /// Freehand brush settings (drawing layers).
  final BrushSettings brushSettings = BrushSettings();

  /// Pixel selection and Select-menu settings.
  final SelectionController selection = SelectionController();

  /// Which warp handles show (Distort / Perspective / Warp).
  final WarpState warpState = WarpState();

  /// The effect the [ToolPanel.effect] panel edits.
  String? effectId;

  /// Shadow / glow panels open on their Inner tab.
  bool innerTab = false;

  bool _backgroundMenu = false;

  /// The dock shows the background sub-menu (colour, effects, size …).
  bool get backgroundMenu => _backgroundMenu;
  set backgroundMenu(bool on) {
    if (_backgroundMenu == on) return;
    _backgroundMenu = on;
    if (!on &&
        (_panel == ToolPanel.background ||
            _panel == ToolPanel.backgroundEffects)) {
      _panel = null;
    }
    notifyListeners();
  }

  ToolPanel? get panel => _panel;
  bool get showLayers => _showLayers;
  ToolMode get mode => _mode;

  set mode(ToolMode m) {
    if (_mode == m) return;
    if (m == ToolMode.hand) {
      toggleHand();
      return;
    }
    _beforeHand = null;
    _mode = m;
    selection.setActive(m == ToolMode.select);
    if (m != ToolMode.select && _panel == ToolPanel.selection) _panel = null;
    notifyListeners();
  }

  /// The tool the hand interrupted (warp, mask, selection…).
  ToolMode? _beforeHand;

  /// The hand pans the view for a moment, as Photoshop's space bar: the
  /// layer stays selected, the panel open, and turning the hand off goes
  /// back to the tool that was in use (warp corners, mask brush…), rather
  /// than dropping it.
  void toggleHand() {
    if (_mode == ToolMode.hand) {
      final back = _beforeHand ?? ToolMode.move;
      _beforeHand = null;
      _mode = back;
    } else {
      _beforeHand = _mode;
      _mode = ToolMode.hand;
    }
    selection.setActive(
      _mode == ToolMode.select || _beforeHand == ToolMode.select,
    );
    notifyListeners();
  }

  set panel(ToolPanel? p) {
    if (_panel == p) return;
    _panel = p;
    // Another panel while panning: the hand no longer returns to the old
    // tool.
    _beforeHand = null;
    // The mask panel drives the mask tool.
    if (p == ToolPanel.mask) {
      _mode = ToolMode.mask;
    } else if (p == ToolPanel.pen) {
      _mode = ToolMode.pen;
    } else if (p == ToolPanel.brush) {
      _mode = ToolMode.draw;
    } else if (p == ToolPanel.selection) {
      _mode = ToolMode.select;
    } else if (p == ToolPanel.warp) {
      _mode = ToolMode.warp;
    } else if (_mode == ToolMode.mask ||
        _mode == ToolMode.pen ||
        _mode == ToolMode.draw ||
        _mode == ToolMode.select ||
        _mode == ToolMode.warp) {
      _mode = ToolMode.move;
      maskBrush.clearPen();
    }
    selection.setActive(_mode == ToolMode.select);
    notifyListeners();
  }

  @override
  void dispose() {
    maskBrush.dispose();
    penState.dispose();
    brushSettings.dispose();
    selection.dispose();
    warpState.dispose();
    super.dispose();
  }

  void togglePanel(ToolPanel p) => panel = _panel == p ? null : p;

  set showLayers(bool v) {
    if (_showLayers == v) return;
    _showLayers = v;
    notifyListeners();
  }
}

class EditorScope extends InheritedWidget {
  const EditorScope({
    super.key,
    required this.controller,
    required this.ui,
    required super.child,
  });

  final EditorController controller;
  final EditorUiState ui;

  static EditorScope of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<EditorScope>()!;

  @override
  bool updateShouldNotify(EditorScope old) =>
      controller != old.controller || ui != old.ui;
}
