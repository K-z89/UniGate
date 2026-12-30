import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'log_redact.dart';

/// Best-effort append to `crash.log` in the app support directory.
///
/// Wired to the zone guard / FlutterError / PlatformDispatcher error
/// hooks in main.dart so a Windows freeze-or-crash report has something
/// concrete attached instead of "it just closed". Entries are redacted
/// with the same rules as the diagnostics log, the file is truncated
/// once it grows past [_maxBytes], and every failure here is swallowed:
/// crash logging must never crash the app.
const int _maxBytes = 256 * 1024;

Future<void> appendCrashLog(String message, [StackTrace? stack]) async {
  try {
    final dir = await getApplicationSupportDirectory();
    final file = File(p.join(dir.path, 'crash.log'));
    if (await file.exists() && await file.length() > _maxBytes) {
      await file.writeAsString('');
    }
    final stamp = DateTime.now().toUtc().toIso8601String();
    final entry = StringBuffer('$stamp ${redactSecrets(message)}\n');
    if (stack != null) {
      entry.write('${redactSecrets(stack.toString())}\n');
    }
    await file.writeAsString(entry.toString(), mode: FileMode.append);
  } on Object {
    // Intentionally ignored.
  }
}
