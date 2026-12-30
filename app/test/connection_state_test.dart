import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:unigate/core/clipboard_detect.dart';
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
  Completer<void>? startGate;
  Completer<void>? stopGate;
  Completer<List<ProbeResult>>? probeGate;
  Object? startError;
  int startCount = 0;
  int stopCount = 0;

  @override
  Future<ImportResult> parseImport(String raw) async => const ImportResult(
        type: 'base64',
        nodes: const <ImportedNode>[
          const ImportedNode(
            id: '',
            name: 'Germany 1',
            protocol: 'vless',
            server: 'de.example.com',
            port: 443,
            raw: 'vless://secret@de.example.com:443#Germany',
          ),
          const ImportedNode(
            id: '',
            name: 'Netherlands 1',
            protocol: 'vless',
            server: 'nl.example.com',
            port: 443,
            raw: 'vless://secret@nl.example.com:443#Netherlands',
          ),
        ],
        mtproto: const <ImportedMtProto>[],
        subscription: const SubscriptionInfo(),
      );

  @override
  Future<BuildConfigResult> buildConfig(Map<String, dynamic> settings) async =>
      const BuildConfigResult(config: '{}', warnings: <CoreWarning>[]);

  @override
  Future<String?> start(String configJson) async {
    startCount++;
    final error = startError;
    if (error != null) throw error;
    await startGate?.future;
    return null;
  }

  @override
  Future<void> stop() async {
    stopCount++;
    await stopGate?.future;
  }

  @override
  Future<void> switchNode(String tag) async {}

  @override
  Future<CoreStatus> status() async => const CoreStatus(running: false);

  @override
  Future<List<ProbeResult>> probe(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind,
  ) async {
    final gate = probeGate;
    if (gate != null) return gate.future;
    return nodes.map((n) => ProbeResult(id: '${n['id']}', ms: 50)).toList();
  }

  @override
  Future<CoreStats> stats() async => const CoreStats(available: false);

  @override
  Future<Map<String, dynamic>> registerWarp() async => <String, dynamic>{};
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(condition(), isTrue);
}

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late AppDatabase db;
  late _FakeSecureStore secure;
  late _FakeBridge bridge;
  late ProviderContainer container;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('unigate_conn_');
    db = AppDatabase(
      factory: databaseFactoryFfi,
      path: '${tempDir.path}/unigate.db',
    );
    secure = _FakeSecureStore();
    bridge = _FakeBridge();
    container = ProviderContainer(
      overrides: <Override>[
        databaseProvider.overrideWithValue(db),
        secureStoreProvider.overrideWithValue(secure),
        coreBridgeProvider.overrideWithValue(bridge),
      ],
    );
    await container.read(settingsProvider.notifier).ready;
  });

  tearDown(() async {
    container.dispose();
    await tempDir.delete(recursive: true);
  });

  Future<NodeProfile> importAndPick() async {
    await container.read(libraryProvider.notifier).importRaw(
        'https://panel.example.com/sub/t', ImportKind.subscriptionUrl);
    return container.read(libraryProvider).nodes.first;
  }

  test('auto-pilot with no nodes surfaces an error, not silence', () async {
    await container.read(connectionProvider.notifier).autoPilotConnect();
    final state = container.read(connectionProvider);
    expect(state.error, 'no_nodes');
    expect(state.busy, isFalse);
    expect(state.lastAttemptAutoPilot, isTrue);
  });

  test('cancel during engine start stops the engine it started', () async {
    final node = await importAndPick();
    bridge.startGate = Completer<void>();
    final attempt = container.read(connectionProvider.notifier).connect(node);
    await _until(() => bridge.startCount == 1);
    var state = container.read(connectionProvider);
    expect(state.phase, ConnectionPhase.connecting);
    expect(state.canCancel, isTrue);
    expect(state.pendingNodeName, node.name);

    container.read(connectionProvider.notifier).cancelConnection();
    state = container.read(connectionProvider);
    expect(state.busy, isFalse);
    expect(state.notice, ConnectionNotice.cancelled);

    bridge.startGate!.complete();
    await attempt;
    state = container.read(connectionProvider);
    expect(state.running, isFalse);
    expect(bridge.stopCount, greaterThanOrEqualTo(1));
  });

  test('cancel during auto-pilot probing never connects', () async {
    await importAndPick();
    bridge.probeGate = Completer<List<ProbeResult>>();
    final attempt =
        container.read(connectionProvider.notifier).autoPilotConnect();
    await _until(
      () => container.read(connectionProvider).phase == ConnectionPhase.probing,
    );
    container.read(connectionProvider.notifier).cancelConnection();
    bridge.probeGate!.complete(const <ProbeResult>[]);
    await attempt;
    expect(bridge.startCount, 0);
    expect(container.read(connectionProvider).running, isFalse);
  });

  test('failed connect keeps the attempt for retry, retry connects', () async {
    final node = await importAndPick();
    bridge.startError = StateError('boom');
    await container.read(connectionProvider.notifier).connect(node);
    var state = container.read(connectionProvider);
    expect(state.error, contains('boom'));
    expect(state.running, isFalse);
    expect(state.lastAttemptNodeId, node.id);

    bridge.startError = null;
    await container.read(connectionProvider.notifier).retryLast();
    state = container.read(connectionProvider);
    expect(state.running, isTrue);
    expect(state.error, isNull);
    expect(state.notice, ConnectionNotice.connected);
  });

  test('disconnect reports its phase and is not cancellable', () async {
    final node = await importAndPick();
    await container.read(connectionProvider.notifier).connect(node);
    expect(container.read(connectionProvider).running, isTrue);

    bridge.stopGate = Completer<void>();
    final attempt = container.read(connectionProvider.notifier).disconnect();
    await _until(
      () =>
          container.read(connectionProvider).phase ==
          ConnectionPhase.disconnecting,
    );
    final state = container.read(connectionProvider);
    expect(state.canCancel, isFalse);
    container.read(connectionProvider.notifier).cancelConnection();
    expect(container.read(connectionProvider).busy, isTrue);

    bridge.stopGate!.complete();
    await attempt;
    final done = container.read(connectionProvider);
    expect(done.running, isFalse);
    expect(done.notice, ConnectionNotice.disconnected);
    // Selection survives for the next connect.
    expect(done.lastAttemptNodeId, node.id);
  });

  test('switching while running reports the switching phase', () async {
    await importAndPick();
    final nodes = container.read(libraryProvider).nodes;
    await container.read(connectionProvider.notifier).connect(nodes.first);
    bridge.startGate = Completer<void>();
    final attempt =
        container.read(connectionProvider.notifier).connect(nodes.last);
    await _until(
      () =>
          container.read(connectionProvider).phase == ConnectionPhase.switching,
    );
    bridge.startGate!.complete();
    await attempt;
    expect(container.read(connectionProvider).running, isTrue);
    expect(
      container.read(settingsProvider).activeNodeId,
      nodes.last.id,
    );
  });
}
