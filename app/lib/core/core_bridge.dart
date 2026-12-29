import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';

import 'models.dart';

enum ProbeKind { tcp, real, gaming }

class CoreUnavailableException implements Exception {
  const CoreUnavailableException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'CoreUnavailable($code): $message';
}

class ImportedNode {
  const ImportedNode({
    required this.id,
    required this.name,
    required this.protocol,
    required this.server,
    required this.port,
    required this.raw,
  });

  final String id;
  final String name;
  final String protocol;
  final String server;
  final int port;
  final String raw;

  factory ImportedNode.fromJson(Map<String, dynamic> json) => ImportedNode(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        protocol: '${json['protocol'] ?? ''}',
        server: '${json['server'] ?? ''}',
        port: (json['port'] as num?)?.toInt() ?? 0,
        raw: '${json['raw'] ?? ''}',
      );
}

class ImportedMtProto {
  const ImportedMtProto({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.secret,
  });

  final String id;
  final String name;
  final String host;
  final int port;
  final String secret;

  factory ImportedMtProto.fromJson(Map<String, dynamic> json) =>
      ImportedMtProto(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? json['host'] ?? ''}',
        host: '${json['host'] ?? json['server'] ?? ''}',
        port: (json['port'] as num?)?.toInt() ?? 443,
        secret: '${json['secret'] ?? ''}',
      );
}

class ImportResult {
  const ImportResult({
    required this.type,
    required this.nodes,
    required this.mtproto,
    this.subscription,
  });

  final String type;
  final List<ImportedNode> nodes;
  final List<ImportedMtProto> mtproto;
  final SubscriptionInfo? subscription;

  factory ImportResult.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> maps(Object? v) => v is List
        ? v
            .whereType<Map<dynamic, dynamic>>()
            .map((e) => e.map((k, value) => MapEntry('$k', value)))
            .toList()
        : const <Map<String, dynamic>>[];
    final sub = json['subscription'];
    return ImportResult(
      type: '${json['type'] ?? 'unknown'}',
      nodes: maps(json['nodes']).map(ImportedNode.fromJson).toList(),
      mtproto: maps(json['mtproto']).map(ImportedMtProto.fromJson).toList(),
      subscription: sub is Map
          ? SubscriptionInfo.fromJson(
              sub.map((k, v) => MapEntry('$k', v)),
            )
          : null,
    );
  }
}

class CoreWarning {
  const CoreWarning({required this.code, required this.message});

  final String code;
  final String message;
}

class BuildConfigResult {
  const BuildConfigResult({required this.config, required this.warnings});

  final String config;
  final List<CoreWarning> warnings;
}

class CoreStatus {
  const CoreStatus({required this.running, this.activeTag, this.since});

  final bool running;
  final String? activeTag;
  final DateTime? since;
}

class ProbeResult {
  const ProbeResult({
    required this.id,
    this.ms,
    this.jitterMs,
    this.lossPct,
    this.error,
  });

  final String id;
  final int? ms;
  final double? jitterMs;
  final double? lossPct;
  final String? error;

  bool get ok => ms != null && error == null;
}

class CoreStats {
  const CoreStats({
    this.upBps = 0,
    this.downBps = 0,
    this.upTotal = 0,
    this.downTotal = 0,
  });

  final int upBps;
  final int downBps;
  final int upTotal;
  final int downTotal;
}

abstract class CoreBridge {
  Future<ImportResult> parseImport(String raw);
  Future<BuildConfigResult> buildConfig(Map<String, dynamic> settings);
  Future<void> start(String configJson);
  Future<void> stop();
  Future<void> switchNode(String tag);
  Future<CoreStatus> status();
  Future<List<ProbeResult>> probe(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind,
  );
  Future<CoreStats> stats();
  Future<Map<String, dynamic>> registerWarp();
}

Map<String, dynamic> _asMap(Object? value) {
  if (value is String) {
    final decoded = jsonDecode(value);
    if (decoded is Map) return decoded.map((k, v) => MapEntry('$k', v));
    throw const CoreUnavailableException(
      'bad_response',
      'Core returned a non-object JSON payload.',
    );
  }
  if (value is Map) return value.map((k, v) => MapEntry('$k', v));
  throw const CoreUnavailableException(
    'bad_response',
    'Core returned an empty or invalid payload.',
  );
}

List<dynamic> _asList(Object? value) {
  if (value is String) {
    final decoded = jsonDecode(value);
    if (decoded is List) return decoded;
  }
  if (value is List) return value;
  throw const CoreUnavailableException(
    'bad_response',
    'Core returned an empty or invalid list payload.',
  );
}

class MethodChannelCoreBridge implements CoreBridge {
  MethodChannelCoreBridge([MethodChannel? channel])
      : _channel = channel ?? const MethodChannel('unigate/core');

  final MethodChannel _channel;

  Future<Object?> _invoke(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException {
      throw const CoreUnavailableException(
        'core_unavailable',
        'Native core bridge is not registered on this platform/build.',
      );
    } on PlatformException catch (e) {
      throw CoreUnavailableException(e.code, e.message ?? e.code);
    }
  }

  @override
  Future<ImportResult> parseImport(String raw) async {
    final result = await _invoke('parseImport', <String, dynamic>{'raw': raw});
    return ImportResult.fromJson(_asMap(result));
  }

  @override
  Future<BuildConfigResult> buildConfig(
    Map<String, dynamic> settings,
  ) async {
    final result = await _invoke(
      'buildConfig',
      <String, dynamic>{'settingsJson': jsonEncode(settings)},
    );
    final map = _asMap(result);
    final warnings = <CoreWarning>[];
    final rawWarnings = map['warnings'];
    if (rawWarnings is List) {
      for (final w in rawWarnings.whereType<Map<dynamic, dynamic>>()) {
        warnings.add(
          CoreWarning(
            code: '${w['code'] ?? ''}',
            message: '${w['message'] ?? ''}',
          ),
        );
      }
    }
    final config = map['config'];
    return BuildConfigResult(
      config: config is String ? config : jsonEncode(config ?? <String, dynamic>{}),
      warnings: warnings,
    );
  }

  @override
  Future<void> start(String configJson) =>
      _invoke('start', <String, dynamic>{'configJson': configJson});

  @override
  Future<void> stop() => _invoke('stop');

  @override
  Future<void> switchNode(String tag) =>
      _invoke('switchNode', <String, dynamic>{'tag': tag});

  @override
  Future<CoreStatus> status() async {
    final map = _asMap(await _invoke('status'));
    final since = map['since'];
    return CoreStatus(
      running: map['running'] as bool? ?? false,
      activeTag: map['activeTag'] as String?,
      since: since is num
          ? DateTime.fromMillisecondsSinceEpoch(since.toInt() * 1000)
          : since is String
              ? DateTime.tryParse(since)
              : null,
    );
  }

  @override
  Future<List<ProbeResult>> probe(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind,
  ) async {
    final result = await _invoke('probe', <String, dynamic>{
      'nodesJson': jsonEncode(nodes),
      'kind': kind.name,
    });
    return _asList(result)
        .whereType<Map<dynamic, dynamic>>()
        .map(
          (m) => ProbeResult(
            id: '${m['id'] ?? ''}',
            ms: (m['ms'] as num?)?.toInt(),
            jitterMs: (m['jitterMs'] as num?)?.toDouble(),
            lossPct: (m['lossPct'] as num?)?.toDouble(),
            error: m['error'] as String?,
          ),
        )
        .toList();
  }

  @override
  Future<CoreStats> stats() async {
    final map = _asMap(await _invoke('stats'));
    int v(String key) => (map[key] as num?)?.toInt() ?? 0;
    return CoreStats(
      upBps: v('upBps'),
      downBps: v('downBps'),
      upTotal: v('upTotal'),
      downTotal: v('downTotal'),
    );
  }

  @override
  Future<Map<String, dynamic>> registerWarp() async =>
      _asMap(await _invoke('registerWarp'));
}

class FfiCoreBridge implements CoreBridge {
  FfiCoreBridge({String? libraryPath}) : _libraryPath = libraryPath;

  final String? _libraryPath;

  Never _unavailable() {
    final path = _libraryPath ?? _defaultLibraryName();
    try {
      DynamicLibrary.open(path);
    } on Object {
      throw CoreUnavailableException(
        'dll_missing',
        'Native core library "$path" was not found next to the app. '
            'Build it with app/scripts/build_windows_core.ps1.',
      );
    }
    throw const CoreUnavailableException(
      'ffi_not_bound',
      'Native core library is present but FFI symbol bindings are not '
          'wired yet (Phase 1 stub). See app/windows/README.md.',
    );
  }

  String _defaultLibraryName() {
    if (Platform.isWindows) return 'unigate_core.dll';
    if (Platform.isMacOS) return 'libunigate_core.dylib';
    return 'libunigate_core.so';
  }

  @override
  Future<ImportResult> parseImport(String raw) async => _unavailable();
  @override
  Future<BuildConfigResult> buildConfig(
    Map<String, dynamic> settings,
  ) async =>
      _unavailable();
  @override
  Future<void> start(String configJson) async => _unavailable();
  @override
  Future<void> stop() async => _unavailable();
  @override
  Future<void> switchNode(String tag) async => _unavailable();
  @override
  Future<CoreStatus> status() async => _unavailable();
  @override
  Future<List<ProbeResult>> probe(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind,
  ) async =>
      _unavailable();
  @override
  Future<CoreStats> stats() async => _unavailable();
  @override
  Future<Map<String, dynamic>> registerWarp() async => _unavailable();
}

CoreBridge createDefaultBridge() {
  if (Platform.isAndroid || Platform.isIOS) return MethodChannelCoreBridge();
  return FfiCoreBridge();
}
