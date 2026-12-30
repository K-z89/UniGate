import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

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
    this.nodeJson = const <String, dynamic>{},
  });

  final String id;
  final String name;
  final String protocol;
  final String server;
  final int port;
  final String raw;

  /// Full parser.Node JSON as returned by the core, passed back verbatim
  /// inside buildConfig settings (`nodes: [...]`). Contains secrets; never
  /// log it.
  final Map<String, dynamic> nodeJson;

  factory ImportedNode.fromJson(Map<String, dynamic> json) => ImportedNode(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        protocol: '${json['protocol'] ?? ''}',
        server: '${json['server'] ?? ''}',
        port: (json['port'] as num?)?.toInt() ?? 0,
        raw: '${json['raw'] ?? ''}',
        nodeJson: json,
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
        name: '${json['name'] ?? json['host'] ?? json['server'] ?? ''}',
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
    this.subscriptionHost,
    this.warnings = const <String>[],
  });

  final String type;
  final List<ImportedNode> nodes;
  final List<ImportedMtProto> mtproto;
  final SubscriptionInfo? subscription;

  /// Host of the subscription URL the core fetched, if any. Only the
  /// host is kept (fallback profile title); the full URL carries the
  /// account token and is discarded here.
  final String? subscriptionHost;
  final List<String> warnings;

  factory ImportResult.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> maps(Object? v) => v is List
        ? v
            .whereType<Map<dynamic, dynamic>>()
            .map((e) => e.map((k, value) => MapEntry('$k', value)))
            .toList()
        : const <Map<String, dynamic>>[];
    final sub = json['subscription'];
    final warnings = json['warnings'];
    return ImportResult(
      type: '${json['kind'] ?? json['type'] ?? 'unknown'}',
      nodes: maps(json['nodes']).map(ImportedNode.fromJson).toList(),
      mtproto: maps(json['mtproto']).map(ImportedMtProto.fromJson).toList(),
      subscription: sub is Map
          ? SubscriptionInfo.fromJson(
              sub.map((k, v) => MapEntry('$k', v)),
            )
          : null,
      subscriptionHost: sub is Map ? _hostOf(sub['url']) : null,
      warnings: warnings is List
          ? warnings.map((e) => '$e').toList()
          : const <String>[],
    );
  }
}

String? _hostOf(Object? url) {
  if (url is! String || url.isEmpty) return null;
  final host = Uri.tryParse(url)?.host;
  return (host == null || host.isEmpty) ? null : host;
}

class CoreWarning {
  const CoreWarning({required this.code, required this.message});

  final String code;
  final String message;
}

class BuildConfigResult {
  const BuildConfigResult({
    required this.config,
    required this.warnings,
    this.activeTag,
    this.finalTag,
    this.nodeTags = const <String>[],
  });

  final String config;
  final List<CoreWarning> warnings;
  final String? activeTag;
  final String? finalTag;
  final List<String> nodeTags;

  factory BuildConfigResult.fromJson(Map<String, dynamic> json) {
    final warnings = <CoreWarning>[];
    final rawWarnings = json['warnings'];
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
    final config = json['config'];
    final tags = json['node_tags'] ?? json['nodeTags'];
    return BuildConfigResult(
      config:
          config is String ? config : jsonEncode(config ?? <String, dynamic>{}),
      warnings: warnings,
      activeTag: (json['active_tag'] ?? json['activeTag']) as String?,
      finalTag: (json['final_tag'] ?? json['finalTag']) as String?,
      nodeTags:
          tags is List ? tags.map((e) => '$e').toList() : const <String>[],
    );
  }
}

class CoreStatus {
  const CoreStatus({
    required this.running,
    this.engineReady = false,
    this.activeTag,
    this.since,
  });

  final bool running;
  final bool engineReady;
  final String? activeTag;
  final DateTime? since;

  factory CoreStatus.fromJson(Map<String, dynamic> json) {
    final since = json['started_at'] ?? json['since'];
    return CoreStatus(
      running: json['running'] as bool? ?? false,
      engineReady:
          (json['engine_ready'] ?? json['engineReady']) as bool? ?? false,
      activeTag: (json['active_tag'] ?? json['activeTag']) as String?,
      since: since is num
          ? DateTime.fromMillisecondsSinceEpoch(since.toInt() * 1000)
          : since is String
              ? DateTime.tryParse(since)
              : null,
    );
  }
}

class ProbeResult {
  const ProbeResult({
    required this.id,
    this.ms,
    this.jitterMs,
    this.lossPct,
    this.error,
    this.errorKind,
  });

  final String id;
  final int? ms;
  final double? jitterMs;
  final double? lossPct;
  final String? error;

  /// Structured failure classification from the core
  /// (timeout/dns/refused/unreachable/reset/cancelled/protect_failed/
  /// other/unavailable). Null on older cores; [failure] then falls
  /// back to message matching.
  final String? errorKind;

  bool get ok => ms != null && error == null;

  /// Failure classification for display: only an actual timeout may be
  /// labelled "Timeout"; DNS/refused/core errors are plain failures.
  ProbeFailure? get failure {
    if (ok) return null;
    if (errorKind != null && errorKind!.isNotEmpty) {
      return errorKind == 'timeout'
          ? ProbeFailure.timeout
          : ProbeFailure.failed;
    }
    final message = (error ?? '').toLowerCase();
    if (message.contains('timeout') ||
        message.contains('timed out') ||
        message.contains('deadline')) {
      return ProbeFailure.timeout;
    }
    return ProbeFailure.failed;
  }
}

enum ProbeFailure { timeout, failed }

class CoreStats {
  const CoreStats({
    this.upBps = 0,
    this.downBps = 0,
    this.upTotal = 0,
    this.downTotal = 0,
    this.available = true,
  });

  final int upBps;
  final int downBps;
  final int upTotal;
  final int downTotal;

  /// False when the core has no traffic-counting engine in this
  /// session (bridge.Stats.available): counters are then unknown, not
  /// genuinely zero, and the UI must not present them as 0 B/s.
  final bool available;

  factory CoreStats.fromJson(Map<String, dynamic> json) {
    int v(List<String> keys) {
      for (final key in keys) {
        final value = json[key];
        if (value is num) return value.toInt();
      }
      return 0;
    }

    return CoreStats(
      upBps: v(<String>['uplink_bps', 'upBps']),
      downBps: v(<String>['downlink_bps', 'downBps']),
      upTotal: v(<String>['uplink_bytes', 'upTotal']),
      downTotal: v(<String>['downlink_bytes', 'downTotal']),
      available: json['available'] as bool? ?? true,
    );
  }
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

/// Decodes one core JSON envelope:
/// `{"ok":true,"data":...}` / `{"ok":false,"error":{"code","message"}}`.
/// Payloads without an envelope are returned as-is (older/native shims that
/// already unwrapped). Throws [CoreUnavailableException] with the core's
/// structured code on `ok:false`.
Object? decodeCoreEnvelope(Object? value) {
  Object? decoded = value;
  if (value is String) {
    if (value.trim().isEmpty) {
      throw const CoreUnavailableException(
        'bad_response',
        'Core returned an empty payload.',
      );
    }
    try {
      decoded = jsonDecode(value);
    } on FormatException {
      throw const CoreUnavailableException(
        'bad_response',
        'Core returned a non-JSON payload.',
      );
    }
  }
  if (decoded is Map && decoded.containsKey('ok')) {
    if (decoded['ok'] == true) return decoded['data'];
    final error = decoded['error'];
    if (error is Map) {
      throw CoreUnavailableException(
        '${error['code'] ?? 'core_error'}',
        '${error['message'] ?? 'core call failed'}',
      );
    }
    throw const CoreUnavailableException('core_error', 'core call failed');
  }
  return decoded;
}

Map<String, dynamic> coreDataMap(Object? value) {
  final data = decodeCoreEnvelope(value);
  if (data is Map) return data.map((k, v) => MapEntry('$k', v));
  throw const CoreUnavailableException(
    'bad_response',
    'Core returned a non-object JSON payload.',
  );
}

/// Parses a probe payload. The core returns
/// `{"mode":..., "results":[{name,server,port,protocol,delay_ms,error}]}` or,
/// for gaming mode, `{"mode":"gaming","stability":[{name,rtt_ms,jitter_ms,
/// loss_pct,ok,...}]}`. Results are matched back to [requested] nodes by
/// order (the core preserves input order), falling back to server:port.
List<ProbeResult> parseProbeResults(
  Object? value,
  List<Map<String, dynamic>> requested,
) {
  final data = decodeCoreEnvelope(value);
  List<dynamic> rows;
  if (data is List) {
    rows = data;
  } else if (data is Map) {
    final raw = data['results'] ?? data['stability'];
    rows = raw is List ? raw : const <dynamic>[];
  } else {
    throw const CoreUnavailableException(
      'bad_response',
      'Core returned an invalid probe payload.',
    );
  }
  final results = <ProbeResult>[];
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    if (row is! Map) continue;
    final m = row.map((k, v) => MapEntry('$k', v));
    var id = '${m['id'] ?? ''}';
    if (id.isEmpty && i < requested.length) {
      id = '${requested[i]['id'] ?? ''}';
    }
    if (id.isEmpty) {
      for (final node in requested) {
        if ('${node['server']}' == '${m['server']}' &&
            '${node['port']}' == '${m['port']}') {
          id = '${node['id'] ?? ''}';
          break;
        }
      }
    }
    final delay = (m['delay_ms'] ?? m['rtt_ms'] ?? m['ms']) as num?;
    final error = m['error'] as String?;
    final okFlag = m['ok'] as bool?;
    final failed =
        error != null || okFlag == false || (delay != null && delay < 0);
    results.add(
      ProbeResult(
        id: id,
        ms: failed || delay == null ? null : delay.round(),
        jitterMs: (m['jitter_ms'] ?? m['jitterMs']) is num
            ? ((m['jitter_ms'] ?? m['jitterMs']) as num).toDouble()
            : null,
        lossPct: (m['loss_pct'] ?? m['lossPct']) is num
            ? ((m['loss_pct'] ?? m['lossPct']) as num).toDouble()
            : null,
        error: failed ? (error ?? 'probe_failed') : null,
        errorKind: m['error_kind'] as String?,
      ),
    );
  }
  return results;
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
    return ImportResult.fromJson(coreDataMap(result));
  }

  @override
  Future<BuildConfigResult> buildConfig(
    Map<String, dynamic> settings,
  ) async {
    final result = await _invoke(
      'buildConfig',
      <String, dynamic>{'settingsJson': jsonEncode(settings)},
    );
    return BuildConfigResult.fromJson(coreDataMap(result));
  }

  @override
  Future<void> start(String configJson) async {
    decodeCoreEnvelope(
      await _invoke('start', <String, dynamic>{'configJson': configJson}),
    );
  }

  @override
  Future<void> stop() async {
    decodeCoreEnvelope(await _invoke('stop'));
  }

  @override
  Future<void> switchNode(String tag) async {
    decodeCoreEnvelope(
      await _invoke('switchNode', <String, dynamic>{'tag': tag}),
    );
  }

  @override
  Future<CoreStatus> status() async =>
      CoreStatus.fromJson(coreDataMap(await _invoke('status')));

  @override
  Future<List<ProbeResult>> probe(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind,
  ) async {
    final result = await _invoke('probe', <String, dynamic>{
      'nodesJson': jsonEncode(nodes),
      'kind': kind.name,
    });
    return parseProbeResults(result, nodes);
  }

  @override
  Future<CoreStats> stats() async =>
      CoreStats.fromJson(coreDataMap(await _invoke('stats')));

  @override
  Future<Map<String, dynamic>> registerWarp() async =>
      coreDataMap(await _invoke('registerWarp'));
}

typedef _UniGateUnaryNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _UniGateUnary = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _UniGateNullaryNative = Pointer<Utf8> Function();
typedef _UniGateNullary = Pointer<Utf8> Function();
typedef _UniGateFreeNative = Void Function(Pointer<Utf8>);
typedef _UniGateFree = void Function(Pointer<Utf8>);

/// Desktop bridge over the Go c-shared library (`core/cmd/unigate-core`,
/// `UniGate*` exports returning heap-allocated JSON-envelope C strings that
/// must be released with `UniGateFree`).
///
/// Library lookup order: explicit [libraryPath], then next to the
/// executable (`unigate.dll` / `unigate_core.dll` on Windows,
/// `libunigate.so` / `libunigate_core.so` on Linux,
/// `libunigate.dylib` / `libunigate_core.dylib` on macOS), then the bare
/// library name via the OS loader. A missing library yields a structured
/// `dll_missing` error; a library without the expected exports yields
/// `core_unavailable`.
///
/// Calls are synchronous FFI calls wrapped in futures. Long calls (probe,
/// subscription fetch inside parseImport, WARP registration) therefore block
/// the calling isolate for their duration; this matches the gomobile
/// behaviour on Android where the MethodChannel handler offloads to a
/// background executor instead.
class FfiCoreBridge implements CoreBridge {
  FfiCoreBridge({String? libraryPath, String? executableDir})
      : _libraryPath = libraryPath,
        _executableDir = executableDir;

  final String? _libraryPath;
  final String? _executableDir;
  DynamicLibrary? _library;
  _UniGateFree? _free;

  static List<String> libraryFileNames() {
    if (Platform.isWindows) return <String>['unigate.dll', 'unigate_core.dll'];
    if (Platform.isMacOS) {
      return <String>['libunigate.dylib', 'libunigate_core.dylib'];
    }
    return <String>['libunigate.so', 'libunigate_core.so'];
  }

  List<String> _candidates() {
    final explicit = _libraryPath;
    if (explicit != null && explicit.isNotEmpty) return <String>[explicit];
    final names = libraryFileNames();
    final exeDir = _executableDir ?? p.dirname(Platform.resolvedExecutable);
    return <String>[
      for (final name in names) p.join(exeDir, name),
      ...names,
    ];
  }

  DynamicLibrary _load() {
    final existing = _library;
    if (existing != null) return existing;
    final candidates = _candidates();
    for (final candidate in candidates) {
      try {
        final library = DynamicLibrary.open(candidate);
        _library = library;
        return library;
      } on Object {
        continue;
      }
    }
    throw CoreUnavailableException(
      'dll_missing',
      'Native core library was not found (looked for '
          '${candidates.join(', ')}). Build it with '
          'scripts/build_windows_core.ps1 (Windows) or '
          'scripts/build-core.sh shared, and place it next to the app '
          'executable.',
    );
  }

  T _lookup<T>(String symbol, T Function(DynamicLibrary library) resolve) {
    try {
      return resolve(_load());
    } on ArgumentError {
      throw CoreUnavailableException(
        'core_unavailable',
        'Native core library does not export $symbol; rebuild the core '
            'with -tags "unigate_cshared unigate_desktop with_singbox '
            'with_quic with_wireguard with_utls".',
      );
    }
  }

  _UniGateUnary _unary(String symbol) => _lookup<_UniGateUnary>(
        symbol,
        (library) =>
            library.lookupFunction<_UniGateUnaryNative, _UniGateUnary>(symbol),
      );

  _UniGateNullary _nullary(String symbol) => _lookup<_UniGateNullary>(
        symbol,
        (library) => library
            .lookupFunction<_UniGateNullaryNative, _UniGateNullary>(symbol),
      );

  String _takeString(Pointer<Utf8> pointer) {
    if (pointer == nullptr) {
      throw const CoreUnavailableException(
        'bad_response',
        'Core returned a null string.',
      );
    }
    try {
      return pointer.toDartString();
    } finally {
      _free ??= _lookup<_UniGateFree>(
        'UniGateFree',
        (library) => library.lookupFunction<_UniGateFreeNative, _UniGateFree>(
          'UniGateFree',
        ),
      );
      _free!(pointer);
    }
  }

  Object? _callUnary(String symbol, String argument) {
    final fn = _unary(symbol);
    final nativeArgument = argument.toNativeUtf8();
    try {
      return decodeCoreEnvelope(_takeString(fn(nativeArgument)));
    } finally {
      calloc.free(nativeArgument);
    }
  }

  Object? _callNullary(String symbol) {
    final fn = _nullary(symbol);
    return decodeCoreEnvelope(_takeString(fn()));
  }

  Map<String, dynamic> _callUnaryMap(String symbol, String argument) {
    final data = _callUnary(symbol, argument);
    if (data is Map) return data.map((k, v) => MapEntry('$k', v));
    throw const CoreUnavailableException(
      'bad_response',
      'Core returned a non-object JSON payload.',
    );
  }

  Map<String, dynamic> _callNullaryMap(String symbol) {
    final data = _callNullary(symbol);
    if (data is Map) return data.map((k, v) => MapEntry('$k', v));
    throw const CoreUnavailableException(
      'bad_response',
      'Core returned a non-object JSON payload.',
    );
  }

  @override
  Future<ImportResult> parseImport(String raw) async =>
      ImportResult.fromJson(_callUnaryMap('UniGateParseImportJSON', raw));

  @override
  Future<BuildConfigResult> buildConfig(
    Map<String, dynamic> settings,
  ) async =>
      BuildConfigResult.fromJson(
        _callUnaryMap('UniGateBuildConfigJSON', jsonEncode(settings)),
      );

  @override
  Future<void> start(String configJson) async {
    _callUnary('UniGateStart', configJson);
  }

  @override
  Future<void> stop() async {
    _callNullary('UniGateStop');
  }

  @override
  Future<void> switchNode(String tag) async {
    _callUnary('UniGateSwitchNode', tag);
  }

  @override
  Future<CoreStatus> status() async =>
      CoreStatus.fromJson(_callNullaryMap('UniGateStatusJSON'));

  @override
  Future<List<ProbeResult>> probe(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind,
  ) async {
    final payload = jsonEncode(<String, dynamic>{
      'mode': kind.name,
      'nodes': nodes,
    });
    final data = _callUnary('UniGateProbeJSON', payload);
    return parseProbeResults(data, nodes);
  }

  @override
  Future<CoreStats> stats() async =>
      CoreStats.fromJson(_callNullaryMap('UniGateStatsJSON'));

  @override
  Future<Map<String, dynamic>> registerWarp() async =>
      _callUnaryMap('UniGateRegisterWarpJSON', '');
}

CoreBridge createDefaultBridge() {
  if (Platform.isAndroid || Platform.isIOS) return MethodChannelCoreBridge();
  return FfiCoreBridge();
}
