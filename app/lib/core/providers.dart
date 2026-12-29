import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'clipboard_detect.dart';
import 'core_bridge.dart';
import 'database.dart';
import 'log_redact.dart';
import 'models.dart';
import 'secure_store.dart';

final databaseProvider = Provider<AppDatabase>((ref) => AppDatabase());
final secureStoreProvider = Provider<SecureStore>((ref) => SecureStore());
final coreBridgeProvider = Provider<CoreBridge>((ref) => createDefaultBridge());
final diagnosticsLogProvider =
    Provider<DiagnosticsLog>((ref) => DiagnosticsLog());

class SettingsNotifier extends StateNotifier<AppSettings> {
  SettingsNotifier(this._ref) : super(const AppSettings()) {
    _load();
  }

  final Ref _ref;

  Future<void> _load() async {
    try {
      state = await _ref.read(databaseProvider).loadSettings();
    } on Object catch (e) {
      _ref.read(diagnosticsLogProvider).add('settings load failed: $e');
    }
  }

  Future<void> update(AppSettings next) async {
    state = next;
    try {
      await _ref.read(databaseProvider).saveSettings(next);
    } on Object catch (e) {
      _ref.read(diagnosticsLogProvider).add('settings save failed: $e');
    }
  }
}

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

class LibraryState {
  const LibraryState({
    this.profiles = const <Profile>[],
    this.nodes = const <NodeProfile>[],
    this.mtproto = const <MtProtoProxy>[],
    this.loading = true,
  });

  final List<Profile> profiles;
  final List<NodeProfile> nodes;
  final List<MtProtoProxy> mtproto;
  final bool loading;

  NodeProfile? nodeById(String? id) {
    for (final node in nodes) {
      if (node.id == id) return node;
    }
    return null;
  }

  Profile? profileById(String? id) {
    for (final profile in profiles) {
      if (profile.id == id) return profile;
    }
    return null;
  }
}

class LibraryNotifier extends StateNotifier<LibraryState> {
  LibraryNotifier(this._ref) : super(const LibraryState()) {
    reload();
  }

  final Ref _ref;

  Future<void> reload() async {
    try {
      final db = _ref.read(databaseProvider);
      final results = await Future.wait<Object>(<Future<Object>>[
        db.profiles(),
        db.nodes(),
        db.mtprotoProxies(),
      ]);
      state = LibraryState(
        profiles: results[0] as List<Profile>,
        nodes: results[1] as List<NodeProfile>,
        mtproto: results[2] as List<MtProtoProxy>,
        loading: false,
      );
    } on Object catch (e) {
      _ref.read(diagnosticsLogProvider).add('library load failed: $e');
      state = const LibraryState(loading: false);
    }
  }

  Future<int> importRaw(String raw, ImportKind kind) async {
    final bridge = _ref.read(coreBridgeProvider);
    final db = _ref.read(databaseProvider);
    final secure = _ref.read(secureStoreProvider);
    final result = await bridge.parseImport(raw);
    final now = DateTime.now().millisecondsSinceEpoch;
    final profileId = 'profile-$now';
    final title = result.subscription?.title ??
        (result.nodes.isNotEmpty ? result.nodes.first.name : result.type);
    String? subscriptionSecretKey;
    if (kind == ImportKind.subscriptionUrl) {
      subscriptionSecretKey = SecureStore.subscriptionUrlKey(profileId);
      await secure.write(subscriptionSecretKey, raw.trim());
    }
    await db.insertProfile(
      Profile(
        id: profileId,
        title: title.isEmpty ? result.type : title,
        sourceType: result.type,
        subscriptionSecretKey: subscriptionSecretKey,
        subscription: result.subscription,
        createdAtMs: now,
      ),
    );
    for (var i = 0; i < result.nodes.length; i++) {
      final node = result.nodes[i];
      final nodeId = node.id.isEmpty ? '$profileId-node-$i' : node.id;
      final secretKey = SecureStore.nodeRawKey(nodeId);
      await secure.write(secretKey, node.raw);
      await db.insertNode(
        NodeProfile(
          id: nodeId,
          profileId: profileId,
          name: node.name.isEmpty ? node.server : node.name,
          protocol: node.protocol,
          server: node.server,
          port: node.port,
          secretKey: secretKey,
        ),
      );
    }
    for (var i = 0; i < result.mtproto.length; i++) {
      final proxy = result.mtproto[i];
      final proxyId = proxy.id.isEmpty ? '$profileId-mt-$i' : proxy.id;
      final secretKey = SecureStore.mtprotoSecretKey(proxyId);
      await secure.write(secretKey, proxy.secret);
      await db.insertMtProto(
        MtProtoProxy(
          id: proxyId,
          profileId: profileId,
          name: proxy.name.isEmpty ? proxy.host : proxy.name,
          host: proxy.host,
          port: proxy.port,
          secretKey: secretKey,
        ),
      );
    }
    _ref.read(diagnosticsLogProvider).add(
          'import type=${result.type} nodes=${result.nodes.length} '
          'mtproto=${result.mtproto.length}',
        );
    await reload();
    return result.nodes.length + result.mtproto.length;
  }

  Future<void> deleteProfile(Profile profile) async {
    final db = _ref.read(databaseProvider);
    final secure = _ref.read(secureStoreProvider);
    for (final node in state.nodes.where((n) => n.profileId == profile.id)) {
      await secure.delete(node.secretKey);
    }
    for (final proxy
        in state.mtproto.where((m) => m.profileId == profile.id)) {
      await secure.delete(proxy.secretKey);
    }
    final subKey = profile.subscriptionSecretKey;
    if (subKey != null) await secure.delete(subKey);
    await db.deleteProfile(profile.id);
    await reload();
  }
}

final libraryProvider =
    StateNotifierProvider<LibraryNotifier, LibraryState>(LibraryNotifier.new);

class ConnectionState {
  const ConnectionState({
    this.running = false,
    this.busy = false,
    this.activeTag,
    this.since,
    this.error,
    this.warnings = const <CoreWarning>[],
  });

  final bool running;
  final bool busy;
  final String? activeTag;
  final DateTime? since;
  final String? error;
  final List<CoreWarning> warnings;

  ConnectionState copyWith({
    bool? running,
    bool? busy,
    String? activeTag,
    DateTime? since,
    String? error,
    List<CoreWarning>? warnings,
    bool clearError = false,
    bool clearSince = false,
  }) {
    return ConnectionState(
      running: running ?? this.running,
      busy: busy ?? this.busy,
      activeTag: activeTag ?? this.activeTag,
      since: clearSince ? null : (since ?? this.since),
      error: clearError ? null : (error ?? this.error),
      warnings: warnings ?? this.warnings,
    );
  }
}

class ConnectionNotifier extends StateNotifier<ConnectionState> {
  ConnectionNotifier(this._ref) : super(const ConnectionState());

  final Ref _ref;

  Map<String, dynamic> _settingsJson(
    AppSettings settings,
    NodeProfile node,
    String raw,
  ) {
    return <String, dynamic>{
      'node': <String, dynamic>{
        'id': node.id,
        'tag': node.tag,
        'name': node.name,
        'protocol': node.protocol,
        'server': node.server,
        'port': node.port,
        'raw': raw,
      },
      'routing': <String, dynamic>{
        'preset': settings.routingPreset.name,
        'customDirectDomains': settings.customDirectDomains,
        'customProxyDomains': settings.customProxyDomains,
        'customBlockDomains': settings.customBlockDomains,
        'splitTunnelApps': settings.splitTunnelApps,
      },
      'warp': <String, dynamic>{
        'enabled': settings.warpEnabled,
        'mode': settings.warpMode.name,
        'domains': settings.warpDomains,
      },
      'gaming': <String, dynamic>{
        'enabled': settings.gamingEnabled,
        'jitterThresholdMs': settings.jitterThresholdMs,
        'aggressiveKeepalive': settings.aggressiveKeepalive,
        'gameAppsOnly': settings.gameAppsOnly,
        'mtu': 1280,
      },
      'autoPilot': settings.autoPilot,
    };
  }

  Future<void> connect(NodeProfile node) async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true);
    final log = _ref.read(diagnosticsLogProvider);
    try {
      final settings = _ref.read(settingsProvider);
      final raw =
          await _ref.read(secureStoreProvider).read(node.secretKey) ?? '';
      final bridge = _ref.read(coreBridgeProvider);
      final built = await bridge.buildConfig(_settingsJson(settings, node, raw));
      for (final warning in built.warnings) {
        log.add('build warning ${warning.code}: ${warning.message}');
      }
      if (state.running) {
        await bridge.switchNode(node.tag);
      } else {
        await bridge.start(built.config);
      }
      state = ConnectionState(
        running: true,
        activeTag: node.tag,
        since: state.since ?? DateTime.now(),
        warnings: built.warnings,
      );
      log.add('connected tag=${node.tag} protocol=${node.protocol}');
    } on CoreUnavailableException catch (e) {
      state = state.copyWith(busy: false, error: e.message);
      log.add('connect failed code=${e.code}: ${e.message}');
    } on Object catch (e) {
      state = state.copyWith(busy: false, error: '$e');
      log.add('connect failed: $e');
    }
  }

  Future<void> disconnect() async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true);
    try {
      await _ref.read(coreBridgeProvider).stop();
      state = const ConnectionState();
      _ref.read(diagnosticsLogProvider).add('disconnected');
    } on Object catch (e) {
      state = state.copyWith(busy: false, error: '$e');
      _ref.read(diagnosticsLogProvider).add('disconnect failed: $e');
    }
  }

  Future<void> autoPilotConnect() async {
    final library = _ref.read(libraryProvider);
    if (library.nodes.isEmpty) return;
    final results = await _ref
        .read(probeProvider.notifier)
        .probeNodes(library.nodes, ProbeKind.real);
    ProbeResult? best;
    for (final result in results) {
      if (!result.ok) continue;
      if (best == null || result.ms! < best.ms!) best = result;
    }
    final node = library.nodeById(best?.id) ?? library.nodes.first;
    await _ref.read(settingsProvider.notifier).update(
          _ref
              .read(settingsProvider)
              .copyWith(activeNodeId: node.id, activeProfileId: node.profileId),
        );
    await connect(node);
  }
}

final connectionProvider =
    StateNotifierProvider<ConnectionNotifier, ConnectionState>(
  ConnectionNotifier.new,
);

final statsProvider = StreamProvider<CoreStats>((ref) {
  final bridge = ref.watch(coreBridgeProvider);
  return Stream<int>.periodic(const Duration(seconds: 1), (i) => i)
      .asyncMap((_) async {
    try {
      return await bridge.stats();
    } on Object {
      return const CoreStats();
    }
  });
});

final usageProvider = FutureProvider<List<UsageDay>>((ref) async {
  try {
    return await ref.watch(databaseProvider).usageDays();
  } on Object {
    return const <UsageDay>[];
  }
});

class ProbeNotifier extends StateNotifier<Map<String, ProbeResult>> {
  ProbeNotifier(this._ref) : super(const <String, ProbeResult>{});

  final Ref _ref;

  Future<List<ProbeResult>> probeNodes(
    List<NodeProfile> nodes,
    ProbeKind kind,
  ) async {
    final secure = _ref.read(secureStoreProvider);
    final payload = <Map<String, dynamic>>[];
    for (final node in nodes) {
      payload.add(<String, dynamic>{
        'id': node.id,
        'name': node.name,
        'protocol': node.protocol,
        'server': node.server,
        'port': node.port,
        'raw': await secure.read(node.secretKey) ?? '',
      });
    }
    return _run(payload, kind);
  }

  Future<List<ProbeResult>> probeMtProto(List<MtProtoProxy> proxies) async {
    final payload = proxies
        .map(
          (proxy) => <String, dynamic>{
            'id': proxy.id,
            'protocol': 'mtproto',
            'server': proxy.host,
            'port': proxy.port,
          },
        )
        .toList();
    return _run(payload, ProbeKind.tcp);
  }

  Future<List<ProbeResult>> _run(
    List<Map<String, dynamic>> payload,
    ProbeKind kind,
  ) async {
    try {
      final results =
          await _ref.read(coreBridgeProvider).probe(payload, kind);
      state = <String, ProbeResult>{
        ...state,
        for (final result in results) result.id: result,
      };
      return results;
    } on Object catch (e) {
      _ref
          .read(diagnosticsLogProvider)
          .add('probe ${kind.name} failed: $e');
      final failed = payload
          .map(
            (node) => ProbeResult(id: '${node['id']}', error: '$e'),
          )
          .toList();
      state = <String, ProbeResult>{
        ...state,
        for (final result in failed) result.id: result,
      };
      return failed;
    }
  }
}

final probeProvider =
    StateNotifierProvider<ProbeNotifier, Map<String, ProbeResult>>(
  ProbeNotifier.new,
);

String encodeSettingsForLog(AppSettings settings) =>
    redactSecrets(jsonEncode(settings.toJson()));
