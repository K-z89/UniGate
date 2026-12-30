import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:unigate/core/core_bridge.dart';
import 'package:unigate/core/database.dart';
import 'package:unigate/core/models.dart';
import 'package:unigate/core/providers.dart';
import 'package:unigate/core/secure_store.dart';

class _FakeSecureStore extends SecureStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _FakeBridge implements CoreBridge {
  Object? startError;
  String? startDiagnostics = 'generation=1 core_start=+10ms running=+12ms';
  int startCalls = 0;
  int stopCalls = 0;
  Completer<String?>? startGate;

  @override
  Future<ImportResult> parseImport(String raw) async => const ImportResult(
        type: 'uri',
        nodes: <ImportedNode>[],
        mtproto: <ImportedMtProto>[],
        subscription: SubscriptionInfo(),
      );

  @override
  Future<BuildConfigResult> buildConfig(Map<String, dynamic> settings) async =>
      const BuildConfigResult(
        config: '{"outbounds":[]}',
        warnings: <CoreWarning>[],
        activeTag: 'node-1',
      );

  @override
  Future<String?> start(String configJson) async {
    startCalls++;
    if (startGate != null) return startGate!.future;
    final error = startError;
    if (error != null) throw error;
    return startDiagnostics;
  }

  @override
  Future<void> stop() async => stopCalls++;

  @override
  Future<void> switchNode(String tag) async {}

  @override
  Future<CoreStatus> status() async => const CoreStatus(running: false);

  @override
  Future<List<ProbeResult>> probe(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind,
  ) async =>
      const <ProbeResult>[];

  @override
  Future<CoreStats> stats() async => const CoreStats(available: false);

  @override
  Future<Map<String, dynamic>> registerWarp() async => <String, dynamic>{};
}

const _node = NodeProfile(
  id: 'node-1',
  profileId: 'profile-1',
  name: 'Germany 1',
  protocol: 'vless',
  server: 'de.example.com',
  port: 443,
  secretKey: 'node:node-1',
);

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late AppDatabase db;
  late _FakeSecureStore secure;
  late _FakeBridge bridge;

  ProviderContainer makeContainer() => ProviderContainer(
        overrides: <Override>[
          databaseProvider.overrideWithValue(db),
          secureStoreProvider.overrideWithValue(secure),
          coreBridgeProvider.overrideWithValue(bridge),
        ],
      );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('unigate_connect_');
    db = AppDatabase(
      factory: databaseFactoryFfi,
      path: '${tempDir.path}/unigate.db',
    );
    secure = _FakeSecureStore()
      ..values['node:node-1'] =
          'vless://11111111-2222-3333-4444-555555555555@de.example.com:443#DE';
    bridge = _FakeBridge();
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  test('connect success surfaces step diagnostics and clears busy', () async {
    final container = makeContainer();
    addTearDown(container.dispose);
    await container.read(settingsProvider.notifier).ready;
    await container.read(connectionProvider.notifier).connect(_node);

    final state = container.read(connectionProvider);
    expect(state.running, isTrue);
    expect(state.busy, isFalse);
    expect(state.error, isNull);
    final log = container.read(diagnosticsLogProvider).entries.join('\n');
    expect(log, contains('connect step=build_config'));
    expect(log, contains('connect step=core_start'));
    expect(log, contains('connect diagnostics: generation=1'));
    expect(log, contains('connected tag=node-1'));
  });

  test('connect failure is structured, logged with step, never busy',
      () async {
    bridge.startError = const CoreUnavailableException(
      'core_start_failed',
      'creating sing-box instance: create network monitor: netlink banned',
      diagnostics: 'generation=2 tun_established=+5ms error=core_start_failed',
    );
    final container = makeContainer();
    addTearDown(container.dispose);
    await container.read(settingsProvider.notifier).ready;
    await container.read(connectionProvider.notifier).connect(_node);

    final state = container.read(connectionProvider);
    expect(state.running, isFalse);
    expect(state.busy, isFalse);
    expect(state.error, startsWith('core_start_failed: '));
    final log = container.read(diagnosticsLogProvider).entries.join('\n');
    expect(log, contains('connect failed step=core_start'));
    expect(log, contains('code=core_start_failed'));
    expect(log, contains('connect diagnostics: generation=2'));
  });

  test('second connect while busy is ignored, not queued', () async {
    bridge.startGate = Completer<String?>();
    final container = makeContainer();
    addTearDown(container.dispose);
    await container.read(settingsProvider.notifier).ready;
    final first = container.read(connectionProvider.notifier).connect(_node);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(container.read(connectionProvider).busy, isTrue);
    await container.read(connectionProvider.notifier).connect(_node);
    expect(bridge.startCalls, 1);
    bridge.startGate!.complete('generation=3 running=+1ms');
    await first;
    expect(container.read(connectionProvider).running, isTrue);
    expect(container.read(connectionProvider).busy, isFalse);
  });
}
