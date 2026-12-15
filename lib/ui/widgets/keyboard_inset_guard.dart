import 'package:flutter/widgets.dart';

/// Drops a keyboard inset that outlived the keyboard.
///
/// Android sometimes doesn't report that the keyboard closed — when it
/// hides while another screen (a file picker, a closing page or panel) is
/// in front — and the app stays squeezed into the top half until it is
/// restarted. A keyboard only shows for a focused text field, so while
/// none has focus the bottom inset is ignored.
class KeyboardInsetGuard extends StatelessWidget {
  const KeyboardInsetGuard({super.key, required this.child});
  final Widget child;

  static bool get typing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null || !ctx.mounted) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorStateOfType<EditableTextState>() != null;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: FocusManager.instance,
    builder: (context, child) {
      final mq = MediaQuery.of(context);
      if (mq.viewInsets.bottom <= 0 || typing) return child!;
      return MediaQuery(
        data: mq.copyWith(viewInsets: mq.viewInsets.copyWith(bottom: 0)),
        child: child!,
      );
    },
    child: child,
  );
}
