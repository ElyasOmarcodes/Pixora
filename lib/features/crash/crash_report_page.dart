import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/crash/crash_reporter.dart';
import '../../core/premium/premium.dart';
import '../../l10n/app_localizations.dart';

/// Where crash reports go.
const String kCrashEmail = 'ElyasOmar100@gmail.com';

/// Shown on the launch after a crash: what happened in plain words,
/// whether the work was saved, the technical details, and ways to send
/// them to the developer (Gmail, WhatsApp, Telegram, any app).
class CrashReportPage extends StatelessWidget {
  const CrashReportPage({super.key, required this.report});
  final CrashReport report;

  static String _cause(AppLocalizations l, ExitCause c) => switch (c) {
    ExitCause.lowMemory => l.crashCauseMemory,
    ExitCause.nativeCrash => l.crashCauseNative,
    ExitCause.crash => l.crashCauseCrash,
    ExitCause.freeze => l.crashCauseFreeze,
    ExitCause.killed => l.crashCauseKilled,
    ExitCause.unknown => l.crashCauseUnknown,
  };

  static IconData _icon(ExitCause c) => switch (c) {
    ExitCause.lowMemory => Icons.memory_rounded,
    ExitCause.freeze => Icons.hourglass_disabled_rounded,
    _ => Icons.report_problem_rounded,
  };

  Future<void> _open(BuildContext context, Uri uri, {bool copy = false}) async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (copy) await Clipboard.setData(ClipboardData(text: report.details));
    var ok = false;
    try {
      ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          !ok
              ? l.openAppFailed
              : copy
              ? l.crashPasteHint
              : l.crashSendVia,
        ),
      ),
    );
  }

  /// Links carry the text in the address: keep it to a size every app
  /// accepts (the full report is copied as well).
  String get _short => report.details.length > 5000
      ? '${report.details.substring(0, 5000)}\n…'
      : report.details;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final loc = MaterialLocalizations.of(context);
    final saved = report.lastSaved;
    final project = report.project ?? '—';
    final subject = 'Pixora crash report (${CrashReporter.instance.version})';
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(
            title: Text(l.crashTitle),
            automaticallyImplyLeading: false,
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            sliver: SliverList.list(
              children: [
                Card.filled(
                  color: scheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          _icon(report.cause),
                          color: scheme.onErrorContainer,
                          size: 32,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            _cause(l, report.cause),
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: scheme.onErrorContainer,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Card.filled(
                  child: ListTile(
                    leading: Icon(
                      saved != null
                          ? Icons.cloud_done_rounded
                          : Icons.cloud_off_rounded,
                      color: saved != null ? scheme.primary : scheme.error,
                    ),
                    title: Text(
                      saved != null
                          ? l.crashSaved(
                              project,
                              loc.formatTimeOfDay(
                                TimeOfDay.fromDateTime(saved),
                              ),
                            )
                          : l.crashNotSaved(project),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  l.crashSendHint,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      icon: const Icon(Icons.mail_rounded),
                      label: const Text('Gmail'),
                      onPressed: () => _open(
                        context,
                        Uri(
                          scheme: 'mailto',
                          path: kCrashEmail,
                          query:
                              'subject=${Uri.encodeComponent(subject)}'
                              '&body=${Uri.encodeComponent(_short)}',
                        ),
                      ),
                    ),
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.chat_rounded),
                      label: const Text('WhatsApp'),
                      onPressed: () => _open(
                        context,
                        Uri.parse(
                          'https://wa.me/${Premium.whatsapp}'
                          '?text=${Uri.encodeComponent(_short)}',
                        ),
                      ),
                    ),
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.send_rounded),
                      label: const Text('Telegram'),
                      // Telegram can't prefill a message to a person: the
                      // report is copied to paste in the chat.
                      onPressed: () => _open(
                        context,
                        Uri.parse('https://t.me/${Premium.telegram}'),
                        copy: true,
                      ),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.copy_rounded),
                      label: Text(l.crashCopy),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        await Clipboard.setData(
                          ClipboardData(text: report.details),
                        );
                        messenger.showSnackBar(
                          SnackBar(content: Text(l.crashCopied)),
                        );
                      },
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.share_rounded),
                      label: Text(l.crashOtherApp),
                      onPressed: () => SharePlus.instance.share(
                        ShareParams(text: report.details, subject: subject),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Text(
                  l.crashDetails,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: SelectableText(
                      report.details,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                        height: 1.35,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(l.crashContinue),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
