import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:unigate/core/async_utils.dart';
import 'package:unigate/core/clipboard_detect.dart';
import 'package:unigate/core/core_bridge.dart';
import 'package:unigate/core/database.dart';
import 'package:unigate/core/providers.dart';
import 'package:unigate/core/secure_store.dart';

class _CountingSecureStore extends SecureStore {
  final Map<String, String> values = <String, String>{};
  int reads = 0;
  int writes = 0;
  int inFlight = 0;
  int maxInFlight = 0;

  Future<T> _track<T>(Future<T> Function() op) async {
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      return await op();
    } finally {
      inFlight--;
    }
  }

  @override
  Future<void> write(String key, String value) => _track(() async {
        writes++;
        values[key] = value;
      });

  @override
  Future<String?> read(String key) => _track(() async {
        reads++;
        return values[key];
      });

  @override
  Future<void> delete(String key) => _track(() async {
        values.remove(key);
      });
}

class _FakeBridge implements CoreBridge {
  _FakeBridge(this.importResult);

  ImportResult importResult;
  int probeCalls = 0;

  @override
  Future<ImportResult> parseImport(String raw) async => importResult;

  @override
  Future<BuildConfigResult> buildConfig(Map<String, dynamic> settings) async =>
      const BuildConfigResult(config: '{}', warnings: <CoreWarning>[]);

  @override
  Future<String?> start(String configJson) async => null;

  @override
  Future<void> stop() async {}

  @override
  Future<void> switchNode(String tag) async {}

  @override
  Future<CoreStatus> status() async => const CoreStatus(running: false);

  @override
  Future<List<ProbeResult>> probe(
    List<Map<String, dynamic>> nodes,
    ProbeKind kind,
  ) async {
    probeCalls++;
    return nodes
        .map((node) => ProbeResult(id: '${node['id']}', ms: 12))
        .toList();
  }

  @override
  Future<CoreStats> stats() async => const CoreStats(available: false);

  @override
  Future<Map<String, dynamic>> registerWarp() async => <String, dynamic>{};
}

void main() {
  sqfliteFfiInit();

  test('mapBounded caps concurrency and preserves order', () async {
    var inFlight = 0;
    var maxInFlight = 0;
    final results = await mapBounded<int, int>(
      List<int>.generate(50, (i) => i),
      8,
      (item, index) async {
        inFlight++;
        if (inFlight > maxInFlight) maxInFlight = inFlight;
        await Future<void>.delayed(const Duration(milliseconds: 1));
        inFlight--;
        return item * 2;
      },
    );
    expect(results, List<int>.generate(50, (i) => i * 2));
    expect(maxInFlight, lessThanOrEqualTo(8));
    expect(maxInFlight, greaterThan(1));
  });

  group('import + probe preparation', () {
    late Directory tempDir;
    late AppDatabase db;
    late _CountingSecureStore secure;
    late _FakeBridge bridge;
    late ProviderContainer container;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('unigate_perf_');
      db = AppDatabase(
        factory: databaseFactoryFfi,
        path: '${tempDir.path}/unigate.db',
      );
      secure = _CountingSecureStore();
      bridge = _FakeBridge(
        ImportResult(
          type: 'base64',
          nodes: <ImportedNode>[
            for (var i = 0; i < 100; i++)
              ImportedNode(
                id: '',
                name: 'node-$i',
                protocol: 'vless',
                server: 's$i.example.com',
                port: 443,
                raw: 'vless://secret@s$i.example.com:443#node-$i',
                nodeJson: <String, dynamic>{
                  'name': 'node-$i',
                  'protocol': 'vless',
                  'server': 's$i.example.com',
                  'port': 443,
                  'uuid': 'uuid-$i',
                },
              ),
          ],
          mtproto: const <ImportedMtProto>[],
        ),
      );
      container = ProviderContainer(
        overrides: <Override>[
          databaseProvider.overrideWithValue(db),
          secureStoreProvider.overrideWithValue(secure),
          coreBridgeProvider.overrideWithValue(bridge),
        ],
      );
      addTearDown(container.dispose);
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('large import batches DB rows and bounds secure writes', () async {
      await container.read(settingsProvider.notifier).ready;
      final count = await container.read(libraryProvider.notifier).importRaw(
          'https://panel.example.com/sub/token', ImportKind.subscriptionUrl);
      expect(count, 100);
      final nodes = await db.nodes();
      expect(nodes.length, 100);
      expect(secure.writes, 101, reason: '100 node secrets + subscription URL');
      expect(secure.maxInFlight, lessThanOrEqualTo(secureStoreConcurrency));
      expect(secure.maxInFlight, greaterThan(1),
          reason: 'secure writes must not be serial');
      expect(
        secure.values[nodes.first.secretKey],
        contains('"uuid"'),
        reason: 'full node JSON stored, encoded off the UI isolate',
      );
    });

    test('probe preparation caches payloads until invalidated', () async {
      await container.read(settingsProvider.notifier).ready;
      await container.read(libraryProvider.notifier).importRaw(
          'https://panel.example.com/sub/token', ImportKind.subscriptionUrl);
      final nodes = container.read(libraryProvider).nodes;
      expect(nodes.length, 100);

      secure.reads = 0;
      final first = await container
          .read(probeProvider.notifier)
          .probeNodes(nodes, ProbeKind.tcp);
      expect(first.length, 100);
      expect(secure.reads, 100);

      secure.reads = 0;
      await container
          .read(probeProvider.notifier)
          .probeNodes(nodes, ProbeKind.tcp);
      expect(secure.reads, 0, reason: 'second probe reuses cached payloads');
      expect(bridge.probeCalls, 2);

      container.read(probeProvider.notifier).invalidateCache();
      secure.reads = 0;
      await container
          .read(probeProvider.notifier)
          .probeNodes(nodes, ProbeKind.tcp);
      expect(secure.reads, 100);
    });
  });
}
