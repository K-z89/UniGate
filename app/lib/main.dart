import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'core/providers.dart';
import 'platform/app_tray.dart';
import 'features/home/home_screen.dart';
import 'features/profiles/profiles_screen.dart';
import 'features/settings/settings_screen.dart';
import 'l10n/app_strings.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
  final container = ProviderContainer();
  if (Platform.isWindows) {
    _initTray(container);
  }
  runApp(
    UncontrolledProviderScope(container: container, child: const UniGateApp()),
  );
}

AppTray? _tray;

void _initTray(ProviderContainer container) {
  final tray = AppTray(
    onToggleConnection: () async {
      final connection = container.read(connectionProvider);
      if (connection.running) {
        await container.read(connectionProvider.notifier).disconnect();
      } else {
        final settings = container.read(settingsProvider);
        final library = container.read(libraryProvider);
        final node = resolveSelectedNode(library, settings);
        if (node != null) {
          await container.read(connectionProvider.notifier).connect(node);
        }
      }
      _syncTray(container);
    },
    onQuit: () async {
      await container.read(connectionProvider.notifier).disconnect();
      await _tray?.hide();
      exit(0);
    },
  );
  _tray = tray;
  container.listen(connectionProvider, (_, __) {
    _syncTray(container);
  });
  _syncTray(container);
}

void _syncTray(ProviderContainer container) {
  final tray = _tray;
  if (tray == null) return;
  final settings = container.read(settingsProvider);
  final connection = container.read(connectionProvider);
  final strings = AppStrings(
    resolveAppLocale(
      settings.localeChoice,
      WidgetsBinding.instance.platformDispatcher.locales,
    ),
  );
  final toggleLabel = connection.running ? strings.disconnect : strings.connect;
  final tooltip =
      'UniGate - ${connection.running ? strings.connected : strings.disconnected}';
  if (tray.isVisible) {
    tray.update(
      toggleLabel: toggleLabel,
      quitLabel: strings.quit,
      tooltip: tooltip,
    );
  } else {
    tray.show(
      toggleLabel: toggleLabel,
      quitLabel: strings.quit,
      tooltip: tooltip,
    );
  }
}

class UniGateApp extends ConsumerStatefulWidget {
  const UniGateApp({super.key});

  @override
  ConsumerState<UniGateApp> createState() => _UniGateAppState();
}

class _UniGateAppState extends ConsumerState<UniGateApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    // Follow device language changes while the choice is "system".
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final themeMode = switch (settings.themeMode) {
      'dark' => ThemeMode.dark,
      'light' => ThemeMode.light,
      _ => ThemeMode.system,
    };
    const seed = Color(0xFF0E7C86);
    return MaterialApp(
      title: 'UniGate',
      debugShowCheckedModeBanner: false,
      locale: resolveAppLocale(
        settings.localeChoice,
        WidgetsBinding.instance.platformDispatcher.locales,
      ),
      supportedLocales: AppStrings.supportedLocales,
      localizationsDelegates: const <LocalizationsDelegate<Object>>[
        AppStrings.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      themeMode: themeMode,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.light,
        ),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
        ),
      ),
      home: const AppShell(),
    );
  }
}

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    // Keep the subscription auto-update scheduler alive for the session.
    ref.watch(subscriptionSchedulerProvider);
    final strings = AppStrings.of(context);
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: const <Widget>[
          HomeScreen(),
          ProfilesScreen(),
          SettingsScreen(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (index) => setState(() => _index = index),
        destinations: <NavigationDestination>[
          NavigationDestination(
            icon: const Icon(Icons.home_outlined),
            selectedIcon: const Icon(Icons.home),
            label: strings.home,
          ),
          NavigationDestination(
            icon: const Icon(Icons.list_alt_outlined),
            selectedIcon: const Icon(Icons.list_alt),
            label: strings.profiles,
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings_outlined),
            selectedIcon: const Icon(Icons.settings),
            label: strings.settings,
          ),
        ],
      ),
    );
  }
}
