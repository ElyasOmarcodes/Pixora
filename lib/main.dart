import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/app_scope.dart';
import 'app/pixora_app.dart';
import 'core/colors/recent_colors.dart';
import 'core/crash/crash_reporter.dart';
import 'core/fonts/font_catalog.dart';
import 'core/patterns/pattern_library.dart';
import 'core/platform/platform_services.dart';
import 'core/settings/app_settings.dart';
import 'core/colors/print_profile.dart';
import 'document/render/blend_shader.dart';
import 'editor/actions/action_registry.dart';
import 'features/settings/settings_page.dart' show kAppVersion;
import 'projects/project_repository.dart';
import 'ui/widgets/resizable_sheet.dart';

/// [args] carries files passed on the command line — how Windows and Linux
/// hand over a double-clicked `.pixora` file.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Catches errors from here on, and finds out whether the last run
  // crashed (its report is shown once the app is up).
  await CrashReporter.instance.init(version: kAppVersion);
  // Edge to edge, like native Android apps: the app draws behind
  // transparent status and navigation bars.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge).ignore();

  // The blend-mode shader loads alongside the settings (a few ms).
  final shader = BlendShader.load();
  final proofShader = PrintProfile.loadShader();
  final platform = PlatformServices.create();
  final settings = await AppSettings.load();
  final store = await platform.openProjectStore(
    customRoot: settings.storageRoot,
  );
  await platform.initFileOpening(args);
  final fonts = FontCatalog(platform, settings);
  // Imported fonts load in the background; text re-lays out when ready.
  fonts.init().ignore();
  RecentColors.instance.load().ignore();
  PatternLibrary.instance.load().ignore();
  SheetHeights.load().ignore();

  await shader;
  await proofShader;

  final services = AppServices(
    settings: settings,
    platform: platform,
    projects: ProjectRepository(store),
    actions: ActionRegistry(),
    fonts: fonts,
  );

  // Premium checks its code in the background (a few ms).
  services.premium.init().ignore();

  runApp(AppScope(services: services, child: const PixoraApp()));
}
