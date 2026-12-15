import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/app_scope.dart';
import '../../../app/theme/app_theme.dart';
import '../../../core/fonts/font_catalog.dart';
import '../../../document/render/text_layout.dart';
import '../../../l10n/app_localizations.dart';
import '../../../ui/widgets/confirm_dialog.dart';
import '../../../document/model/text_span_style.dart';
import '../widgets/rich_text_field.dart';

/// What the font picker returns: the family and, when the user chose
/// "part of text", the range to apply it to.
class FontPick {
  const FontPick(this.family, [this.range]);
  final String family;
  final TextRange? range;
}

/// Opens the full-page font picker. With [partSpans] set (a text layer),
/// the user can also pick a part of [sample] to apply the font to.
Future<FontPick?> showFontPicker(
  BuildContext context, {
  required String current,
  String sample = '',
  List<TextSpanStyle>? partSpans,
}) => Navigator.of(context).push<FontPick>(
  PageRouteBuilder(
    fullscreenDialog: true,
    transitionDuration: PixTokens.medium,
    reverseTransitionDuration: PixTokens.fast,
    pageBuilder: (_, _, _) =>
        _FontPickerPage(current: current, sample: sample, partSpans: partSpans),
    transitionsBuilder: (_, a, _, child) => FadeTransition(
      opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, 0.06),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: a, curve: PixTokens.emphasized)),
        child: child,
      ),
    ),
  ),
);

enum _Tab { pixora, mine, recent, favorites }

class _FontPickerPage extends StatefulWidget {
  const _FontPickerPage({
    required this.current,
    required this.sample,
    this.partSpans,
  });
  final String current;
  final String sample;
  final List<TextSpanStyle>? partSpans;

  @override
  State<_FontPickerPage> createState() => _FontPickerPageState();
}

class _FontPickerPageState extends State<_FontPickerPage> {
  late String _selected = widget.current;
  _Tab _tab = _Tab.pixora;
  FontScript? _script;
  String _query = '';
  TextRange? _range;

  String get _sample {
    final t = widget.sample.trim().replaceAll('\n', ' ');
    if (t.isEmpty) return 'پیکسورا Pixora';
    return t.length > 40 ? '${t.substring(0, 40)}…' : t;
  }

  List<String> _families(FontCatalog c) {
    final list = switch (_tab) {
      _Tab.pixora => [
        for (final f in FontCatalog.bundled)
          if (_script == null || f.script == _script) f.family,
      ],
      _Tab.mine => [for (final f in c.userFonts) f.family],
      _Tab.recent => c.recent.where(c.isAvailable).toList(),
      _Tab.favorites => c.favorites.where(c.isAvailable).toList(),
    };
    final q = _query.trim().toLowerCase();
    return q.isEmpty
        ? list
        : list.where((f) => f.toLowerCase().contains(q)).toList();
  }

  void _apply(FontCatalog catalog, String family) {
    catalog.markUsed(family);
    Navigator.pop(context, FontPick(family, _range));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final catalog = AppScope.of(context).fonts;

    return ListenableBuilder(
      listenable: catalog,
      builder: (context, _) {
        final families = _families(catalog);
        final showImport = _tab == _Tab.mine;
        // My fonts: each folder's fonts under its own header.
        final entries = <Object>[];
        if (showImport && _query.trim().isEmpty) {
          for (final g in catalog.groups) {
            entries.add(g);
            entries.addAll(g.fonts.map((f) => f.family));
          }
        } else {
          entries.addAll(families);
        }
        return Scaffold(
          backgroundColor: theme.scaffoldBackgroundColor,
          body: CustomScrollView(
            slivers: [
              SliverAppBar(
                pinned: true,
                expandedHeight: 210,
                backgroundColor: scheme.surface,
                surfaceTintColor: Colors.transparent,
                leading: IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
                title: Text(
                  l.font,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                actions: [
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 12),
                    child: FilledButton.icon(
                      onPressed: () => _apply(catalog, _selected),
                      icon: const Icon(Icons.check_rounded, size: 18),
                      label: Text(l.apply),
                    ),
                  ),
                ],
                flexibleSpace: FlexibleSpaceBar(
                  collapseMode: CollapseMode.pin,
                  background: _Preview(sample: _sample, family: _selected),
                ),
              ),
              if (widget.partSpans != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: TextPartSelector(
                      text: widget.sample,
                      spans: widget.partSpans!,
                      fontFamily: _selected,
                      onChanged: (r) => setState(() => _range = r),
                    ),
                  ),
                ),
              SliverPersistentHeader(
                pinned: true,
                delegate: _TabsHeader(
                  height: 124,
                  child: Container(
                    color: theme.scaffoldBackgroundColor,
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                    child: Column(
                      children: [
                        _TabBar(
                          selected: _tab,
                          labels: {
                            _Tab.pixora: (
                              Icons.auto_awesome_rounded,
                              l.fontsApp,
                            ),
                            _Tab.mine: (
                              Icons.folder_special_rounded,
                              l.fontsMine,
                            ),
                            _Tab.recent: (Icons.history_rounded, l.fontsRecent),
                            _Tab.favorites: (
                              Icons.favorite_rounded,
                              l.fontsFavorites,
                            ),
                          },
                          onChanged: (t) => setState(() => _tab = t),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          onChanged: (v) => setState(() => _query = v),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: l.searchFonts,
                            prefixIcon: const Icon(Icons.search_rounded),
                            filled: true,
                            fillColor: scheme.onSurface.withValues(alpha: 0.05),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(18),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_tab == _Tab.pixora)
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 48,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        for (final (s, label) in [
                          (null, l.filterAll),
                          (FontScript.arabic, l.fontsArabicScript),
                          (FontScript.latin, l.fontsLatin),
                        ])
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 6,
                            ),
                            child: ChoiceChip(
                              label: Text(label),
                              selected: _script == s,
                              onSelected: (_) => setState(() => _script = s),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              if (families.isEmpty && !showImport)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _Empty(
                    icon: switch (_tab) {
                      _Tab.recent => Icons.history_rounded,
                      _Tab.favorites => Icons.favorite_border_rounded,
                      _ => Icons.search_off_rounded,
                    },
                    text: l.nothingHereYet,
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 32),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      childCount: entries.length + (showImport ? 1 : 0),
                      (context, i) {
                        if (showImport && i == 0) {
                          return _ImportRow(
                            hint: families.isEmpty ? l.noUserFonts : null,
                            label: l.importFont,
                            onTap: () async {
                              final added = await catalog.import();
                              if (added.isNotEmpty && mounted) {
                                setState(() => _selected = added.first);
                              }
                            },
                          );
                        }
                        final entry = entries[i - (showImport ? 1 : 0)];
                        if (entry is FontGroup) {
                          return _GroupHeader(
                            group: entry,
                            onDelete: () async {
                              if (await showConfirmDialog(
                                context,
                                title: l.deleteFontFolderTitle(
                                  entry.name.isEmpty
                                      ? l.fontsWithoutFolder
                                      : entry.name,
                                  entry.fonts.length,
                                ),
                              )) {
                                await catalog.removeGroup(entry.name);
                              }
                            },
                          );
                        }
                        final f = entry as String;
                        final user = catalog.userFonts
                            .where((u) => u.family == f)
                            .firstOrNull;
                        return _FontRow(
                          family: f,
                          sample: _sample,
                          selected: f == _selected,
                          favorite: catalog.isFavorite(f),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() => _selected = f);
                          },
                          onDoubleTap: () => _apply(catalog, f),
                          onFavorite: () => catalog.toggleFavorite(f),
                          onDelete: user == null
                              ? null
                              : () async {
                                  if (await showConfirmDialog(
                                    context,
                                    title: l.deleteFontTitle(f),
                                  )) {
                                    await catalog.remove(user);
                                  }
                                },
                        );
                      },
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// A folder of imported fonts: its name, when it was imported, how many
/// fonts, and a button to delete them all.
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.group, required this.onDelete});
  final FontGroup group;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final t = group.importedAt;
    final date = t == null
        ? null
        : MaterialLocalizations.of(context).formatMediumDate(t);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 0, 4),
      child: Row(
        children: [
          Icon(Icons.folder_rounded, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  group.name.isEmpty ? l.fontsWithoutFolder : group.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  [?date, l.fontCount(group.fonts.length)].join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: l.deleteFolder,
            onPressed: onDelete,
            icon: const Icon(Icons.delete_sweep_outlined),
          ),
        ],
      ),
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview({required this.sample, required this.family});
  final String sample;
  final String family;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [
            scheme.primary.withValues(alpha: 0.20),
            scheme.tertiary.withValues(alpha: 0.14),
            scheme.surface,
          ],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(24, 96, 24, 18),
      alignment: Alignment.center,
      child: AnimatedSwitcher(
        duration: PixTokens.fast,
        child: Column(
          key: ValueKey(family),
          mainAxisSize: MainAxisSize.min,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                sample,
                maxLines: 1,
                textDirection: detectTextDirection(sample),
                style: TextStyle(
                  fontFamily: family == 'System' ? null : family,
                  fontFamilyFallback: FontCatalog.fallback,
                  fontSize: 40,
                  height: 1.3,
                  color: scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                family,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TabBar extends StatelessWidget {
  const _TabBar({
    required this.selected,
    required this.labels,
    required this.onChanged,
  });
  final _Tab selected;
  final Map<_Tab, (IconData, String)> labels;
  final ValueChanged<_Tab> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      height: 46,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          for (final e in labels.entries)
            Expanded(
              child: GestureDetector(
                onTap: () => onChanged(e.key),
                child: AnimatedContainer(
                  duration: PixTokens.fast,
                  curve: PixTokens.curve,
                  decoration: BoxDecoration(
                    color: e.key == selected
                        ? scheme.surface
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: e.key == selected
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.08),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        e.value.$1,
                        size: 16,
                        color: e.key == selected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          e.value.$2,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: e.key == selected
                                ? FontWeight.w800
                                : FontWeight.w500,
                            color: e.key == selected
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TabsHeader extends SliverPersistentHeaderDelegate {
  _TabsHeader({required this.child, required this.height});
  final Widget child;
  final double height;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlaps) =>
      child;

  @override
  bool shouldRebuild(_TabsHeader old) => true;
}

class _FontRow extends StatelessWidget {
  const _FontRow({
    required this.family,
    required this.sample,
    required this.selected,
    required this.favorite,
    required this.onTap,
    required this.onDoubleTap,
    required this.onFavorite,
    this.onDelete,
  });

  final String family;
  final String sample;
  final bool selected;
  final bool favorite;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onFavorite;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.10)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: selected ? scheme.primary : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          onDoubleTap: onDoubleTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 2, 6),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: PixTokens.fast,
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? scheme.primary : Colors.transparent,
                    border: Border.all(
                      color: selected ? scheme.primary : scheme.outlineVariant,
                      width: 2,
                    ),
                  ),
                  child: selected
                      ? Icon(
                          Icons.check_rounded,
                          size: 14,
                          color: scheme.onPrimary,
                        )
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        sample,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: detectTextDirection(sample),
                        style: TextStyle(
                          fontFamily: family == 'System' ? null : family,
                          fontFamilyFallback: FontCatalog.fallback,
                          fontSize: 22,
                          height: 1.3,
                          color: scheme.onSurface,
                        ),
                      ),
                      Text(
                        family,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: selected
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                          fontWeight: selected ? FontWeight.w800 : null,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onDelete != null)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: onDelete,
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: onFavorite,
                  icon: Icon(
                    favorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    color: favorite
                        ? const Color(0xFFFF5A7A)
                        : scheme.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ImportRow extends StatelessWidget {
  const _ImportRow({required this.label, required this.onTap, this.hint});
  final String label;
  final String? hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: scheme.primary.withValues(alpha: 0.06),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: scheme.primary.withValues(alpha: 0.5),
            width: 1.5,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: scheme.primary,
                  child: Icon(Icons.add_rounded, color: scheme.onPrimary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$label  ·  .ttf / .otf',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (hint != null)
                        Text(
                          hint!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.08),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 40, color: scheme.primary),
          ),
          const SizedBox(height: 14),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
