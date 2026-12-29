import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../core/core_bridge.dart';

typedef _RegOpenKeyExWNative = Int32 Function(
  IntPtr hKey,
  Pointer<Utf16> subKey,
  Uint32 options,
  Uint32 desiredAccess,
  Pointer<IntPtr> result,
);
typedef _RegOpenKeyExW = int Function(
  int hKey,
  Pointer<Utf16> subKey,
  int options,
  int desiredAccess,
  Pointer<IntPtr> result,
);
typedef _RegQueryValueExWNative = Int32 Function(
  IntPtr hKey,
  Pointer<Utf16> valueName,
  Pointer<Uint32> reserved,
  Pointer<Uint32> type,
  Pointer<Uint8> data,
  Pointer<Uint32> dataSize,
);
typedef _RegQueryValueExW = int Function(
  int hKey,
  Pointer<Utf16> valueName,
  Pointer<Uint32> reserved,
  Pointer<Uint32> type,
  Pointer<Uint8> data,
  Pointer<Uint32> dataSize,
);
typedef _RegSetValueExWNative = Int32 Function(
  IntPtr hKey,
  Pointer<Utf16> valueName,
  Uint32 reserved,
  Uint32 type,
  Pointer<Uint8> data,
  Uint32 dataSize,
);
typedef _RegSetValueExW = int Function(
  int hKey,
  Pointer<Utf16> valueName,
  int reserved,
  int type,
  Pointer<Uint8> data,
  int dataSize,
);
typedef _RegDeleteValueWNative = Int32 Function(
  IntPtr hKey,
  Pointer<Utf16> valueName,
);
typedef _RegDeleteValueW = int Function(int hKey, Pointer<Utf16> valueName);
typedef _RegCloseKeyNative = Int32 Function(IntPtr hKey);
typedef _RegCloseKey = int Function(int hKey);
typedef _InternetSetOptionWNative = Int32 Function(
  IntPtr handle,
  Uint32 option,
  Pointer<Void> buffer,
  Uint32 bufferLength,
);
typedef _InternetSetOptionW = int Function(
  int handle,
  int option,
  Pointer<Void> buffer,
  int bufferLength,
);
typedef _SendMessageTimeoutWNative = IntPtr Function(
  IntPtr hWnd,
  Uint32 message,
  IntPtr wParam,
  Pointer<Utf16> lParam,
  Uint32 flags,
  Uint32 timeoutMs,
  Pointer<IntPtr> result,
);
typedef _SendMessageTimeoutW = int Function(
  int hWnd,
  int message,
  int wParam,
  Pointer<Utf16> lParam,
  int flags,
  int timeoutMs,
  Pointer<IntPtr> result,
);

class _PreviousProxy {
  const _PreviousProxy({this.enable, this.server, this.override});

  final int? enable;
  final String? server;
  final String? override;
}

/// Windows system-proxy fallback (no admin rights needed), used when TUN
/// mode is unavailable. Writes the per-user WinINET settings under
/// `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`
/// (`ProxyEnable`, `ProxyServer`, `ProxyOverride`) through advapi32 FFI,
/// then notifies running applications via `InternetSetOption`
/// (SETTINGS_CHANGED + REFRESH) and a `WM_SETTINGCHANGE` broadcast.
///
/// [enable] snapshots the previous values and [disable] restores them
/// exactly (deleting values that did not exist), so a pre-existing user
/// proxy is never clobbered. Guarded to Windows; other platforms get a
/// structured `unsupported_platform` error.
class WindowsSystemProxy {
  WindowsSystemProxy({bool Function()? isWindows})
      : _isWindows = isWindows ?? (() => Platform.isWindows);

  final bool Function() _isWindows;
  _PreviousProxy? _previous;

  static const int _hkeyCurrentUser = 0x80000001;
  static const int _keyRead = 0x20019;
  static const int _keyWrite = 0x20006;
  static const int _regSz = 1;
  static const int _regDword = 4;
  static const String _subKey =
      r'Software\Microsoft\Windows\CurrentVersion\Internet Settings';

  bool get isEnabledByUs => _previous != null;

  void _requireWindows() {
    if (!_isWindows()) {
      throw const CoreUnavailableException(
        'unsupported_platform',
        'Windows system-proxy fallback is only available on Windows.',
      );
    }
  }

  Future<void> enable({required String host, required int port}) async {
    _requireWindows();
    if (host.isEmpty || port <= 0 || port > 65535) {
      throw const CoreUnavailableException(
        'invalid_proxy',
        'Proxy host/port are invalid.',
      );
    }
    final key = _openKey(_keyRead | _keyWrite);
    try {
      _previous ??= _PreviousProxy(
        enable: _queryDword(key, 'ProxyEnable'),
        server: _queryString(key, 'ProxyServer'),
        override: _queryString(key, 'ProxyOverride'),
      );
      _setDword(key, 'ProxyEnable', 1);
      _setString(key, 'ProxyServer', '$host:$port');
      _setString(key, 'ProxyOverride', '<local>');
    } finally {
      _closeKey(key);
    }
    _notifySettingsChanged();
  }

  Future<void> disable() async {
    _requireWindows();
    final previous = _previous;
    final key = _openKey(_keyRead | _keyWrite);
    try {
      if (previous == null) {
        _setDword(key, 'ProxyEnable', 0);
      } else {
        _restoreDword(key, 'ProxyEnable', previous.enable);
        _restoreString(key, 'ProxyServer', previous.server);
        _restoreString(key, 'ProxyOverride', previous.override);
      }
    } finally {
      _closeKey(key);
    }
    _previous = null;
    _notifySettingsChanged();
  }

  DynamicLibrary get _advapi32 => DynamicLibrary.open('advapi32.dll');

  int _openKey(int access) {
    final open = _advapi32
        .lookupFunction<_RegOpenKeyExWNative, _RegOpenKeyExW>('RegOpenKeyExW');
    final subKey = _subKey.toNativeUtf16();
    final result = calloc<IntPtr>();
    try {
      final status = open(_hkeyCurrentUser, subKey, 0, access, result);
      if (status != 0) {
        throw CoreUnavailableException(
          'windows_proxy_failed',
          'RegOpenKeyExW failed with error $status.',
        );
      }
      return result.value;
    } finally {
      calloc.free(subKey);
      calloc.free(result);
    }
  }

  void _closeKey(int key) {
    _advapi32.lookupFunction<_RegCloseKeyNative, _RegCloseKey>(
      'RegCloseKey',
    )(key);
  }

  int? _queryDword(int key, String name) {
    final query =
        _advapi32.lookupFunction<_RegQueryValueExWNative, _RegQueryValueExW>(
            'RegQueryValueExW');
    final namePtr = name.toNativeUtf16();
    final type = calloc<Uint32>();
    final data = calloc<Uint32>();
    final size = calloc<Uint32>()..value = sizeOf<Uint32>();
    try {
      final status = query(
        key,
        namePtr,
        nullptr,
        type,
        data.cast<Uint8>(),
        size,
      );
      if (status != 0) return null;
      return data.value;
    } finally {
      calloc.free(namePtr);
      calloc.free(type);
      calloc.free(data);
      calloc.free(size);
    }
  }

  String? _queryString(int key, String name) {
    final query =
        _advapi32.lookupFunction<_RegQueryValueExWNative, _RegQueryValueExW>(
            'RegQueryValueExW');
    final namePtr = name.toNativeUtf16();
    final type = calloc<Uint32>();
    final size = calloc<Uint32>();
    try {
      var status = query(key, namePtr, nullptr, type, nullptr, size);
      if (status != 0 || size.value == 0) return null;
      final buffer = calloc<Uint8>(size.value);
      try {
        status = query(key, namePtr, nullptr, type, buffer, size);
        if (status != 0) return null;
        return buffer.cast<Utf16>().toDartString();
      } finally {
        calloc.free(buffer);
      }
    } finally {
      calloc.free(namePtr);
      calloc.free(type);
      calloc.free(size);
    }
  }

  void _setDword(int key, String name, int value) {
    final set =
        _advapi32.lookupFunction<_RegSetValueExWNative, _RegSetValueExW>(
      'RegSetValueExW',
    );
    final namePtr = name.toNativeUtf16();
    final data = calloc<Uint32>()..value = value;
    try {
      final status = set(
        key,
        namePtr,
        0,
        _regDword,
        data.cast<Uint8>(),
        sizeOf<Uint32>(),
      );
      if (status != 0) {
        throw CoreUnavailableException(
          'windows_proxy_failed',
          'RegSetValueExW($name) failed with error $status.',
        );
      }
    } finally {
      calloc.free(namePtr);
      calloc.free(data);
    }
  }

  void _setString(int key, String name, String value) {
    final set =
        _advapi32.lookupFunction<_RegSetValueExWNative, _RegSetValueExW>(
      'RegSetValueExW',
    );
    final namePtr = name.toNativeUtf16();
    final data = value.toNativeUtf16();
    try {
      final status = set(
        key,
        namePtr,
        0,
        _regSz,
        data.cast<Uint8>(),
        (value.length + 1) * 2,
      );
      if (status != 0) {
        throw CoreUnavailableException(
          'windows_proxy_failed',
          'RegSetValueExW($name) failed with error $status.',
        );
      }
    } finally {
      calloc.free(namePtr);
      calloc.free(data);
    }
  }

  void _deleteValue(int key, String name) {
    final delete =
        _advapi32.lookupFunction<_RegDeleteValueWNative, _RegDeleteValueW>(
            'RegDeleteValueW');
    final namePtr = name.toNativeUtf16();
    try {
      delete(key, namePtr);
    } finally {
      calloc.free(namePtr);
    }
  }

  void _restoreDword(int key, String name, int? value) {
    if (value == null) {
      _deleteValue(key, name);
    } else {
      _setDword(key, name, value);
    }
  }

  void _restoreString(int key, String name, String? value) {
    if (value == null) {
      _deleteValue(key, name);
    } else {
      _setString(key, name, value);
    }
  }

  void _notifySettingsChanged() {
    try {
      final internetSetOption = DynamicLibrary.open('wininet.dll')
          .lookupFunction<_InternetSetOptionWNative, _InternetSetOptionW>(
        'InternetSetOptionW',
      );
      const internetOptionSettingsChanged = 39;
      const internetOptionRefresh = 37;
      internetSetOption(0, internetOptionSettingsChanged, nullptr, 0);
      internetSetOption(0, internetOptionRefresh, nullptr, 0);
    } on Object {
      // Notification is best-effort; new processes read the registry anyway.
    }
    try {
      final sendMessage = DynamicLibrary.open('user32.dll')
          .lookupFunction<_SendMessageTimeoutWNative, _SendMessageTimeoutW>(
        'SendMessageTimeoutW',
      );
      const hwndBroadcast = 0xFFFF;
      const wmSettingChange = 0x001A;
      const smtoAbortIfHung = 0x0002;
      final section = 'Software\\Microsoft\\Windows\\CurrentVersion\\'
              'Internet Settings'
          .toNativeUtf16();
      final result = calloc<IntPtr>();
      try {
        sendMessage(
          hwndBroadcast,
          wmSettingChange,
          0,
          section,
          smtoAbortIfHung,
          1000,
          result,
        );
      } finally {
        calloc.free(section);
        calloc.free(result);
      }
    } on Object {
      // Best-effort broadcast.
    }
  }
}
