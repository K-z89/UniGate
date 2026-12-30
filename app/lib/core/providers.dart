import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'clipboard_detect.dart';
import 'core_bridge.dart';
import 'database.dart';
import 'log_redact.dart';
import 'models.dart';
import 'profile_title.dart';
import 'secure_store.dart';
import 'subscription_scheduler.dart';
import 'traffic.dart';

final databaseProvider = Provider<AppDatabase>((ref) => AppDatabase());
final secureStoreProvider = Provider<SecureStore>((ref) => SecureStore());
final coreBridgeProvider = Provider<CoreBridge>((ref) => createDefaultBridge());
final diagnosticsLogProvider =
    Provider<DiagnosticsLog>((ref) => DiagnosticsLog());

/// Whether persisted settings have finished loading. Until this is
/// true the settings state is still the built-in defaults, and the UI
/// must not present them as truth (that is how a Persian device
/// flashed English and "no node selected" on startup).
final settingsLoadedProvider = StateProvider<bool>((ref) => false);

class SettingsNotifier extends StateNotifier<AppSettings> {
  SettingsNotifier(this._ref) : super(const AppSettings()) {
    _ready = _load();
  }

  final Ref _ref;
  late final Future<void> _ready;
  Future<void> _queue = Future<void>.value();

  /// Completes once persisted settings have been loaded (or failed).
  Future<void> get ready => _ready;

  Future<void> _load() async {
    try {
      state = await _ref.read(databaseProvider).loadSettings();
    } on Object catch (e) {
      _ref.read(diagnosticsLogProvider).add('settings load failed: $e');
    } finally {
      _ref.read(settingsLoadedProvider.notifier).state = true;
    }
  }

  /// Applies [change] to the current (loaded) settings and persists
  /// the result. Mutations are serialized and gated on the initial
  /// load: previously a tap before the load finished saved a copy of
  /// the defaults over the stored settings, and the late load then
  /// replaced the in-memory state, silently dropping the selection.
  Future<void> mutate(AppSettings Function(AppSettings current) change) {
    final run = _queue.then((_) async {
      await _ready;
      final next = change(state);
      state = next;
      try {
        await _ref.read(databaseProvider).saveSettings(next);
      } on Object catch (e) {
        _ref.read(diagnosticsLogProvider).add('settings save failed: $e');
      }
    });
    _queue = run.catchError((Object _) {});
    return run;
  }

  Future<void> update(AppSettings next) => mutate((_) => next);

  /// Persists [node] as the selected node (survives disconnect and
  /// app restart; the Profiles "Active" badge and the Home connect
  /// button both read this same selection).
  Future<void> selectNode(NodeProfile node) => mutate(
        (current) => current.copyWith(
          activeNodeId: node.id,
          activeProfileId: node.profileId,
        ),
      );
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

/// The node the connect button acts on: the persisted selection when
/// it still exists, otherwise the first node of the selected profile,
/// otherwise the first node. Library reconciliation persists this
/// fallback, so the Home node and the Profiles "Active" badge agree.
NodeProfile? resolveSelectedNode(LibraryState library, AppSettings settings) {
  final selected = library.nodeById(settings.activeNodeId);
  if (selected != null) return selected;
  for (final node in library.nodes) {
    if (node.profileId == settings.activeProfileId) return node;
  }
  return library.nodes.isEmpty ? null : library.nodes.first;
}

class LibraryNotifier extends StateNotifier<LibraryState> {
  LibraryNotifier(this._ref) : super(const LibraryState()) {
    reload();
  }

  final Ref _ref;

  // Import/refresh/delete/reload are serialized: a reload snapshot
  // taken before an import landed used to overwrite the imported
  // nodes in UI state (Home then claimed no node was selected while
  // Profiles still showed them).
  Future<void> _queue = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() op) {
    final run = _queue.then((_) => op());
    _queue = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> reload() => _serialized(_reload);

  Future<void> _reload() async {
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
      await _reconcileSelection();
    } on Object catch (e) {
      _ref.read(diagnosticsLogProvider).add('library load failed: $e');
      state = const LibraryState(loading: false);
    }
  }

  /// Self-heals the persisted selection after every library change:
  /// if the selected node is gone (deleted profile, stale id from an
  /// older build, first import with nothing selected) the fallback
  /// node becomes the persisted selection, so Home, the connect
  /// button and the "Active" badge always agree. With no nodes left
  /// the selection is cleared.
  Future<void> _reconcileSelection() async {
    final settingsNotifier = _ref.read(settingsProvider.notifier);
    await settingsNotifier.ready;
    final settings = _ref.read(settingsProvider);
    if (state.nodes.isEmpty) {
      if (settings.activeNodeId != null || settings.activeProfileId != null) {
        await settingsNotifier.mutate(
          (current) =>
              current.copyWith(clearActiveNode: true, clearActiveProfile: true),
        );
      }
      return;
    }
    if (state.nodeById(settings.activeNodeId) != null) return;
    final fallback = resolveSelectedNode(state, settings);
    if (fallback != null) await settingsNotifier.selectNode(fallback);
  }

  Future<int> importRaw(String raw, ImportKind kind) =>
      _serialized(() => _importRaw(raw, kind));

  Future<int> _importRaw(String raw, ImportKind kind) async {
    final bridge = _ref.read(coreBridgeProvider);
    final db = _ref.read(databaseProvider);
    final secure = _ref.read(secureStoreProvider);
    final result = await bridge.parseImport(raw);
    final now = DateTime.now().millisecondsSinceEpoch;
    final profileId = 'profile-$now';
    final title =
        resolveImportedProfileTitle(result, kind: kind, rawInput: raw);
    String? subscriptionSecretKey;
    if (kind == ImportKind.subscriptionUrl) {
      subscriptionSecretKey = SecureStore.subscriptionUrlKey(profileId);
      await secure.write(subscriptionSecretKey, raw.trim());
    }
    await db.insertProfile(
      Profile(
        id: profileId,
        title: title,
        sourceType: result.type,
        subscriptionSecretKey: subscriptionSecretKey,
        subscription: result.subscription,
        createdAtMs: now,
        updatedAtMs: now,
      ),
    );
    final count = await _storeChildren(profileId, result);
    _ref.read(diagnosticsLogProvider).add(
          'import type=${result.type} nodes=${result.nodes.length} '
          'mtproto=${result.mtproto.length}',
        );
    await _reload();
    return count;
  }

  Future<int> _storeChildren(String profileId, ImportResult result) async {
    final db = _ref.read(databaseProvider);
    final secure = _ref.read(secureStoreProvider);
    for (var i = 0; i < result.nodes.length; i++) {
      final node = result.nodes[i];
      final nodeId = node.id.isEmpty ? '$profileId-node-$i' : node.id;
      final secretKey = SecureStore.nodeRawKey(nodeId);
      // Store the full parser node JSON (credentials included) in secure
      // storage; nodes imported from Clash/sing-box JSON may have no raw
      // URI to re-parse at connect time.
      await secure.write(
        secretKey,
        node.nodeJson.isNotEmpty ? jsonEncode(node.nodeJson) : node.raw,
      );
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
    return result.nodes.length + result.mtproto.length;
  }

  /// Re-fetches one subscription profile through the core (which performs
  /// the HTTPS fetch and parses quota headers), replacing its nodes and
  /// quota metadata. The stored URL stays in secure storage and is never
  /// logged. On failure the previous nodes are kept.
  Future<void> refreshSubscription(Profile profile) =>
      _serialized(() => _refreshSubscription(profile));

  Future<void> _refreshSubscription(Profile profile) async {
    final secretKey = profile.subscriptionSecretKey;
    if (secretKey == null) return;
    final secure = _ref.read(secureStoreProvider);
    final url = await secure.read(secretKey);
    if (url == null || url.isEmpty) {
      throw const CoreUnavailableException(
        'subscription_url_missing',
        'Stored subscription URL is missing.',
      );
    }
    final result = await _ref.read(coreBridgeProvider).parseImport(url);
    if (result.nodes.isEmpty && result.mtproto.isEmpty) {
      throw const CoreUnavailableException(
        'subscription_empty',
        'Subscription refresh returned no nodes; keeping previous nodes.',
      );
    }
    // Node ids are positional within the profile, so a reordered
    // subscription would silently repoint the persisted selection at
    // a different node. Remember the selected node's identity and
    // re-select the matching node after the swap.
    final settings = _ref.read(settingsProvider);
    final selectedBefore = state.nodeById(settings.activeNodeId);
    final db = _ref.read(databaseProvider);
    for (final node in state.nodes.where((n) => n.profileId == profile.id)) {
      await secure.delete(node.secretKey);
    }
    for (final proxy in state.mtproto.where((m) => m.profileId == profile.id)) {
      await secure.delete(proxy.secretKey);
    }
    await db.deleteProfileChildren(profile.id);
    await _storeChildren(profile.id, result);
    final title = resolveImportedProfileTitle(
      result,
      kind: ImportKind.subscriptionUrl,
      rawInput: url,
    );
    await db.updateProfileSubscription(
      profile.id,
      result.subscription ?? profile.subscription,
      DateTime.now().millisecondsSinceEpoch,
      title: title.isEmpty ? null : title,
    );
    _ref.read(diagnosticsLogProvider).add(
          'subscription refreshed profile=${profile.id} '
          'nodes=${result.nodes.length}',
        );
    if (selectedBefore != null && selectedBefore.profileId == profile.id) {
      final fresh = await db.nodes();
      NodeProfile? match;
      for (final node in fresh.where((n) => n.profileId == profile.id)) {
        if (node.name == selectedBefore.name &&
            node.server == selectedBefore.server &&
            node.port == selectedBefore.port &&
            node.protocol == selectedBefore.protocol) {
          match = node;
          break;
        }
      }
      match ??= fresh.where((n) => n.profileId == profile.id).firstOrNull;
      if (match != null) {
        await _ref.read(settingsProvider.notifier).selectNode(match);
      }
    }
    await _reload();
  }

  Future<void> refreshSubscriptionById(String profileId) async {
    final profiles = await _ref.read(databaseProvider).profiles();
    for (final profile in profiles) {
      if (profile.id == profileId) {
        await refreshSubscription(profile);
        return;
      }
    }
  }

  Future<void> deleteProfile(Profile profile) =>
      _serialized(() => _deleteProfile(profile));

  Future<void> _deleteProfile(Profile profile) async {
    final db = _ref.read(databaseProvider);
    final secure = _ref.read(secureStoreProvider);
    for (final node in state.nodes.where((n) => n.profileId == profile.id)) {
      await secure.delete(node.secretKey);
    }
    for (final proxy in state.mtproto.where((m) => m.profileId == profile.id)) {
      await secure.delete(proxy.secretKey);
    }
    final subKey = profile.subscriptionSecretKey;
    if (subKey != null) await secure.delete(subKey);
    await db.deleteProfile(profile.id);
    await _reload();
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
  final SessionTrafficTracker _traffic = SessionTrafficTracker();

  SessionTrafficTracker get trafficTracker => _traffic;

  /// Builds core `configbuilder.Settings` JSON (snake_case, as documented
  /// in core/configbuilder). The selected node's full parser JSON is
  /// obtained by re-parsing its stored raw config through the core, so no
  /// protocol fields are lost between import and connect.
  Future<Map<String, dynamic>> _settingsJson(
    AppSettings settings,
    NodeProfile node,
    String raw,
  ) async {
    final bridge = _ref.read(coreBridgeProvider);
    Map<String, dynamic> nodeJson = <String, dynamic>{};
    if (raw.trimLeft().startsWith('{')) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          nodeJson = decoded.map((k, v) => MapEntry('$k', v));
        }
      } on FormatException {
        nodeJson = <String, dynamic>{};
      }
    }
    if (nodeJson.isEmpty) {
      try {
        final parsed = await bridge.parseImport(raw);
        nodeJson = parsed.nodes.isNotEmpty
            ? parsed.nodes.first.nodeJson
            : <String, dynamic>{};
      } on Object {
        nodeJson = <String, dynamic>{};
      }
    }
    if (nodeJson.isEmpty) {
      nodeJson = <String, dynamic>{
        'name': node.name,
        'protocol': node.protocol,
        'server': node.server,
        'port': node.port,
        'raw': raw,
      };
    }
    final routing = switch (settings.routingPreset) {
      RoutingPreset.global => <String, dynamic>{},
      RoutingPreset.bypassIran => <String, dynamic>{
          'bypass_iran': true,
          'bypass_private': true,
        },
      RoutingPreset.bypassLan => <String, dynamic>{'bypass_private': true},
      RoutingPreset.adBlock => <String, dynamic>{
          'adblock': true,
          'bypass_private': true,
        },
    };
    routing['direct_domains'] = settings.customDirectDomains;
    routing['proxy_domains'] = settings.customProxyDomains;
    routing['block_domains'] = settings.customBlockDomains;

    var warp = <String, dynamic>{'enabled': false};
    if (settings.warpEnabled) {
      final accountJson =
          await _ref.read(secureStoreProvider).read(SecureStore.warpAccountKey);
      if (accountJson != null && accountJson.isNotEmpty) {
        try {
          final account = jsonDecode(accountJson) as Map<String, dynamic>;
          warp = <String, dynamic>{
            'enabled': true,
            'mode': settings.warpMode == WarpMode.all ? 'all' : 'smart',
            'private_key': account['private_key'] ?? '',
            'addresses': account['addresses'] ?? <String>[],
            'peer_public_key': account['peer_public_key'] ?? '',
            'endpoint': account['endpoint'] ?? '',
            'reserved': account['reserved'] ?? <int>[],
            'mtu': 1280,
            'custom_domains': settings.warpDomains,
          };
        } on FormatException {
          warp = <String, dynamic>{'enabled': false};
        }
      }
    }

    return <String, dynamic>{
      'mode': settings.autoPilot ? 'autopilot' : 'manual',
      'nodes': <Map<String, dynamic>>[nodeJson],
      'selected': node.name,
      'platform': Platform.operatingSystem,
      'gaming': settings.gamingEnabled,
      'routing': routing,
      'warp': warp,
      'split_tunnel': <String, dynamic>{
        if (Platform.isAndroid)
          'exclude_packages': settings.splitTunnelApps
        else
          'exclude_processes': settings.splitTunnelApps,
      },
      'tun': <String, dynamic>{
        'mtu': settings.gamingEnabled ? 1280 : 1500,
      },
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
      final built = await bridge.buildConfig(
        await _settingsJson(settings, node, raw),
      );
      for (final warning in built.warnings) {
        log.add('build warning ${warning.code}: ${warning.message}');
      }
      if (state.running) {
        // The running engine's selector only contains the previous config's
        // nodes, so switching profiles is a flush + restart, not a bare
        // selector switch.
        await _flushSessionTraffic();
        await bridge.stop();
        _traffic.end();
      }
      await bridge.start(built.config);
      _traffic.begin();
      // The node we actually connected to becomes the persisted
      // selection (covers tray/quick-switcher/Auto-Pilot paths), so
      // disconnect and restart keep showing and reusing it.
      await _ref.read(settingsProvider.notifier).selectNode(node);
      state = ConnectionState(
        running: true,
        activeTag: built.activeTag ?? node.tag,
        since: DateTime.now(),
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

  /// Flushes the session's unflushed bytes into `usage_daily`. Safe to call
  /// repeatedly: the tracker only writes each byte once.
  Future<void> _flushSessionTraffic() async {
    try {
      final stats = await _ref.read(coreBridgeProvider).stats();
      _traffic.observe(stats.upTotal, stats.downTotal);
    } on Object {
      // Core already stopped/unavailable: flush whatever was last observed.
    }
    final flushed = await _traffic.flush(
      dayKey(DateTime.now()),
      _ref.read(databaseProvider).addUsage,
    );
    if (flushed.upBytes > 0 || flushed.downBytes > 0) {
      _ref.read(diagnosticsLogProvider).add(
            'session traffic flushed up=${flushed.upBytes} '
            'down=${flushed.downBytes}',
          );
      _ref.invalidate(usageProvider);
    }
  }

  Future<void> disconnect() async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true);
    Object? failure;
    try {
      await _ref.read(coreBridgeProvider).stop();
    } on Object catch (e) {
      failure = e;
    }
    // Flush even if stop failed: the tracker advances its baseline, so
    // these bytes cannot be double-counted by a later disconnect.
    try {
      await _flushSessionTraffic();
    } on Object catch (e) {
      failure ??= e;
      _ref.read(diagnosticsLogProvider).add('traffic flush failed: $e');
    }
    _traffic.end();
    if (failure == null) {
      state = const ConnectionState();
      _ref.read(diagnosticsLogProvider).add('disconnected');
    } else {
      state = state.copyWith(busy: false, error: '$failure');
      _ref.read(diagnosticsLogProvider).add('disconnect failed: $failure');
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
    await _ref.read(settingsProvider.notifier).selectNode(node);
    await connect(node);
  }
}

final connectionProvider =
    StateNotifierProvider<ConnectionNotifier, ConnectionState>(
  ConnectionNotifier.new,
);

/// Polls core traffic stats once a second, but only while connected
/// and never with overlapping calls. The old periodic+asyncMap version
/// polled even while disconnected and queued a call every second
/// behind long core operations (probe/subscription fetch share the
/// native single-thread executor), so readings arrived stale or not
/// at all and the UI sat at 0 B/s. A failed/timed-out poll yields
/// `available: false` instead of fake zeros.
final statsProvider = StreamProvider<CoreStats>((ref) async* {
  final running = ref.watch(
    connectionProvider.select((connection) => connection.running),
  );
  if (!running) {
    yield const CoreStats();
    return;
  }
  final bridge = ref.watch(coreBridgeProvider);
  while (true) {
    try {
      final stats = await bridge.stats().timeout(const Duration(seconds: 2));
      ref
          .read(connectionProvider.notifier)
          .trafficTracker
          .observe(stats.upTotal, stats.downTotal);
      yield stats;
    } on Object {
      yield const CoreStats(available: false);
    }
    await Future<void>.delayed(const Duration(seconds: 1));
  }
});

/// Subscription auto-update scheduler, armed from the stored interval and
/// re-armed whenever the setting changes. Watched once from the app shell
/// so it lives for the whole session.
final subscriptionSchedulerProvider = Provider<SubscriptionScheduler>((ref) {
  final scheduler = SubscriptionScheduler(
    loadItems: () async {
      final profiles = await ref.read(databaseProvider).profiles();
      return profiles
          .where((profile) => profile.isSubscription)
          .map(
            (profile) => SubscriptionScheduleItem(
              profileId: profile.id,
              lastUpdatedMs: profile.lastUpdatedMs,
              updateIntervalHours: profile.subscription?.updateIntervalHours,
            ),
          )
          .toList();
    },
    refresh: (profileId) =>
        ref.read(libraryProvider.notifier).refreshSubscriptionById(profileId),
    onError: (error) => ref
        .read(diagnosticsLogProvider)
        .add('subscription auto-update failed: $error'),
  );
  ref.listen<int>(
    settingsProvider.select((settings) => settings.subscriptionUpdateHours),
    (previous, next) {
      if (previous != next) {
        unawaited(scheduler.reschedule(Duration(hours: next)));
      }
    },
  );
  ref.onDispose(scheduler.stop);
  unawaited(
    scheduler.start(
      Duration(hours: ref.read(settingsProvider).subscriptionUpdateHours),
    ),
  );
  return scheduler;
});

final usageProvider = FutureProvider<List<UsageDay>>((ref) async {
  try {
    return await ref.watch(databaseProvider).usageDays();
  } on Object {
    return const <UsageDay>[];
  }
});

class ProbeState {
  const ProbeState({
    this.results = const <String, ProbeResult>{},
    this.probingIds = const <String>{},
  });

  final Map<String, ProbeResult> results;

  /// Nodes with a probe currently in flight, so the UI can show
  /// progress instead of leaving the previous result (or nothing)
  /// on screen for the whole real-delay test.
  final Set<String> probingIds;

  ProbeResult? operator [](String id) => results[id];
  bool isProbing(String id) => probingIds.contains(id);
}

class ProbeNotifier extends StateNotifier<ProbeState> {
  ProbeNotifier(this._ref) : super(const ProbeState());

  final Ref _ref;

  Future<List<ProbeResult>> probeNodes(
    List<NodeProfile> nodes,
    ProbeKind kind,
  ) async {
    final secure = _ref.read(secureStoreProvider);
    final payload = <Map<String, dynamic>>[];
    for (final node in nodes) {
      final stored = await secure.read(node.secretKey) ?? '';
      final entry = <String, dynamic>{
        'id': node.id,
        'name': node.name,
        'protocol': node.protocol,
        'server': node.server,
        'port': node.port,
        'raw': stored,
      };
      if (stored.trimLeft().startsWith('{')) {
        try {
          final decoded = jsonDecode(stored);
          if (decoded is Map) {
            entry.addAll(decoded.map((k, v) => MapEntry('$k', v)));
            entry['id'] = node.id;
          }
        } on FormatException {
          // Keep the raw URI form.
        }
      }
      payload.add(entry);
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
    final ids = payload.map((node) => '${node['id']}').toSet();
    state = ProbeState(
      results: state.results,
      probingIds: <String>{...state.probingIds, ...ids},
    );
    try {
      final results = await _ref.read(coreBridgeProvider).probe(payload, kind);
      state = ProbeState(
        results: <String, ProbeResult>{
          ...state.results,
          for (final result in results) result.id: result,
        },
        probingIds: state.probingIds.difference(ids),
      );
      return results;
    } on Object catch (e) {
      _ref.read(diagnosticsLogProvider).add('probe ${kind.name} failed: $e');
      final failed = payload
          .map(
            (node) => ProbeResult(id: '${node['id']}', error: '$e'),
          )
          .toList();
      state = ProbeState(
        results: <String, ProbeResult>{
          ...state.results,
          for (final result in failed) result.id: result,
        },
        probingIds: state.probingIds.difference(ids),
      );
      return failed;
    }
  }
}

final probeProvider =
    StateNotifierProvider<ProbeNotifier, ProbeState>(ProbeNotifier.new);

String encodeSettingsForLog(AppSettings settings) =>
    redactSecrets(jsonEncode(settings.toJson()));
