import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/clipboard_detect.dart';

void main() {
  group('classifyImport', () {
    test('subscription URL', () {
      expect(
        classifyImport('https://example.com/sub?token=abc'),
        ImportKind.subscriptionUrl,
      );
      expect(
        classifyImport(' http://sub.example.org/link '),
        ImportKind.subscriptionUrl,
      );
    });

    test('single node URIs', () {
      expect(
        classifyImport('vless://uuid@example.com:443?security=tls#node'),
        ImportKind.singleUri,
      );
      expect(
        classifyImport('trojan://pass@example.com:443#node'),
        ImportKind.singleUri,
      );
      expect(
        classifyImport('ss://YWVzLTI1Ni1nY206cGFzcw@example.com:8388#node'),
        ImportKind.singleUri,
      );
      expect(
        classifyImport('hysteria2://pass@example.com:443#node'),
        ImportKind.singleUri,
      );
    });

    test('multiple node URIs, one per line', () {
      const raw = 'vless://uuid@a.example.com:443#a\n'
          'trojan://pass@b.example.com:443#b';
      expect(classifyImport(raw), ImportKind.singleUri);
    });

    test('mtproto links', () {
      expect(
        classifyImport('tg://proxy?server=example.com&port=443&secret=ee00'),
        ImportKind.singleUri,
      );
      expect(
        classifyImport('https://t.me/proxy?server=example.com&port=443'),
        ImportKind.singleUri,
      );
    });

    test('wireguard conf', () {
      const conf = '[Interface]\n'
          'PrivateKey = abcdefghijklmnopqrstuvwxyz0123456789abcd=\n'
          'Address = 10.0.0.2/32\n'
          '[Peer]\n'
          'PublicKey = abcdefghijklmnopqrstuvwxyz0123456789abcd=\n'
          'Endpoint = example.com:51820\n';
      expect(classifyImport(conf), ImportKind.wireguardConf);
    });

    test('base64 subscription payload', () {
      final payload = base64Encode(
        utf8.encode('vless://uuid@example.com:443#node'),
      );
      expect(classifyImport(payload), ImportKind.base64);
    });

    test('unknown inputs', () {
      expect(classifyImport(''), ImportKind.unknown);
      expect(classifyImport('hello world'), ImportKind.unknown);
      expect(classifyImport('https://'), ImportKind.unknown);
      expect(classifyImport('not a link at all!!!'), ImportKind.unknown);
    });
  });
}
