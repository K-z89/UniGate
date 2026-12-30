import 'dart:async';

import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/models.dart';
import '../../core/profile_title.dart';
import '../../core/providers.dart';
import '../../core/traffic.dart';
import '../../l10n/app_strings.dart';
import '../shared/state_views.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    // Created stopped: the pulse only runs while connected or busy.
    // Repeating it unconditionally kept the frame loop (and battery)
    // busy on an idle screen.
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  void _syncPulse(bool active) {
    if (active && !_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    } else if (!active && _pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    // Narrow watches: a settings slider drag or a probe result for
    // another node must not rebuild the whole Home screen.
    final toggles = ref.watch(
      settingsProvider.select(
        (s) => (s.autoPilot, s.warpEnabled, s.gamingEnabled),
      ),
    );
    final selection = ref.watch(
      settingsProvider.select((s) => (s.activeNodeId, s.activeProfileId)),
    );
    final library = ref.watch(libraryProvider);
    final connection = ref.watch(connectionProvider);
    final stats = ref.watch(statsProvider).valueOrNull ?? const CoreStats();
    final settingsLoaded = ref.watch(settingsLoadedProvider);
    final settings = ref.read(settingsProvider);
    final activeNode = resolveSelectedNode(
      library,
      settings.copyWith(
        activeNodeId: selection.$1,
        activeProfileId: selection.$2,
      ),
    );
    final activeProfile = library.profileById(activeNode?.profileId);
    final latency = ref.watch(
      probeProvider.select(
        (p) => activeNode == null ? null : p[activeNode.id]?.ms,
      ),
    );

    ref.listen<bool>(
      connectionProvider.select((c) => c.running || c.busy),
      (_, active) => _syncPulse(active),
    );
    // Announce one-shot outcomes; the status text alone is easy to
    // miss when the user tapped from the quick switcher.
    ref.listen<ConnectionNotice>(
      connectionProvider.select((c) => c.notice),
      (_, notice) {
        if (!mounted || notice == ConnectionNotice.none) return;
        final name =
            ref.read(connectionProvider).pendingNodeName ?? activeNode?.name;
        final message = switch (notice) {
          ConnectionNotice.connected =>
            name == null ? strings.connected : strings.connectedTo(name),
          ConnectionNotice.disconnected => strings.disconnected,
          ConnectionNotice.cancelled => strings.connectionCancelled,
          ConnectionNotice.none => '',
        };
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      },
    );

    // Until persisted settings/library have loaded, the defaults
    // (no selection, English) are not the truth; don't flash
    // "No node selected" at a user who has profiles.
    if (library.loading || !settingsLoaded) {
      return Scaffold(
        appBar: AppBar(title: Text(strings.appTitle)),
        body: LoadingState(label: strings.loading),
      );
    }

    final canConnect =
        toggles.$1 ? library.nodes.isNotEmpty : activeNode != null;

    return Scaffold(
      appBar: AppBar(title: Text(strings.appTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          if (library.loadError != null) ...<Widget>[
            ErrorBanner(
              title: strings.libraryLoadFailed,
              details: library.loadError,
              onRetry: () => ref.read(libraryProvider.notifier).reload(),
            ),
            const SizedBox(height: 12),
          ],
          ConnectPanel(
            connection: connection,
            canConnect: canConnect,
            pulse: _pulse,
            onPrimary: () async {
              final notifier = ref.read(connectionProvider.notifier);
              if (connection.running && !connection.busy) {
                await notifier.disconnect();
              } else if (toggles.$1) {
                await notifier.autoPilotConnect();
              } else if (activeNode != null) {
                await notifier.connect(activeNode);
              }
            },
            onCancel: () =>
                ref.read(connectionProvider.notifier).cancelConnection(),
            onRetry: () => ref.read(connectionProvider.notifier).retryLast(),
          ),
          const SizedBox(height: 12),
          if (activeNode != null)
            Center(
              child: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  Chip(
                    label: Text(activeNode.protocol.toUpperCase()),
                    visualDensity: VisualDensity.compact,
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Text(
                      connection.pendingNodeName ?? activeNode.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            )
          else
            EmptyState(
              icon: Icons.cloud_off_outlined,
              title: strings.noNodeSelected,
              message: strings.addFirstProfile,
            ),
          if (connection.warnings.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            _WarningsCard(warnings: connection.warnings),
          ],
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: <Widget>[
                  _Metric(
                    label: strings.download,
                    value: connection.running && !stats.available
                        ? '-'
                        : formatBps(stats.downBps),
                  ),
                  _Metric(
                    label: strings.upload,
                    value: connection.running && !stats.available
                        ? '-'
                        : formatBps(stats.upBps),
                  ),
                  _SessionMetric(
                    label: strings.sessionTime,
                    since: connection.since,
                    running: connection.running,
                  ),
                  _Metric(
                    label: strings.exitLatency,
                    value: latency == null ? '-' : '$latency ${strings.ms}',
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            onPressed: () => _showQuickSwitcher(context),
            icon: const Icon(Icons.swap_horiz),
            label: Text(strings.quickSwitch),
          ),
          const SizedBox(height: 12),
          _TrafficCard(
            profile: activeProfile,
            // Only unflushed session bytes are added on top of stored
            // rows; after disconnect they live in usage_daily. Using
            // the tracker's pending bytes (not the core's cumulative
            // totals) avoids double-counting after a mid-session
            // flush on node switch.
            sessionUp: connection.running
                ? ref
                    .read(connectionProvider.notifier)
                    .trafficTracker
                    .pendingUpBytes
                : 0,
            sessionDown: connection.running
                ? ref
                    .read(connectionProvider.notifier)
                    .trafficTracker
                    .pendingDownBytes
                : 0,
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: <Widget>[
                SwitchListTile(
                  title: Text(strings.autoPilot),
                  subtitle: Text(strings.autoPilotHint),
                  value: toggles.$1,
                  onChanged: (value) => _toggle(
                    (s) => s.copyWith(autoPilot: value),
                    running: connection.running,
                  ),
                ),
                SwitchListTile(
                  title: Text(strings.warp),
                  subtitle: Text(strings.warpHint),
                  value: toggles.$2,
                  onChanged: (value) => _toggle(
                    (s) => s.copyWith(warpEnabled: value),
                    running: connection.running,
                  ),
                ),
                SwitchListTile(
                  title: Text(strings.gaming),
                  subtitle: Text(strings.gamingHint),
                  value: toggles.$3,
                  onChanged: (value) => _toggle(
                    (s) => s.copyWith(gamingEnabled: value),
                    running: connection.running,
                  ),
                ),
                if (toggles.$3)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: Row(
                      children: <Widget>[
                        const Icon(Icons.battery_alert_outlined, size: 18),
                        const SizedBox(width: 8),
                        Expanded(child: Text(strings.gamingBatteryNote)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _toggle(
    AppSettings Function(AppSettings current) change, {
    required bool running,
  }) {
    ref.read(settingsProvider.notifier).mutate(change);
    if (running && mounted) {
      // The running engine keeps its built config; say so instead of
      // letting the toggle look like it took effect immediately.
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(AppStrings.of(context).appliesOnReconnect)),
        );
    }
  }

  void _showQuickSwitcher(BuildContext context) {
    final strings = AppStrings.of(context);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        return Consumer(
          builder: (context, ref, _) {
            final library = ref.watch(libraryProvider);
            final activeNodeId = ref.watch(
              settingsProvider.select((s) => s.activeNodeId),
            );
            final connection = ref.watch(connectionProvider);
            final counts = <String, int>{};
            for (final node in library.nodes) {
              counts[node.profileId] = (counts[node.profileId] ?? 0) + 1;
            }
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.8,
                ),
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 24),
                  children: <Widget>[
                    if (connection.busy)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: BusyBanner(
                          label: connectionPhaseLabel(strings, connection),
                        ),
                      ),
                    ListTile(
                      leading: const Icon(Icons.auto_awesome),
                      title: Text(strings.autoPilot),
                      subtitle: Text(strings.autoPilotHint),
                      enabled: !connection.busy && library.nodes.isNotEmpty,
                      onTap: () async {
                        Navigator.of(sheetContext).pop();
                        await ref
                            .read(settingsProvider.notifier)
                            .mutate((s) => s.copyWith(autoPilot: true));
                        await ref
                            .read(connectionProvider.notifier)
                            .autoPilotConnect();
                      },
                    ),
                    const Divider(),
                    if (library.nodes.isEmpty)
                      EmptyState(
                        icon: Icons.cloud_off_outlined,
                        title: strings.noProfilesYet,
                        message: strings.addFirstProfile,
                      ),
                    for (final profile in library.profiles)
                      ListTile(
                        key: ValueKey<String>('qs-profile-${profile.id}'),
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(
                          profileDisplayTitle(
                            profile,
                            profileNodes: library.nodes
                                .where((n) => n.profileId == profile.id)
                                .toList(),
                            fallback: profile.isSubscription
                                ? strings.subscriptionProfile
                                : strings.importedProfile,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${profile.isSubscription ? strings.subscriptionProfile : strings.importedProfile}'
                          ' • ${counts[profile.id] ?? 0} ${strings.nodes}',
                        ),
                        onTap: () => _pickProfile(
                          sheetContext,
                          profile,
                          library.nodes
                              .where((n) => n.profileId == profile.id)
                              .firstOrNull,
                        ),
                      ),
                    if (library.profiles.isNotEmpty) const Divider(),
                    for (final node in library.nodes)
                      ListTile(
                        key: ValueKey<String>('qs-node-${node.id}'),
                        leading: Chip(
                          label: Text(node.protocol.toUpperCase()),
                          visualDensity: VisualDensity.compact,
                        ),
                        title: Text(
                          node.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${node.server}:${node.port}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        selected: activeNodeId == node.id,
                        trailing: activeNodeId == node.id
                            ? Semantics(
                                label: strings.selectedNodeLabel,
                                child: const Icon(Icons.check_circle),
                              )
                            : null,
                        onTap: () => _pickNode(sheetContext, node),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _pickProfile(
    BuildContext sheetContext,
    Profile profile,
    NodeProfile? firstNode,
  ) async {
    final strings = AppStrings.of(context);
    if (firstNode == null) {
      // Was a silent return; the profile exists but has no nodes.
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(strings.noNodesInProfile)));
      return;
    }
    await _pickNode(sheetContext, firstNode);
  }

  Future<void> _pickNode(BuildContext sheetContext, NodeProfile node) async {
    final strings = AppStrings.of(context);
    final wasRunning = ref.read(connectionProvider).running;
    Navigator.of(sheetContext).pop();
    await ref.read(settingsProvider.notifier).selectNode(node);
    if (!mounted) return;
    if (wasRunning) {
      // Phase/notice on Home report switching progress and outcome.
      await ref.read(connectionProvider.notifier).connect(node);
    } else {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(strings.nodeSelected(node.name))),
        );
    }
  }
}

/// Localized label for the current connection phase.
String connectionPhaseLabel(AppStrings strings, ConnectionState connection) {
  return switch (connection.phase) {
    ConnectionPhase.probing => strings.findingFastestNode,
    ConnectionPhase.connecting => strings.connecting,
    ConnectionPhase.switching => strings.switchingNode,
    ConnectionPhase.disconnecting => strings.disconnecting,
    ConnectionPhase.idle =>
      connection.running ? strings.connected : strings.disconnected,
  };
}

/// The big connect button plus status, progress, cancel and
/// error/retry. Pure presentation (all state via constructor) so
/// widget tests can drive every phase without providers or a core.
/// Fixed sizes keep the layout from jumping between states.
class ConnectPanel extends StatelessWidget {
  const ConnectPanel({
    super.key,
    required this.connection,
    required this.canConnect,
    required this.onPrimary,
    required this.onCancel,
    required this.onRetry,
    this.pulse,
  });

  final ConnectionState connection;
  final bool canConnect;
  final VoidCallback onPrimary;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final Animation<double>? pulse;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    final busy = connection.busy;
    final buttonLabel = busy
        ? connectionPhaseLabel(strings, connection)
        : connection.running
            ? strings.disconnect
            : strings.connect;
    final statusLabel = connectionPhaseLabel(strings, connection);

    Widget button = SizedBox(
      width: 180,
      height: 180,
      child: FilledButton(
        style: FilledButton.styleFrom(
          shape: const CircleBorder(),
          backgroundColor: connection.running || busy
              ? theme.colorScheme.primary
              : theme.colorScheme.surfaceContainerHighest,
          foregroundColor: connection.running || busy
              ? theme.colorScheme.onPrimary
              : theme.colorScheme.onSurface,
        ),
        onPressed:
            busy || (!connection.running && !canConnect) ? null : onPrimary,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            SizedBox(
              width: 48,
              height: 48,
              child: busy
                  ? const CircularProgressIndicator()
                  : Icon(
                      Icons.power_settings_new,
                      size: 48,
                      semanticLabel: buttonLabel,
                    ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                buttonLabel,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
    final animation = pulse;
    if (animation != null) {
      button = AnimatedBuilder(
        animation: animation,
        builder: (context, child) {
          final scale =
              connection.running || busy ? 1.0 + (animation.value * 0.04) : 1.0;
          return Transform.scale(scale: scale, child: child);
        },
        child: button,
      );
    }

    final error = connection.error;
    return Column(
      children: <Widget>[
        Center(child: button),
        const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: Text(
            statusLabel,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
        ),
        // Reserved slot: cancel appearing/disappearing must not
        // shove the cards below it up and down.
        SizedBox(
          height: 48,
          child: connection.canCancel
              ? TextButton.icon(
                  onPressed: onCancel,
                  icon: const Icon(Icons.close),
                  label: Text(strings.cancelConnection),
                )
              : null,
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          alignment: Alignment.topCenter,
          child: error == null
              ? const SizedBox.shrink()
              : ErrorBanner(
                  title: error == 'no_nodes'
                      ? strings.noNodeSelected
                      : strings.connectionFailed,
                  details: error == 'no_nodes' ? null : error,
                  onRetry: canConnect || connection.lastAttemptAutoPilot
                      ? onRetry
                      : null,
                ),
        ),
      ],
    );
  }
}

class _WarningsCard extends StatelessWidget {
  const _WarningsCard({required this.warnings});

  final List<CoreWarning> warnings;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Icon(Icons.warning_amber_outlined),
                const SizedBox(width: 8),
                Text(
                  strings.warnings,
                  style: theme.textTheme.titleSmall,
                ),
              ],
            ),
            for (final warning in warnings)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SelectableText(warning.message),
              ),
          ],
        ),
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: <Widget>[
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontFeatures: const <FontFeature>[
                FontFeature.tabularFigures(),
              ],
            ),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// Session clock with its own 1s ticker, so the tick rebuilds this
/// metric only — not the whole Home screen (the old screen-level
/// setState rebuilt every card every second).
class _SessionMetric extends StatefulWidget {
  const _SessionMetric({
    required this.label,
    required this.since,
    required this.running,
  });

  final String label;
  final DateTime? since;
  final bool running;

  @override
  State<_SessionMetric> createState() => _SessionMetricState();
}

class _SessionMetricState extends State<_SessionMetric> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(_SessionMetric oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  void _syncTicker() {
    final shouldTick = widget.running && widget.since != null;
    if (shouldTick && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!shouldTick) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final since = widget.since;
    final elapsed =
        since == null ? Duration.zero : DateTime.now().difference(since);
    return _Metric(label: widget.label, value: formatDuration(elapsed));
  }
}

class _TrafficCard extends ConsumerWidget {
  const _TrafficCard({
    required this.profile,
    required this.sessionUp,
    required this.sessionDown,
  });

  final Profile? profile;
  final int sessionUp;
  final int sessionDown;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppStrings.of(context);
    final usageAsync = ref.watch(usageProvider);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              strings.subscriptionTraffic,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            usageAsync.when(
              // Fixed-height placeholders keep the card from jumping
              // when usage arrives.
              loading: () => const SizedBox(
                height: 140,
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (error, _) => ErrorBanner(
                title: strings.usageLoadFailed,
                details: '$error',
                onRetry: () => ref.invalidate(usageProvider),
              ),
              data: (usage) => _TrafficBody(
                usage: usage,
                profile: profile,
                sessionUp: sessionUp,
                sessionDown: sessionDown,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TrafficBody extends StatelessWidget {
  const _TrafficBody({
    required this.usage,
    required this.profile,
    required this.sessionUp,
    required this.sessionDown,
  });

  final List<UsageDay> usage;
  final Profile? profile;
  final int sessionUp;
  final int sessionDown;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final summary = aggregateTraffic(
      usage,
      now: DateTime.now(),
      sessionUpBytes: sessionUp,
      sessionDownBytes: sessionDown,
    );
    final subscription = profile?.subscription;
    final now = DateTime.now();
    final maxDay = summary.last7Days
        .map((d) => d.totalBytes)
        .fold<int>(1, (a, b) => a > b ? a : b);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            _Metric(
              label: strings.todayUsage,
              value: formatBytes(summary.today.totalBytes),
            ),
            _Metric(
              label: strings.weekUsage,
              value: formatBytes(summary.weekTotalBytes),
            ),
            _Metric(
              label: strings.totalLocalUsage,
              value: formatBytes(summary.totalBytes),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Semantics(
          label: '${strings.last7Days}: ${formatBytes(summary.weekTotalBytes)}',
          child: SizedBox(
            height: 72,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                for (final day in summary.last7Days)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: <Widget>[
                          Container(
                            height: 4 + (52 * day.totalBytes / maxDay),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            day.day.substring(8),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (subscription != null) ...<Widget>[
          const Divider(height: 24),
          if (!subscription.quotaKnown)
            // No subscription-userinfo headers: quota is unknown,
            // not unlimited.
            Text('${strings.remainingTraffic}: ${strings.unknown}')
          else if (subscription.isUnlimited)
            Text('${strings.remainingTraffic}: ${strings.unlimited}')
          else ...<Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Text(strings.remainingTraffic),
                Text(formatBytes(subscription.remainingBytes ?? 0)),
              ],
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: subscription.usedFraction ?? 0,
            ),
          ],
          if (subscription.expire > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                subscription.isExpiredAt(now)
                    ? strings.expired
                    : '${subscription.daysToExpiry(now)} ${strings.daysToExpiry}',
              ),
            ),
        ],
      ],
    );
  }
}
