import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/crash/crash_reporter.dart';
import '../../core/premium/premium.dart';
import '../premium/premium_page.dart';
import '../../core/imaging/image_formats.dart';
import '../../core/colors/print_profile.dart';
import '../home/widgets/color_mode_sheet.dart';
import '../home/widgets/psd_import_sheet.dart';
import '../../document/psd/psd_exporter.dart';
import '../../core/platform/platform_services.dart';
import '../../app/app_scope.dart';
import '../../app/theme/app_theme.dart';
import '../../document/render/document_renderer.dart';
import '../../document/model/document.dart';
import '../../document/model/layer.dart';
import '../../document/model/text_span_style.dart';
import '../../editor/editor_controller.dart';
import '../../editor/tools/draw_tool.dart';
import '../../editor/tools/editor_tool.dart';
import '../../editor/tools/grid_tool.dart';
import '../../editor/tools/mask_tool.dart';
import '../../core/fonts/font_catalog.dart';
import 'dialogs/font_picker.dart';
import 'dialogs/icon_picker.dart';
import 'pen_targets.dart';
import '../../core/icons/icon_catalog.dart';
import '../../editor/tools/pen_tool.dart';
import '../../editor/tools/select_tool.dart';
import '../../editor/tools/warp_tool.dart';
import '../../editor/selection/selection_controller.dart';
import 'dialogs/text_dialog.dart';
import 'dialogs/close_dialog.dart';
import '../../ui/widgets/confirm_dialog.dart';
import '../../editor/tools/transform_tool.dart';
import '../../l10n/app_localizations.dart';
import '../../projects/project_fonts.dart';
import 'dialogs/font_embedding_dialog.dart';
import 'panels/selection_panel.dart' show LayerPickSheet;
import '../../ui/widgets/color_picker.dart';
import '../../projects/pixora_format.dart';
import '../../projects/project_share.dart';
import '../../projects/project_store.dart';
import '../../ui/layer_style.dart';
import '../home/widgets/new_canvas_dialog.dart';
import 'dialogs/crop_page.dart';
import 'widgets/pasteboard.dart';
import 'dialogs/effects_page.dart';
import 'effects_catalog.dart';
import '../home/widgets/text_prompt.dart';
import 'editor_scope.dart';
import 'panels/tool_panel_host.dart';
import 'widgets/canvas_view.dart';
import 'widgets/context_dock.dart';
import '../../ui/widgets/pattern_source.dart';
import 'widgets/editor_top_bar.dart';
import 'widgets/export_sheet.dart';
import 'widgets/layer_actions.dart';
import 'widgets/layers_panel.dart';
import 'widgets/smart_edit_banner.dart';
import '../../ui/widgets/resizable_sheet.dart';

/// What a nested editor ("Edit contents" of a smart object) hands back.
class SmartEditResult {
  const SmartEditResult(this.document, this.assets);
  final PixDocument document;
  final Map<String, Uint8List> assets;
}

class EditorPage extends StatefulWidget {
  const EditorPage({super.key, required this.project, this.smartName});

  final StoredProject project;

  /// Set when editing the contents of a smart object: nothing is saved to
  /// the library; closing pops a [SmartEditResult] (or null to discard).
  final String? smartName;

  bool get nested => smartName != null;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> with WidgetsBindingObserver {
  late final AppServices _services = AppScope.of(context);
  late final EditorController _editor;
  final EditorUiState _ui = EditorUiState();
  final CanvasViewController _canvas = CanvasViewController();
  late final TransformTool _moveTool = TransformTool(
    onEditRequest: (l) {
      if (l is TextLayer) _editText(l);
    },
  );
  final HandTool _handTool = HandTool();
  final GridTool _gridTool = GridTool();
  late final MaskTool _maskTool = MaskTool(_ui.maskBrush);
  late final PenTool _penTool = PenTool(_ui.penState);
  late final MaskPenTarget _maskPen = MaskPenTarget(_editor);
  late final PanelHooks _hooks = PanelHooks(
    addIcon: () => unawaited(_addIcon()),
    startPen: _startPen,
    startBrush: _startBrush,
    maskPen: _maskPen,
    selectTool: _selectTool,
    selectionPen: _selectionPen,
    addImage: () {
      _ui.panel = null;
      unawaited(_addImage());
    },
    addSvg: () {
      _ui.panel = null;
      unawaited(_addSvg());
    },
    placePsd: () {
      _ui.panel = null;
      unawaited(_placePsd());
    },
  );
  late final SelectTool _selectTool = SelectTool(_ui.selection);
  final SelectionPenTarget _selectionPen = SelectionPenTarget();
  late final DrawTool _drawTool = DrawTool(_ui.brushSettings);
  late final WarpTool _warpTool = WarpTool(_ui.warpState);

  /// The drawing layer the brush panel is painting into.
  String? _drawingId;

  EditorTool get _tool => switch (_ui.mode) {
    ToolMode.move => _moveTool,
    ToolMode.hand => _handTool,
    ToolMode.grid => _gridTool,
    ToolMode.mask =>
      _ui.maskBrush.kind == MaskToolKind.pen ? _penTool : _maskTool,
    ToolMode.pen => _penTool,
    ToolMode.draw => _drawTool,
    ToolMode.select =>
      _ui.selection.tool == SelectToolKind.pen ? _penTool : _selectTool,
    ToolMode.warp => _warpTool,
  };

  /// Points the pen at what it should edit: the selected vector layer in
  /// pen mode, the mask outline in mask-pen mode. Leaving the pen tidies
  /// the path (re-centred) or removes an empty one.
  ToolPanel? _lastPanel;

  void _syncPen() {
    final pen = _ui.penState;
    final p = _ui.panel;
    if (p == ToolPanel.selection && _lastPanel != ToolPanel.selection) {
      // Opening Selection works on the selected layer (what it samples
      // and what cut, copy, fill… change); with none, on the whole canvas.
      final id = _editor.selectedId;
      _ui.selection.targetId = id != null && !_editor.hasMultiSelection
          ? id
          : null;
    }
    _lastPanel = p;
    // Leaving the brush tidies the drawing (re-centred) or removes an
    // empty one.
    final sel = _editor.selectedLayer;
    if (p == ToolPanel.brush && sel is DrawingLayer) {
      if (_drawingId != sel.id) _finishDrawing();
      _drawingId = sel.id;
    } else if (_drawingId != null) {
      _finishDrawing();
    }
    if (p == ToolPanel.pen) {
      final l = _editor.selectedLayer;
      if (l is PathLayer) {
        final t = pen.target;
        if (t is! PathLayerPenTarget || t.id != l.id) {
          _finishPen();
          pen.reset();
          pen.target = PathLayerPenTarget(_editor, l.id);
          pen.active = l.contours.isEmpty ? 0 : l.contours.length - 1;
        }
      }
    } else if (p == ToolPanel.mask && _ui.maskBrush.kind == MaskToolKind.pen) {
      if (pen.target != _maskPen) {
        _finishPen();
        pen.reset();
        pen.target = _maskPen;
      }
    } else if (p == ToolPanel.selection &&
        _ui.selection.tool == SelectToolKind.pen) {
      if (pen.target != _selectionPen) {
        _finishPen();
        pen.reset();
        pen.target = _selectionPen;
      }
    } else if (pen.target != null) {
      _finishPen();
      pen.reset();
      _maskPen.clear();
      _selectionPen.clear();
    }
    // Rebuild only when what the page shows changed (the canvas tool, the
    // panel, the layers sheet) — not on every brush-size or pen tweak.
    final key = (
      _ui.mode,
      p,
      _ui.showLayers,
      _ui.maskBrush.kind,
      _ui.selection.tool,
    );
    if (key != _uiKey && mounted) {
      _uiKey = key;
      setState(() {});
    }
  }

  (ToolMode, ToolPanel?, bool, MaskToolKind, SelectToolKind)? _uiKey;

  void _finishDrawing() {
    final id = _drawingId;
    _drawingId = null;
    if (id == null) return;
    final l = _editor.document.layerById(id);
    if (l is! DrawingLayer) return;
    if (l.strokes.isEmpty) {
      _editor.deleteLayers([l.id]);
    } else {
      _editor.normalizeDrawing(l.id);
    }
  }

  void _startBrush() {
    final l = AppLocalizations.of(context);
    _editor.addDrawing(name: l.drawing);
    _ui.panel = ToolPanel.brush;
  }

  void _finishPen() {
    final t = _ui.penState.target;
    if (t is! PathLayerPenTarget) return;
    final l = _editor.document.layerById(t.id);
    if (l is! PathLayer) return;
    if (l.contours.every((c) => c.nodes.length < 2)) {
      _editor.deleteLayers([l.id]);
    } else {
      _editor.normalizePath(l.id);
    }
  }

  Future<void> _addIcon() async {
    final l = AppLocalizations.of(context);
    final color = Theme.of(context).colorScheme.primary;
    final pick = await showIconPicker(context);
    if (pick == null) return;
    _editor.addIcon(
      pick.name,
      pick.pathData,
      style: pick.style,
      filled: pick.filled,
      weight: pick.weight,
      name: l.icon,
      color: color,
    );
    _ui.panel = ToolPanel.fill;
  }

  Future<void> _changeIcon(IconLayer layer) async {
    final pick = await showIconPicker(
      context,
      current: IconPick(
        name: layer.iconName,
        pathData: layer.pathData,
        style: layer.style,
        filled: layer.filled,
        weight: layer.weight,
      ),
    );
    if (pick == null) return;
    _editor.replaceIcon(
      layer.id,
      pick.name,
      pick.pathData,
      style: pick.style,
      filled: pick.filled,
      weight: pick.weight,
    );
  }

  void _startPen() {
    final l = AppLocalizations.of(context);
    final unit = math.min(_editor.document.width, _editor.document.height);
    _editor.addPath(
      PathLayer(
        LayerProps(name: l.vector),
        strokeColor: Theme.of(context).colorScheme.primary,
        strokeWidth: math.max(2, unit * 0.01),
      ),
      name: l.vector,
    );
    _ui.panel = ToolPanel.pen;
  }

  Timer? _saveTimer;
  int _savedRevision = -1;
  bool _saving = false;
  bool _pendingSave = false;
  String? _lastSelection;

  /// Whether the project was already in the library when it was opened
  /// (decides what "don't save" means when closing).
  bool? _existedBefore;

  // Restored when a nested editor closes (they're app-wide hooks).
  PrintPaper? _outerPaper;
  Future<ui.Image?> Function()? _outerCapture;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _editor = EditorController(document: widget.project.document)
      ..assets.addAll(widget.project.assets)
      ..addListener(_onEditorChanged);
    _ui.addListener(_syncPen);
    _outerPaper = PrintProfile.activePaper.value;
    _outerCapture = Eyedropper.capture;
    PrintProfile.activePaper.value = PrintPaper.of(
      widget.project.document.print,
    );
    // The colour pickers' eyedropper samples the current design.
    Eyedropper.capture = () =>
        _editor.renderer.renderImage(_editor.document, maxSide: 1600);
    _ui.maskBrush.addListener(_syncPen);
    _ui.selection.addListener(_syncPen);
    for (final id in widget.project.document.referencedAssets) {
      unawaited(_editor.assets.decode(id));
    }
    // Fonts the project carries (plain ones join the user's fonts).
    if (widget.nested) return;
    final doc = widget.project.document;
    var bytes = 0;
    for (final b in widget.project.assets.values) {
      bytes += b.length;
    }
    CrashReporter.instance.beginEditing(
      doc.name,
      info:
          '${doc.allLayers.length} layers, ${doc.width.round()}×'
          '${doc.height.round()} px, ${(bytes / 1048576).toStringAsFixed(1)} '
          'MB of images',
    );
    unawaited(_services.fonts.useProjectFonts(widget.project.assets));
    unawaited(
      _services.projects
          .exists(widget.project.document.id)
          .then((v) => _existedBefore = v),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (!widget.nested) CrashReporter.instance.endEditing();
    Eyedropper.capture = widget.nested ? _outerCapture : null;
    PrintProfile.activePaper.value = widget.nested ? _outerPaper : null;
    _saveTimer?.cancel();
    _editor.removeListener(_onEditorChanged);
    _ui.removeListener(_syncPen);
    _ui.maskBrush.removeListener(_syncPen);
    _ui.selection.removeListener(_syncPen);
    _maskPen.dispose();
    _editor.dispose();
    _ui.dispose();
    _canvas.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------- saving

  bool get _dirty => _editor.revision != _savedRevision;

  /// When the oldest unsaved change was made: autosave waits for a pause
  /// in editing, but never longer than [_maxUnsaved] (continuous editing
  /// used to put saving off until the app was gone).
  DateTime? _unsavedSince;
  static const _maxUnsaved = Duration(seconds: 8);
  int _stepRevision = 0;

  /// Leaving the app (another app, the home screen, the screen off): save
  /// now — Android may end a background app without warning.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.nested) return;
    final away =
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused;
    CrashReporter.instance.background(
      state == AppLifecycleState.hidden || state == AppLifecycleState.paused,
    );
    if (away && _dirty && _services.settings.autosave) {
      if (_editor.isPreviewing) _editor.commit('edit');
      _saveTimer?.cancel();
      unawaited(_save());
    }
  }

  void _onEditorChanged() {
    if (!widget.nested && _editor.revision != _stepRevision) {
      _stepRevision = _editor.revision;
      final label = _editor.history.undoLabel;
      CrashReporter.instance.step(
        '${label ?? 'change'} · ${_editor.document.allLayers.length} layers'
        '${_editor.selectedId == null ? '' : ' · selected ${_editor.selectedLayer?.runtimeType}'}',
      );
    }
    // Colour pickers work in ink for print documents.
    PrintProfile.activePaper.value = PrintPaper.of(_editor.document.print);
    if (_editor.selectedId != _lastSelection) {
      _lastSelection = _editor.selectedId;
      final p = _ui.panel;
      final keep =
          p == ToolPanel.grid ||
          p == ToolPanel.snap ||
          p == ToolPanel.rulers ||
          p == ToolPanel.pen ||
          ((p == ToolPanel.background || p == ToolPanel.backgroundEffects) &&
              _editor.selectedId == null);
      if (!keep) _ui.panel = null;
      if (_editor.selectedId != null) _ui.backgroundMenu = false;
    }
    if (!widget.nested &&
        _services.settings.autosave &&
        _dirty &&
        !_editor.isPreviewing) {
      final since = _unsavedSince ??= DateTime.now();
      _saveTimer?.cancel();
      _saveTimer = DateTime.now().difference(since) > _maxUnsaved
          ? Timer(Duration.zero, _save)
          : Timer(const Duration(milliseconds: 1400), _save);
    }
    // Live previews (dragging, pen, sliders) repaint the canvas and the
    // widgets that listen to the editor themselves; rebuilding the whole
    // page every frame made long gestures heavy.
    if (_editor.isPreviewing) return;
    setState(() {});
  }

  Future<void> _save() async {
    if (widget.nested) return;
    if (_saving) {
      _pendingSave = true;
      return;
    }
    _saving = true;
    try {
      final doc = _editor.document;
      final rev = _editor.revision;
      final started = DateTime.now();
      final thumb = await _editor.renderer.renderPng(doc, maxSide: 420);
      await _services.projects.save(
        doc,
        _editor.assets.allBytes,
        thumbnail: thumb,
      );
      _savedRevision = rev;
      // Changes made while writing stay unsaved, counted from then.
      _unsavedSince = _dirty ? started : null;
      CrashReporter.instance.saved();
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('Pixora: save failed: $e');
    } finally {
      _saving = false;
      if (_pendingSave) {
        _pendingSave = false;
        unawaited(_save());
      }
    }
  }

  /// Asks what to do with changes made since the project was opened:
  /// save them, throw them away (restoring the project as it was), or keep
  /// editing.
  /// Back closes what is open first, the way native apps do — the
  /// layers drawer, a panel, the background menu, a tool, the selected
  /// layer — and only then the document. Returns whether it closed one.
  bool _closeTopmost() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null && primary.context?.widget is EditableText) {
      primary.unfocus();
      return true;
    }
    if (_ui.showLayers && !ScreenClass.of(context).isWide) {
      _ui.showLayers = false;
      return true;
    }
    if (_ui.panel != null) {
      _ui.panel = null;
      return true;
    }
    if (_ui.backgroundMenu) {
      _ui.backgroundMenu = false;
      return true;
    }
    if (_ui.mode != ToolMode.move) {
      if (_editor.isPreviewing) _editor.commit('edit');
      _ui.mode = ToolMode.move;
      return true;
    }
    if (_editor.selectedIds.isNotEmpty) {
      _editor.deselect();
      return true;
    }
    return false;
  }

  Future<void> _requestClose() async {
    if (_editor.isPreviewing) _editor.commit('edit');
    if (widget.nested) {
      if (_editor.revision == 0) {
        Navigator.of(context).pop();
        return;
      }
      final choice = await showApplySmartDialog(context);
      if (!mounted || choice == null) return;
      choice == CloseChoice.save
          ? await _saveAndExit()
          : await _discardAndExit();
      return;
    }
    if (_editor.revision == 0) {
      await _saveAndExit();
      return;
    }
    final choice = await showCloseProjectDialog(context);
    if (!mounted || choice == null) return;
    switch (choice) {
      case CloseChoice.save:
        await _saveAndExit();
      case CloseChoice.discard:
        await _discardAndExit();
    }
  }

  Future<void> _discardAndExit() async {
    _saveTimer?.cancel();
    final nav = Navigator.of(context);
    if (widget.nested) {
      nav.pop();
      return;
    }
    // Wait for an autosave that is still writing.
    while (_saving) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final original = widget.project.document;
    try {
      if (_existedBefore ?? true) {
        if (_savedRevision >= 0) {
          final thumb = await _editor.renderer.renderPng(
            original,
            maxSide: 420,
          );
          await _services.projects.save(
            original,
            widget.project.assets,
            thumbnail: thumb,
          );
        }
      } else if (_savedRevision >= 0) {
        await _services.projects.delete(original.id);
      }
    } catch (e) {
      debugPrint('Pixora: discard failed: $e');
    }
    if (mounted) nav.pop();
  }

  Future<void> _saveAndExit() async {
    _saveTimer?.cancel();
    final nav = Navigator.of(context);
    if (_editor.isPreviewing) _editor.commit('edit');
    if (widget.nested) {
      nav.pop(SmartEditResult(_editor.document, _editor.assets.allBytes));
      return;
    }
    if (_dirty || _savedRevision < 0) await _save();
    if (mounted) nav.pop();
  }

  // ------------------------------------------------------------ actions

  Color _contrastingTextColor() {
    // On an artboard: its own background.
    final board = _editor.currentArtboard?.artboard;
    final bg = board != null
        ? board.color
        : _editor.document.background?.primary;
    if (bg == null || bg.a < 0.5) return Colors.white;
    return bg.computeLuminance() > 0.6
        ? const Color(0xFF1B1B1F)
        : Colors.white;
  }

  /// Font for new text: the last one used, else the default.
  String get _lastFont {
    final fonts = _services.fonts;
    return fonts.recent.where(fonts.isAvailable).firstOrNull ??
        FontCatalog.defaultFamily;
  }

  Future<void> _addText() async {
    final l = AppLocalizations.of(context);
    final r = await showTextDialog(context, fontFamily: _lastFont);
    if (r == null || r.text.trim().isEmpty) return;
    final layer = _editor.addText(
      r.text,
      name: l.text,
      color: _contrastingTextColor(),
      fontFamily: r.fontFamily,
    );
    if (r.spans.isNotEmpty) {
      _editor.updateLayer(
        layer.id,
        (x) => (x as TextLayer).copyWith(spans: r.spans),
        label: 'text',
      );
    }
  }

  Future<void> _editText(TextLayer layer) async {
    final r = await showTextDialog(
      context,
      initial: layer.text,
      fontFamily: layer.fontFamily,
      spans: layer.spans,
    );
    if (r == null || r.text.trim().isEmpty) return;
    _editor.updateLayer(
      layer.id,
      (l) => (l as TextLayer).copyWith(
        text: r.text,
        fontFamily: r.fontFamily,
        spans: r.spans,
      ),
      label: 'text',
    );
  }

  Future<void> _pickFont(TextLayer layer) async {
    final f = await showFontPicker(
      context,
      current: layer.fontFamily,
      sample: layer.text,
      partSpans: layer.spans,
    );
    if (f == null) return;
    final r = f.range;
    _editor.updateLayer(layer.id, (l) {
      final t = l as TextLayer;
      return r == null
          // Whole text: the new font replaces per-part fonts.
          ? t.copyWith(
              fontFamily: f.family,
              spans: TextSpans.clear(t.spans, 0, t.text.length, color: false),
            )
          : t.copyWith(
              spans: TextSpans.apply(
                t.spans,
                r.start,
                r.end,
                fontFamily: f.family,
              ),
            );
    }, label: 'font');
  }

  /// Opens a picked Photoshop file's layers (asking how) for placing them
  /// in a smart object; null when cancelled.
  Future<StoredProject?> _readPsd(PickedFile file) =>
      openPsdFile(context, file.name, file.bytes);

  /// Photoshop's "Place Embedded": a PSD becomes a smart object holding
  /// its layers.
  Future<void> _placePsd([PickedFile? file]) async {
    if (!await requirePremium(context, PremiumFeature.smartObject) ||
        !mounted) {
      return;
    }
    file ??= await _services.platform.pickPsdFile();
    if (file == null || !mounted) return;
    final p = await _readPsd(file);
    if (p == null || !mounted) return;
    _editor.placeDocument(
      p.document,
      p.assets,
      source: file.bytes,
      sourceName: file.name,
    );
  }

  Future<void> _addImage() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final picked = await _services.platform.pickImage(keepPsd: true);
    if (picked == null) return;
    if (PlatformServices.isPsd(picked.bytes)) return _placePsd(picked);
    try {
      await _editor.addImage(picked.bytes, name: l.image);
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(l.imageOpenFailed)));
    }
  }

  /// An SVG file, drawn sharp at the document's size.
  Future<void> _addSvg() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final picked = await _services.platform.pickSvgFile();
    if (picked == null || !mounted) return;
    final doc = _editor.document;
    try {
      final png = await ImageFormats.normalize(
        picked.name,
        picked.bytes,
        svgSize: math.min(4096, math.max(doc.width, doc.height)).toDouble(),
      );
      await _editor.addImage(png, name: l.image);
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(l.imageOpenFailed)));
    }
  }

  /// Android is short of memory: free the bitmaps kept for speed (they
  /// are drawn again as needed) before the system starts failing to draw
  /// — first visible as toolbar icons vanishing.
  @override
  void didHaveMemoryPressure() {
    DocumentRenderer.trimMemory(_editor.rasterCache);
    if (mounted) setState(() {});
  }

  Future<void> _changeColorMode() async {
    final doc = _editor.document;
    final from = PrintPaper.of(doc.print);
    final mode = await showColorModeSheet(
      context,
      printLikely: doc.isPrint,
      current: from ?? 'screen',
    );
    if (mode == false || !mounted) return;
    final to = mode is PrintPaper ? mode : null;
    if (to == from) return;
    final go = await confirmColorModeChange(
      context,
      from: from,
      to: to,
      gamut: _gamutShare,
    );
    if (!go || !mounted) return;
    _editor.apply(
      'color_mode',
      (d) => to != null ? d.copyWith(print: to.id) : d.copyWith(screen: true),
    );
  }

  /// How much of the design [paper] can't print (a small render).
  Future<double?> _gamutShare(PrintPaper paper) async {
    try {
      final profile = await PrintProfile.load(paper);
      if (profile == null) return null;
      final img = await _editor.renderer.renderImage(
        _editor.document,
        maxSide: 220,
      );
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final n = img.width * img.height;
      img.dispose();
      if (data == null) return null;
      return profile.outOfGamutShare(data.buffer.asUint8List(), n);
    } catch (e) {
      debugPrint('Pixora: gamut check failed: $e');
      return null;
    }
  }

  Future<void> _resizeCanvas() async {
    final d = _editor.document;
    final r = await showNewCanvasDialog(
      context,
      width: d.width,
      height: d.height,
      dpi: d.dpi,
      resizing: true,
    );
    if (r != null) {
      _editor.resizeCanvas(
        r.width,
        r.height,
        scaleContent: r.scaleContent,
        dpi: r.dpi,
      );
    }
  }

  Future<void> _renameDocument() async {
    final l = AppLocalizations.of(context);
    final name = await showTextPrompt(
      context,
      title: l.rename,
      label: l.projectName,
      initial: _editor.document.name,
    );
    if (name != null && name.trim().isNotEmpty) {
      _editor.renameDocument(name.trim());
    }
  }

  // ------------------------------------------------------- smart objects

  /// Opens the content in a nested editor; on "apply" every linked
  /// instance gets the new content.
  Future<void> _editSmart(SmartObjectLayer layer) async {
    if (!await requirePremium(context, PremiumFeature.smartObject) ||
        !mounted) {
      return;
    }
    if (_editor.isPreviewing) _editor.commit('edit');
    final outer = _editor.document;
    final content = layer.content.copyWith(
      name: layer.props.name,
      print: outer.print,
    );
    final result = await Navigator.of(context).push<SmartEditResult>(
      MaterialPageRoute(
        builder: (_) => EditorPage(
          project: StoredProject(content, _editor.assets.allBytes),
          smartName: layer.props.name,
        ),
      ),
    );
    if (result == null || !mounted) return;
    for (final e in result.assets.entries) {
      if (!_editor.assets.contains(e.key)) {
        _editor.assets.add(e.value, id: e.key);
        unawaited(_editor.assets.decode(e.key));
      }
    }
    final doc = result.document.copyWith(name: layer.content.name);
    // Keep the original file when nothing was changed inside.
    if (doc == content.copyWith(name: layer.content.name)) return;
    _editor.setSmartContent(layer.contentId, doc);
  }

  Future<void> _replaceSmart(SmartObjectLayer layer) async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final platform = _services.platform;
    // Phones pick photos from the gallery, which has no PSDs: ask first.
    PickedFile? picked;
    if (platform.info.isMobile) {
      final psd = await showModalBottomSheet<bool>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_library_rounded),
                title: Text(l.pickPhoto),
                onTap: () => Navigator.pop(context, false),
              ),
              ListTile(
                leading: const Icon(Icons.layers_rounded),
                title: Text(l.psdOpen),
                subtitle: Text(l.psdOpenHint),
                onTap: () => Navigator.pop(context, true),
              ),
            ],
          ),
        ),
      );
      if (psd == null) return;
      picked = psd ? await platform.pickPsdFile() : await platform.pickImage();
    } else {
      picked = await platform.pickImage(keepPsd: true);
    }
    if (picked == null || !mounted) return;
    if (PlatformServices.isPsd(picked.bytes)) {
      final p = await _readPsd(picked);
      if (p == null || !mounted) return;
      _editor.replaceSmartWithDocument(
        layer.id,
        p.document,
        p.assets,
        source: picked.bytes,
        sourceName: picked.name,
      );
      return;
    }
    try {
      await _editor.replaceSmartWithImage(
        layer.id,
        picked.bytes,
        name: picked.name,
      );
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(l.imageOpenFailed)));
    }
  }

  /// Saves the object's original file, or its content as a PNG.
  Future<void> _exportSmart(SmartObjectLayer layer) async {
    final platform = _services.platform;
    final source = layer.sourceAssetId == null
        ? null
        : _editor.assets.bytesOf(layer.sourceAssetId!);
    Uint8List? bytes = source;
    var name = layer.sourceName ?? '${layer.props.name}.png';
    if (bytes == null) {
      // Layered contents go out as a PSD, as Photoshop's Export Contents.
      await runWithProgress(context, () async {
        bytes = await PsdExporter(_editor.renderer).export(layer.content);
      });
      name = '${layer.props.name}.psd';
    }
    if (bytes == null || !mounted) return;
    final ext = name.split('.').last.toLowerCase();
    final mime = switch (ext) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'webp' => 'image/webp',
      'psd' || 'psb' => 'image/vnd.adobe.photoshop',
      _ => 'application/octet-stream',
    };
    if (platform.prefersShare) {
      await platform.share(bytes!, name, mime);
    } else {
      await platform.saveFileAs(bytes!, name, mime);
    }
  }

  Future<void> _replaceImage(RasterLayer layer) async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final picked = await _services.platform.pickImage();
    if (picked == null) return;
    try {
      await _editor.replaceImage(layer.id, picked.bytes);
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(l.imageOpenFailed)));
    }
  }

  /// Crop & resize page, always starting from the original pixels.
  Future<void> _cropImage(RasterLayer layer) async {
    final source = layer.sourceAssetId ?? layer.assetId;
    final image = await _editor.assets.decode(source);
    if (image == null || !mounted) return;
    final r = await showCropPage(context, image: image, initial: layer.crop);
    if (r == null) return;
    _editor.applyCrop(layer.id, r.bytes, r.width, r.height, r.state);
  }

  void _openSaveSheet() => unawaited(
    showSaveSheet(
      context,
      saved: !_dirty && _savedRevision >= 0,
      onSaveChanges: () => unawaited(_saveNow()),
      onSaveAsCopy: () => unawaited(_saveAsCopy()),
      onExportProject: () => unawaited(_exportProject()),
      onSaveImage: () => unawaited(showExportSheet(context, _editor)),
    ),
  );

  Future<void> _saveNow() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    _saveTimer?.cancel();
    if (_editor.isPreviewing) _editor.commit('edit');
    await _save();
    messenger.showSnackBar(SnackBar(content: Text(l.allSaved)));
  }

  Future<void> _saveAsCopy() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final name = await showTextPrompt(
      context,
      title: l.saveAsCopy,
      label: l.projectName,
      initial: '${_editor.document.name} 2',
    );
    if (name == null || name.trim().isEmpty) return;
    final doc = _editor.document;
    final thumb = await _editor.renderer.renderPng(doc, maxSide: 420);
    await _services.projects.saveAsCopy(
      doc,
      _editor.assets.allBytes,
      name: name.trim(),
      thumbnail: thumb,
    );
    messenger.showSnackBar(
      SnackBar(content: Text(l.projectSavedAs(name.trim()))),
    );
  }

  Future<void> _confirmDeleteLayers(List<String> ids) async {
    if (ids.isEmpty) return;
    final l = AppLocalizations.of(context);
    final single = ids.length == 1
        ? _editor.document.layerById(ids.first)
        : null;
    final ok = await showConfirmDialog(
      context,
      title: single != null
          ? l.deleteLayerTitle(single.props.name)
          : l.deleteLayersTitle(ids.length),
      message: l.undoHint,
    );
    if (ok) _editor.deleteLayers(ids);
  }

  void _deleteSelectedGuide() {
    final ref = _gridTool.selected;
    if (ref == null) return;
    _gridTool.selected = null;
    _editor.updateGuides((_) => GuideGeometry.remove(_editor.document, ref));
  }

  void _toggleRulers() =>
      _services.settings.showRulers = !_services.settings.showRulers;

  void _toggleGridVisible() => _editor.updateGuides(
    (g) => g.copyWith(grid: g.grid.copyWith(visible: !g.grid.visible)),
  );

  Future<void> _exportProject() async {
    final platform = _services.platform;
    final fonts = _services.fonts;
    final doc = _editor.document;
    // Fonts the text uses that other Pixora installs don't ship with.
    final custom = [
      for (final f in ProjectFonts.usedFamilies(doc))
        if (!fonts.isBundled(f)) f,
    ];
    var embed = FontEmbedding.none;
    if (custom.isNotEmpty) {
      final choice = await showFontEmbeddingDialog(context, custom);
      if (choice == null || !mounted) return;
      embed = choice;
    }
    Uint8List? bytes;
    await runWithProgress(context, () async {
      final thumb = await _editor.renderer.renderPng(doc, maxSide: 420);
      final all = _editor.assets.allBytes;
      final assets = <String, Uint8List>{
        for (final e in all.entries)
          if (!ProjectFonts.isKey(e.key)) e.key: e.value,
      };
      if (embed != FontEmbedding.none) {
        for (final family in custom) {
          final locked = all[ProjectFonts.key(family, locked: true)];
          if (locked != null) {
            // A locked font can only ever travel locked.
            assets[ProjectFonts.key(family, locked: true)] = locked;
            continue;
          }
          final data =
              all[ProjectFonts.key(family, locked: false)] ??
              await fonts.userFontBytes(family);
          if (data == null) continue;
          assets[ProjectFonts.key(
                family,
                locked: embed == FontEmbedding.locked,
              )] =
              data;
        }
      }
      bytes = await compute(_encodeProject, (doc, assets, thumb));
    });
    if (!mounted || bytes == null) return;
    await deliverProjectFile(context, platform, bytes!, doc.name);
  }

  late final LayerCommands _commands = LayerCommands(
    openPanel: (p) {
      if (!ScreenClass.of(context).isWide) _ui.showLayers = false;
      _ui.panel = p;
    },
    editText: _editText,
    pickFont: _pickFont,
    replaceImage: _replaceImage,
    cropImage: (r) => unawaited(_cropImage(r)),
    deleteLayers: (ids) => unawaited(_confirmDeleteLayers(ids)),
    changeIcon: (l) => unawaited(_changeIcon(l)),
    runAsync: (job) => runWithProgress(context, job),
    openEffects: (l) => unawaited(_openEffects(l.id)),
    editSmart: (l) => unawaited(_editSmart(l)),
    replaceSmart: (l) => unawaited(_replaceSmart(l)),
    exportSmart: (l) => unawaited(_exportSmart(l)),
    editEffect: (layerId, type, id) {
      final (panel, inner) = panelForEffect(type);
      _showEffectPanel(
        layerId,
        EffectsPageResult(
          panel ?? ToolPanel.effect,
          effectId: id,
          inner: inner,
        ),
      );
    },
  );

  /// The Layer effects page; what was picked opens in its panel.
  Future<void> _openEffects(String layerId) async {
    final r = await showEffectsPage(context, editor: _editor, layerId: layerId);
    if (r == null || !mounted) return;
    _showEffectPanel(layerId, r);
  }

  void _showEffectPanel(String layerId, EffectsPageResult r) {
    _editor.select(layerId);
    if (!ScreenClass.of(context).isWide) _ui.showLayers = false;
    _ui
      ..effectId = r.effectId
      ..innerTab = r.inner
      ..panel = null
      ..panel = r.panel;
  }

  /// Photoshop-compatible shortcuts (⌘ on Apple platforms, Ctrl elsewhere).
  Map<ShortcutActivator, VoidCallback> get _shortcuts {
    final apple = _services.platform.info.isApple;
    final e = _editor;
    SingleActivator mod(
      LogicalKeyboardKey k, {
      bool shift = false,
      bool alt = false,
    }) => SingleActivator(
      k,
      control: !apple,
      meta: apple,
      shift: shift,
      alt: alt,
    );
    void withSel(void Function(String id) f) {
      final id = e.selectedId;
      if (id != null) f(id);
    }

    void run(Future<void> Function() job) => unawaited(_commands.runAsync(job));
    final l = AppLocalizations.of(context);

    return {
      mod(LogicalKeyboardKey.keyZ): e.undo,
      mod(LogicalKeyboardKey.keyZ, shift: true): e.redo,
      mod(LogicalKeyboardKey.keyY): e.redo,
      mod(LogicalKeyboardKey.keyS): () => unawaited(_saveNow()),
      mod(LogicalKeyboardKey.keyS, shift: true): () =>
          unawaited(showExportSheet(context, e)),
      mod(LogicalKeyboardKey.keyJ): e.duplicateSelected,
      mod(LogicalKeyboardKey.keyA): e.selectAll,
      mod(LogicalKeyboardKey.keyD): e.deselect,
      mod(LogicalKeyboardKey.keyG): () => e.groupSelected(name: l.group),
      mod(LogicalKeyboardKey.keyG, shift: true): () => withSel(e.ungroup),
      mod(LogicalKeyboardKey.keyG, alt: true): () => withSel(e.toggleClip),
      mod(LogicalKeyboardKey.keyE): () => run(() async {
        if (e.topLevelSelection.length > 1) {
          await e.mergeSelected();
        } else if (e.selectedId != null) {
          await e.mergeDown(e.selectedId!);
        }
      }),
      mod(LogicalKeyboardKey.keyE, shift: true): () =>
          run(() => e.mergeVisible(name: l.merge)),
      mod(LogicalKeyboardKey.bracketRight): () =>
          withSel((id) => e.arrange(id, LayerArrange.forward)),
      mod(LogicalKeyboardKey.bracketLeft): () =>
          withSel((id) => e.arrange(id, LayerArrange.backward)),
      mod(LogicalKeyboardKey.bracketRight, shift: true): () =>
          withSel((id) => e.arrange(id, LayerArrange.front)),
      mod(LogicalKeyboardKey.bracketLeft, shift: true): () =>
          withSel((id) => e.arrange(id, LayerArrange.back)),
      mod(LogicalKeyboardKey.digit0): _canvas.fit,
      mod(LogicalKeyboardKey.digit1): () => _canvas.zoomTo(1),
      mod(LogicalKeyboardKey.equal): () => _canvas.zoomBy(1.25),
      mod(LogicalKeyboardKey.add): () => _canvas.zoomBy(1.25),
      mod(LogicalKeyboardKey.minus): () => _canvas.zoomBy(0.8),
      mod(LogicalKeyboardKey.quote): _toggleGridVisible,
      mod(LogicalKeyboardKey.keyR): _toggleRulers,
      mod(LogicalKeyboardKey.semicolon, shift: true): () =>
          _services.settings.snapping = !_services.settings.snapping,
      const SingleActivator(LogicalKeyboardKey.keyV): () =>
          _ui.mode = ToolMode.move,
      const SingleActivator(LogicalKeyboardKey.keyH): () =>
          _ui.mode = ToolMode.hand,
      const SingleActivator(LogicalKeyboardKey.delete): _deleteKey,
      const SingleActivator(LogicalKeyboardKey.backspace): _deleteKey,
      const SingleActivator(LogicalKeyboardKey.escape): () {
        _ui.panel = null;
        if (_ui.mode != ToolMode.move) {
          _ui.mode = ToolMode.move;
        } else {
          e.deselect();
        }
      },
      for (final (k, dx, dy) in [
        (LogicalKeyboardKey.arrowLeft, -1.0, 0.0),
        (LogicalKeyboardKey.arrowRight, 1.0, 0.0),
        (LogicalKeyboardKey.arrowUp, 0.0, -1.0),
        (LogicalKeyboardKey.arrowDown, 0.0, 1.0),
      ]) ...{
        SingleActivator(k): () => e.nudgeSelection(dx, dy),
        SingleActivator(k, shift: true): () =>
            e.nudgeSelection(dx * 10, dy * 10),
      },
    };
  }

  /// Tapping the canvas closes the settings-like panels (grid, snap),
  /// except while grid lines are being edited.
  void _onCanvasTap() {
    final p = _ui.panel;
    if (_ui.mode == ToolMode.grid) return;
    if (p == ToolPanel.grid || p == ToolPanel.snap || p == ToolPanel.rulers) {
      _ui.panel = null;
    }
  }

  void _deleteKey() {
    if (_ui.mode == ToolMode.grid) {
      _deleteSelectedGuide();
    } else if (_ui.mode == ToolMode.move) {
      unawaited(_confirmDeleteLayers(_editor.topLevelSelection));
    }
  }

  // -------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final screen = ScreenClass.of(context);
    final wide = screen.isWide;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _closeTopmost()) return;
        unawaited(_requestClose());
      },
      child: EditorScope(
        controller: _editor,
        ui: _ui,
        child: PatternSource(
          assets: _editor.assets,
          pickImage: _pickPatternImage,
          fromLayer: _patternFromLayer,
          fromSelection: _patternFromSelection,
          hasLayer: () => _editor.document.allLayers.isNotEmpty,
          hasSelection: () => _ui.selection.hasSelection,
          child: CallbackShortcuts(
            bindings: _shortcuts,
            child: Focus(
              autofocus: true,
              child: Scaffold(
                body: ListenableBuilder(
                  listenable: _ui,
                  builder: (context, _) => Stack(
                    children: [
                      SafeArea(
                        // The phone bar paints behind the status bar itself.
                        top: wide,
                        child: Column(
                          children: [
                            EditorTopBar(
                              editor: _editor,
                              ui: _ui,
                              settings: _services.settings,
                              canvas: _canvas,
                              wide: wide,
                              saved: !_dirty,
                              actions: _topBarActions,
                            ),
                            if (widget.nested)
                              SmartEditBanner(
                                name: widget.smartName!,
                                onDone: () => unawaited(_saveAndExit()),
                              ),
                            Expanded(
                              child: wide
                                  ? _buildWide(context, screen)
                                  : _buildCompact(context),
                            ),
                          ],
                        ),
                      ),
                      if (!wide) _layersDrawer(context, screen),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------ pattern sources

  /// Photo → crop page (free ratio) → pattern tile.
  Future<Uint8List?> _pickPatternImage() async {
    final picked = await _services.platform.pickImage();
    if (picked == null || !mounted) return null;
    final codec = await ui.instantiateImageCodec(picked.bytes);
    final frame = await codec.getNextFrame();
    codec.dispose();
    if (!mounted) {
      frame.image.dispose();
      return null;
    }
    // Not disposed here: the crop page still paints it while it closes.
    final r = await showCropPage(context, image: frame.image);
    return r?.bytes;
  }

  /// Pattern from a layer chosen in the layers list (as in Selection).
  Future<Uint8List?> _patternFromLayer() async {
    final id = await showResizableSheet<String>(
      context: context,
      id: 'layers',
      builder: (_) => LayerPickSheet(
        editor: _editor,
        current: _editor.selectedId,
        title: AppLocalizations.of(context).fromLayer,
      ),
    );
    return id == null ? null : _editor.renderLayerPng(id);
  }

  Future<Uint8List?> _patternFromSelection() async {
    final sel = _ui.selection.current;
    if (sel == null) return null;
    return _editor.renderSelection(sel, sourceId: _ui.selection.targetId);
  }

  late final TopBarActions _topBarActions = TopBarActions(
    back: () => unawaited(_requestClose()),
    rename: () => unawaited(_renameDocument()),
    save: _openSaveSheet,
    exportImage: () => unawaited(showExportSheet(context, _editor)),
    resizeCanvas: () => unawaited(_resizeCanvas()),
    colorMode: () => unawaited(_changeColorMode()),
    exportProject: () => unawaited(_exportProject()),
    editLayer: _editSelected,
    deleteSelection: () =>
        unawaited(_confirmDeleteLayers(_editor.topLevelSelection)),
  );

  void _editSelected() {
    switch (_editor.selectedLayer) {
      case final TextLayer t:
        unawaited(_editText(t));
      case final RasterLayer r:
        unawaited(_replaceImage(r));
      case ShapeLayer():
        _ui.panel = ToolPanel.shapeStyle;
      case final IconLayer i:
        unawaited(_changeIcon(i));
      case PathLayer():
        _ui.panel = ToolPanel.pen;
      case DrawingLayer():
        _ui.panel = ToolPanel.brush;
      case final SmartObjectLayer s:
        unawaited(_editSmart(s));
      case final AdjustmentLayer a:
        _showEffectPanel(
          a.id,
          EffectsPageResult(
            ToolPanel.effect,
            effectId: a.props.effects.firstOrNull?.id,
          ),
        );
      case GroupLayer() || null:
        _ui.showLayers = true;
    }
  }

  Widget _canvasView() {
    final s = _services.settings;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => CanvasView(
        editor: _editor,
        tool: _tool,
        snap: SnapOptions(
          enabled: s.snapping,
          canvas: s.snapCanvas,
          guides: s.snapGuides,
          layers: s.snapLayers,
          angles: s.snapAngles,
        ),
        showRulers: s.showRulers,
        rulerLayer: s.rulerLayer,
        rulerUnit: s.rulerUnit,
        guideColor: s.guideColor,
        controller: _canvas,
        onTap: _onCanvasTap,
        pasteboardColor: s.pasteboardColor,
        pasteboardPattern: PasteboardPattern.of(s.pasteboardPattern),
        pasteboardLayers: s.pasteboardLayers,
        onPasteboardMenu: () {
          HapticFeedback.mediumImpact();
          showPasteboardSheet(context);
        },
      ),
    );
  }

  ContextDock _dock({bool vertical = false}) => ContextDock(
    editor: _editor,
    ui: _ui,
    vertical: vertical,
    onAddText: _addText,
    onAddImage: _addImage,
    onPlacePsd: () => unawaited(_placePsd()),
    onEditText: _editText,
    onPickFont: _pickFont,
    onResizeCanvas: _resizeCanvas,
    commands: _commands,
  );

  Widget _buildCompact(BuildContext context) {
    final theme = Theme.of(context);
    final pix = PixColors.of(context);
    final size = MediaQuery.sizeOf(context);
    final l = AppLocalizations.of(context);
    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(child: _canvasView()),
              if (_editor.document.layers.isEmpty && _ui.panel == null)
                Positioned(
                  left: 24,
                  right: 24,
                  bottom: 16,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.inverseSurface.withValues(
                            alpha: 0.85,
                          ),
                          borderRadius: BorderRadius.circular(
                            PixTokens.radiusL,
                          ),
                        ),
                        child: Text(
                          l.noLayers,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: theme.colorScheme.onInverseSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: theme.bottomSheetTheme.backgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(PixTokens.radiusL),
            ),
            boxShadow: [
              BoxShadow(
                color: pix.softShadow,
                blurRadius: 24,
                offset: const Offset(0, -4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ToolPanelHost(
                editor: _editor,
                ui: _ui,
                maxHeight: size.height * 0.36,
                hooks: _hooks,
              ),
              _dock(),
            ],
          ),
        ),
      ],
    );
  }

  /// Phones and small tablets: the layers panel is a full-height sheet
  /// that runs edge to edge from the top of the screen, so the list gets as
  /// much room as possible. Swipe it towards the edge or tap the handle to
  /// close it.
  Widget _layersDrawer(BuildContext context, ScreenClass screen) {
    final theme = Theme.of(context);
    final pix = PixColors.of(context);
    final width = screen.panelWidth(MediaQuery.sizeOf(context).width);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final open = _ui.showLayers;
    // Built while open or sliding; once closed it stops listening to the
    // editor and painting, so edits on the canvas don't rebuild a hidden
    // list of hundreds of layers.
    if (open) _layersShown = true;
    final shown = _layersShown;
    return AnimatedPositionedDirectional(
      duration: PixTokens.medium,
      curve: PixTokens.emphasized,
      top: 0,
      bottom: 0,
      end: open ? 0 : -width - 24,
      width: width,
      onEnd: () {
        if (!_ui.showLayers && _layersShown && mounted) {
          setState(() => _layersShown = false);
        }
      },
      child: Offstage(
        offstage: !shown,
        child: TickerMode(
          enabled: shown,
          child: IgnorePointer(
            ignoring: !open,
            child: GestureDetector(
              onHorizontalDragEnd: (d) {
                final v = d.primaryVelocity ?? 0;
                // Towards the screen edge: right in LTR, left in RTL.
                if ((rtl ? -v : v) > 250) _ui.showLayers = false;
              },
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: theme.bottomSheetTheme.backgroundColor,
                  borderRadius: const BorderRadiusDirectional.horizontal(
                    start: Radius.circular(PixTokens.radiusXL),
                  ).resolve(Directionality.of(context)),
                  boxShadow: [BoxShadow(color: pix.softShadow, blurRadius: 32)],
                ),
                child: SafeArea(
                  left: rtl,
                  right: !rtl,
                  child: Row(
                    children: [
                      // Grab edge.
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _ui.showLayers = false,
                        child: SizedBox(
                          width: 14,
                          child: Center(
                            child: Container(
                              width: 4,
                              height: 44,
                              decoration: BoxDecoration(
                                color: theme.colorScheme.onSurfaceVariant
                                    .withValues(alpha: 0.3),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: LayersPanel(
                          editor: _editor,
                          commands: _commands,
                          active: shown,
                          onClose: () => _ui.showLayers = false,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The layers drawer is open or still sliding shut.
  bool _layersShown = false;

  Widget _buildWide(BuildContext context, ScreenClass screen) {
    final theme = Theme.of(context);
    final side = theme.bottomSheetTheme.backgroundColor;
    return Row(
      children: [
        ColoredBox(
          color: side ?? theme.colorScheme.surface,
          child: _dock(vertical: true),
        ),
        Expanded(child: _canvasView()),
        SizedBox(
          width: screen.panelWidth(MediaQuery.sizeOf(context).width),
          child: ColoredBox(
            color: side ?? theme.colorScheme.surface,
            child: Column(
              children: [
                Expanded(
                  child: LayersPanel(editor: _editor, commands: _commands),
                ),
                const Divider(height: 1),
                ToolPanelHost(
                  editor: _editor,
                  ui: _ui,
                  maxHeight: 440,
                  hooks: _hooks,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

Uint8List _encodeProject((PixDocument, Map<String, Uint8List>, Uint8List?) a) =>
    PixoraFormat.encode(a.$1, a.$2, thumbnail: a.$3);
