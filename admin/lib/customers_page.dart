import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'generate_page.dart';
import 'store.dart';

String _date(DateTime? d) => d == null
    ? '—'
    // Isolated left-to-right so Pashto text around it can't reorder it.
    : '\u2066${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}\u2069';

enum _Filter { all, active, expired, unpaid }

/// The customers grid: a spreadsheet-like table, editable row by row.
class CustomersPage extends StatefulWidget {
  const CustomersPage({super.key, required this.store});
  final AdminStore store;

  @override
  State<CustomersPage> createState() => _CustomersPageState();
}

class _CustomersPageState extends State<CustomersPage> {
  String _query = '';
  _Filter _filter = _Filter.all;
  int _sort = 5;
  bool _asc = false;

  AdminStore get _store => widget.store;

  List<Customer> _rows(DateTime now) {
    final q = _query.toLowerCase();
    final list = _store.customers.where((c) {
      if (q.isNotEmpty &&
          !'${c.name} ${c.contact} ${c.device} ${c.model} ${c.notes}'
              .toLowerCase()
              .contains(q)) {
        return false;
      }
      return switch (_filter) {
        _Filter.all => true,
        _Filter.active => c.activeAt(now),
        _Filter.expired => !c.activeAt(now),
        _Filter.unpaid => !c.paid,
      };
    }).toList();
    Comparable key(Customer c) => switch (_sort) {
      0 => c.name,
      1 => c.contact,
      2 => c.device,
      3 => c.plan.index,
      4 => c.price,
      5 => c.issued.millisecondsSinceEpoch,
      6 => c.lifetime ? 1 << 30 : c.days,
      7 => c.expires?.millisecondsSinceEpoch ?? 1 << 60,
      8 => c.usedDays(now),
      9 => c.leftDays(now) ?? 1 << 30,
      _ => c.paid ? 1 : 0,
    };
    list.sort((a, b) {
      final r = key(a).compareTo(key(b));
      return _asc ? r : -r;
    });
    return list;
  }

  void _onSort(int i, bool asc) => setState(() {
    _sort = i;
    _asc = asc;
  });

  Future<void> _edit(Customer c) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _EditSheet(store: _store, customer: c),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        final now = DateTime.now();
        final rows = _rows(now);
        final all = _store.customers;
        final active = all.where((c) => c.activeAt(now)).length;
        final revenue = all.where((c) => c.paid).fold<int>(0, (s, c) => s + c.price);
        final owed = all.where((c) => !c.paid).fold<int>(0, (s, c) => s + c.price);
        DataColumn col(String t, {bool numeric = false}) =>
            DataColumn(label: Text(t), numeric: numeric, onSort: _onSort);
        return CustomScrollView(
          slivers: [
            SliverAppBar.large(
              title: const Text('مشتریان'),
              actions: [
                IconButton(
                  tooltip: 'CSV (اکسل) ته صادرول',
                  icon: const Icon(Icons.table_view_rounded),
                  onPressed: all.isEmpty
                      ? null
                      : () => SharePlus.instance.share(
                          ShareParams(
                            files: [
                              XFile.fromData(
                                Uint8List.fromList(
                                  [0xEF, 0xBB, 0xBF, ...utf8.encode(_store.csv(now))],
                                ),
                                mimeType: 'text/csv',
                                name: 'pixora_customers.csv',
                              ),
                            ],
                            fileNameOverrides: ['pixora_customers.csv'],
                          ),
                        ),
                ),
              ],
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        _Stat(label: 'ټول', value: '${all.length}', icon: Icons.groups_rounded),
                        _Stat(label: 'فعال', value: '$active', icon: Icons.bolt_rounded),
                        _Stat(label: 'عاید', value: '$revenue اف', icon: Icons.payments_rounded),
                        _Stat(label: 'پاتې پیسې', value: '$owed اف', icon: Icons.hourglass_bottom_rounded),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SearchBar(
                      hintText: 'لټون: نوم، شمېره، وسیله…',
                      leading: const Icon(Icons.search_rounded),
                      elevation: const WidgetStatePropertyAll(0),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final f in _Filter.values)
                          FilterChip(
                            label: Text(switch (f) {
                              _Filter.all => 'ټول',
                              _Filter.active => 'فعال',
                              _Filter.expired => 'ختم شوي',
                              _Filter.unpaid => 'نه دي ورکړي',
                            }),
                            selected: _filter == f,
                            onSelected: (_) => setState(() => _filter = f),
                          ),
                      ],
                    ),
                    if (rows.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            Icon(Icons.swipe_rounded, size: 16, color: scheme.outline),
                            const SizedBox(width: 6),
                            Text(
                              'ټول کالمونه لیدو ته جدول کیڼ/ښي ته کش کړئ · د سمون لپاره پر قطار ټک وکړئ',
                              style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (rows.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.inbox_rounded, size: 56, color: scheme.outline),
                      const SizedBox(height: 8),
                      Text(
                        all.isEmpty ? 'تر اوسه هیڅ کوډ نه دی جوړ شوی' : 'هیڅ ونه موندل شو',
                        style: theme.textTheme.bodyLarge,
                      ),
                    ],
                  ),
                ),
              )
            else
              SliverToBoxAdapter(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                  child: DataTable(
                    sortColumnIndex: _sort,
                    sortAscending: _asc,
                    showCheckboxColumn: false,
                    headingRowColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
                    border: TableBorder.all(color: scheme.outlineVariant, width: 0.6),
                    columnSpacing: 18,
                    columns: [
                      col('نوم'),
                      col('اړیکه'),
                      col('وسیله'),
                      col('پلان'),
                      col('بیه (اف)', numeric: true),
                      col('د جوړېدو نېټه'),
                      col('ورځې', numeric: true),
                      col('ختمېږي'),
                      col('تېرې ورځې', numeric: true),
                      col('پاتې ورځې', numeric: true),
                      col('پیسې'),
                    ],
                    rows: [
                      for (final c in rows)
                        DataRow(
                          onSelectChanged: (_) => _edit(c),
                          color: c.activeAt(now)
                              ? null
                              : WidgetStatePropertyAll(scheme.errorContainer.withValues(alpha: 0.35)),
                          cells: [
                            DataCell(_cell(c.name.isEmpty ? '—' : c.name)),
                            DataCell(_cell(c.contact, textDirection: TextDirection.ltr)),
                            DataCell(
                              _cell(
                                c.device,
                                textDirection: TextDirection.ltr,
                                style: const TextStyle(fontFamily: 'monospace'),
                              ),
                            ),
                            DataCell(_cell(planLabel(c.plan))),
                            DataCell(_cell('${c.price}')),
                            DataCell(_cell(_date(c.issued))),
                            DataCell(_cell(c.lifetime ? '∞' : '${c.days}')),
                            DataCell(_cell(c.lifetime ? 'هیڅکله' : _date(c.expires))),
                            DataCell(_cell('${c.usedDays(now)}')),
                            DataCell(
                              _cell(
                                c.lifetime ? '∞' : '${c.leftDays(now)}',
                                style: TextStyle(
                                  color: c.activeAt(now) ? null : scheme.error,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            DataCell(
                              Icon(
                                c.paid ? Icons.check_circle_rounded : Icons.schedule_rounded,
                                color: c.paid ? scheme.primary : scheme.error,
                                size: 20,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// One grid cell: a single line, like a spreadsheet.
Widget _cell(String text, {TextDirection? textDirection, TextStyle? style}) =>
    Text(text, maxLines: 1, softWrap: false, textDirection: textDirection, style: style);

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, required this.icon});
  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Card.filled(
        margin: const EdgeInsets.symmetric(horizontal: 3),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          child: Column(
            children: [
              Icon(icon, size: 20, color: theme.colorScheme.primary),
              const SizedBox(height: 4),
              FittedBox(child: Text(value, style: theme.textTheme.titleMedium)),
              Text(label, style: theme.textTheme.labelSmall),
            ],
          ),
        ),
      ),
    );
  }
}

/// Edits one row: name, contact, model, price, paid and notes. The code
/// itself (device, plan, days) cannot change: make a new one instead.
class _EditSheet extends StatefulWidget {
  const _EditSheet({required this.store, required this.customer});
  final AdminStore store;
  final Customer customer;

  @override
  State<_EditSheet> createState() => _EditSheetState();
}

class _EditSheetState extends State<_EditSheet> {
  late final _name = TextEditingController(text: widget.customer.name);
  late final _contact = TextEditingController(text: widget.customer.contact);
  late final _model = TextEditingController(text: widget.customer.model);
  late final _price = TextEditingController(text: '${widget.customer.price}');
  late final _notes = TextEditingController(text: widget.customer.notes);
  late bool _paid = widget.customer.paid;

  @override
  void dispose() {
    for (final c in [_name, _contact, _model, _price, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final c = widget.customer
      ..name = _name.text.trim()
      ..contact = _contact.text.trim()
      ..model = _model.text.trim()
      ..price = int.tryParse(_price.text.trim()) ?? widget.customer.price
      ..paid = _paid
      ..notes = _notes.text.trim();
    await widget.store.update(c);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded),
        title: const Text('دا مشتري حذف شي؟'),
        content: const Text('یوازې له لیست څخه لرې کیږي؛ هغه کوډ چې ورکړل شوی کار کوي.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('نه')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('حذف')),
        ],
      ),
    );
    if (ok != true) return;
    await widget.store.remove(widget.customer);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.customer;
    final theme = Theme.of(context);
    final now = DateTime.now();
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('د مشتري سمون', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              '${planLabel(c.plan)} · ${_date(c.issued)} → ${c.lifetime ? 'تلپاتې' : _date(c.expires)}'
              ' · ${c.lifetime ? '' : 'پاتې ${c.leftDays(now)} ورځې'}',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'نوم', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _contact,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'اړیکه', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _model,
              decoration: const InputDecoration(labelText: 'موبایل', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _price,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'بیه',
                suffixText: 'اف',
                border: OutlineInputBorder(),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('پیسې ترلاسه شوې'),
              value: _paid,
              onChanged: (v) => setState(() => _paid = v),
            ),
            TextField(
              controller: _notes,
              decoration: const InputDecoration(labelText: 'یادښت', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.key_rounded),
              title: const Text('کوډ کاپي کړه'),
              subtitle: Text(
                c.device,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontFamily: 'monospace'),
              ),
              onTap: () {
                Clipboard.setData(ClipboardData(text: c.code));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('کاپي شو')));
              },
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton.icon(
                  onPressed: _delete,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('حذف'),
                ),
                const Spacer(),
                FilledButton(onPressed: _save, child: const Text('ثبت')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
