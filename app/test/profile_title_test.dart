import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/clipboard_detect.dart';
import 'package:unigate/core/core_bridge.dart';
import 'package:unigate/core/models.dart';
import 'package:unigate/core/profile_title.dart';

ImportedNode _node(String name) => ImportedNode(
      id: '',
      name: name,
      protocol: 'trojan',
      server: 'example.com',
      port: 443,
      raw: 'trojan://secret@example.com:443',
    );

void main() {
  group('decodeProfileTitle', () {
    test('decodes base64: profile-title (Persian)', () {
      const title = 'اشتراک من';
      final encoded = 'base64:${base64.encode(utf8.encode(title))}';
      expect(decodeProfileTitle(encoded), title);
    });

    test('decodes base64: without padding and url-safe alphabet', () {
      const title = 'My Subscription >>';
      final encoded =
          'base64:${base64Url.encode(utf8.encode(title)).replaceAll('=', '')}';
      expect(decodeProfileTitle(encoded), title);
    });

    test('plain title passes through, kind tokens are rejected', () {
      expect(decodeProfileTitle('  Panel A '), 'Panel A');
      expect(decodeProfileTitle('base64'), isNull);
      expect(decodeProfileTitle('uri_list'), isNull);
      expect(decodeProfileTitle(''), isNull);
      expect(decodeProfileTitle(null), isNull);
      expect(decodeProfileTitle('base64:not!!base64'), isNull);
    });
  });

  group('resolveImportedProfileTitle', () {
    test(
        'subscription without header title falls back to host, '
        'not first node name', () {
      final result = ImportResult(
        type: 'base64',
        nodes: <ImportedNode>[
          _node('هر چند وقت یکبار ساب لینک رو آپدیت کنید'),
          _node('Germany 1'),
        ],
        mtproto: const <ImportedMtProto>[],
        subscription: const SubscriptionInfo(),
        subscriptionHost: 'panel.example.com',
      );
      expect(
        resolveImportedProfileTitle(
          result,
          kind: ImportKind.subscriptionUrl,
          rawInput: 'https://panel.example.com/sub/secret-token',
        ),
        'panel.example.com',
      );
    });

    test('header title wins over host', () {
      final result = ImportResult(
        type: 'base64',
        nodes: <ImportedNode>[_node('Germany 1')],
        mtproto: const <ImportedMtProto>[],
        subscription: const SubscriptionInfo(title: 'Mobutu VPN'),
        subscriptionHost: 'panel.example.com',
      );
      expect(
        resolveImportedProfileTitle(result, kind: ImportKind.subscriptionUrl),
        'Mobutu VPN',
      );
    });

    test('still-encoded header title is decoded', () {
      final result = ImportResult(
        type: 'base64',
        nodes: <ImportedNode>[_node('Germany 1')],
        mtproto: const <ImportedMtProto>[],
        subscription: SubscriptionInfo(
          title: 'base64:${base64.encode(utf8.encode('پلن طلایی'))}',
        ),
      );
      expect(
        resolveImportedProfileTitle(result, kind: ImportKind.subscriptionUrl),
        'پلن طلایی',
      );
    });

    test('single URI import uses the node name', () {
      final result = ImportResult(
        type: 'uri',
        nodes: <ImportedNode>[_node('My Server')],
        mtproto: const <ImportedMtProto>[],
      );
      expect(
        resolveImportedProfileTitle(result, kind: ImportKind.singleUri),
        'My Server',
      );
    });

    test('multi-node non-subscription import has no fake title', () {
      final result = ImportResult(
        type: 'uri_list',
        nodes: <ImportedNode>[_node('A'), _node('B')],
        mtproto: const <ImportedMtProto>[],
      );
      expect(
        resolveImportedProfileTitle(result, kind: ImportKind.singleUri),
        '',
      );
    });
  });

  group('profileDisplayTitle healing', () {
    Profile profile(String title, {bool subscription = true}) => Profile(
          id: 'p1',
          title: title,
          sourceType: 'base64',
          subscriptionSecretKey: subscription ? 'k' : null,
          createdAtMs: 0,
        );

    NodeProfile node(String name) => NodeProfile(
          id: name,
          profileId: 'p1',
          name: name,
          protocol: 'vless',
          server: 'example.com',
          port: 443,
          secretKey: 'k-$name',
        );

    test('stored "base64" title falls back', () {
      expect(
        profileDisplayTitle(
          profile('base64'),
          profileNodes: <NodeProfile>[node('A')],
          fallback: 'Subscription',
        ),
        'Subscription',
      );
    });

    test('subscription title copied from dummy first node falls back', () {
      const instruction = 'هر چند وقت یکبار ساب لینک رو آپدیت کنید';
      expect(
        profileDisplayTitle(
          profile(instruction),
          profileNodes: <NodeProfile>[node(instruction), node('Germany 1')],
          fallback: 'Subscription',
        ),
        'Subscription',
      );
    });

    test('legit title is kept', () {
      expect(
        profileDisplayTitle(
          profile('Mobutu VPN'),
          profileNodes: <NodeProfile>[node('Germany 1'), node('France 1')],
          fallback: 'Subscription',
        ),
        'Mobutu VPN',
      );
    });
  });

  group('subscription quota known vs unknown', () {
    test('all-zero metadata means unknown, not unlimited', () {
      const sub = SubscriptionInfo();
      expect(sub.quotaKnown, isFalse);
    });

    test('unlimited plan with expiry is known-unlimited', () {
      const sub = SubscriptionInfo(total: 0, expire: 1893456000);
      expect(sub.quotaKnown, isTrue);
      expect(sub.isUnlimited, isTrue);
    });

    test('quota plan is known', () {
      const sub = SubscriptionInfo(total: 1000, download: 5);
      expect(sub.quotaKnown, isTrue);
      expect(sub.remainingBytes, 995);
    });
  });

  group('probe failure classification', () {
    test('only real timeouts are labelled timeout', () {
      expect(
        const ProbeResult(id: 'a', error: 'dial tcp: i/o timeout').failure,
        ProbeFailure.timeout,
      );
      expect(
        const ProbeResult(id: 'a', error: 'context deadline exceeded').failure,
        ProbeFailure.timeout,
      );
      expect(
        const ProbeResult(id: 'a', error: 'connection refused').failure,
        ProbeFailure.failed,
      );
      expect(
        const ProbeResult(id: 'a', ms: 42).failure,
        isNull,
      );
      expect(
        const ProbeResult(id: 'a', error: 'x', errorKind: 'timeout').failure,
        ProbeFailure.timeout,
      );
      expect(
        const ProbeResult(
          id: 'a',
          error: 'dial timeout',
          errorKind: 'refused',
        ).failure,
        ProbeFailure.failed,
      );
      final parsed = parseProbeResults(
        '{"ok":true,"data":{"results":[{"delay_ms":-1,'
        '"error":"nope","error_kind":"dns"}]}}',
        <Map<String, dynamic>>[
          <String, dynamic>{'id': 'n1'},
        ],
      );
      expect(parsed.single.errorKind, 'dns');
      expect(parsed.single.failure, ProbeFailure.failed);
    });
  });

  test('stats available flag parsed', () {
    final stats = CoreStats.fromJson(<String, dynamic>{
      'uplink_bytes': 0,
      'downlink_bytes': 0,
      'available': false,
    });
    expect(stats.available, isFalse);
  });

  test('import result keeps only subscription host, not the token URL', () {
    final result = ImportResult.fromJson(<String, dynamic>{
      'kind': 'base64',
      'nodes': const <Map<String, dynamic>>[],
      'subscription': <String, dynamic>{
        'url': 'https://panel.example.com/sub/secret-token',
        'total': 100,
      },
    });
    expect(result.subscriptionHost, 'panel.example.com');
  });
}
