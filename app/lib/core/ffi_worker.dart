import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// Long-lived worker isolate that owns every synchronous `dart:ffi` call
/// into the Go core library.
///
/// Why: the c-shared exports block for their whole duration (probe,
/// subscription fetch inside parseImport, engine start/stop, ...).
/// Calling them from the UI isolate froze the Windows app on connect,
/// node switch and ping. All FFI now runs here; the UI isolate only
/// exchanges small id-correlated messages.
///
/// Protocol (plain sendable maps):
///   worker -> client  {'type': 'ready', 'port': SendPort}
///                     {'type': 'load_error', 'code': c, 'message': m}
///   client -> worker  {'id': int, 'op': String, 'arg': String?}
///   worker -> client  {'id': int, 'ok': true, 'data': decodedJson}
///                     {'id': int, 'ok': false, 'code': c, 'message': m}
///
/// The worker also JSON-decodes the core envelope, so large payloads
/// (subscription imports, built configs) are parsed off the UI isolate;
/// only the decoded object graph crosses back.
///
/// Failure model: each request has a caller-supplied timeout. On timeout
/// the isolate is abandoned and killed and the next request respawns a
/// fresh worker; other in-flight requests fail with
/// `core_worker_restarted` instead of hanging. A worker crash/exit fails
/// in-flight requests with `core_worker_crashed` and likewise respawns
/// lazily. Engine state lives in the DLL's process-wide Go globals, not
/// in the isolate, so a respawned worker reattaches to the same running
/// engine. The one unavoidable risk is killing the isolate while a call
/// holds a Go mutex; timeouts are generous for that reason.

typedef CoreWorkerEntry = void Function(CoreWorkerInit init);

/// Spawn argument. [arg] is an opaque sendable value for test doubles;
/// the production entry ignores it.
class CoreWorkerInit {
  const CoreWorkerInit({
    required this.replyTo,
    this.libraryPath,
    this.executableDir,
    this.arg,
  });

  final SendPort replyTo;
  final String? libraryPath;
  final String? executableDir;
  final Object? arg;
}

class CoreWorkerException implements Exception {
  const CoreWorkerException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'CoreWorker($code): $message';
}

class _Pending {
  _Pending(this.completer, this.timer);

  final Completer<Object?> completer;
  final Timer timer;
}

class CoreWorkerClient {
  CoreWorkerClient({
    required CoreWorkerEntry entry,
    this.libraryPath,
    this.executableDir,
    this.workerArg,
    this.spawnTimeout = const Duration(seconds: 15),
    this.loadErrorCache = const Duration(seconds: 30),
  }) : _entry = entry;

  final CoreWorkerEntry _entry;
  final String? libraryPath;
  final String? executableDir;
  final Object? workerArg;
  final Duration spawnTimeout;

  /// A failed library load (missing DLL / missing symbols) is cached
  /// briefly so a 1s stats poll cannot respawn-loop, then retried so
  /// dropping the DLL next to the executable recovers without restart.
  final Duration loadErrorCache;

  Isolate? _isolate;
  SendPort? _port;
  ReceivePort? _replies;
  ReceivePort? _errors;
  ReceivePort? _exits;
  Future<SendPort>? _starting;
  final Map<int, _Pending> _pending = <int, _Pending>{};
  int _nextId = 0;
  int _generation = 0;
  CoreWorkerException? _cachedLoadError;
  DateTime? _cachedLoadErrorAt;

  /// How many workers have been spawned (test/diagnostic visibility).
  int spawnCount = 0;

  bool get isRunning => _port != null;

  Future<Object?> call(String op, String? arg,
      {required Duration timeout}) async {
    final port = await _ensureWorker();
    final generation = _generation;
    final id = _nextId++;
    final completer = Completer<Object?>();
    final timer = Timer(timeout, () => _onTimeout(generation, id, op, timeout));
    _pending[id] = _Pending(completer, timer);
    port.send(<String, Object?>{'id': id, 'op': op, 'arg': arg});
    return completer.future;
  }

  Future<SendPort> _ensureWorker() {
    final port = _port;
    if (port != null) return Future<SendPort>.value(port);
    final cached = _cachedLoadError;
    final cachedAt = _cachedLoadErrorAt;
    if (cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < loadErrorCache) {
      return Future<SendPort>.error(cached);
    }
    return _starting ??= _spawn().whenComplete(() => _starting = null);
  }

  Future<SendPort> _spawn() async {
    final generation = ++_generation;
    spawnCount++;
    final replies = ReceivePort();
    final errors = ReceivePort();
    final exits = ReceivePort();
    _replies = replies;
    _errors = errors;
    _exits = exits;
    final ready = Completer<SendPort>();
    replies.listen((Object? message) {
      if (generation != _generation) return;
      if (message is! Map) return;
      final type = message['type'];
      if (type == 'ready') {
        final port = message['port'] as SendPort;
        _port = port;
        _cachedLoadError = null;
        _cachedLoadErrorAt = null;
        if (!ready.isCompleted) ready.complete(port);
        return;
      }
      if (type == 'load_error') {
        final error = CoreWorkerException(
          '${message['code'] ?? 'core_unavailable'}',
          '${message['message'] ?? 'Native core failed to load.'}',
        );
        _cachedLoadError = error;
        _cachedLoadErrorAt = DateTime.now();
        if (!ready.isCompleted) ready.completeError(error);
        _teardown(generation, kill: true);
        return;
      }
      final id = message['id'];
      if (id is! int) return;
      final pending = _pending.remove(id);
      if (pending == null) return;
      pending.timer.cancel();
      if (message['ok'] == true) {
        pending.completer.complete(message['data']);
      } else {
        pending.completer.completeError(
          CoreWorkerException(
            '${message['code'] ?? 'core_error'}',
            '${message['message'] ?? 'core call failed'}',
          ),
        );
      }
    });
    errors.listen((Object? message) {
      if (generation != _generation) return;
      final detail = message is List && message.isNotEmpty
          ? '${message.first}'
          : '$message';
      _failAll(
        generation,
        CoreWorkerException(
          'core_worker_crashed',
          'Native core worker crashed: $detail',
        ),
      );
      if (!ready.isCompleted) {
        ready.completeError(
          const CoreWorkerException(
            'core_worker_crashed',
            'Native core worker crashed during startup.',
          ),
        );
      }
    });
    exits.listen((Object? _) {
      if (generation != _generation) return;
      _failAll(
        generation,
        const CoreWorkerException(
          'core_worker_crashed',
          'Native core worker exited unexpectedly.',
        ),
      );
      if (!ready.isCompleted) {
        ready.completeError(
          const CoreWorkerException(
            'core_worker_crashed',
            'Native core worker exited during startup.',
          ),
        );
      }
    });
    try {
      _isolate = await Isolate.spawn<CoreWorkerInit>(
        _entry,
        CoreWorkerInit(
          replyTo: replies.sendPort,
          libraryPath: libraryPath,
          executableDir: executableDir,
          arg: workerArg,
        ),
        onError: errors.sendPort,
        onExit: exits.sendPort,
        errorsAreFatal: false,
        debugName: 'unigate-core-worker',
      );
    } on Object catch (e) {
      _teardown(generation, kill: false);
      throw CoreWorkerException(
        'core_worker_crashed',
        'Could not spawn native core worker: $e',
      );
    }
    try {
      return await ready.future.timeout(spawnTimeout);
    } on TimeoutException {
      _teardown(generation, kill: true);
      throw CoreWorkerException(
        'core_timeout',
        'Native core worker did not start within '
            '${spawnTimeout.inSeconds}s.',
      );
    }
  }

  void _onTimeout(int generation, int id, String op, Duration timeout) {
    if (generation != _generation) return;
    final pending = _pending.remove(id);
    if (pending == null) return;
    pending.completer.completeError(
      CoreWorkerException(
        'core_timeout',
        'Native core call "$op" did not finish within '
            '${timeout.inSeconds}s; the core worker was restarted.',
      ),
    );
    // Abandon + respawn: the blocked FFI call cannot be interrupted
    // cooperatively, so the whole isolate goes. Other in-flight
    // requests fail fast rather than queue behind a dead worker.
    _failAll(
      generation,
      const CoreWorkerException(
        'core_worker_restarted',
        'Native core worker was restarted after a timeout.',
      ),
    );
  }

  void _failAll(int generation, CoreWorkerException error) {
    if (generation != _generation) return;
    final pending = Map<int, _Pending>.of(_pending);
    _pending.clear();
    for (final entry in pending.values) {
      entry.timer.cancel();
      if (!entry.completer.isCompleted) {
        entry.completer.completeError(error);
      }
    }
    _teardown(generation, kill: true);
  }

  void _teardown(int generation, {required bool kill}) {
    if (generation != _generation) return;
    _generation++;
    _port = null;
    if (kill) _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _replies?.close();
    _errors?.close();
    _exits?.close();
    _replies = null;
    _errors = null;
    _exits = null;
  }

  /// Kills the worker and fails in-flight requests. The next [call]
  /// respawns lazily.
  void dispose() {
    _failAll(
      _generation,
      const CoreWorkerException(
        'core_worker_restarted',
        'Native core worker was disposed.',
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Production worker: loads the Go c-shared library and serves FFI calls.
// ---------------------------------------------------------------------------

typedef _UniGateUnaryNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _UniGateUnary = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _UniGateNullaryNative = Pointer<Utf8> Function();
typedef _UniGateNullary = Pointer<Utf8> Function();
typedef _UniGateFreeNative = Void Function(Pointer<Utf8>);
typedef _UniGateFree = void Function(Pointer<Utf8>);

const Map<String, String> _unarySymbols = <String, String>{
  'parseImport': 'UniGateParseImportJSON',
  'buildConfig': 'UniGateBuildConfigJSON',
  'start': 'UniGateStart',
  'switchNode': 'UniGateSwitchNode',
  'probe': 'UniGateProbeJSON',
  'registerWarp': 'UniGateRegisterWarpJSON',
};

const Map<String, String> _nullarySymbols = <String, String>{
  'stop': 'UniGateStop',
  'status': 'UniGateStatusJSON',
  'stats': 'UniGateStatsJSON',
};

List<String> coreLibraryFileNames() {
  if (Platform.isWindows) return <String>['unigate.dll', 'unigate_core.dll'];
  if (Platform.isMacOS) {
    return <String>['libunigate.dylib', 'libunigate_core.dylib'];
  }
  return <String>['libunigate.so', 'libunigate_core.so'];
}

/// Loaded library with every export resolved and validated up front,
/// including `UniGateFree`. The old bridge looked symbols up per call
/// and resolved Free lazily inside the string-release path, so a
/// library without Free leaked every returned string before failing.
class _NativeCore {
  _NativeCore._(this._unary, this._nullary, this._free);

  final Map<String, _UniGateUnary> _unary;
  final Map<String, _UniGateNullary> _nullary;
  final _UniGateFree _free;

  static List<String> _candidates(String? libraryPath, String? executableDir) {
    if (libraryPath != null && libraryPath.isNotEmpty) {
      return <String>[libraryPath];
    }
    final names = coreLibraryFileNames();
    final exeDir = executableDir ?? p.dirname(Platform.resolvedExecutable);
    return <String>[
      for (final name in names) p.join(exeDir, name),
      ...names,
    ];
  }

  static _NativeCore load(String? libraryPath, String? executableDir) {
    final candidates = _candidates(libraryPath, executableDir);
    DynamicLibrary? library;
    String? loadedFrom;
    final loadErrors = <String>[];
    var anyFileExisted = false;
    for (final candidate in candidates) {
      final isPath = candidate.contains('/') || candidate.contains(r'\');
      if (isPath && !File(candidate).existsSync()) continue;
      anyFileExisted = true;
      try {
        library = DynamicLibrary.open(candidate);
        loadedFrom = candidate;
        break;
      } on Object catch (e) {
        loadErrors.add('$candidate: $e');
      }
    }
    if (library == null) {
      if (!anyFileExisted) {
        throw CoreWorkerException(
          'dll_missing',
          'Native core library was not found (looked for '
              '${candidates.join(', ')}). Build it with '
              'scripts/build_windows_core.ps1 (Windows) or '
              'scripts/build-core.sh shared, and place it next to the '
              'app executable.',
        );
      }
      throw CoreWorkerException(
        'dll_load_failed',
        'Native core library exists but could not be loaded '
            '(${loadErrors.join('; ')}). This usually means a wrong '
            'architecture build or a missing runtime dependency.',
      );
    }
    final missing = <String>[];
    final unary = <String, _UniGateUnary>{};
    final nullary = <String, _UniGateNullary>{};
    _UniGateFree? free;
    for (final entry in _unarySymbols.entries) {
      try {
        unary[entry.key] = library
            .lookupFunction<_UniGateUnaryNative, _UniGateUnary>(entry.value);
      } on ArgumentError {
        missing.add(entry.value);
      }
    }
    for (final entry in _nullarySymbols.entries) {
      try {
        nullary[entry.key] =
            library.lookupFunction<_UniGateNullaryNative, _UniGateNullary>(
                entry.value);
      } on ArgumentError {
        missing.add(entry.value);
      }
    }
    try {
      free = library
          .lookupFunction<_UniGateFreeNative, _UniGateFree>('UniGateFree');
    } on ArgumentError {
      missing.add('UniGateFree');
    }
    if (missing.isNotEmpty || free == null) {
      throw CoreWorkerException(
        'core_unavailable',
        'Native core library $loadedFrom does not export '
            '${missing.join(', ')}; rebuild the core with '
            '-tags "unigate_cshared unigate_desktop with_singbox '
            'with_quic with_wireguard with_utls".',
      );
    }
    return _NativeCore._(unary, nullary, free);
  }

  /// The single release path for core-owned strings: copy out, then
  /// always free exactly once, even if decoding the copy throws.
  String _takeString(Pointer<Utf8> pointer) {
    if (pointer == nullptr) {
      throw const CoreWorkerException(
        'bad_response',
        'Core returned a null string.',
      );
    }
    try {
      return pointer.toDartString();
    } finally {
      _free(pointer);
    }
  }

  String call(String op, String? arg) {
    final unary = _unary[op];
    if (unary != null) {
      final nativeArg = (arg ?? '').toNativeUtf8();
      try {
        return _takeString(unary(nativeArg));
      } finally {
        calloc.free(nativeArg);
      }
    }
    final nullary = _nullary[op];
    if (nullary != null) return _takeString(nullary());
    throw CoreWorkerException('core_error', 'Unknown core operation "$op".');
  }
}

/// Decodes one core JSON envelope in the worker so large payloads never
/// parse on the UI isolate. Mirrors `decodeCoreEnvelope` in
/// core_bridge.dart (kept separate to avoid an import cycle).
Object? _decodeEnvelope(String payload) {
  if (payload.trim().isEmpty) {
    throw const CoreWorkerException(
      'bad_response',
      'Core returned an empty payload.',
    );
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(payload);
  } on FormatException {
    throw const CoreWorkerException(
      'bad_response',
      'Core returned a non-JSON payload.',
    );
  }
  if (decoded is Map && decoded.containsKey('ok')) {
    if (decoded['ok'] == true) return decoded['data'];
    final error = decoded['error'];
    if (error is Map) {
      throw CoreWorkerException(
        '${error['code'] ?? 'core_error'}',
        '${error['message'] ?? 'core call failed'}',
      );
    }
    throw const CoreWorkerException('core_error', 'core call failed');
  }
  return decoded;
}

/// Top-level entry point for the production FFI worker isolate.
void ffiCoreWorkerMain(CoreWorkerInit init) {
  final _NativeCore core;
  try {
    core = _NativeCore.load(init.libraryPath, init.executableDir);
  } on CoreWorkerException catch (e) {
    init.replyTo.send(<String, Object?>{
      'type': 'load_error',
      'code': e.code,
      'message': e.message,
    });
    return;
  }
  final requests = ReceivePort();
  init.replyTo.send(<String, Object?>{
    'type': 'ready',
    'port': requests.sendPort,
  });
  requests.listen((Object? message) {
    if (message is! Map) return;
    final id = message['id'];
    final op = '${message['op'] ?? ''}';
    final arg = message['arg'] as String?;
    try {
      final data = _decodeEnvelope(core.call(op, arg));
      init.replyTo.send(<String, Object?>{
        'id': id,
        'ok': true,
        'data': data,
      });
    } on CoreWorkerException catch (e) {
      init.replyTo.send(<String, Object?>{
        'id': id,
        'ok': false,
        'code': e.code,
        'message': e.message,
      });
    } on Object catch (e) {
      init.replyTo.send(<String, Object?>{
        'id': id,
        'ok': false,
        'code': 'core_error',
        'message': '$e',
      });
    }
  });
}
