import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../document/model/blend.dart';
import '../../../document/model/layer.dart';
import '../../../editor/editor_controller.dart';
import '../../../l10n/app_localizations.dart';
import '../../../ui/widgets/pix_slider.dart';
import 'panel_common.dart';

/// Opacity || Fill, blend mode (grouped like Photoshop) and clipping mask.
///
/// Opacity fades the whole layer with its styles; Fill (Photoshop's Fill
/// opacity) fades only the layer's own pixels, so stroke, shadows and
/// glows stay. On desktop, hovering a blend mode previews it on the
/// canvas; clicking applies it.
class OpacityPanel extends StatefulWidget {
  const OpacityPanel({
    super.key,
    required this.editor,
    required this.layer,
    this.fillFirst = false,
  });
  final EditorController editor;
  final Layer layer;

  /// Open on the Fill tab.
  final bool fillFirst;

  @override
  State<OpacityPanel> createState() => _OpacityPanelState();
}

class _OpacityPanelState extends State<OpacityPanel> {
  late bool _fill = widget.fillFirst;

  EditorController get editor => widget.editor;
  Layer get layer => widget.layer;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final group = layer is GroupLayer ? layer as GroupLayer : null;
    final pass = group?.passThrough ?? false;
    final current = layer.props.blendMode;
    final chips = <Widget>[
      // Groups: Photoshop's Pass Through — its layers blend straight onto
      // what lies beneath.
      if (group != null) ...[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: ChoiceChip(
            label: const Text('Pass Through', textDirection: TextDirection.ltr),
            selected: pass,
            onSelected: (_) => editor.updateLayer(
              layer.id,
              (x) => (x as GroupLayer)
                  .copyWith(passThrough: true)
                  .update((p) => p.copyWith(blendMode: PixBlendMode.normal)),
              label: 'blend',
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
          child: VerticalDivider(width: 1, color: theme.dividerColor),
        ),
      ],
    ];
    BlendCategory? lastCategory;
    for (final m in PixBlendMode.photoshopOrder) {
      if (lastCategory != null && m.category != lastCategory) {
        chips.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            child: VerticalDivider(width: 1, color: theme.dividerColor),
          ),
        );
      }
      lastCategory = m.category;
      chips.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: MouseRegion(
            onEnter: (_) {
              if (m != current) {
                editor.previewLayer(
                  layer.id,
                  (x) => x.update((p) => p.copyWith(blendMode: m)),
                );
              }
            },
            onExit: (_) => editor.cancelPreview(),
            child: ChoiceChip(
              label: Text(m.label, textDirection: TextDirection.ltr),
              selected: !pass && current == m,
              onSelected: (_) => editor.updateLayer(
                layer.id,
                (x) => (x is GroupLayer ? x.copyWith(passThrough: false) : x)
                    .update((p) => p.copyWith(blendMode: m)),
                label: 'blend',
              ),
            ),
          ),
        ),
      );
    }

    String pct(double v) => '${(v * 100).round()}%';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: false,
                  icon: const Icon(Icons.opacity_rounded),
                  label: Text('${l.opacity} ${pct(layer.props.opacity)}'),
                ),
                ButtonSegment(
                  value: true,
                  icon: const Icon(Icons.format_color_fill_rounded),
                  label: Text(
                    '${l.fillOpacity} ${pct(layer.props.fillOpacity)}',
                  ),
                ),
              ],
              selected: {_fill},
              onSelectionChanged: (v) => setState(() => _fill = v.first),
            ),
          ),
        ),
        if (!_fill)
          PixSlider(
            label: l.opacity,
            value: layer.props.opacity,
            min: 0,
            max: 1,
            defaultValue: 1,
            format: pct,
            onChanged: (v) => editor.updateProps(
              layer.id,
              (p) => p.copyWith(opacity: v),
              live: true,
            ),
            onChangeEnd: (_) => editor.commit('opacity'),
          )
        else ...[
          PixSlider(
            label: l.fillOpacity,
            value: layer.props.fillOpacity,
            min: 0,
            max: 1,
            defaultValue: 1,
            format: pct,
            onChanged: (v) => editor.updateProps(
              layer.id,
              (p) => p.copyWith(fillOpacity: v),
              live: true,
            ),
            onChangeEnd: (_) => editor.commit('fill_opacity'),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 2),
            child: Text(
              l.fillOpacityHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          SwitchListTile.adaptive(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            secondary: const Icon(Icons.layers_rounded),
            title: Text(l.blendInteriorEffects),
            subtitle: Text(l.blendInteriorEffectsHint),
            value: layer.props.blendInterior,
            onChanged: (v) => editor.updateProps(
              layer.id,
              (p) => p.copyWith(blendInterior: v),
              label: 'blend_interior',
            ),
          ),
        ],
        PanelLabel(l.blendMode),
        SizedBox(
          height: 52,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            children: chips,
          ),
        ),
        SwitchListTile.adaptive(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          secondary: const Icon(Icons.subdirectory_arrow_right_rounded),
          title: Text(l.clippingMask),
          value: layer.props.clip,
          onChanged: (_) => editor.toggleClip(layer.id),
        ),
        const SizedBox(height: 4),
      ],
    );
  }
}

/// Stacking order, flip/rotate and alignment. With several layers
/// selected, flip/rotate treat them as one unit and alignment lines them
/// up with each other.
class ArrangePanel extends StatelessWidget {
  const ArrangePanel({super.key, required this.editor, required this.layer});
  final EditorController editor;
  final Layer layer;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final id = layer.id;
    final ids = editor.topLevelSelection.isEmpty
        ? [id]
        : editor.topLevelSelection;
    final single = ids.length == 1;
    final i = editor.document.indexOf(id);
    final top = editor.document.siblingsOf(id).length - 1;
    VoidCallback? order(bool enabled, LayerArrange a) =>
        single && enabled ? () => editor.arrange(id, a) : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PanelLabel(l.arrange),
        TileRow(
          children: [
            PanelTile(
              icon: Icons.flip_to_front_rounded,
              label: l.toFront,
              onTap: order(i < top, LayerArrange.front),
            ),
            PanelTile(
              icon: Icons.arrow_upward_rounded,
              label: l.forward,
              onTap: order(i < top, LayerArrange.forward),
            ),
            PanelTile(
              icon: Icons.arrow_downward_rounded,
              label: l.backward,
              onTap: order(i > 0, LayerArrange.backward),
            ),
            PanelTile(
              icon: Icons.flip_to_back_rounded,
              label: l.toBack,
              onTap: order(i > 0, LayerArrange.back),
            ),
            PanelTile(
              icon: Icons.flip_rounded,
              label: l.flipH,
              onTap: () => editor.flipLayers(ids, horizontal: true),
            ),
            PanelTile(
              iconWidget: const RotatedBox(
                quarterTurns: 1,
                child: Icon(Icons.flip_rounded),
              ),
              icon: null,
              label: l.flipV,
              onTap: () => editor.flipLayers(ids, horizontal: false),
            ),
            PanelTile(
              icon: Icons.rotate_90_degrees_cw_rounded,
              label: l.rotate,
              onTap: () => editor.rotateLayers(ids, math.pi / 2),
            ),
          ],
        ),
        PanelLabel(l.align),
        TileRow(
          children: [
            for (final (icon, label, a) in [
              (
                Icons.align_horizontal_left_rounded,
                l.alignLeft,
                LayerAlign.left,
              ),
              (
                Icons.align_horizontal_center_rounded,
                l.alignCenter,
                LayerAlign.centerH,
              ),
              (
                Icons.align_horizontal_right_rounded,
                l.alignRight,
                LayerAlign.right,
              ),
              (Icons.align_vertical_top_rounded, l.alignTop, LayerAlign.top),
              (
                Icons.align_vertical_center_rounded,
                l.alignMiddle,
                LayerAlign.centerV,
              ),
              (
                Icons.align_vertical_bottom_rounded,
                l.alignBottom,
                LayerAlign.bottom,
              ),
            ])
              PanelTile(
                icon: icon,
                label: label,
                onTap: () => editor.alignLayers(ids, a),
              ),
            if (single)
              PanelTile(
                icon: Icons.center_focus_strong_rounded,
                label: l.reset,
                onTap: () => editor.resetTransform(id),
              ),
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
