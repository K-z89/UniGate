import 'dart:convert';

import 'clipboard_detect.dart';
import 'core_bridge.dart';
import 'models.dart';

/// Import-kind tokens the core reports in `Result.kind`. These describe
/// the payload format (e.g. a subscription body that happened to be a
/// base64 URI list) and must never be shown as a profile title/subtitle.
const Set<String> importKindTokens = <String>{
  'base64',
  'uri',
  'uri_list',
  'subscription_url',
  'subscription',
  'wireguard_conf',
  'wireguard_zip',
  'clash_yaml',
  'singbox_json',
  'mtproto',
  'unknown',
};

bool isImportKindToken(String? value) =>
    value != null && importKindTokens.contains(value.trim().toLowerCase());

/// Decodes a subscription `profile-title` header value.
///
/// Panels commonly send `profile-title: base64:<utf8-base64>`; the core
/// decodes that already, but the app decodes defensively too (older
/// cores, titles stored before the core fix, percent-encoded values).
/// Returns null when nothing usable remains, including when the value
/// is just an import-kind token such as "base64".
String? decodeProfileTitle(String? raw) {
  if (raw == null) return null;
  var title = raw.trim();
  if (title.isEmpty) return null;
  if (title.toLowerCase().startsWith('base64:')) {
    final payload = title.substring('base64:'.length).trim();
    final decoded = _decodeBase64Utf8(payload);
    if (decoded == null) return null;
    title = decoded.trim();
  } else if (title.contains('%')) {
    try {
      title = Uri.decodeComponent(title).trim();
    } on FormatException {
      // Keep the raw value.
    } on ArgumentError {
      // Keep the raw value.
    }
  }
  if (title.isEmpty || isImportKindToken(title)) return null;
  return title;
}

String? _decodeBase64Utf8(String payload) {
  var normalized = payload.replaceAll(RegExp(r'\s+'), '');
  normalized = normalized.replaceAll('-', '+').replaceAll('_', '/');
  final remainder = normalized.length % 4;
  if (remainder == 1) return null;
  if (remainder != 0) {
    normalized = normalized.padRight(normalized.length + (4 - remainder), '=');
  }
  try {
    return utf8.decode(base64.decode(normalized));
  } on FormatException {
    return null;
  }
}

/// Host part of a subscription URL, for use as a fallback title. Only
/// the host is ever extracted; the full URL (which carries the account
/// token) is never stored in the profile row or logged.
String? subscriptionHostOf(String? url) {
  if (url == null) return null;
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty) return null;
  return uri.host;
}

/// Title to store for a freshly imported/refreshed profile.
///
/// Fallback chain: decoded subscription profile-title -> subscription
/// host -> single imported node's name -> '' (the UI then shows a
/// localized generic label). A multi-node subscription must never take
/// its title from the first node: panels prepend dummy "info" nodes
/// (e.g. an instruction to update the subscription link), which is how
/// that instruction text ended up as the profile name.
String resolveImportedProfileTitle(
  ImportResult result, {
  required ImportKind kind,
  String? rawInput,
}) {
  final headerTitle = decodeProfileTitle(result.subscription?.title);
  if (headerTitle != null) return headerTitle;
  final isSubscription =
      kind == ImportKind.subscriptionUrl || result.subscription != null;
  if (isSubscription) {
    final host = result.subscriptionHost ??
        (kind == ImportKind.subscriptionUrl
            ? subscriptionHostOf(rawInput)
            : null);
    if (host != null && host.isNotEmpty) return host;
    return '';
  }
  if (result.nodes.length == 1) {
    final name = result.nodes.first.name.trim();
    if (name.isNotEmpty && !isImportKindToken(name)) return name;
  }
  if (result.nodes.isEmpty && result.mtproto.length == 1) {
    final name = result.mtproto.first.name.trim();
    if (name.isNotEmpty && !isImportKindToken(name)) return name;
  }
  return '';
}

/// Title to display for a stored [profile], healing rows written by
/// older builds: kind tokens ("base64") and, for subscriptions, a title
/// copied from the first (dummy/info) node fall back to [fallback].
String profileDisplayTitle(
  Profile profile, {
  required List<NodeProfile> profileNodes,
  required String fallback,
}) {
  final title = decodeProfileTitle(profile.title);
  if (title == null) return fallback;
  if (profile.isSubscription &&
      profileNodes.length > 1 &&
      title == profileNodes.first.name.trim()) {
    return fallback;
  }
  return title;
}
