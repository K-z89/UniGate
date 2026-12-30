import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'ffi_worker.dart';
import 'models.dart';

export 'ffi_worker.dart' show CoreWorkerEntry, CoreWorkerInit;

enum ProbeKind { tcp, real, gaming }

class CoreUnavailableException implements Exception {
  const CoreUnavailableException(this.code, this.message, {this.diagnostics});

  final String code;
  final String message;

  /// Connect step diagnostics from the platform layer (stage timings
  /// and the stuck/failed step), when available. Surfaced verbatim
  /// in the Diagnostics log; contains no secrets.
  final String? diagnostics;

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
    this.lastStartMs,
    this.lastStartDegraded = false,
    this.lastErrorCode,
    this.lastError,
  });

  final bool running;
  final bool engineReady;
  final String? activeTag;
  final DateTime? since;

  /// Connect diagnostics from the core's last start attempt.
  final int? lastStartMs;
  final bool lastStartDegraded;
  final String? lastErrorCode;
  final String? lastError;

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
      lastStartMs: (json['last_start_ms'] as num?)?.toInt(),
      lastStartDegraded: json['last_start_degraded'] as bool? ?? false,
      lastErrorCode: json['last_error_code'] as String?,
      lastError: json['last_error'] as String?,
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

/// Optional capability: probe in chunks, reporting each chunk's results
/// as they land so the UI updates progressively instead of waiting for
/// the slowest node in the whole list. Implemented by the desktop FFI
/// bridge; the Android MethodChannel bridge deliberately does not
/// implement it (its handler already offloads natively), and callers
/// fall back to [CoreBridge.probe].
abstract class ChunkedProbeBridge {
  Future<List<ProbeResult>> probeChunked(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind, {
    required void Function(List<ProbeResult> chunkResults) onProgress,
  });
}

abstract class CoreBridge {
  Future<ImportResult> parseImport(String raw);
  Future<BuildConfigResult> buildConfig(Map<String, dynamic> settings);
  /// Starts the core; returns platform connect diagnostics (stage
  /// timings) when the platform provides them.
  Future<String?> start(String configJson);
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
      throw CoreUnavailableException(
        e.code,
        e.message ?? e.code,
        diagnostics: e.details is String ? e.details as String : null,
      );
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
  Future<String?> start(String configJson) async {
    final result =
        await _invoke('start', <String, dynamic>{'configJson': configJson});
    // Android returns the connect step diagnostics string; older
    // shims return an envelope/null.
    if (result is String && result.isNotEmpty) return result;
    decodeCoreEnvelope(result);
    return null;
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

/// Per-operation timeouts for the FFI worker. Generous on purpose: a
/// timeout kills and respawns the worker isolate, and killing it while
/// a call holds a Go mutex is the one unrecoverable-ish path, so these
/// only fire when the core is genuinely wedged.
class CoreTimeouts {
  const CoreTimeouts({
    this.parseImport = const Duration(seconds: 90),
    this.buildConfig = const Duration(seconds: 20),
    this.start = const Duration(seconds: 45),
    this.stop = const Duration(seconds: 20),
    this.switchNode = const Duration(seconds: 15),
    this.status = const Duration(seconds: 5),
    this.probeChunk = const Duration(seconds: 60),
    this.stats = const Duration(seconds: 3),
    this.registerWarp = const Duration(seconds: 90),
  });

  final Duration parseImport;
  final Duration buildConfig;
  final Duration start;
  final Duration stop;
  final Duration switchNode;
  final Duration status;
  final Duration probeChunk;
  final Duration stats;
  final Duration registerWarp;
}

/// Desktop bridge over the Go c-shared library (`core/cmd/unigate-core`,
/// `UniGate*` exports), executed in a dedicated long-lived worker
/// isolate (see ffi_worker.dart). No FFI call ever runs on the UI
/// isolate; requests are id-correlated, each op has a timeout, and a
/// timeout/crash abandons and respawns the worker. Engine state lives
/// in the DLL's process-wide globals, so respawn reattaches to the
/// running engine instead of resetting it.
///
/// Library lookup (inside the worker): explicit [libraryPath], then
/// next to the executable (`unigate.dll` / `unigate_core.dll` on
/// Windows, `libunigate.so` / `libunigate_core.so` on Linux,
/// `libunigate.dylib` / `libunigate_core.dylib` on macOS), then the
/// bare library name via the OS loader. Missing file => `dll_missing`;
/// present but unloadable => `dll_load_failed`; missing exports
/// (validated up front, including `UniGateFree`) => `core_unavailable`.
class FfiCoreBridge implements CoreBridge, ChunkedProbeBridge {
  FfiCoreBridge({
    String? libraryPath,
    String? executableDir,
    CoreWorkerEntry? workerEntry,
    Object? workerArg,
    this.timeouts = const CoreTimeouts(),
    this.probeChunkSize = 16,
  }) : _worker = CoreWorkerClient(
          entry: workerEntry ?? ffiCoreWorkerMain,
          libraryPath: libraryPath,
          executableDir: executableDir,
          workerArg: workerArg,
        );

  final CoreWorkerClient _worker;
  final CoreTimeouts timeouts;

  /// Nodes per probe request. Small enough that a stats/status call
  /// queued between chunks waits at most one chunk, large enough that
  /// per-request overhead stays negligible.
  final int probeChunkSize;

  Future<CoreStats>? _statsInFlight;

  /// Diagnostic/test visibility into worker respawns.
  int get workerSpawnCount => _worker.spawnCount;

  static List<String> libraryFileNames() => coreLibraryFileNames();

  void dispose() => _worker.dispose();

  Future<Object?> _call(String op, String? arg, Duration timeout) async {
    try {
      return await _worker.call(op, arg, timeout: timeout);
    } on CoreWorkerException catch (e) {
      throw CoreUnavailableException(e.code, e.message);
    }
  }

  Future<Map<String, dynamic>> _callMap(
    String op,
    String? arg,
    Duration timeout,
  ) async {
    final data = await _call(op, arg, timeout);
    if (data is Map) return data.map((k, v) => MapEntry('$k', v));
    throw const CoreUnavailableException(
      'bad_response',
      'Core returned a non-object JSON payload.',
    );
  }

  @override
  Future<ImportResult> parseImport(String raw) async => ImportResult.fromJson(
        await _callMap('parseImport', raw, timeouts.parseImport),
      );

  @override
  Future<BuildConfigResult> buildConfig(
    Map<String, dynamic> settings,
  ) async =>
      BuildConfigResult.fromJson(
        await _callMap(
          'buildConfig',
          jsonEncode(settings),
          timeouts.buildConfig,
        ),
      );

  @override
  Future<String?> start(String configJson) async {
    final data = await _call('start', configJson, timeouts.start);
    if (data is Map) {
      final status =
          CoreStatus.fromJson(data.map((k, v) => MapEntry('$k', v)));
      return 'core_start_ms=${status.lastStartMs} '
          'degraded=${status.lastStartDegraded}';
    }
    return null;
  }

  @override
  Future<void> stop() async {
    await _call('stop', null, timeouts.stop);
  }

  @override
  Future<void> switchNode(String tag) async {
    await _call('switchNode', tag, timeouts.switchNode);
  }

  @override
  Future<CoreStatus> status() async => CoreStatus.fromJson(
        await _callMap('status', null, timeouts.status),
      );

  @override
  Future<List<ProbeResult>> probe(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind,
  ) =>
      probeChunked(nodes, kind, onProgress: (_) {});

  /// Sends one chunk at a time and reports each chunk as it lands.
  /// Sequential chunks (not all queued at once) are what let stats and
  /// status calls interleave between chunks instead of waiting behind
  /// the entire probe list in the worker's FIFO.
  @override
  Future<List<ProbeResult>> probeChunked(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind, {
    required void Function(List<ProbeResult> chunkResults) onProgress,
  }) async {
    final all = <ProbeResult>[];
    final size = probeChunkSize < 1 ? 1 : probeChunkSize;
    for (var i = 0; i < nodes.length; i += size) {
      final end = i + size > nodes.length ? nodes.length : i + size;
      final chunk = nodes.sublist(i, end);
      final payload = jsonEncode(<String, dynamic>{
        'mode': kind.name,
        'nodes': chunk,
      });
      final data = await _call('probe', payload, timeouts.probeChunk);
      final results = parseProbeResults(data, chunk);
      all.addAll(results);
      onProgress(results);
    }
    return all;
  }

  /// Coalesced: concurrent callers (1s UI poll + session-traffic flush)
  /// share one worker request instead of queueing duplicates behind
  /// long operations.
  @override
  Future<CoreStats> stats() {
    final inFlight = _statsInFlight;
    if (inFlight != null) return inFlight;
    late final Future<CoreStats> future;
    future = () async {
      try {
        return CoreStats.fromJson(
          await _callMap('stats', null, timeouts.stats),
        );
      } finally {
        if (identical(_statsInFlight, future)) _statsInFlight = null;
      }
    }();
    _statsInFlight = future;
    return future;
  }

  @override
  Future<Map<String, dynamic>> registerWarp() =>
      _callMap('registerWarp', '', timeouts.registerWarp);
}

CoreBridge createDefaultBridge() {
  if (Platform.isAndroid || Platform.isIOS) return MethodChannelCoreBridge();
  return FfiCoreBridge();
}
