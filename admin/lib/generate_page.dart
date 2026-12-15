import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pixora_license/pixora_license.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'store.dart';

String planLabel(LicensePlan p) => switch (p) {
  LicensePlan.monthly => 'میاشتنی',
  LicensePlan.yearly => 'کلنی',
  LicensePlan.lifetime => 'تلپاتې',
  LicensePlan.custom => 'ځانګړی',
};

/// Makes a gift code: paste the customer's request (the device code and
/// model are read from it), choose the plan, and send the code back.
class GeneratePage extends StatefulWidget {
  const GeneratePage({
    super.key,
    required this.store,
    required this.onOpenSettings,
  });
  final AdminStore store;
  final VoidCallback onOpenSettings;

  @override
  State<GeneratePage> createState() => _GeneratePageState();
}

class _GeneratePageState extends State<GeneratePage> {
  final _request = TextEditingController();
  final _device = TextEditingController();
  final _model = TextEditingController();
  final _name = TextEditingController();
  final _contact = TextEditingController();
  final _days = TextEditingController(text: '30');
  final _price = TextEditingController();
  final _notes = TextEditingController();
  LicensePlan _plan = LicensePlan.yearly;
  bool _paid = true;
  bool _busy = false;
  Customer? _made;

  AdminStore get _store => widget.store;

  @override
  void initState() {
    super.initState();
    _price.text = '${_store.priceOf(_plan)}';
    _days.text = '${_plan.defaultDays}';
  }

  @override
  void dispose() {
    for (final c in [_request, _device, _model, _name, _contact, _days, _price, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  void _setPlan(LicensePlan p) {
    setState(() {
      _plan = p;
      _price.text = '${_store.priceOf(p)}';
      if (p != LicensePlan.custom) _days.text = '${p.defaultDays}';
    });
  }

  /// Reads the device code, model and plan out of a pasted request.
  void _parse(String text) {
    final dev = DeviceCode.find(text);
    if (dev != null) _device.text = DeviceCode.format(dev);
    final model = RegExp(r'Model:\s*(.+)').firstMatch(text)?.group(1);
    if (model != null) _model.text = model.trim();
    final plan = RegExp(r'Plan:\s*(\S+)').firstMatch(text)?.group(1)?.toLowerCase();
    if (plan != null) {
      final p = switch (plan) {
        'monthly' || 'میاشتنی' || 'ماهانه' => LicensePlan.monthly,
        'yearly' || 'کلنی' || 'سالانه' => LicensePlan.yearly,
        'lifetime' || 'تلپاتې' || 'مادام‌العمر' => LicensePlan.lifetime,
        _ => null,
      };
      if (p != null) _setPlan(p);
    }
    setState(() {});
  }

  Future<void> _generate() async {
    final messenger = ScaffoldMessenger.of(context);
    if (DeviceCode.normalize(_device.text) == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('د وسیلې کوډ سم نه دی (۱۲ توري: XXXX-XXXX-XXXX)')),
      );
      return;
    }
    final days = int.tryParse(_days.text.trim()) ?? 0;
    if (_plan != LicensePlan.lifetime && (days <= 0 || days > 65000)) {
      messenger.showSnackBar(const SnackBar(content: Text('د ورځو شمېر سم ولیکئ')));
      return;
    }
    setState(() => _busy = true);
    try {
      final c = await _store.issue(
        name: _name.text.trim(),
        contact: _contact.text.trim(),
        device: _device.text,
        model: _model.text.trim(),
        plan: _plan,
        days: days,
        price: int.tryParse(_price.text.trim()) ?? 0,
        paid: _paid,
        notes: _notes.text.trim(),
      );
      setState(() => _made = c);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _message(Customer c) =>
      'ستاسو د پیکسورا پریمیم کوډ (${planLabel(c.plan)}):\n\n${c.code}\n\n'
      'پیکسورا خلاص کړئ ← پریمیم ← «زه د ډالۍ کوډ لرم» او کوډ پکې پیسټ کړئ.';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) => CustomScrollView(
        slivers: [
          const SliverAppBar.large(title: Text('د ډالۍ کوډ جوړول')),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            sliver: SliverList.list(
              children: [
                if (!_store.hasKey)
                  Card.filled(
                    color: scheme.errorContainer,
                    child: ListTile(
                      leading: const Icon(Icons.key_off_rounded),
                      title: const Text('لومړی د لاسلیک کیلي (Signing key) واردکړئ'),
                      subtitle: const Text('له دې پرته کوډونه نه جوړیږي.'),
                      trailing: FilledButton(
                        onPressed: widget.onOpenSettings,
                        child: const Text('تنظیمات'),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                TextField(
                  controller: _request,
                  minLines: 3,
                  maxLines: 6,
                  onChanged: _parse,
                  decoration: InputDecoration(
                    labelText: 'د مشتري غوښتنه (پیغام دلته پیسټ کړئ)',
                    helperText: 'د وسیلې کوډ، موبایل او پلان په خپله لوستل کیږي',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: 'پیسټ',
                      icon: const Icon(Icons.content_paste_rounded),
                      onPressed: () async {
                        final d = await Clipboard.getData(Clipboard.kTextPlain);
                        if (d?.text == null) return;
                        _request.text = d!.text!;
                        _parse(d.text!);
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _device,
                  textDirection: TextDirection.ltr,
                  onChanged: (_) => setState(() {}),
                  style: const TextStyle(fontFamily: 'monospace', letterSpacing: 1.5),
                  decoration: InputDecoration(
                    labelText: 'د وسیلې کوډ',
                    hintText: 'XXXX-XXXX-XXXX',
                    border: const OutlineInputBorder(),
                    prefixIcon: const Icon(Icons.smartphone_rounded),
                    suffixIcon: DeviceCode.normalize(_device.text) != null
                        ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                        : null,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _name,
                        decoration: const InputDecoration(
                          labelText: 'د مشتري نوم',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.person_rounded),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _contact,
                        textDirection: TextDirection.ltr,
                        decoration: const InputDecoration(
                          labelText: 'شمېره / ټلګرام',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.call_rounded),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _model,
                  decoration: const InputDecoration(
                    labelText: 'موبایل (ماډل)',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.phone_android_rounded),
                  ),
                ),
                const SizedBox(height: 16),
                Text('پلان', style: theme.textTheme.titleSmall),
                const SizedBox(height: 6),
                SegmentedButton<LicensePlan>(
                  segments: [
                    for (final p in LicensePlan.values)
                      ButtonSegment(value: p, label: Text(planLabel(p))),
                  ],
                  selected: {_plan},
                  onSelectionChanged: (s) => _setPlan(s.first),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    if (_plan != LicensePlan.lifetime) ...[
                      Expanded(
                        child: TextField(
                          controller: _days,
                          enabled: _plan == LicensePlan.custom,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'ورځې',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: TextField(
                        controller: _price,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'بیه',
                          prefixText: '\$',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('پیسې ترلاسه شوې'),
                  value: _paid,
                  onChanged: (v) => setState(() => _paid = v),
                ),
                TextField(
                  controller: _notes,
                  decoration: const InputDecoration(
                    labelText: 'یادښت',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54)),
                  onPressed: !_store.hasKey || _busy ? null : _generate,
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_awesome_rounded),
                  label: const Text('کوډ جوړ کړه'),
                ),
                if (_made case final c?) ...[
                  const SizedBox(height: 20),
                  Card.filled(
                    color: scheme.primaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.verified_rounded, color: scheme.primary),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'کوډ جوړ شو — ${c.name.isEmpty ? c.device : c.name}',
                                  style: theme.textTheme.titleMedium,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          SelectableText(
                            c.code,
                            textDirection: TextDirection.ltr,
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: () {
                                  Clipboard.setData(ClipboardData(text: c.code));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('کاپي شو')),
                                  );
                                },
                                icon: const Icon(Icons.copy_rounded),
                                label: const Text('کاپي'),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: () => SharePlus.instance.share(
                                  ShareParams(text: _message(c)),
                                ),
                                icon: const Icon(Icons.share_rounded),
                                label: const Text('شریکول'),
                              ),
                              if (RegExp(r'\d{6,}').hasMatch(c.contact))
                                FilledButton.tonalIcon(
                                  onPressed: () => launchUrl(
                                    Uri.parse(
                                      'https://wa.me/${c.contact.replaceAll(RegExp(r'\D'), '')}'
                                      '?text=${Uri.encodeComponent(_message(c))}',
                                    ),
                                    mode: LaunchMode.externalApplication,
                                  ),
                                  icon: const Icon(Icons.chat_rounded),
                                  label: const Text('واټساپ'),
                                ),
                              FilledButton.tonalIcon(
                                onPressed: () => launchUrl(
                                  Uri.parse(
                                    'https://t.me/share/url?url=${Uri.encodeComponent(c.code)}'
                                    '&text=${Uri.encodeComponent(_message(c))}',
                                  ),
                                  mode: LaunchMode.externalApplication,
                                ),
                                icon: const Icon(Icons.send_rounded),
                                label: const Text('ټلګرام'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
