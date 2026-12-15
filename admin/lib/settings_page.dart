import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pixora_license/pixora_license.dart';

import 'generate_page.dart';
import 'store.dart';

/// The signing key and the default prices.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.store});
  final AdminStore store;

  Future<void> _importKey(BuildContext context) async {
    final ctl = TextEditingController();
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    if (clip?.text?.contains('PRIVATE') ?? false) ctl.text = clip!.text!;
    if (!context.mounted) return;
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.key_rounded),
        title: const Text('د لاسلیک کیلي'),
        content: TextField(
          controller: ctl,
          minLines: 2,
          maxLines: 4,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(
            hintText: 'PRIVATE …',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('لغوه')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('واردول')),
        ],
      ),
    );
    ctl.dispose();
    if (text == null || text.trim().isEmpty) return;
    final err = await store.importKey(text);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(switch (err) {
          null => 'کیلي ثبت شوه ✓',
          'mismatch' => 'دا کیلي د پیکسورا له کیلي سره سمون نه خوري',
          _ => 'کیلي سمه نه ده',
        }),
      ),
    );
  }

  Future<void> _price(BuildContext context, LicensePlan p) async {
    final ctl = TextEditingController(text: '${store.priceOf(p)}');
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('د ${planLabel(p)} بیه'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(suffixText: 'اف', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('لغوه')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, int.tryParse(ctl.text.trim())),
            child: const Text('ثبت'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (v != null && v >= 0) await store.setPrice(p, v);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => CustomScrollView(
        slivers: [
          const SliverAppBar.large(title: Text('تنظیمات')),
          SliverList.list(
            children: [
              ListTile(
                leading: Icon(
                  store.hasKey ? Icons.verified_user_rounded : Icons.key_off_rounded,
                  color: store.hasKey ? scheme.primary : scheme.error,
                ),
                title: const Text('د لاسلیک کیلي'),
                subtitle: Text(
                  store.hasKey
                      ? 'وارده شوې — کوډونه جوړېدای شي'
                      : 'نشته — د PRIVATE کرښه دلته پیسټ کړئ',
                ),
                trailing: store.hasKey
                    ? IconButton(
                        tooltip: 'لرې کول',
                        icon: const Icon(Icons.delete_outline_rounded),
                        onPressed: store.removeKey,
                      )
                    : null,
                onTap: () => _importKey(context),
              ),
              const Divider(),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text('بیې (افغانۍ)'),
              ),
              for (final p in [LicensePlan.monthly, LicensePlan.yearly, LicensePlan.lifetime])
                ListTile(
                  leading: const Icon(Icons.sell_outlined),
                  title: Text(planLabel(p)),
                  trailing: Text('${store.priceOf(p)} اف'),
                  onTap: () => _price(context, p),
                ),
              const Divider(),
              const ListTile(
                leading: Icon(Icons.shield_outlined),
                title: Text('خوندیتوب'),
                subtitle: Text(
                  'کیلي او د مشتریانو لیست یوازې په همدې موبایل کې ساتل کیږي. '
                  'کیلي له هیچا سره مه شریکوئ او په خوندي ځای کې یې بیک اپ وساتئ.',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
