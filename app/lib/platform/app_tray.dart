import 'dart:io';

import 'package:tray_manager/tray_manager.dart';

/// Minimal real system tray (Windows desktop) via tray_manager: icon +
/// tooltip + context menu with Connect/Disconnect and Quit. Labels are
/// supplied by the caller from the active EN/FA strings and actions are
/// callbacks into the app's providers, so this class owns no connection
/// logic. No-op on non-Windows platforms.
///
/// tray_manager is pinned to the 0.5.x plugin line: 0.9.x builds its
/// native library through a Dart build hook that requires GTK/X11
/// development packages on Linux, which breaks `flutter test` on Linux
/// (and the Ubuntu CI job) for a Windows-only feature.
class AppTray {
  AppTray({
    required this.onToggleConnection,
    required this.onQuit,
    bool Function()? isWindows,
  }) : _isWindows = isWindows ?? (() => Platform.isWindows);

  final Future<void> Function() onToggleConnection;
  final Future<void> Function() onQuit;
  final bool Function() _isWindows;

  bool _visible = false;

  bool get isSupported => _isWindows();
  bool get isVisible => _visible;

  Future<void> show({
    required String toggleLabel,
    required String quitLabel,
    required String tooltip,
  }) async {
    if (!isSupported) return;
    await trayManager.setIcon('assets/tray_icon.ico');
    await trayManager.setToolTip(tooltip);
    await _setMenu(toggleLabel, quitLabel);
    _visible = true;
  }

  /// Rebuilds the menu/tooltip when connection state or locale changes.
  Future<void> update({
    required String toggleLabel,
    required String quitLabel,
    required String tooltip,
  }) async {
    if (!isSupported || !_visible) return;
    await trayManager.setToolTip(tooltip);
    await _setMenu(toggleLabel, quitLabel);
  }

  Future<void> _setMenu(String toggleLabel, String quitLabel) {
    return trayManager.setContextMenu(
      Menu(
        items: <MenuItem>[
          MenuItem(
            key: 'toggle_connection',
            label: toggleLabel,
            onClick: (_) => onToggleConnection(),
          ),
          MenuItem.separator(),
          MenuItem(
            key: 'quit',
            label: quitLabel,
            onClick: (_) => onQuit(),
          ),
        ],
      ),
    );
  }

  Future<void> hide() async {
    if (!isSupported) return;
    await trayManager.destroy();
    _visible = false;
  }
}
