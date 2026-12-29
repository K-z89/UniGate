import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/core_bridge.dart';
import 'package:unigate/core/models.dart';

void main() {
  group('decodeCoreEnvelope', () {
    test('unwraps ok envelope', () {
      final data = decodeCoreEnvelope(
        jsonEncode(<String, dynamic>{
          'ok': true,
          'data': <String, dynamic>{'running': true},
        }),
      );
      expect((data as Map)['running'], isTrue);
    });

    test('throws structured code on error envelope', () {
      expect(
        () => decodeCoreEnvelope(
          '{"ok":false,"error":{"code":"engine_unavailable",'
          '"message":"not linked"}}',
        ),
        throwsA(
          isA<CoreUnavailableException>()
              .having((e) => e.code, 'code', 'engine_unavailable'),
        ),
      );
    });

    test('passes through unenveloped payloads', () {
      expect(decodeCoreEnvelope('{"running":false}'),
          isA<Map<dynamic, dynamic>>());
    });
  });

  group('core JSON shapes', () {
    test('stats snake_case from bridge.Stats', () {
      final stats = CoreStats.fromJson(<String, dynamic>{
        'uplink_bytes': 100,
        'downlink_bytes': 200,
        'uplink_bps': 10.6,
        'downlink_bps': 20.2,
      });
      expect(stats.upTotal, 100);
      expect(stats.downTotal, 200);
      expect(stats.upBps, 10);
      expect(stats.downBps, 20);
    });

    test('status snake_case from bridge.Status', () {
      final status = CoreStatus.fromJson(<String, dynamic>{
        'running': true,
        'engine_ready': true,
        'active_tag': 'node-1',
        'started_at': '2026-12-29T12:00:00Z',
      });
      expect(status.running, isTrue);
      expect(status.engineReady, isTrue);
      expect(status.activeTag, 'node-1');
      expect(status.since, DateTime.utc(2026, 12, 29, 12));
    });

    test('import result kind/nodes/subscription snake_case', () {
      final result = ImportResult.fromJson(<String, dynamic>{
        'kind': 'subscription',
        'nodes': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'A',
            'protocol': 'vless',
            'server': 'example.com',
            'port': 443,
            'raw': 'vless://secret',
          },
        ],
        'mtproto': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'TG',
            'server': 'tg.example.com',
            'port': 443,
            'secret': 'abc',
          },
        ],
        'subscription': <String, dynamic>{
          'upload': 1,
          'download': 2,
          'total': 100,
          'update_interval_hours': 6,
          'support_url': 'https://example.com/support',
        },
      });
      expect(result.type, 'subscription');
      expect(result.nodes.single.nodeJson['protocol'], 'vless');
      expect(result.mtproto.single.host, 'tg.example.com');
      expect(result.subscription?.updateIntervalHours, 6);
      expect(result.subscription?.supportUrl, 'https://example.com/support');
    });

    test('subscription info camelCase still parses (stored JSON)', () {
      final sub = SubscriptionInfo.fromJson(<String, dynamic>{
        'updateInterval': 12,
        'supportUrl': 'https://example.com',
      });
      expect(sub.updateIntervalHours, 12);
    });

    test('build config result tags', () {
      final built = BuildConfigResult.fromJson(<String, dynamic>{
        'config': <String, dynamic>{'outbounds': <dynamic>[]},
        'warnings': <Map<String, dynamic>>[
          <String, dynamic>{'code': 'w1', 'message': 'careful'},
        ],
        'active_tag': 'proxy',
        'final_tag': 'proxy',
        'node_tags': <String>['node-a'],
      });
      expect(built.config, contains('outbounds'));
      expect(built.warnings.single.code, 'w1');
      expect(built.nodeTags, <String>['node-a']);
    });

    test('probe results matched by order, failures mapped', () {
      final requested = <Map<String, dynamic>>[
        <String, dynamic>{'id': 'n1', 'server': 'a.example.com', 'port': 443},
        <String, dynamic>{'id': 'n2', 'server': 'b.example.com', 'port': 443},
      ];
      final results = parseProbeResults(
        <String, dynamic>{
          'mode': 'tcp',
          'results': <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'A',
              'server': 'a.example.com',
              'port': 443,
              'delay_ms': 42.4,
            },
            <String, dynamic>{
              'name': 'B',
              'server': 'b.example.com',
              'port': 443,
              'delay_ms': -1,
              'error': 'timeout',
            },
          ],
        },
        requested,
      );
      expect(results[0].id, 'n1');
      expect(results[0].ms, 42);
      expect(results[0].ok, isTrue);
      expect(results[1].id, 'n2');
      expect(results[1].ok, isFalse);
      expect(results[1].error, 'timeout');
    });

    test('gaming stability payload', () {
      final results = parseProbeResults(
        <String, dynamic>{
          'mode': 'gaming',
          'stability': <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'A',
              'rtt_ms': 30.0,
              'jitter_ms': 2.5,
              'loss_pct': 0.0,
              'ok': true,
            },
          ],
        },
        <Map<String, dynamic>>[
          <String, dynamic>{'id': 'n1'},
        ],
      );
      expect(results.single.ms, 30);
      expect(results.single.jitterMs, 2.5);
    });
  });

  group('FfiCoreBridge', () {
    test('missing library yields structured dll_missing', () async {
      final bridge = FfiCoreBridge(
        libraryPath: '/nonexistent/unigate-definitely-missing.dll',
      );
      await expectLater(
        bridge.status(),
        throwsA(
          isA<CoreUnavailableException>()
              .having((e) => e.code, 'code', 'dll_missing'),
        ),
      );
    });
  });
}
