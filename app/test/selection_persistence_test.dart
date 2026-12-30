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
  _FakeBridge(this.importResult);

  ImportResult importResult;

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
  ) async =>
      const <ProbeResult>[];

  @override
  Future<CoreStats> stats() async => const CoreStats(available: false);

  @override
  Future<Map<String, dynamic>> registerWarp() async => <String, dynamic>{};
}

ImportedNode _node(String name, String server) => ImportedNode(
      id: '',
      name: name,
      protocol: 'vless',
      server: server,
      port: 443,
      raw: 'vless://secret@$server:443#$name',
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
    tempDir = await Directory.systemTemp.createTemp('unigate_test_');
    db = AppDatabase(
      factory: databaseFactoryFfi,
      path: '${tempDir.path}/unigate.db',
    );
    secure = _FakeSecureStore();
    bridge = _FakeBridge(
      ImportResult(
        type: 'base64',
        nodes: <ImportedNode>[
          _node('info-node', '127.0.0.1'),
          _node('Germany 1', 'de.example.com'),
          _node('Netherlands 1', 'nl.example.com'),
        ],
        mtproto: const <ImportedMtProto>[],
        subscription: const SubscriptionInfo(),
        subscriptionHost: 'panel.example.com',
      ),
    );
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  test('import auto-selects a node and persists it across restart', () async {
    final first = makeContainer();
    await first.read(settingsProvider.notifier).ready;
    await first.read(libraryProvider.notifier).importRaw(
        'https://panel.example.com/sub/token', ImportKind.subscriptionUrl);

    final library = first.read(libraryProvider);
    expect(library.nodes, hasLength(3));
    // Title falls back to the subscription host, never the first
    // (dummy/info) node name and never the "base64" kind token.
    expect(library.profiles.single.title, 'panel.example.com');
    final selectedId = first.read(settingsProvider).activeNodeId;
    expect(selectedId, isNotNull);
    expect(library.nodeById(selectedId), isNotNull);
    first.dispose();

    // Simulated app restart: fresh providers over the same database.
    final second = makeContainer();
    await second.read(settingsProvider.notifier).ready;
    await second.read(libraryProvider.notifier).reload();
    expect(second.read(settingsProvider).activeNodeId, selectedId);
    expect(
      resolveSelectedNode(
        second.read(libraryProvider),
        second.read(settingsProvider),
      )?.id,
      selectedId,
    );
    second.dispose();
  });

  test('explicit selection survives disconnect state reset and restart',
      () async {
    final first = makeContainer();
    await first.read(settingsProvider.notifier).ready;
    await first.read(libraryProvider.notifier).importRaw(
        'https://panel.example.com/sub/token', ImportKind.subscriptionUrl);
    final target = first
        .read(libraryProvider)
        .nodes
        .firstWhere((n) => n.name == 'Netherlands 1');
    await first.read(settingsProvider.notifier).selectNode(target);
    // Disconnect only resets connection state; selection must remain.
    await first.read(connectionProvider.notifier).disconnect();
    expect(first.read(settingsProvider).activeNodeId, target.id);
    first.dispose();

    final second = makeContainer();
    await second.read(settingsProvider.notifier).ready;
    await second.read(libraryProvider.notifier).reload();
    expect(second.read(settingsProvider).activeNodeId, target.id);
    expect(second.read(settingsProvider).activeProfileId, target.profileId);
    second.dispose();
  });

  test('stale persisted selection is reconciled to an existing node', () async {
    await db.saveSettings(
      const AppSettings(activeNodeId: 'gone', activeProfileId: 'gone-profile'),
    );
    final container = makeContainer();
    await container.read(settingsProvider.notifier).ready;
    await container.read(libraryProvider.notifier).importRaw(
        'https://panel.example.com/sub/token', ImportKind.subscriptionUrl);
    final settings = container.read(settingsProvider);
    expect(settings.activeNodeId, isNot('gone'));
    expect(
      container.read(libraryProvider).nodeById(settings.activeNodeId),
      isNotNull,
    );
    container.dispose();
  });

  test('deleting the selected profile reselects, then clears', () async {
    final container = makeContainer();
    await container.read(settingsProvider.notifier).ready;
    await container.read(libraryProvider.notifier).importRaw(
        'https://panel.example.com/sub/token', ImportKind.subscriptionUrl);
    expect(container.read(settingsProvider).activeNodeId, isNotNull);
    await container
        .read(libraryProvider.notifier)
        .deleteProfile(container.read(libraryProvider).profiles.single);
    expect(container.read(libraryProvider).nodes, isEmpty);
    expect(container.read(settingsProvider).activeNodeId, isNull);
    expect(container.read(settingsProvider).activeProfileId, isNull);
    container.dispose();
  });

  test('subscription refresh keeps selection on the same node identity',
      () async {
    final container = makeContainer();
    await container.read(settingsProvider.notifier).ready;
    await container.read(libraryProvider.notifier).importRaw(
        'https://panel.example.com/sub/token', ImportKind.subscriptionUrl);
    final target = container
        .read(libraryProvider)
        .nodes
        .firstWhere((n) => n.name == 'Netherlands 1');
    await container.read(settingsProvider.notifier).selectNode(target);

    // Refresh returns the same nodes in a different order; positional
    // ids change meaning, selection must follow the node identity.
    bridge.importResult = ImportResult(
      type: 'base64',
      nodes: <ImportedNode>[
        _node('Netherlands 1', 'nl.example.com'),
        _node('Germany 1', 'de.example.com'),
      ],
      mtproto: const <ImportedMtProto>[],
      subscription: const SubscriptionInfo(total: 1000, download: 10),
      subscriptionHost: 'panel.example.com',
    );
    await container
        .read(libraryProvider.notifier)
        .refreshSubscription(container.read(libraryProvider).profiles.single);

    final settings = container.read(settingsProvider);
    final selected =
        container.read(libraryProvider).nodeById(settings.activeNodeId);
    expect(selected?.name, 'Netherlands 1');
    container.dispose();
  });

  test('settings mutation before load does not clobber stored selection',
      () async {
    await db.saveSettings(
      const AppSettings(activeNodeId: 'node-9', localeChoice: 'fa'),
    );
    final container = makeContainer();
    // Mutate immediately, before the async load completes.
    await container
        .read(settingsProvider.notifier)
        .mutate((s) => s.copyWith(gamingEnabled: true));
    final settings = container.read(settingsProvider);
    expect(settings.activeNodeId, 'node-9');
    expect(settings.localeChoice, 'fa');
    expect(settings.gamingEnabled, isTrue);
    final stored = await db.loadSettings();
    expect(stored.activeNodeId, 'node-9');
    expect(stored.gamingEnabled, isTrue);
    container.dispose();
  });
}
