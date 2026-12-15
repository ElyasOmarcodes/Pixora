import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../ui/layer_style.dart';
import '../../../document/model/layer.dart';

/// Strip under the top bar of a nested editor: says whose contents are
/// being edited and offers the way back.
class SmartEditBanner extends StatelessWidget {
  const SmartEditBanner({super.key, required this.name, required this.onDone});

  final String name;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final accent = LayerStyle.color(LayerKind.smart);
    return Material(
      color: Color.alphaBlend(accent.withValues(alpha: 0.16), scheme.surface),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 6, 6),
        child: Row(
          children: [
            Icon(LayerStyle.icon(LayerKind.smart), size: 18, color: accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l.editingContentsOf(name),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: onDone,
              icon: const Icon(Icons.check_rounded, size: 18),
              label: Text(l.applyChanges),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
