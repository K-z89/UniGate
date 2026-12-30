import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/clipboard_detect.dart';
import '../../core/core_bridge.dart';
import '../../core/models.dart';
import '../../core/profile_title.dart';
import '../../core/providers.dart';
import '../../l10n/app_strings.dart';
import 'qr_scan_page.dart';

class ProfilesScreen extends ConsumerStatefulWidget {
  const ProfilesScreen({super.key});

  @override
  ConsumerState<ProfilesScreen> createState() => _ProfilesScreenState();
}

class _ProfilesScreenState extends ConsumerState<ProfilesScreen> {
  bool _sortByLatency = false;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final library = ref.watch(libraryProvider);
    final settings = ref.watch(settingsProvider);
    final probes = ref.watch(probeProvider);
    final nodes = List<NodeProfile>.of(library.nodes);
    if (_sortByLatency) {
      nodes.sort((a, b) {
        final am = probes[a.id]?.ms ?? 1 << 30;
        final bm = probes[b.id]?.ms ?? 1 << 30;
        return am.compareTo(bm);
      });
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(strings.profiles),
        actions: <Widget>[
          IconButton(
            tooltip: strings.testAll,
            icon: const Icon(Icons.speed),
            onPressed: nodes.isEmpty
                ? null
                : () => ref
                    .read(probeProvider.notifier)
                    .probeNodes(nodes, ProbeKind.real),
          ),
          IconButton(
            tooltip: strings.sortByLatency,
            icon: Icon(
              _sortByLatency ? Icons.sort : Icons.sort_by_alpha,
            ),
            onPressed: () => setState(() => _sortByLatency = !_sortByLatency),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: strings.addProfile,
        onPressed: () => _showAddSheet(context),
        child: const Icon(Icons.add),
      ),
      body: library.loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              // Bottom padding clears the FAB (56dp + margins) so the
              // last card's ping buttons are reachable, not hidden
              // under the + button.
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 112),
              children: <Widget>[
                for (final profile in library.profiles)
                  Card(
                    child: ListTile(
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
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (profile.isSubscription)
                            IconButton(
                              tooltip: strings.refreshSubscription,
                              icon: const Icon(Icons.refresh),
                              onPressed: () => _refresh(profile),
                            ),
                          IconButton(
                            tooltip: strings.delete,
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => ref
                                .read(libraryProvider.notifier)
                                .deleteProfile(profile),
                          ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                Text(
                  strings.nodes,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (nodes.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Text(strings.noNodes),
                  ),
                for (final node in nodes)
                  NodeCard(
                    node: node,
                    selected: settings.activeNodeId == node.id,
                    latencyText: _latencyText(
                      probes[node.id],
                      probing: probes.isProbing(node.id),
                      strings: strings,
                    ),
                    probing: probes.isProbing(node.id),
                    onTap: () =>
                        ref.read(settingsProvider.notifier).selectNode(node),
                    onTcpPing: () => ref
                        .read(probeProvider.notifier)
                        .probeNodes(<NodeProfile>[node], ProbeKind.tcp),
                    onRealDelay: () => ref
                        .read(probeProvider.notifier)
                        .probeNodes(<NodeProfile>[node], ProbeKind.real),
                  ),
                if (library.mtproto.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 16),
                  Text(
                    strings.mtproto,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  for (final proxy in library.mtproto)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              proxy.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: <Widget>[
                                const Chip(
                                  label: Text('MTP'),
                                  visualDensity: VisualDensity.compact,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '${proxy.host}:${proxy.port}'
                                    '${_latencyText(probes[proxy.id], probing: probes.isProbing(proxy.id), strings: strings)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                IconButton(
                                  tooltip: strings.tcpPing,
                                  icon: const Icon(Icons.network_ping),
                                  onPressed: () => ref
                                      .read(probeProvider.notifier)
                                      .probeMtProto(<MtProtoProxy>[proxy]),
                                ),
                                IconButton(
                                  tooltip: strings.openInTelegram,
                                  icon: const Icon(Icons.send_outlined),
                                  onPressed: () => _openTelegram(proxy),
                                ),
                                IconButton(
                                  tooltip: strings.copy,
                                  icon: const Icon(Icons.copy_outlined),
                                  onPressed: () => _copyTelegramLink(proxy),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            ),
    );
  }

  Future<void> _refresh(Profile profile) async {
    final strings = AppStrings.of(context);
    try {
      await ref.read(libraryProvider.notifier).refreshSubscription(profile);
      if (!mounted) return;
      _showMessage(strings.imported);
    } on Object catch (e) {
      ref.read(diagnosticsLogProvider).add('subscription refresh failed: $e');
      if (!mounted) return;
      _showMessage('${strings.importFailed}: $e');
    }
  }

  String _latencyText(
    ProbeResult? result, {
    required bool probing,
    required AppStrings strings,
  }) {
    if (probing) return '  •  …';
    if (result == null) return '';
    if (result.ms != null) return '  •  ${result.ms} ${strings.ms}';
    return result.failure == ProbeFailure.timeout
        ? '  •  ${strings.timeout}'
        : '  •  ${strings.probeFailed}';
  }

  Future<String?> _telegramLink(MtProtoProxy proxy) async {
    final secret = await ref.read(secureStoreProvider).read(proxy.secretKey);
    if (secret == null || secret.isEmpty) return null;
    return 'tg://proxy?server=${Uri.encodeQueryComponent(proxy.host)}'
        '&port=${proxy.port}'
        '&secret=${Uri.encodeQueryComponent(secret)}';
  }

  Future<void> _openTelegram(MtProtoProxy proxy) async {
    final link = await _telegramLink(proxy);
    if (link == null) return;
    final launched = await launchUrl(Uri.parse(link));
    if (!launched && mounted) {
      await _copyTelegramLink(proxy);
    }
  }

  Future<void> _copyTelegramLink(MtProtoProxy proxy) async {
    final strings = AppStrings.of(context);
    final link = await _telegramLink(proxy);
    if (link == null || !mounted) return;
    await Clipboard.setData(ClipboardData(text: link));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.copied)),
    );
  }

  void _showAddSheet(BuildContext context) {
    final strings = AppStrings.of(context);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                leading: const Icon(Icons.content_paste),
                title: Text(strings.pasteClipboard),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  final data = await Clipboard.getData(Clipboard.kTextPlain);
                  final text = data?.text?.trim() ?? '';
                  if (!mounted) return;
                  if (text.isEmpty) {
                    _showMessage(strings.clipboardEmpty);
                    return;
                  }
                  await _import(text);
                },
              ),
              ListTile(
                leading: const Icon(Icons.qr_code_scanner),
                title: Text(strings.scanQr),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  final scanned = await Navigator.of(context).push<String>(
                    MaterialPageRoute<String>(
                      builder: (_) => const QrScanPage(),
                    ),
                  );
                  if (scanned != null && scanned.isNotEmpty && mounted) {
                    await _import(scanned);
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.file_open_outlined),
                title: Text(strings.importFile),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await _importFile();
                },
              ),
              const SizedBox(height: 16),
            ],
          ),
        );
      },
    );
  }

  Future<void> _importFile() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const <String>['conf', 'zip', 'json', 'txt'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.single;
    final bytes = file.bytes;
    if (bytes == null) return;
    final extension = (file.extension ?? '').toLowerCase();
    final raw = extension == 'zip'
        ? base64Encode(bytes)
        : utf8.decode(bytes, allowMalformed: true);
    await _import(raw);
  }

  Future<void> _import(String raw) async {
    final strings = AppStrings.of(context);
    final kind = classifyImport(raw);
    if (kind == ImportKind.unknown) {
      _showMessage(strings.unknownFormat);
      return;
    }
    try {
      await ref.read(libraryProvider.notifier).importRaw(raw, kind);
      if (!mounted) return;
      _showMessage(strings.imported);
    } on Object catch (e) {
      ref.read(diagnosticsLogProvider).add('import failed: $e');
      if (!mounted) return;
      _showMessage('${strings.importFailed}: $e');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
}

/// One node row. Two-row layout: the name gets the full card width on
/// the first row (single line, ellipsis), and protocol/host/actions
/// share the second. The old single ListTile squeezed the title
/// between a protocol chip and an Active chip + two icon buttons, so
/// at phone widths the name wrapped one word per line. Directional
/// layout (Row/Expanded) keeps it correct in RTL too.
class NodeCard extends StatelessWidget {
  const NodeCard({
    super.key,
    required this.node,
    required this.selected,
    required this.latencyText,
    required this.probing,
    required this.onTap,
    required this.onTcpPing,
    required this.onRealDelay,
  });

  final NodeProfile node;
  final bool selected;
  final String latencyText;
  final bool probing;
  final VoidCallback onTap;
  final VoidCallback onTcpPing;
  final VoidCallback onRealDelay;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      node.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  if (selected) ...<Widget>[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        strings.active,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: <Widget>[
                  Chip(
                    label: Text(node.protocol.toUpperCase()),
                    visualDensity: VisualDensity.compact,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${node.server}:${node.port}$latencyText',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  if (probing)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else ...<Widget>[
                    IconButton(
                      tooltip: strings.tcpPing,
                      icon: const Icon(Icons.network_ping),
                      onPressed: onTcpPing,
                    ),
                    IconButton(
                      tooltip: strings.realDelay,
                      icon: const Icon(Icons.timer_outlined),
                      onPressed: onRealDelay,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
