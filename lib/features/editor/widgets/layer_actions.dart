import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/theme/app_theme.dart';
import '../../../document/model/layer.dart';
import '../../../editor/editor_controller.dart';
import '../../../l10n/app_localizations.dart';
import '../../../ui/layer_style.dart';
import '../../../ui/widgets/pressable.dart';
import '../../../core/premium/premium.dart';
import '../../premium/premium_page.dart';
import '../../premium/pro_badge.dart';
import '../editor_scope.dart';
import '../../../ui/widgets/pix_dialog.dart';

/// Things the layers UI asks the editor page to do (open a tool panel,
/// show the text sheet, pick a replacement image…).
class LayerCommands {
  const LayerCommands({
    required this.openPanel,
    required this.editText,
    required this.pickFont,
    required this.replaceImage,
    required this.cropImage,
    required this.deleteLayers,
    required this.changeIcon,
    required this.runAsync,
    required this.openEffects,
    required this.editEffect,
    required this.editSmart,
    required this.replaceSmart,
    required this.exportSmart,
  });

  /// Opens a smart object's content in a nested editor.
  final void Function(SmartObjectLayer layer) editSmart;

  /// Picks an image or PSD to replace a smart object's content.
  final void Function(SmartObjectLayer layer) replaceSmart;

  /// Saves a smart object's content (its original file when it has one).
  final void Function(SmartObjectLayer layer) exportSmart;

  /// Opens the panel that edits one effect ([type]; [effectId] for pixel
  /// filters) of a layer.
  final void Function(String layerId, String type, String? effectId) editEffect;

  /// Opens the Layer effects page (filters and styles) for a layer.
  final void Function(Layer layer) openEffects;

  /// Opens the icon browser to swap an icon layer's icon.
  final void Function(IconLayer layer) changeIcon;

  final void Function(ToolPanel panel) openPanel;
  final void Function(TextLayer layer) editText;
  final void Function(TextLayer layer) pickFont;
  final void Function(RasterLayer layer) replaceImage;

  /// Opens the crop & resize page for an image.
  final void Function(RasterLayer layer) cropImage;

  /// Deletes layers after asking for confirmation.
  final void Function(List<String> ids) deleteLayers;

  /// Runs a slow operation (merge, rasterize) with a progress indicator.
  final Future<void> Function(Future<void> Function() job) runAsync;
}

class QuickAction {
  const QuickAction(
    this.icon,
    this.label,
    this.run, {
    this.destructive = false,
    this.enabled = true,
    this.pro,
  });
  final IconData icon;
  final String label;
  final VoidCallback run;
  final bool destructive;

  /// Needs Premium (marked PRO; asks for it first).
  final PremiumFeature? pro;

  /// Shown dimmed and does nothing when false (e.g. nothing to paste).
  final bool enabled;
}

/// The actions that make sense for [layer], most used first.
List<QuickAction> quickActionsFor(
  Layer layer,
  EditorController e,
  LayerCommands cmd,
  AppLocalizations l, {
  required VoidCallback onRename,
}) {
  final id = layer.id;
  final ids = [id];
  QuickAction panel(IconData i, String label, ToolPanel p) =>
      QuickAction(i, label, () {
        e.select(id);
        cmd.openPanel(p);
      });
  final center = QuickAction(Icons.center_focus_strong_rounded, l.center, () {
    e.alignLayers(ids, LayerAlign.centerH);
    e.alignLayers(ids, LayerAlign.centerV);
  });
  final rotate = QuickAction(
    Icons.rotate_90_degrees_cw_rounded,
    l.rotate,
    () => e.rotateLayers(ids, math.pi / 2),
  );
  final flipH = QuickAction(
    Icons.flip_rounded,
    l.flipH,
    () => e.flipLayers(ids, horizontal: true),
  );
  final duplicate = QuickAction(
    Icons.copy_all_rounded,
    l.duplicate,
    () => e.duplicateLayer(id),
  );
  final rename = QuickAction(
    Icons.drive_file_rename_outline_rounded,
    l.rename,
    onRename,
  );
  final clip = QuickAction(
    layer.props.clip
        ? Icons.layers_clear_rounded
        : Icons.subdirectory_arrow_right_rounded,
    l.clippingMask,
    () => e.toggleClip(id),
  );
  final rasterize = QuickAction(
    Icons.grain_rounded,
    l.rasterize,
    () => cmd.runAsync(() => e.rasterizeLayer(id)),
  );
  final siblings = e.document.siblingsOf(id).length;
  final index = e.document.indexOf(id);
  final toFront = QuickAction(
    Icons.flip_to_front_rounded,
    l.toFront,
    index < siblings - 1 ? () => e.arrange(id, LayerArrange.front) : () {},
  );
  final toBack = QuickAction(
    Icons.flip_to_back_rounded,
    l.toBack,
    index > 0 ? () => e.arrange(id, LayerArrange.back) : () {},
  );
  final delete = QuickAction(
    Icons.delete_outline_rounded,
    l.delete,
    () => cmd.deleteLayers([id]),
    destructive: true,
  );
  // Opacity || Fill: two quick entries into the same panel.
  final blend = panel(Icons.opacity_rounded, l.opacity, ToolPanel.opacity);
  final fill = panel(
    Icons.format_color_fill_rounded,
    l.fillOpacity,
    ToolPanel.fillOpacity,
  );
  final mask = panel(
    Icons.vignette_rounded,
    layer.props.hasMaskLayer ? l.layerMask : l.addLayerMask,
    ToolPanel.mask,
  );
  final shadow = panel(Icons.blur_circular_rounded, l.shadow, ToolPanel.shadow);
  final adjust = panel(Icons.tune_rounded, l.adjust, ToolPanel.adjust);

  final addFx = QuickAction(
    Icons.auto_fix_high_rounded,
    l.addEffect,
    () => cmd.openEffects(layer),
  );
  final copyFx = QuickAction(
    Icons.style_rounded,
    l.copyEffects,
    () => e.copyStyle(id),
  );
  final linked = e.isLinked(id);
  final selectLinked = QuickAction(
    Icons.link_rounded,
    l.selectLinked,
    () => e.selectLinked(id),
  );
  final unlink = QuickAction(
    Icons.link_off_rounded,
    l.unlinkLayers,
    () => e.unlinkLayers(ids),
  );
  final pasteFx = QuickAction(
    Icons.content_paste_rounded,
    l.pasteEffects,
    () => e.pasteStyle(ids),
    enabled: e.hasCopiedStyle,
  );

  final list = switch (layer) {
    TextLayer t => [
      QuickAction(Icons.edit_rounded, l.editText, () => cmd.editText(t)),
      QuickAction(Icons.font_download_rounded, l.font, () => cmd.pickFont(t)),
      panel(Icons.text_format_rounded, l.style, ToolPanel.textStyle),
      panel(Icons.palette_rounded, l.color, ToolPanel.fill),
      panel(Icons.border_color_rounded, l.stroke, ToolPanel.stroke),
      shadow,
      blend,
      fill,
      center,
      rotate,
      flipH,
      clip,
      mask,
      duplicate,
      toFront,
      toBack,
      rename,
      rasterize,
      delete,
    ],
    AdjustmentLayer a => [
      QuickAction(
        Icons.tune_rounded,
        l.edit,
        () =>
            cmd.editEffect(a.id, a.adjustment, a.props.effects.firstOrNull?.id),
      ),
      blend,
      fill,
      clip,
      mask,
      duplicate,
      toFront,
      toBack,
      rename,
      delete,
    ],
    SmartObjectLayer s => [
      QuickAction(
        Icons.edit_note_rounded,
        l.editContents,
        () => cmd.editSmart(s),
      ),
      QuickAction(
        Icons.find_replace_rounded,
        l.replaceContents,
        () => cmd.replaceSmart(s),
      ),
      QuickAction(
        Icons.ios_share_rounded,
        l.exportContents,
        () => cmd.exportSmart(s),
      ),
      QuickAction(
        Icons.library_add_rounded,
        l.newSmartViaCopy,
        () => e.newSmartObjectViaCopy(id),
      ),
      QuickAction(
        Icons.layers_rounded,
        l.convertToLayers,
        () => e.smartObjectToLayers(id),
      ),
      QuickAction(
        Icons.aspect_ratio_rounded,
        l.originalSize,
        () => e.resetSmartObjectSize(id),
      ),
      adjust,
      panel(Icons.auto_awesome_rounded, l.filters, ToolPanel.filters),
      panel(Icons.border_style_rounded, l.stroke, ToolPanel.stroke),
      shadow,
      blend,
      fill,
      center,
      rotate,
      flipH,
      QuickAction(
        Icons.flip_rounded,
        l.flipV,
        () => e.flipLayers(ids, horizontal: false),
      ),
      clip,
      mask,
      duplicate,
      toFront,
      toBack,
      rename,
      rasterize,
      delete,
    ],
    RasterLayer r => [
      adjust,
      panel(Icons.auto_awesome_rounded, l.filters, ToolPanel.filters),
      QuickAction(
        Icons.find_replace_rounded,
        l.replaceImage,
        () => cmd.replaceImage(r),
      ),
      QuickAction(Icons.crop_rounded, l.crop, () => cmd.cropImage(r)),
      panel(Icons.format_color_fill_rounded, l.colorFill, ToolPanel.colorFill),
      panel(Icons.border_style_rounded, l.stroke, ToolPanel.stroke),
      shadow,
      blend,
      fill,
      center,
      rotate,
      flipH,
      QuickAction(
        Icons.flip_rounded,
        l.flipV,
        () => e.flipLayers(ids, horizontal: false),
      ),
      clip,
      mask,
      duplicate,
      toFront,
      toBack,
      rename,
      delete,
    ],
    ShapeLayer _ => [
      panel(Icons.category_rounded, l.shape, ToolPanel.shapeStyle),
      panel(Icons.palette_rounded, l.color, ToolPanel.fill),
      panel(Icons.border_style_rounded, l.stroke, ToolPanel.stroke),
      shadow,
      blend,
      fill,
      center,
      rotate,
      flipH,
      clip,
      mask,
      duplicate,
      toFront,
      toBack,
      rename,
      rasterize,
      delete,
    ],
    IconLayer i => [
      QuickAction(
        Icons.find_replace_rounded,
        l.changeIcon,
        () => cmd.changeIcon(i),
      ),
      panel(Icons.palette_rounded, l.color, ToolPanel.fill),
      panel(Icons.style_rounded, l.style, ToolPanel.iconStyle),
      panel(Icons.border_style_rounded, l.stroke, ToolPanel.stroke),
      shadow,
      blend,
      fill,
      center,
      rotate,
      flipH,
      clip,
      mask,
      duplicate,
      toFront,
      toBack,
      rename,
      rasterize,
      delete,
    ],
    PathLayer _ => [
      panel(Icons.draw_rounded, l.editPath, ToolPanel.pen),
      panel(Icons.line_style_rounded, l.lineStyle, ToolPanel.line),
      panel(Icons.border_style_rounded, l.stroke, ToolPanel.stroke),
      shadow,
      blend,
      fill,
      center,
      rotate,
      flipH,
      clip,
      mask,
      duplicate,
      toFront,
      toBack,
      rename,
      rasterize,
      delete,
    ],
    DrawingLayer _ => [
      panel(Icons.brush_rounded, l.draw, ToolPanel.brush),
      panel(Icons.palette_rounded, l.color, ToolPanel.fill),
      panel(Icons.border_style_rounded, l.stroke, ToolPanel.stroke),
      shadow,
      blend,
      fill,
      center,
      rotate,
      flipH,
      clip,
      mask,
      duplicate,
      toFront,
      toBack,
      rename,
      rasterize,
      delete,
    ],
    GroupLayer g => [
      QuickAction(Icons.folder_off_rounded, l.ungroup, () => e.ungroup(g.id)),
      rename,
      blend,
      fill,
      shadow,
      adjust,
      mask,
      center,
      rotate,
      flipH,
      duplicate,
      toFront,
      toBack,
      QuickAction(
        Icons.call_merge_rounded,
        l.merge,
        () => cmd.runAsync(() => e.rasterizeLayer(id)),
      ),
      delete,
    ],
  };
  if (layer is! SmartObjectLayer) {
    list.insert(
      list.length - 1,
      QuickAction(Icons.filter_none_rounded, l.convertToSmartObject, () {
        e.select(id);
        e.convertToSmartObject();
      }, pro: PremiumFeature.smartObject),
    );
  }
  // Groups: out of the myGroup group, or into the nearest sibling group.
  final d0 = e.document;
  final myGroup = d0.parentOf(id);
  final peers = myGroup?.children ?? d0.layers;
  final myIndex = peers.indexWhere((x) => x.id == id);
  GroupLayer? intoGroup;
  var nearest = 1 << 30;
  for (var i = 0; i < peers.length; i++) {
    final g = peers[i];
    if (g is GroupLayer &&
        g.id != id &&
        (i - myIndex).abs().toInt() < nearest) {
      nearest = (i - myIndex).abs().toInt();
      intoGroup = g;
    }
  }
  final groupMoves = [
    if (myGroup != null)
      QuickAction(Icons.drive_file_move_rtl_rounded, l.moveOut, () {
        final grand = d0.parentOf(myGroup.id)?.id;
        e.moveLayer(id, parentId: grand, index: d0.indexOf(myGroup.id) + 1);
      }),
    if (intoGroup case final g?)
      QuickAction(Icons.drive_file_move_rounded, l.moveIntoGroup, () {
        e.moveLayer(id, parentId: g.id, index: g.children.length);
      }),
  ];
  final del = list.lastIndexOf(delete);
  list.insertAll(del < 0 ? list.length : del, groupMoves);

  // Distort / Perspective / Warp, next to Rotate.
  if (layer is! GroupLayer) {
    final ri = list.indexOf(rotate);
    list.insert(
      ri < 0 ? list.length - 1 : ri + 1,
      panel(Icons.gesture_rounded, l.warp, ToolPanel.warp),
    );
  }

  // Effects: add next to the styles, copy / paste next to Duplicate.
  final at = list.indexOf(shadow);
  list.insert(at < 0 ? 0 : at, addFx);
  final dup = list.indexOf(duplicate);
  list.insertAll(dup < 0 ? list.length - 1 : dup + 1, [
    copyFx,
    pasteFx,
    if (linked) ...[selectLinked, unlink],
  ]);
  return list;
}

/// A button that opens the quick-edit grid for [layer].
class QuickEditButton extends StatefulWidget {
  const QuickEditButton({
    super.key,
    required this.layer,
    required this.editor,
    required this.commands,
    required this.onRename,
    this.buttonBuilder,
  });

  final Layer layer;
  final EditorController editor;
  final LayerCommands commands;
  final VoidCallback onRename;

  /// Custom trigger; receives a callback that toggles the menu.
  final Widget Function(VoidCallback toggle)? buttonBuilder;

  @override
  State<QuickEditButton> createState() => _QuickEditButtonState();
}

class _QuickEditButtonState extends State<QuickEditButton> {
  final _controller = MenuController();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final actions = quickActionsFor(
      widget.layer,
      widget.editor,
      widget.commands,
      l,
      onRename: widget.onRename,
    );
    return MenuAnchor(
      controller: _controller,
      alignmentOffset: const Offset(0, 4),
      style: MenuStyle(
        padding: const WidgetStatePropertyAll(EdgeInsets.all(8)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(PixTokens.radiusL),
          ),
        ),
        elevation: const WidgetStatePropertyAll(8),
      ),
      menuChildren: [
        QuickEditGrid(
          layer: widget.layer,
          actions: actions,
          onPicked: _controller.close,
        ),
      ],
      builder: (context, controller, _) {
        void toggle() {
          HapticFeedback.selectionClick();
          controller.isOpen ? controller.close() : controller.open();
        }

        return widget.buttonBuilder?.call(toggle) ??
            IconButton(
              tooltip: l.quickEdit,
              visualDensity: VisualDensity.compact,
              onPressed: toggle,
              icon: const Icon(Icons.more_horiz_rounded),
            );
      },
    );
  }
}

class QuickEditGrid extends StatelessWidget {
  const QuickEditGrid({
    super.key,
    required this.layer,
    required this.actions,
    required this.onPicked,
  });

  final Layer layer;
  final List<QuickAction> actions;
  final VoidCallback onPicked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context);
    final kindColor = LayerStyle.color(layer.kind);
    return SizedBox(
      width: 300,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: Row(
              children: [
                Icon(LayerStyle.icon(layer.kind), size: 18, color: kindColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    layer.props.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Text(
                  LayerStyle.label(l, layer.kind),
                  style: theme.textTheme.labelSmall?.copyWith(color: kindColor),
                ),
              ],
            ),
          ),
          Wrap(
            children: [
              for (final a in actions)
                _QuickTile(
                  action: a,
                  onTap: a.enabled
                      ? () async {
                          final pro = a.pro;
                          if (pro != null &&
                              !await requirePremium(context, pro)) {
                            return;
                          }
                          onPicked();
                          a.run();
                        }
                      : null,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _QuickTile extends StatelessWidget {
  const _QuickTile({required this.action, required this.onTap});
  final QuickAction action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    var color = action.destructive
        ? theme.colorScheme.error
        : theme.colorScheme.onSurface;
    if (onTap == null) color = color.withValues(alpha: 0.35);
    // Compact tiles: five per row on a phone.
    return Pressable(
      onTap: onTap ?? () {},
      scale: 0.9,
      haptic: onTap != null,
      semanticLabel: action.label,
      child: SizedBox(
        width: 60,
        height: 58,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            WithProBadge(
              pro: action.pro != null,
              inset: -6,
              child: Icon(action.icon, color: color, size: 20),
            ),
            const SizedBox(height: 3),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Text(
                action.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: color,
                  fontSize: 10,
                  height: 1.1,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Runs [job] behind a small blocking progress overlay.
Future<void> runWithProgress(
  BuildContext context,
  Future<void> Function() job,
) async {
  final l = AppLocalizations.of(context);
  final nav = Navigator.of(context);
  unawaited(
    showPixDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(),
              ),
              const SizedBox(width: 18),
              Text(l.working),
            ],
          ),
        ),
      ),
    ),
  );
  try {
    await job();
  } finally {
    nav.pop();
  }
}
