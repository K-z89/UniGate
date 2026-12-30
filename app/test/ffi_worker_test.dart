import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:unigate/core/core_bridge.dart';

/// Mock worker entry. Behaviour is selected by [CoreWorkerInit.arg]:
///  - 'echo'        reply immediately with op-appropriate payloads
///  - 'slow'        delay 300ms before replying
///  - 'count:<path>' append one line per stats call, delay 50ms
///  - 'hang-first:<path>'  first spawn never replies, later spawns echo
///  - 'crash-first:<path>' first spawn throws, later spawns echo
void mockWorkerMain(CoreWorkerInit init) {
  final mode = '${init.arg ?? 'echo'}';
  var firstSpawn = false;
  if (mode.contains(':')) {
    final marker = File(mode.split(':').skip(1).join(':'));
    firstSpawn = !marker.existsSync();
    if (firstSpawn && !mode.startsWith('count')) {
      marker.createSync(recursive: true);
    }
  }
  final requests = ReceivePort();
  init.replyTo.send(<String, Object?>{
    'type': 'ready',
    'port': requests.sendPort,
  });
  requests.listen((Object? message) async {
    if (message is! Map) return;
    final id = message['id'];
    final op = '${message['op']}';
    final arg = message['arg'] as String?;
    if (firstSpawn && mode.startsWith('hang-first')) return;
    if (firstSpawn && mode.startsWith('crash-first')) {
      throw StateError('mock worker crash');
    }
    if (mode == 'slow') {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    if (mode.startsWith('count') && op == 'stats') {
      File(mode.split(':').skip(1).join(':'))
          .writeAsStringSync('stats\n', mode: FileMode.append);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    Object? data;
    switch (op) {
      case 'status':
        data = <String, Object?>{'running': false};
      case 'stats':
        data = <String, Object?>{
          'available': true,
          'uplink_bps': 10,
          'downlink_bps': 20,
          'uplink_bytes': 100,
          'downlink_bytes': 200,
        };
      case 'probe':
        final payload = jsonDecode(arg ?? '{}') as Map<String, dynamic>;
        final nodes = payload['nodes'] as List<dynamic>;
        data = <String, Object?>{
          'results': <Map<String, Object?>>[
            for (final node in nodes)
              <String, Object?>{
                'id': (node as Map)['id'],
                'delay_ms': 7,
              },
          ],
        };
      default:
        data = <String, Object?>{'op': op, 'arg': arg};
    }
    init.replyTo.send(<String, Object?>{'id': id, 'ok': true, 'data': data});
  });
}

FfiCoreBridge mockBridge(
  String mode, {
  CoreTimeouts timeouts = const CoreTimeouts(),
  int probeChunkSize = 16,
}) =>
    FfiCoreBridge(
      workerEntry: mockWorkerMain,
      workerArg: mode,
      timeouts: timeouts,
      probeChunkSize: probeChunkSize,
    );

void main() {
  group('FfiCoreBridge worker isolate', () {
    test('round-trips calls through the worker', () async {
      final bridge = mockBridge('echo');
      addTearDown(bridge.dispose);
      expect((await bridge.status()).running, isFalse);
      expect((await bridge.stats()).downBps, 20);
      expect(bridge.workerSpawnCount, 1);
      await bridge.status();
      expect(bridge.workerSpawnCount, 1, reason: 'worker is long-lived');
    });

    test('slow core call does not block the calling isolate', () async {
      final bridge = mockBridge('slow');
      addTearDown(bridge.dispose);
      var ticks = 0;
      final ticker = Timer.periodic(
        const Duration(milliseconds: 20),
        (_) => ticks++,
      );
      addTearDown(ticker.cancel);
      await bridge.status();
      ticker.cancel();
      expect(ticks, greaterThan(5),
          reason: 'UI isolate timers must keep firing during FFI calls');
    });

    test('timeout abandons and respawns the worker', () async {
      final dir = await Directory.systemTemp.createTemp('unigate_worker_');
      addTearDown(() => dir.delete(recursive: true));
      final bridge = mockBridge(
        'hang-first:${dir.path}/marker',
        timeouts: const CoreTimeouts(status: Duration(milliseconds: 250)),
      );
      addTearDown(bridge.dispose);
      await expectLater(
        bridge.status(),
        throwsA(
          isA<CoreUnavailableException>()
              .having((e) => e.code, 'code', 'core_timeout'),
        ),
      );
      expect(bridge.workerSpawnCount, 1);
      expect((await bridge.status()).running, isFalse);
      expect(bridge.workerSpawnCount, 2, reason: 'respawned after timeout');
    });

    test('worker crash fails in-flight call and respawns', () async {
      final dir = await Directory.systemTemp.createTemp('unigate_worker_');
      addTearDown(() => dir.delete(recursive: true));
      final bridge = mockBridge('crash-first:${dir.path}/marker');
      addTearDown(bridge.dispose);
      await expectLater(
        bridge.status(),
        throwsA(
          isA<CoreUnavailableException>()
              .having((e) => e.code, 'code', 'core_worker_crashed'),
        ),
      );
      expect((await bridge.status()).running, isFalse);
      expect(bridge.workerSpawnCount, 2);
    });

    test('probe reports progress chunk by chunk', () async {
      final bridge = mockBridge('echo', probeChunkSize: 2);
      addTearDown(bridge.dispose);
      final nodes = <Map<String, dynamic>>[
        for (var i = 0; i < 5; i++)
          <String, dynamic>{'id': 'n$i', 'server': 's$i', 'port': 443},
      ];
      final chunkSizes = <int>[];
      final results = await bridge.probeChunked(
        nodes,
        ProbeKind.tcp,
        onProgress: (chunk) => chunkSizes.add(chunk.length),
      );
      expect(chunkSizes, <int>[2, 2, 1]);
      expect(results.map((r) => r.id), <String>['n0', 'n1', 'n2', 'n3', 'n4']);
      expect(results.every((r) => r.ms == 7), isTrue);
    });

    test('concurrent stats calls coalesce into one worker request', () async {
      final dir = await Directory.systemTemp.createTemp('unigate_worker_');
      addTearDown(() => dir.delete(recursive: true));
      final counter = File('${dir.path}/stats.log');
      final bridge = mockBridge('count:${counter.path}');
      addTearDown(bridge.dispose);
      final results = await Future.wait<CoreStats>(<Future<CoreStats>>[
        for (var i = 0; i < 5; i++) bridge.stats(),
      ]);
      expect(results.every((s) => s.upBps == 10), isTrue);
      expect(counter.readAsLinesSync().length, 1);
      await bridge.stats();
      expect(counter.readAsLinesSync().length, 2,
          reason: 'coalescing only joins in-flight calls');
    });

    test('present but unloadable library yields dll_load_failed', () async {
      final dir = await Directory.systemTemp.createTemp('unigate_worker_');
      addTearDown(() => dir.delete(recursive: true));
      final bogus = File('${dir.path}/unigate.dll')
        ..writeAsStringSync('not a shared library');
      final bridge = FfiCoreBridge(libraryPath: bogus.path);
      addTearDown(bridge.dispose);
      await expectLater(
        bridge.status(),
        throwsA(
          isA<CoreUnavailableException>()
              .having((e) => e.code, 'code', 'dll_load_failed'),
        ),
      );
    });

    test('library without UniGate exports yields core_unavailable', () async {
      const libc = '/lib/x86_64-linux-gnu/libc.so.6';
      if (!File(libc).existsSync()) return;
      final bridge = FfiCoreBridge(libraryPath: libc);
      addTearDown(bridge.dispose);
      await expectLater(
        bridge.status(),
        throwsA(
          isA<CoreUnavailableException>()
              .having((e) => e.code, 'code', 'core_unavailable')
              .having(
                (e) => e.message,
                'message',
                contains('UniGateFree'),
              ),
        ),
      );
    });
  });
}
