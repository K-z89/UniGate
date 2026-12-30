import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/models.dart';
import '../../core/profile_title.dart';
import '../../core/providers.dart';
import '../../core/traffic.dart';
import '../../l10n/app_strings.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _pulse.dispose();
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final settings = ref.watch(settingsProvider);
    final library = ref.watch(libraryProvider);
    final connection = ref.watch(connectionProvider);
    final stats = ref.watch(statsProvider).valueOrNull ?? const CoreStats();
    final probes = ref.watch(probeProvider);
    final settingsLoaded = ref.watch(settingsLoadedProvider);
    final activeNode = resolveSelectedNode(library, settings);
    final activeProfile = library.profileById(activeNode?.profileId);
    final latency = activeNode == null ? null : probes[activeNode.id]?.ms;
    final session = connection.since == null
        ? Duration.zero
        : DateTime.now().difference(connection.since!);
    final theme = Theme.of(context);

    // Until persisted settings/library have loaded, the defaults
    // (no selection, English) are not the truth; don't flash
    // "No node selected" at a user who has profiles.
    if (library.loading || !settingsLoaded) {
      return Scaffold(
        appBar: AppBar(title: Text(strings.appTitle)),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(strings.loading),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(strings.appTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Center(
            child: AnimatedBuilder(
              animation: _pulse,
              builder: (context, child) {
                final scale =
                    connection.running ? 1.0 + (_pulse.value * 0.04) : 1.0;
                return Transform.scale(scale: scale, child: child);
              },
              child: SizedBox(
                width: 180,
                height: 180,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    shape: const CircleBorder(),
                    backgroundColor: connection.running
                        ? theme.colorScheme.primary
                        : theme.colorScheme.surfaceContainerHighest,
                    foregroundColor: connection.running
                        ? theme.colorScheme.onPrimary
                        : theme.colorScheme.onSurface,
                  ),
                  onPressed: connection.busy
                      ? null
                      : () async {
                          if (connection.running) {
                            await ref
                                .read(connectionProvider.notifier)
                                .disconnect();
                          } else if (settings.autoPilot) {
                            await ref
                                .read(connectionProvider.notifier)
                                .autoPilotConnect();
                          } else if (activeNode != null) {
                            await ref
                                .read(connectionProvider.notifier)
                                .connect(activeNode);
                          }
                        },
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        Icons.power_settings_new,
                        size: 48,
                        semanticLabel: connection.running
                            ? strings.disconnect
                            : strings.connect,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        connection.busy
                            ? strings.connecting
                            : connection.running
                                ? strings.disconnect
                                : strings.connect,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: Text(
              connection.running ? strings.connected : strings.disconnected,
              style: theme.textTheme.titleMedium,
            ),
          ),
          if (activeNode != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Chip(label: Text(activeNode.protocol.toUpperCase())),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 220),
                      child: Text(
                        activeNode.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            Center(child: Text(strings.noNodeSelected)),
          if (connection.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                connection.error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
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
                  _Metric(
                    label: strings.sessionTime,
                    value: formatDuration(session),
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
                  value: settings.autoPilot,
                  onChanged: (value) => ref
                      .read(settingsProvider.notifier)
                      .mutate((s) => s.copyWith(autoPilot: value)),
                ),
                SwitchListTile(
                  title: Text(strings.warp),
                  subtitle: Text(strings.warpHint),
                  value: settings.warpEnabled,
                  onChanged: (value) => ref
                      .read(settingsProvider.notifier)
                      .mutate((s) => s.copyWith(warpEnabled: value)),
                ),
                SwitchListTile(
                  title: Text(strings.gaming),
                  subtitle: Text(strings.gamingHint),
                  value: settings.gamingEnabled,
                  onChanged: (value) => ref
                      .read(settingsProvider.notifier)
                      .mutate((s) => s.copyWith(gamingEnabled: value)),
                ),
                if (settings.gamingEnabled)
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

  void _showQuickSwitcher(BuildContext context) {
    final strings = AppStrings.of(context);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return Consumer(
          builder: (context, ref, _) {
            final library = ref.watch(libraryProvider);
            final settings = ref.watch(settingsProvider);
            return ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: 24),
              children: <Widget>[
                ListTile(
                  leading: const Icon(Icons.auto_awesome),
                  title: Text(strings.autoPilot),
                  subtitle: Text(strings.autoPilotHint),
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
                for (final profile in library.profiles)
                  ListTile(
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
                      ' • ${library.nodes.where((n) => n.profileId == profile.id).length} ${strings.nodes}',
                    ),
                    onTap: () async {
                      final firstNode = library.nodes
                          .where((n) => n.profileId == profile.id)
                          .firstOrNull;
                      if (firstNode == null) return;
                      Navigator.of(sheetContext).pop();
                      await ref
                          .read(settingsProvider.notifier)
                          .selectNode(firstNode);
                      if (ref.read(connectionProvider).running) {
                        await ref
                            .read(connectionProvider.notifier)
                            .connect(firstNode);
                      }
                    },
                  ),
                const Divider(),
                for (final node in library.nodes)
                  ListTile(
                    leading: Chip(label: Text(node.protocol.toUpperCase())),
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
                    trailing: settings.activeNodeId == node.id
                        ? const Icon(Icons.check_circle)
                        : null,
                    onTap: () async {
                      Navigator.of(sheetContext).pop();
                      await ref
                          .read(settingsProvider.notifier)
                          .selectNode(node);
                      if (ref.read(connectionProvider).running) {
                        await ref
                            .read(connectionProvider.notifier)
                            .connect(node);
                      }
                    },
                  ),
              ],
            );
          },
        );
      },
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
            style: Theme.of(context).textTheme.titleSmall,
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
    final usage = ref.watch(usageProvider).valueOrNull ?? const <UsageDay>[];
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
            SizedBox(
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
        ),
      ),
    );
  }
}
