import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../core/settings/app_settings.dart';
import '../features/splash/splash_page.dart';
import '../l10n/app_localizations.dart';
import '../ui/widgets/keyboard_inset_guard.dart';
import '../ui/widgets/rtl_text_keys.dart';
import 'app_scope.dart';
import 'theme/app_theme.dart';

class PixoraApp extends StatelessWidget {
  const PixoraApp({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = AppScope.of(context).settings;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => DynamicColorBuilder(
        builder: (system, _) {
          final accent = settings.useSystemColors && system != null
              ? system.primary
              : settings.accent;
          return _app(context, settings, accent);
        },
      ),
    );
  }

  Widget _app(BuildContext context, AppSettings settings, Color accent) =>
      MaterialApp(
        title: 'Pixora',
        debugShowCheckedModeBanner: false,
        scrollBehavior: const _PixScrollBehavior(),
        theme: AppTheme.light(accent),
        darkTheme: AppTheme.dark(accent),
        themeMode: settings.themeMode,
        themeAnimationDuration: PixTokens.medium,
        themeAnimationCurve: PixTokens.curve,
        locale: settings.locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          _CupertinoFallbackDelegate(),
        ],
        localeResolutionCallback: (device, supported) {
          if (device == null) return const Locale('en');
          for (final l in supported) {
            if (l.languageCode == device.languageCode) return l;
          }
          return const Locale('en');
        },
        // Arrow keys follow the arrow in right-to-left text fields too.
        builder: (context, child) {
          // Transparent system bars whose icons follow the theme, as in
          // native apps drawn edge to edge.
          final dark = Theme.of(context).brightness == Brightness.dark;
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              statusBarColor: const Color(0x00000000),
              statusBarIconBrightness: dark
                  ? Brightness.light
                  : Brightness.dark,
              statusBarBrightness: dark ? Brightness.dark : Brightness.light,
              systemNavigationBarColor: const Color(0x00000000),
              systemNavigationBarDividerColor: const Color(0x00000000),
              systemNavigationBarIconBrightness: dark
                  ? Brightness.light
                  : Brightness.dark,
              systemNavigationBarContrastEnforced: false,
            ),
            child: KeyboardInsetGuard(child: RtlTextKeys(child: child!)),
          );
        },
        home: const SplashPage(),
      );
}

/// Flutter ships no Cupertino strings for Pashto; borrow the closest
/// supported RTL language so iOS-style widgets still work.
class _CupertinoFallbackDelegate
    extends LocalizationsDelegate<CupertinoLocalizations> {
  const _CupertinoFallbackDelegate();

  static const _fallbacks = {'ps': Locale('fa')};

  @override
  bool isSupported(Locale locale) =>
      _fallbacks.containsKey(locale.languageCode);

  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      GlobalCupertinoLocalizations.delegate.load(
        _fallbacks[locale.languageCode]!,
      );

  @override
  bool shouldReload(_CupertinoFallbackDelegate old) => false;
}

/// Lets toolbars and lists be dragged with a mouse or trackpad too (not
/// only touch), which is how PixelLab-style strips are used on desktop.
class _PixScrollBehavior extends MaterialScrollBehavior {
  const _PixScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };
}
