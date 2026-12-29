import '../core/core_bridge.dart';

class WindowsSystemProxy {
  const WindowsSystemProxy();

  Future<void> enable({required String host, required int port}) async {
    throw const CoreUnavailableException(
      'windows_proxy_not_implemented',
      'Windows system-proxy fallback is a documented stub in Phase 1. '
          'Integration: write HKCU\\Software\\Microsoft\\Windows\\'
          'CurrentVersion\\Internet Settings ProxyEnable/ProxyServer and '
          'broadcast WM_SETTINGCHANGE, or prefer Wintun TUN via the core '
          'DLL. See app/windows/README.md.',
    );
  }

  Future<void> disable() async {
    throw const CoreUnavailableException(
      'windows_proxy_not_implemented',
      'Windows system-proxy fallback is a documented stub in Phase 1.',
    );
  }
}
