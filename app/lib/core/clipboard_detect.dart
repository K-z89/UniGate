import 'dart:convert';

enum ImportKind { subscriptionUrl, singleUri, wireguardConf, base64, unknown }

const _nodeSchemes = <String>{
  'vless',
  'vmess',
  'trojan',
  'ss',
  'ssr',
  'hysteria',
  'hysteria2',
  'hy2',
  'tuic',
  'wireguard',
  'wg',
  'socks',
  'socks5',
  'http-proxy',
};

ImportKind classifyImport(String rawInput) {
  final raw = rawInput.trim();
  if (raw.isEmpty) return ImportKind.unknown;

  if (_looksLikeWireGuardConf(raw)) return ImportKind.wireguardConf;

  final lines = raw
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();

  if (lines.isNotEmpty && lines.every(_isNodeUri)) {
    return ImportKind.singleUri;
  }

  final lower = raw.toLowerCase();
  if (lower.startsWith('tg://proxy') ||
      lower.startsWith('https://t.me/proxy') ||
      lower.startsWith('http://t.me/proxy')) {
    return ImportKind.singleUri;
  }

  if (lines.length == 1 &&
      (lower.startsWith('http://') || lower.startsWith('https://'))) {
    final uri = Uri.tryParse(raw);
    if (uri != null && uri.host.isNotEmpty) {
      return ImportKind.subscriptionUrl;
    }
    return ImportKind.unknown;
  }

  if (_looksLikeBase64Payload(raw)) return ImportKind.base64;

  return ImportKind.unknown;
}

bool _looksLikeWireGuardConf(String raw) {
  final lower = raw.toLowerCase();
  return lower.contains('[interface]') &&
      lower.contains('privatekey') &&
      lower.contains('[peer]');
}

bool _isNodeUri(String line) {
  final sep = line.indexOf('://');
  if (sep <= 0) return false;
  final scheme = line.substring(0, sep).toLowerCase();
  return _nodeSchemes.contains(scheme);
}

bool _looksLikeBase64Payload(String raw) {
  final compact = raw.replaceAll(RegExp(r'\s+'), '');
  if (compact.length < 16) return false;
  if (!RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(compact)) return false;
  var normalized = compact.replaceAll('-', '+').replaceAll('_', '/');
  final remainder = normalized.length % 4;
  if (remainder == 1) return false;
  if (remainder != 0) {
    normalized = normalized.padRight(normalized.length + (4 - remainder), '=');
  }
  try {
    final decoded = utf8.decode(base64.decode(normalized));
    return decoded.contains('://') ||
        _looksLikeWireGuardConf(decoded) ||
        decoded.trim().startsWith('{') ||
        decoded.trim().startsWith('[');
  } on FormatException {
    return false;
  }
}
