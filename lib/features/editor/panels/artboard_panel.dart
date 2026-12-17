import 'package:flutter/material.dart';

import '../../../document/model/artboard_ops.dart';
import '../../../document/model/layer.dart';
import '../../../editor/editor_controller.dart';
import '../../../l10n/app_localizations.dart';
import '../../../ui/widgets/color_picker.dart';
import '../../../ui/widgets/pix_slider.dart';
import 'panel_common.dart';

/// The selected artboard: size (its layers stay put), presets, background,
/// and adding / copying / releasing artboards.
class ArtboardPanel extends StatelessWidget {
  const ArtboardPanel({super.key, required this.editor, required this.board});
  final EditorController editor;
  final GroupLayer board;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final a = board.artboard!;
    final r = a.rect;
    void setRect(Rect next, {bool live = false}) => editor.updateArtboard(
      board.id,
      (x) => x.copyWith(rect: next),
      live: live,
    );
    void commit([_]) => editor.commit('artboard');
    String px(double v) => '${v.round()} px';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TileRow(
          children: [
            PanelTile(
              icon: Icons.add_box_rounded,
              label: l.addArtboard,
              onTap: () => editor.addArtboard(besideId: board.id),
            ),
            PanelTile(
              icon: Icons.copy_all_rounded,
              label: l.duplicate,
              onTap: () => editor.duplicateArtboard(board.id),
            ),
            PanelTile(
              icon: Icons.layers_clear_rounded,
              label: l.releaseArtboard,
              onTap: () => editor.toggleArtboard(board.id),
            ),
            PanelTile(
              icon: Icons.delete_outline_rounded,
              label: l.delete,
              onTap: () => editor.deleteLayers([board.id]),
            ),
          ],
        ),
        PixSlider(
          label: l.width,
          value: r.width.clamp(1, 10000).toDouble(),
          min: 16,
          max: 8000,
          format: px,
          onChanged: (v) => setRect(
            Rect.fromLTWH(r.left, r.top, v.roundToDouble(), r.height),
            live: true,
          ),
          onChangeEnd: commit,
        ),
        PixSlider(
          label: l.height,
          value: r.height.clamp(1, 10000).toDouble(),
          min: 16,
          max: 8000,
          format: px,
          onChanged: (v) => setRect(
            Rect.fromLTWH(r.left, r.top, r.width, v.roundToDouble()),
            live: true,
          ),
          onChangeEnd: commit,
        ),
        PanelLabel(l.artboardPresets),
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            children: [
              for (final (name, w, h) in artboardPresets)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: ChoiceChip(
                    label: Text(name),
                    selected: r.width == w && r.height == h,
                    onSelected: (_) =>
                        setRect(Rect.fromLTWH(r.left, r.top, w, h)),
                  ),
                ),
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: ActionChip(
                  avatar: const Icon(Icons.swap_horiz_rounded, size: 18),
                  label: Text('${r.height.round()}×${r.width.round()}'),
                  onPressed: () =>
                      setRect(Rect.fromLTWH(r.left, r.top, r.height, r.width)),
                ),
              ),
            ],
          ),
        ),
        PanelLabel(l.background),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: ColorStrip(
            value: a.color,
            allowTransparent: true,
            onChanged: (c, {required live}) => editor.updateArtboard(
              board.id,
              (x) => c == null
                  ? x.copyWith(clearColor: true)
                  : x.copyWith(color: c),
              live: live,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Text(
            l.artboardHint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        if (Artboards.of(editor.document).length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Text(
              '${l.artboards}: ${Artboards.of(editor.document).length}',
              style: theme.textTheme.labelMedium,
            ),
          ),
      ],
    );
  }
}
