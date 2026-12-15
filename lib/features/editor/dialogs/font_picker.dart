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

  /// Folder view: the folder that is open (null: all folders).
  String? _openGroup;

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
        final settings = AppScope.of(context).settings;
        final folderView = settings.fontFolderView;
        final groups = catalog.groups;
        final open = groups.where((g) => g.name == _openGroup).firstOrNull;
        if (_openGroup != null && open == null) _openGroup = null;
        final browsing =
            showImport && _query.trim().isEmpty && folderView && open == null;
        // My fonts: each folder's fonts under its own header, or (folder
        // view) only the open folder's fonts.
        final entries = <Object>[];
        if (showImport && _query.trim().isEmpty) {
          if (!folderView) {
            for (final g in groups) {
              entries.add(g);
              entries.addAll(g.fonts.map((f) => f.family));
            }
          } else if (open != null) {
            entries.add(_OpenFolder(open));
            entries.addAll(open.fonts.map((f) => f.family));
          }
        } else {
          entries.addAll(families);
        }
        return PopScope(
          canPop: _openGroup == null || !showImport,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) setState(() => _openGroup = null);
          },
          child: Scaffold(
            backgroundColor: theme.scaffoldBackgroundColor,
            body: CustomScrollView(
              slivers: [
                SliverAppBar(
                  pinned: true,
                  expandedHeight: 210,
                  backgroundColor: scheme.surface,
                  surfaceTintColor: Colors.transparent,
                  leading: IconButton(
                    tooltip: MaterialLocalizations.of(context)
                        .closeButtonTooltip,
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
                              _Tab.recent: (
                                Icons.history_rounded,
                                l.fontsRecent,
                              ),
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
                              fillColor: scheme.onSurface.withValues(
                                alpha: 0.05,
                              ),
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
                    padding: EdgeInsets.fromLTRB(12, 4, 12, browsing ? 4 : 32),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        childCount: entries.length + (showImport ? 1 : 0),
                        (context, i) {
                          if (showImport && i == 0) {
                            return _ImportRow(
                              hint: families.isEmpty ? l.noUserFonts : null,
                              label: l.importFont,
                              folderLabel: catalog.canImportFolder
                                  ? l.importFontFolder
                                  : null,
                              onTap: () => _importFiles(catalog),
                              onFolder: () => _importFolder(catalog),
                              folderView: groups.isEmpty || _query.isNotEmpty
                                  ? null
                                  : folderView,
                              onView: (v) => setState(() {
                                settings.fontFolderView = v;
                                _openGroup = null;
                              }),
                            );
                          }
                          final entry = entries[i - (showImport ? 1 : 0)];
                          if (entry is FontGroup) {
                            return _GroupHeader(
                              group: entry,
                              onRename: () => _rename(catalog, entry),
                              onDelete: () => _deleteGroup(catalog, entry),
                            );
                          }
                          if (entry is _OpenFolder) {
                            return _GroupHeader(
                              group: entry.group,
                              onBack: () => setState(() => _openGroup = null),
                              onRename: () => _rename(catalog, entry.group),
                              onDelete: () =>
                                  _deleteGroup(catalog, entry.group),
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
                if (browsing && groups.isNotEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 32),
                    sliver: SliverGrid(
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 220,
                            mainAxisExtent: 128,
                            mainAxisSpacing: 10,
                            crossAxisSpacing: 10,
                          ),
                      delegate: SliverChildBuilderDelegate(
                        childCount: groups.length,
                        (context, i) => _FolderCard(
                          group: groups[i],
                          selected: groups[i].fonts.any(
                            (f) => f.family == _selected,
                          ),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() => _openGroup = groups[i].name);
                          },
                          onRename: () => _rename(catalog, groups[i]),
                          onDelete: () => _deleteGroup(catalog, groups[i]),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _rename(FontCatalog catalog, FontGroup g) async {
    final l = AppLocalizations.of(context);
    final ctrl = TextEditingController(text: g.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.renameFolder),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(labelText: l.folderName),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(MaterialLocalizations.of(ctx).cancelButtonLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: Text(l.save),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.trim().isEmpty) return;
    catalog.renameGroup(g.name, name);
    if (_openGroup == g.name) setState(() => _openGroup = name.trim());
  }

  Future<void> _deleteGroup(FontCatalog catalog, FontGroup g) async {
    final l = AppLocalizations.of(context);
    if (await showConfirmDialog(
      context,
      title: l.deleteFontFolderTitle(
        g.name.isEmpty ? l.fontsWithoutFolder : g.name,
        g.fonts.length,
      ),
    )) {
      await catalog.removeGroup(g.name);
    }
  }

  /// Selects a newly imported font and, in folder view, opens its folder.
  void _showAdded(FontCatalog catalog, String family) {
    final g = catalog.userFonts.where((f) => f.family == family).firstOrNull;
    setState(() {
      _selected = family;
      if (g != null && _openGroup != null) _openGroup = g.group;
    });
  }

  Future<void> _importFiles(FontCatalog catalog) async {
    final added = await catalog.import();
    if (added.isNotEmpty && mounted) _showAdded(catalog, added.first);
  }

  Future<void> _importFolder(FontCatalog catalog) async {
    final added = await catalog.importFolder();
    if (!mounted) return;
    if (added.isNotEmpty) {
      _showAdded(catalog, added.first);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).noFontsInFolder)),
      );
    }
  }
}

/// A folder's name for display; import dates stay left-to-right.
String _folderLabel(AppLocalizations l, String name) {
  if (name.isEmpty) return l.fontsWithoutFolder;
  return RegExp(r'^\d').hasMatch(name) ? '\u2066$name\u2069' : name;
}

/// The folder open in folder view (its header row).
class _OpenFolder {
  const _OpenFolder(this.group);
  final FontGroup group;
}

/// A folder of imported fonts: its name, when it was imported, how many
/// fonts, and a menu to rename or delete it. With [onBack] it is the open
/// folder of the folder view.
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({
    required this.group,
    required this.onRename,
    required this.onDelete,
    this.onBack,
  });
  final FontGroup group;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final t = group.importedAt;
    final date = t == null
        ? null
        : MaterialLocalizations.of(context).formatMediumDate(t);
    final header = Row(
      children: [
        if (onBack != null)
          IconButton(
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            onPressed: onBack,
            icon: const BackButtonIcon(),
          )
        else
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4, end: 10),
            child: Icon(Icons.folder_rounded, color: scheme.primary),
          ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _folderLabel(l, group.name),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                [l.fontCount(group.fonts.length), ?date].join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        _FolderMenu(onRename: onRename, onDelete: onDelete),
      ],
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(0, onBack == null ? 16 : 6, 0, 4),
      child: onBack == null
          ? header
          : Material(
              color: scheme.primary.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: header,
              ),
            ),
    );
  }
}

class _FolderMenu extends StatelessWidget {
  const _FolderMenu({required this.onRename, required this.onDelete});
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return PopupMenuButton<int>(
      icon: const Icon(Icons.more_vert_rounded),
      onSelected: (v) => v == 0 ? onRename() : onDelete(),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 0,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.drive_file_rename_outline_rounded),
            title: Text(l.renameFolder),
          ),
        ),
        PopupMenuItem(
          value: 1,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.delete_sweep_outlined),
            title: Text(l.deleteFolder),
          ),
        ),
      ],
    );
  }
}

/// A folder in the folder view: its name, a preview in its first fonts
/// and how many fonts it holds. Tap to open it.
class _FolderCard extends StatelessWidget {
  const _FolderCard({
    required this.group,
    required this.selected,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });
  final FontGroup group;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final preview = group.fonts.take(3).toList();
    return Material(
      color: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: selected ? scheme.primary : Colors.transparent,
          width: 1.5,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onRename,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 2, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.folder_rounded, color: scheme.primary, size: 26),
                  const Spacer(),
                  SizedBox(
                    height: 32,
                    child: _FolderMenu(onRename: onRename, onDelete: onDelete),
                  ),
                ],
              ),
              const Spacer(),
              Row(
                children: [
                  for (final f in preview)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: Text(
                        'Aa',
                        style: TextStyle(
                          fontFamily: f.family,
                          fontFamilyFallback: FontCatalog.fallback,
                          fontSize: 20,
                          height: 1.1,
                          color: scheme.onSurface.withValues(alpha: 0.75),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                _folderLabel(l, group.name),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                l.fontCount(group.fonts.length),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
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

/// Import buttons (files, a whole folder) and the folders / list switch.
class _ImportRow extends StatelessWidget {
  const _ImportRow({
    required this.label,
    required this.onTap,
    required this.onFolder,
    required this.onView,
    this.folderLabel,
    this.folderView,
    this.hint,
  });
  final String label;
  final String? folderLabel;
  final String? hint;
  final VoidCallback onTap;
  final VoidCallback onFolder;

  /// Null hides the view switch.
  final bool? folderView;
  final ValueChanged<bool> onView;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget button(IconData icon, String text, String sub, VoidCallback tap) =>
        Expanded(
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
              onTap: tap,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: scheme.primary,
                      child: Icon(icon, color: scheme.onPrimary, size: 20),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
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
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              button(Icons.add_rounded, label, '.ttf / .otf', onTap),
              if (folderLabel != null) ...[
                const SizedBox(width: 8),
                button(
                  Icons.create_new_folder_rounded,
                  folderLabel!,
                  l.importFontFolderHint,
                  onFolder,
                ),
              ],
            ],
          ),
          if (hint != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(
                hint!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          if (folderView != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: SegmentedButton<bool>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                  ),
                  segments: [
                    ButtonSegment(
                      value: true,
                      icon: const Icon(Icons.grid_view_rounded, size: 18),
                      label: Text(l.viewFolders),
                    ),
                    ButtonSegment(
                      value: false,
                      icon: const Icon(Icons.view_list_rounded, size: 18),
                      label: Text(l.viewList),
                    ),
                  ],
                  selected: {folderView!},
                  onSelectionChanged: (v) => onView(v.first),
                ),
              ),
            ),
        ],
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
