import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/log_redact.dart';

void main() {
  group('redactSecrets', () {
    test('redacts node URIs and UUIDs', () {
      const uuid = '123e4567-e89b-12d3-a456-426614174000';
      final out = redactSecrets('connect vless://$uuid@example.com:443#n');
      expect(out, isNot(contains(uuid)));
      expect(out, isNot(contains('vless://')));
      expect(out, contains('[REDACTED]'));
    });

    test('redacts key=value secrets', () {
      final out = redactSecrets(
        'PrivateKey=abcdefghijklmnopqrstuvwxyz0123456789abcd= password=hunter2',
      );
      expect(out, isNot(contains('hunter2')));
      expect(out, isNot(contains('abcdefghijklmnopqrstuvwxyz')));
    });

    test('redacts URL query tokens', () {
      final out = redactSecrets(
        'GET https://example.com/sub?token=supersecrettoken&x=1',
      );
      expect(out, isNot(contains('supersecrettoken')));
      expect(out, contains('x=1'));
    });

    test('redacts long base64 and hex blobs', () {
      final blob = 'A' * 64;
      expect(redactSecrets('key $blob end'), isNot(contains(blob)));
      final hex = '0123456789abcdef' * 4;
      expect(redactSecrets('hash $hex end'), isNot(contains(hex)));
    });

    test('keeps ordinary log text intact', () {
      const line = 'connected tag=node-1 protocol=vless ms=42';
      expect(redactSecrets(line), line);
    });
  });

  group('DiagnosticsLog', () {
    test('redacts on insert and export, caps capacity', () {
      final log = DiagnosticsLog(capacity: 2);
      log.add('first password=secret1');
      log.add('second');
      log.add('third');
      expect(log.entries.length, 2);
      expect(log.exportRedacted(), isNot(contains('secret1')));
    });
  });
}
