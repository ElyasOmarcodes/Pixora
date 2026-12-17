import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pixora_license/pixora_license.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/app_scope.dart';
import '../../core/premium/premium.dart';
import '../../l10n/app_localizations.dart';

/// Opens Pixora Premium: what it unlocks, the plans, how to get a code
/// and — once active — the plan's status.
Future<void> openPremium(BuildContext context) =>
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const PremiumPage()));

/// Whether [feature] may be used; otherwise explains Premium (a sheet
/// with the plans and the code entry) and returns false.
Future<bool> requirePremium(
  BuildContext context,
  PremiumFeature feature,
) async {
  final premium = AppScope.of(context).premium;
  if (premium.allows(feature)) return true;
  unawaited(HapticFeedback.selectionClick());
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (_) => _PaywallSheet(feature: feature),
  );
  return premium.allows(feature);
}

String premiumFeatureName(AppLocalizations l, PremiumFeature f) => switch (f) {
  PremiumFeature.extrude3d => l.premiumF3d,
  PremiumFeature.glitch => l.premiumFGlitch,
  PremiumFeature.dispersion => l.premiumFDispersion,
  PremiumFeature.selectSubject => l.premiumFSubject,
  PremiumFeature.refineEdge => l.premiumFRefine,
  PremiumFeature.printMode => l.premiumFPrint,
  PremiumFeature.highResExport => l.premiumFHighRes,
  PremiumFeature.contourEditor => l.premiumFContour,
  PremiumFeature.proBlur => l.premiumFProBlur,
  PremiumFeature.distort => l.premiumFDistort,
  PremiumFeature.proColor => l.premiumFProColor,
  PremiumFeature.smartObject => l.premiumFSmart,
};

String premiumGroupName(AppLocalizations l, PremiumGroup g) => switch (g) {
  PremiumGroup.ai => l.premiumGroupAi,
  PremiumGroup.effects => l.premiumGroupEffects,
  PremiumGroup.blur => l.premiumGroupBlur,
  PremiumGroup.color => l.premiumGroupColor,
  PremiumGroup.layers => l.premiumGroupLayers,
  PremiumGroup.output => l.premiumGroupOutput,
};

IconData premiumGroupIcon(PremiumGroup g) => switch (g) {
  PremiumGroup.ai => Icons.auto_awesome_rounded,
  PremiumGroup.effects => Icons.blur_on_rounded,
  PremiumGroup.blur => Icons.lens_blur_rounded,
  PremiumGroup.color => Icons.tune_rounded,
  PremiumGroup.layers => Icons.filter_none_rounded,
  PremiumGroup.output => Icons.print_rounded,
};

IconData premiumFeatureIcon(PremiumFeature f) => switch (f) {
  PremiumFeature.extrude3d => Icons.view_in_ar_rounded,
  PremiumFeature.glitch => Icons.broken_image_outlined,
  PremiumFeature.dispersion => Icons.grain_rounded,
  PremiumFeature.selectSubject => Icons.person_search_rounded,
  PremiumFeature.refineEdge => Icons.auto_fix_high_rounded,
  PremiumFeature.printMode => Icons.print_rounded,
  PremiumFeature.highResExport => Icons.hd_rounded,
  PremiumFeature.contourEditor => Icons.show_chart_rounded,
  PremiumFeature.smartObject => Icons.filter_none_rounded,
  PremiumFeature.proBlur => Icons.motion_photos_on_rounded,
  PremiumFeature.distort => Icons.waves_rounded,
  PremiumFeature.proColor => Icons.ssid_chart_rounded,
};

String planName(AppLocalizations l, LicensePlan p) => switch (p) {
  LicensePlan.monthly => l.planMonthly,
  LicensePlan.yearly => l.planYearly,
  LicensePlan.lifetime => l.planLifetime,
  LicensePlan.custom => l.planCustom,
};

class PremiumPage extends StatefulWidget {
  const PremiumPage({super.key});

  @override
  State<PremiumPage> createState() => _PremiumPageState();
}

class _PremiumPageState extends State<PremiumPage> {
  PremiumPlan _plan = Premium.plans[1];

  Future<void> _send(BuildContext context, {required bool telegram}) async {
    final l = AppLocalizations.of(context);
    final premium = AppScope.of(context).premium;
    final text = premium.requestMessage(
      _plan,
      planName: planName(l, _plan.plan),
    );
    await Clipboard.setData(ClipboardData(text: text));
    final uri = telegram
        ? Uri.parse('https://t.me/${Premium.telegram}')
        : Uri.parse(
            'https://wa.me/${Premium.whatsapp}?text=${Uri.encodeComponent(text)}',
          );
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? l.requestCopied : l.openAppFailed)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final premium = AppScope.of(context).premium;
    return ListenableBuilder(
      listenable: premium,
      builder: (context, _) => Scaffold(
        body: CustomScrollView(
          slivers: [
            SliverAppBar.large(title: Text(l.premiumTitle)),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
              sliver: SliverList.list(
                children: [
                  _Hero(premium: premium),
                  const SizedBox(height: 16),
                  if (premium.isPremium)
                    _Status(premium: premium)
                  else
                    const _RedeemCard(),
                  const SizedBox(height: 24),
                  _Heading(l.premiumIncluded),
                  for (final g in PremiumGroup.values)
                    _FeatureGroup(group: g, unlocked: premium.isPremium),
                  _FreeCard(),
                  if (!premium.isPremium) ...[
                    const SizedBox(height: 24),
                    _Heading(l.getCodeTitle),
                    if (Premium.playBuild) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(l.getCodePlay),
                      ),
                      const SizedBox(height: 12),
                      _DeviceCard(code: premium.deviceCode),
                    ] else ...[
                      for (final p in Premium.plans)
                        _PlanCard(
                          plan: p,
                          selected: p == _plan,
                          onTap: () => setState(() => _plan = p),
                        ),
                      const SizedBox(height: 8),
                      _Step(1, l.premiumStep1),
                      _Step(2, l.premiumStep2),
                      _Step(3, l.premiumStep3),
                      _Step(4, l.premiumStep4),
                      const SizedBox(height: 12),
                      _DeviceCard(code: premium.deviceCode),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(52),
                              ),
                              onPressed: () => _send(context, telegram: true),
                              icon: const Icon(Icons.send_rounded),
                              label: Text(l.sendTelegram),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(52),
                              ),
                              onPressed: () => _send(context, telegram: false),
                              icon: const Icon(Icons.chat_rounded),
                              label: Text(l.sendWhatsApp),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 14),
                    Text(
                      l.premiumNote,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The gift-code field right on the page: paste, redeem — the way
/// stores redeem codes.
class _RedeemCard extends StatefulWidget {
  const _RedeemCard();

  @override
  State<_RedeemCard> createState() => _RedeemCardState();
}

class _RedeemCardState extends State<_RedeemCard> {
  final _text = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _redeem() async {
    if (_text.text.trim().isEmpty) {
      final d = await Clipboard.getData(Clipboard.kTextPlain);
      if (d?.text != null) _text.text = d!.text!.trim();
      if (_text.text.trim().isEmpty) return;
    }
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await redeemGiftCode(context, _text.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = r;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card.outlined(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: scheme.primary.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: scheme.primaryContainer,
                  foregroundColor: scheme.onPrimaryContainer,
                  child: const Icon(Icons.redeem_rounded),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    l.redeemTitle,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              l.redeemHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _text,
              minLines: 1,
              maxLines: 3,
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.left,
              style: const TextStyle(fontFamily: 'monospace'),
              onSubmitted: (_) => _redeem(),
              decoration: InputDecoration(
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
                hintText: 'PXR1-…',
                hintTextDirection: TextDirection.ltr,
                errorText: _error,
                errorMaxLines: 3,
                suffixIcon: IconButton(
                  tooltip: l.paste,
                  icon: const Icon(Icons.content_paste_rounded),
                  onPressed: () async {
                    final d = await Clipboard.getData(Clipboard.kTextPlain);
                    if (d?.text != null) {
                      setState(() => _text.text = d!.text!.trim());
                    }
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
              ),
              onPressed: _busy ? null : _redeem,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.lock_open_rounded),
              label: Text(l.activate),
            ),
          ],
        ),
      ),
    );
  }
}

/// Checks [code]; on success celebrates and returns null, otherwise the
/// reason (for the field's error).
Future<String?> redeemGiftCode(BuildContext context, String code) async {
  final l = AppLocalizations.of(context);
  final premium = AppScope.of(context).premium;
  final r = await premium.activate(code);
  if (!r.ok) {
    unawaited(HapticFeedback.heavyImpact());
    return switch (r.error!) {
      CodeError.malformed => l.codeMalformed,
      CodeError.badSignature => l.codeInvalid,
      CodeError.otherDevice => l.codeOtherDevice,
      CodeError.expired => l.codeExpired,
    };
  }
  unawaited(HapticFeedback.mediumImpact());
  if (!context.mounted) return null;
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      icon: Icon(
        Icons.verified_rounded,
        size: 48,
        color: Theme.of(c).colorScheme.primary,
      ),
      title: Text(l.premiumActivated),
      content: Text(
        '${planName(l, r.license!.plan)} · '
        '${r.license!.lifetime ? l.neverExpires : l.daysLeft(r.license!.daysLeft(DateTime.now()) ?? 0)}',
        textAlign: TextAlign.center,
      ),
      actions: [
        FilledButton(onPressed: () => Navigator.pop(c), child: Text(l.done)),
      ],
    ),
  );
  return null;
}

/// One group of Premium features (AI, effects…) as a card.
class _FeatureGroup extends StatelessWidget {
  const _FeatureGroup({required this.group, required this.unlocked});
  final PremiumGroup group;
  final bool unlocked;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final features = [
      for (final f in PremiumFeature.values)
        if (f.group == group && Premium.locked.contains(f)) f,
    ];
    if (features.isEmpty) return const SizedBox.shrink();
    return Card.filled(
      margin: const EdgeInsets.only(bottom: 10),
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(premiumGroupIcon(group), color: scheme.primary, size: 20),
                const SizedBox(width: 8),
                Text(
                  premiumGroupName(l, group),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (final f in features)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        premiumFeatureIcon(f),
                        size: 20,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text(premiumFeatureName(l, f))),
                    Icon(
                      unlocked
                          ? Icons.check_circle_rounded
                          : Icons.lock_outline_rounded,
                      size: 20,
                      color: unlocked ? scheme.primary : scheme.outline,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// What stays free for everyone.
class _FreeCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card.outlined(
      margin: const EdgeInsets.only(top: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        leading: Icon(Icons.favorite_rounded, color: scheme.tertiary),
        title: Text(
          l.premiumFreeTitle,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        subtitle: Text(l.premiumFreeList),
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleMedium
          ?.copyWith(fontWeight: FontWeight.w700),
    ),
  );
}

class _Hero extends StatelessWidget {
  const _Hero({required this.premium});
  final Premium premium;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [scheme.primary, scheme.tertiary],
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.18),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.workspace_premium_rounded,
              size: 38,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  premium.isPremium ? l.premiumActive : l.premiumTagline,
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  l.premiumSub,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: Colors.white.withValues(alpha: 0.9),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The active plan: name, dates and days left.
class _Status extends StatelessWidget {
  const _Status({required this.premium});
  final Premium premium;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lic = premium.license!;
    final loc = MaterialLocalizations.of(context);
    final left = premium.daysLeft;
    final expires = lic.expires;
    return Card.filled(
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
                    '${l.myPlan}: ${planName(l, lic.plan)}',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (left != null && lic.days > 0) ...[
              LinearProgressIndicator(
                value: (left / lic.days).clamp(0.0, 1.0),
                borderRadius: BorderRadius.circular(8),
                minHeight: 8,
              ),
              const SizedBox(height: 8),
            ],
            Text(
              [
                '${l.activatedOn}: ${loc.formatMediumDate(lic.issued.toLocal())}',
                if (expires == null)
                  l.neverExpires
                else
                  '${l.expiresOn}: ${loc.formatMediumDate(expires.toLocal())}',
                if (left != null) l.daysLeft(left),
              ].join('\n'),
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: Text(l.removePremiumTitle),
                      content: Text(l.removePremiumHint),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(c, false),
                          child: Text(
                            MaterialLocalizations.of(c).cancelButtonLabel,
                          ),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(c, true),
                          child: Text(l.remove),
                        ),
                      ],
                    ),
                  );
                  if (ok == true) premium.deactivate();
                },
                icon: const Icon(Icons.logout_rounded),
                label: Text(l.removePremiumTitle),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.plan,
    required this.selected,
    required this.onTap,
  });
  final PremiumPlan plan;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final badge = switch (plan.plan) {
      LicensePlan.yearly => l.savePercent(plan.savePercent),
      LicensePlan.lifetime => l.bestValue,
      _ => null,
    };
    final per = switch (plan.plan) {
      LicensePlan.monthly => l.perMonth,
      LicensePlan.yearly => l.perYear(PremiumPlan.money(plan.price / 12)),
      _ => l.oneTime,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: selected ? scheme.primaryContainer : scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: selected ? scheme.primary : Colors.transparent,
            width: 2,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () {
            unawaited(HapticFeedback.selectionClick());
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 14, 16, 14),
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Icon(
                    selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: selected ? scheme.primary : scheme.outline,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            planName(l, plan.plan),
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (badge != null) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.tertiary,
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                badge,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onTertiary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      Text(
                        per,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  plan.priceText,
                  textDirection: TextDirection.ltr,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: scheme.primary,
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

class _Step extends StatelessWidget {
  const _Step(this.n, this.text);
  final int n;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 13,
            backgroundColor: scheme.primary,
            foregroundColor: scheme.onPrimary,
            child: Text('$n', style: const TextStyle(fontSize: 13)),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}

/// This phone's device code, with a copy button.
class _DeviceCard extends StatelessWidget {
  const _DeviceCard({required this.code});
  final String code;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Icon(Icons.smartphone_rounded, color: scheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l.yourDeviceCode, style: theme.textTheme.labelMedium),
                  SelectableText(
                    code,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontFamily: 'monospace',
                      letterSpacing: 1.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: l.copy,
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: code)));
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(l.copied)));
              },
              icon: const Icon(Icons.copy_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

/// Enter a gift code (typed, pasted, or from an activation link).
class ActivateCodePage extends StatefulWidget {
  const ActivateCodePage({super.key, this.initial});
  final String? initial;

  @override
  State<ActivateCodePage> createState() => _ActivateCodePageState();
}

class _ActivateCodePageState extends State<ActivateCodePage> {
  late final _text = TextEditingController(text: widget.initial ?? '');
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // A code just copied from the chat fills in by itself.
    if (_text.text.isEmpty) {
      unawaited(
        Clipboard.getData(Clipboard.kTextPlain).then((d) {
          final t = d?.text?.trim() ?? '';
          if (mounted && t.toUpperCase().contains(GiftCode.prefix)) {
            setState(() => _text.text = t);
          }
        }),
      );
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null) setState(() => _text.text = data!.text!.trim());
  }

  Future<void> _activate() async {
    final l = AppLocalizations.of(context);
    final premium = AppScope.of(context).premium;
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await premium.activate(_text.text);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!r.ok) {
      unawaited(HapticFeedback.heavyImpact());
      setState(
        () => _error = switch (r.error!) {
          CodeError.malformed => l.codeMalformed,
          CodeError.badSignature => l.codeInvalid,
          CodeError.otherDevice => l.codeOtherDevice,
          CodeError.expired => l.codeExpired,
        },
      );
      return;
    }
    unawaited(HapticFeedback.mediumImpact());
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        icon: Icon(
          Icons.verified_rounded,
          size: 48,
          color: Theme.of(c).colorScheme.primary,
        ),
        title: Text(l.premiumActivated),
        content: Text(
          '${planName(l, r.license!.plan)} · '
          '${r.license!.lifetime ? l.neverExpires : l.daysLeft(r.license!.daysLeft(DateTime.now()) ?? 0)}',
          textAlign: TextAlign.center,
        ),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(c), child: Text(l.done)),
        ],
      ),
    );
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.enterGiftCode)),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(l.enterGiftCodeHint, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 16),
          TextField(
            controller: _text,
            minLines: 3,
            maxLines: 6,
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.left,
            style: const TextStyle(fontFamily: 'monospace', letterSpacing: 1),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: 'PXR1-…',
              hintTextDirection: TextDirection.ltr,
              errorText: _error,
              suffixIcon: IconButton(
                tooltip: l.paste,
                onPressed: _paste,
                icon: const Icon(Icons.content_paste_rounded),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(54),
            ),
            onPressed: _busy ? null : _activate,
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.lock_open_rounded),
            label: Text(l.activate),
          ),
        ],
      ),
    );
  }
}

class _PaywallSheet extends StatelessWidget {
  const _PaywallSheet({required this.feature});
  final PremiumFeature feature;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 32,
              backgroundColor: scheme.primaryContainer,
              foregroundColor: scheme.onPrimaryContainer,
              child: Icon(premiumFeatureIcon(feature), size: 32),
            ),
            const SizedBox(height: 12),
            Text(
              l.premiumFeatureTitle(premiumFeatureName(l, feature)),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              l.premiumFeatureHint,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
              ),
              onPressed: () {
                Navigator.pop(context);
                unawaited(openPremium(context));
              },
              icon: const Icon(Icons.workspace_premium_rounded),
              label: Text(l.seePlans),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () {
                Navigator.pop(context);
                unawaited(
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const ActivateCodePage(),
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.redeem_rounded),
              label: Text(l.haveGiftCode),
            ),
          ],
        ),
      ),
    );
  }
}
