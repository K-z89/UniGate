const _placeholder = '[REDACTED]';

String redactSecrets(String input) {
  var out = input;

  out = out.replaceAll(
    RegExp(
      r'\b(?:vless|vmess|trojan|ss|ssr|hysteria2?|hy2|tuic|wireguard|wg|tg)://\S+',
      caseSensitive: false,
    ),
    _placeholder,
  );
  out = out.replaceAll(
    RegExp(
      r'\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b',
      caseSensitive: false,
    ),
    _placeholder,
  );
  out = out.replaceAllMapped(
    RegExp(
      r'(private[_-]?key|public[_-]?key|preshared[_-]?key|password|passwd|secret|token|authorization|api[_-]?key)\s*[:=]\s*[^&\s]+',
      caseSensitive: false,
    ),
    (m) => '${m.group(1)}=$_placeholder',
  );
  out = out.replaceAllMapped(
    RegExp(
      r'([?&](?:token|secret|password|key|auth)=)[^&\s]+',
      caseSensitive: false,
    ),
    (m) => '${m.group(1)}$_placeholder',
  );
  out = out.replaceAll(
    RegExp(r'\b[A-Za-z0-9+/]{40,}={0,2}\b'),
    _placeholder,
  );
  out = out.replaceAll(RegExp(r'\b[0-9a-fA-F]{32,}\b'), _placeholder);
  return out;
}

class DiagnosticsLog {
  DiagnosticsLog({this.capacity = 500});

  final int capacity;
  final List<String> _entries = <String>[];

  List<String> get entries => List<String>.unmodifiable(_entries);

  void add(String message) {
    final stamp = DateTime.now().toUtc().toIso8601String();
    _entries.add('$stamp ${redactSecrets(message)}');
    while (_entries.length > capacity) {
      _entries.removeAt(0);
    }
  }

  String exportRedacted() => _entries.map(redactSecrets).join('\n');

  void clear() => _entries.clear();
}
