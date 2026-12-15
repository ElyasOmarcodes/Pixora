import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'customers_page.dart';
import 'generate_page.dart';
import 'settings_page.dart';
import 'store.dart';

/// Pixora Admin: makes Pixora Premium gift codes for customers' phones
/// and keeps the customers list.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = await AdminStore.load();
  runApp(AdminApp(store: store));
}

class AdminApp extends StatelessWidget {
  const AdminApp({super.key, required this.store});
  final AdminStore store;

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF6D4AFF),
        brightness: b,
      ),
      splashFactory: InkSparkle.splashFactory,
    );
    return MaterialApp(
      title: 'Pixora Admin',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      locale: const Locale('ps'),
      supportedLocales: const [Locale('ps'), Locale('en')],
      localizationsDelegates: const [
        ...GlobalMaterialLocalizations.delegates,
        _CupertinoPashto(),
      ],
      home: AdminHome(store: store),
    );
  }
}

class AdminHome extends StatefulWidget {
  const AdminHome({super.key, required this.store});
  final AdminStore store;

  @override
  State<AdminHome> createState() => _AdminHomeState();
}

class _AdminHomeState extends State<AdminHome> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          GeneratePage(
            store: store,
            onOpenSettings: () => setState(() => _tab = 2),
          ),
          CustomersPage(store: store),
          SettingsPage(store: store),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.redeem_outlined),
            selectedIcon: Icon(Icons.redeem_rounded),
            label: 'کوډ جوړول',
          ),
          NavigationDestination(
            icon: Icon(Icons.groups_outlined),
            selectedIcon: Icon(Icons.groups_rounded),
            label: 'مشتریان',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded),
            label: 'تنظیمات',
          ),
        ],
      ),
    );
  }
}

/// Flutter has no Cupertino strings for Pashto; use Persian ones.
class _CupertinoPashto extends LocalizationsDelegate<CupertinoLocalizations> {
  const _CupertinoPashto();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'ps';

  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      GlobalCupertinoLocalizations.delegate.load(const Locale('fa'));

  @override
  bool shouldReload(_CupertinoPashto old) => false;
}
