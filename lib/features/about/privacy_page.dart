import 'package:flutter/material.dart';

import 'privacy_text.dart';

/// The privacy policy, in the app's language (English where it has no
/// translation). The same text is published as docs/privacy-policy.html.
class PrivacyPage extends StatelessWidget {
  const PrivacyPage({super.key});

  @override
  Widget build(BuildContext context) {
    final code = Localizations.localeOf(context).languageCode;
    final p = policyTexts[code] ?? policyTexts['en']!;
    final rtl = code == 'ps' || code == 'fa' || code == 'ar';
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Directionality(
      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(title: Text(p.title)),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            Text(
              p.updated,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Card(
              elevation: 0,
              color: scheme.primaryContainer.withValues(alpha: 0.5),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(p.intro, style: theme.textTheme.bodyMedium),
              ),
            ),
            for (final (h, b) in p.sections) ...[
              const SizedBox(height: 16),
              Text(
                h,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              SelectableText(b, style: theme.textTheme.bodyMedium),
            ],
          ],
        ),
      ),
    );
  }
}
